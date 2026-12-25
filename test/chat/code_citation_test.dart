import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/chat/chat_find.dart' show ChatFindMarks;
import 'package:baocode/chat/widgets/code_citation.dart';
import 'package:baocode/chat/widgets/table_selection.dart';
import 'package:baocode/chat/widgets/markdown_view.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/workbench_theme.dart';

Future<void> pumpMarkdown(
  WidgetTester tester,
  String data, {
  String? root = '/p',
  void Function(String path, int start, int end)? onOpen,
  CodeColorizer? colorize,
  CodeBlockColorizer? colorizeBlock,
}) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: CodeCitationScope(
        root: root,
        onOpen: onOpen,
        colorize: colorize,
        colorizeBlock: colorizeBlock,
        child: MarkdownView(data),
      ),
    ),
  ),
);

/// [data] in a page that scrolls, as in the chat: code is taller than the
/// window.
Future<void> pumpMarkdownInPage(WidgetTester tester, String data) =>
    tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CodeCitationScope(
            root: '/p',
            child: SingleChildScrollView(child: MarkdownView(data)),
          ),
        ),
      ),
    );

/// Whether the only thing that scrolls inside [of] is sideways.
bool sidewaysOnly(WidgetTester tester, Finder of) => tester
    .stateList<ScrollableState>(
      find.descendant(of: of, matching: find.byType(Scrollable)),
    )
    .every((scroll) => scroll.position.axis == Axis.horizontal);

/// The texts shown, whole.
List<String> texts(WidgetTester tester) => [
  for (final text in tester.widgetList<RichText>(find.byType(RichText)))
    text.text.toPlainText(),
];

void main() {
  group('a citation', () {
    test('is a fence of first and last line and path', () {
      expect(
        CodeCitation.parse('12:15:app/components/Todo.tsx'),
        const CodeCitation(12, 15, 'app/components/Todo.tsx'),
      );
      expect(
        CodeCitation.parse(r'3:3:C:\src\main.dart'),
        const CodeCitation(3, 3, r'C:\src\main.dart'),
      );
      // A last line before the first: the first alone.
      expect(
        CodeCitation.parse('9:2:a.dart'),
        const CodeCitation(9, 9, 'a.dart'),
      );
      for (final other in [
        null,
        '',
        'dart',
        '12:a.dart',
        '0:3:a.dart',
        '1:2:',
      ]) {
        expect(CodeCitation.parse(other), isNull, reason: other);
      }
    });

    test('names its file and lines', () {
      const lines = CodeCitation(14, 16, 'lib/main.dart');
      expect(lines.fileName, 'main.dart');
      expect(lines.lines, 'Ln 14–16');
      expect(const CodeCitation(7, 7, r'lib\a.dart').fileName, 'a.dart');
      expect(const CodeCitation(7, 7, 'a.dart').lines, 'Ln 7');
    });

    test('opens from the folder the agent works in, as its tools do', () {
      expect(
        const CodeCitation(1, 1, 'lib/a.dart').pathIn('/p'),
        '/p/lib/a.dart',
      );
      expect(
        const CodeCitation(1, 1, '/p/lib/a.dart').pathIn('/p'),
        '/p/lib/a.dart',
      );
      expect(const CodeCitation(1, 1, '../q/a.dart').pathIn('/p'), '/q/a.dart');
      expect(const CodeCitation(1, 1, '/etc/hosts').pathIn('/p'), '/etc/hosts');
    });
  });

  group('the card', () {
    const cited = '''
```14:16:lib/main.dart
import 'icons/emoji_sheet.dart';
import 'icons/icon_library.dart';
import 'icons/icon_storage.dart';
```''';

    testWidgets('shows the file, its lines and the code by line number', (
      tester,
    ) async {
      await pumpMarkdown(tester, cited);
      expect(find.byType(CodeCitationCard), findsOneWidget);
      expect(find.byType(MarkdownCodeBlock), findsNothing);
      final shown = texts(tester);
      expect(shown, containsAll(['main.dart', 'Ln 14–16', '14\n15\n16']));
      expect(shown, contains(contains("import 'icons/icon_storage.dart';")));
    });

    testWidgets('the copy button keeps to the title\'s end', (tester) async {
      await pumpMarkdown(tester, cited);
      final card = tester.getRect(find.byType(CodeCitationCard));
      final copy = tester.getRect(find.byIcon(Codicons.copy));
      expect(card.right - copy.right, lessThan(16));
    });

    testWidgets('other fences stay code blocks', (tester) async {
      await pumpMarkdown(tester, '```dart\nvoid main() {}\n```');
      expect(find.byType(CodeCitationCard), findsNothing);
      expect(find.byType(MarkdownCodeBlock), findsOneWidget);
    });

    testWidgets('one still being written is a card already', (tester) async {
      await pumpMarkdown(tester, 'See:\n\n```3:9:lib/a.dart\nfinal a = 1;');
      expect(find.byType(CodeCitationCard), findsOneWidget);
      expect(texts(tester), contains('final a = 1;'));
    });

    testWidgets('a fence in the code does not close it before its lines', (
      tester,
    ) async {
      await pumpMarkdown(tester, '''
```3:6:lib/prompt.dart
const prompt = \'\'\'
```1:2:a.dart
```
Cite so.\'\'\';
```

After.''');
      expect(find.byType(CodeCitationCard), findsOneWidget);
      expect(find.byType(MarkdownCodeBlock), findsNothing);
      final shown = texts(tester);
      expect(shown, contains('3\n4\n5\n6'));
      expect(shown, contains(contains("Cite so.''';")));
      expect(shown, contains('After.'));
    });

    testWidgets('lines left out, the first fence closes it', (tester) async {
      await pumpMarkdown(tester, '''
```3:40:lib/a.dart
final a = 1;
// ...
```

Then:

```dart
void main() {}
```''');
      expect(find.byType(CodeCitationCard), findsOneWidget);
      expect(find.byType(MarkdownCodeBlock), findsOneWidget);
      expect(texts(tester), contains('Then:'));
    });

    testWidgets('a longer fence holds shorter ones', (tester) async {
      await pumpMarkdown(tester, '````1:3:a.md\n```\nx\n```\n````\n\nAfter.');
      expect(find.byType(CodeCitationCard), findsOneWidget);
      expect(texts(tester), containsAll(['1\n2\n3', 'After.']));
    });

    testWidgets('is as tall as its lines, nothing scrolling down in it', (
      tester,
    ) async {
      final code = [for (var i = 0; i < 60; i++) 'line $i'].join('\n');
      await pumpMarkdownInPage(tester, '```1:60:a.txt\n$code\n```');
      final card = find.byType(CodeCitationCard);
      expect(
        tester.getSize(card).height,
        greaterThan(CodeCitationCard.maxCodeHeight * 2),
      );
      expect(sidewaysOnly(tester, card), isTrue);
    });

    testWidgets('its sideways scrollbar is at the card\'s bottom, not the '
        'code\'s', (tester) async {
      final code = [for (var i = 0; i < 60; i++) 'line $i ${'x' * 400}']
          .join('\n');
      await pumpMarkdownInPage(tester, '```1:60:a.txt\n$code\n```');
      final sideways = tester
          .stateList<ScrollableState>(
            find.descendant(
              of: find.byType(CodeCitationCard),
              matching: find.byType(Scrollable),
            ),
          )
          .singleWhere((scroll) => scroll.position.axis == Axis.horizontal);
      final scrollbar = find.byWidgetPredicate(
        (widget) =>
            widget is Scrollbar &&
            widget.controller == sideways.widget.controller,
      );
      final card = tester.getRect(find.byType(CodeCitationCard));
      final bar = tester.getRect(scrollbar);
      expect(card.bottom - bar.bottom, lessThan(2));
    });

    testWidgets('folds to its title', (tester) async {
      await pumpMarkdown(tester, cited);
      final open = tester.getSize(find.byType(CodeCitationCard)).height;
      await tester.tap(find.byIcon(Codicons.chevronDown));
      await tester.pump();
      expect(texts(tester), isNot(contains('14\n15\n16')));
      expect(
        tester.getSize(find.byType(CodeCitationCard)).height,
        lessThan(open / 2),
      );
      await tester.tap(find.byIcon(Codicons.chevronRight));
      await tester.pump();
      expect(texts(tester), contains('14\n15\n16'));
    });

    testWidgets('its file opens there, lines selected', (tester) async {
      final opened = <(String, int, int)>[];
      await pumpMarkdown(
        tester,
        cited,
        onOpen: (path, start, end) => opened.add((path, start, end)),
      );
      await tester.tap(find.text('main.dart'));
      expect(opened, [('/p/lib/main.dart', 14, 16)]);
      // Folding is not opening.
      expect(texts(tester), contains('14\n15\n16'));
    });

    testWidgets('a file outside the agent\'s folder opens too', (tester) async {
      final opened = <String>[];
      await pumpMarkdown(
        tester,
        '```1:1:/etc/hosts\n127.0.0.1 localhost\n```',
        onOpen: (path, _, _) => opened.add(path),
      );
      await tester.tap(find.text('hosts'));
      expect(opened, ['/etc/hosts']);
    });

    testWidgets('code is colored, lines still the same keep theirs', (
      tester,
    ) async {
      const red = TextStyle(color: Color(0xFFFF0000));
      final asked = <(String, String)>[];
      final answers = <Completer<List<List<TextSpan>>?>>[];
      Future<List<List<TextSpan>>?> colorize(String path, String code) {
        asked.add((path, code));
        return (answers..add(Completer())).last.future;
      }

      List<List<TextSpan>> colored(String code) => [
        for (final line in code.split('\n')) [TextSpan(text: line, style: red)],
      ];
      List<String?> redTexts() {
        final texts = <String?>[];
        for (final text in tester.widgetList<RichText>(find.byType(RichText))) {
          text.text.visitChildren((span) {
            if (span is TextSpan && span.style == red) texts.add(span.text);
            return true;
          });
        }
        return texts;
      }

      await pumpMarkdown(
        tester,
        '```1:2:a.dart\nfinal a = 1;',
        colorize: colorize,
      );
      answers.last.complete(colored('final a = 1;'));
      await tester.pump();
      expect(asked, [('a.dart', 'final a = 1;')]);
      expect(redTexts(), ['final a = 1;']);

      // Written on: the first line keeps its colors until the rest's come.
      const both = 'final a = 1;\nfinal b = 2;';
      await pumpMarkdown(tester, '```1:2:a.dart\n$both', colorize: colorize);
      expect(asked.last, ('a.dart', both));
      expect(redTexts(), ['final a = 1;']);
      answers.last.complete(colored(both));
      await tester.pump();
      await tester.pump();
      expect(redTexts(), ['final a = 1;', 'final b = 2;']);
    });
  });

  group('a code block', () {
    testWidgets('is a card titled by its language, without line numbers', (
      tester,
    ) async {
      await pumpMarkdown(tester, '```json title="a.json"\n{"a": 1}\n```');
      expect(find.byType(MarkdownCodeBlock), findsOneWidget);
      final shown = texts(tester);
      expect(shown, containsAll(['json', '{"a": 1}']));
      expect(shown, isNot(contains('1')));
    });

    for (final fence in ['', 'text']) {
      testWidgets('of plain text ("$fence") has no title to fold it', (
        tester,
      ) async {
        await pumpMarkdown(tester, '```$fence\nsame: 45 bytes\n```');
        expect(find.byType(MarkdownCodeBlock), findsOneWidget);
        expect(texts(tester), contains('same: 45 bytes'));
        expect(find.byIcon(Codicons.chevronDown), findsNothing);
        expect(find.byIcon(Codicons.copy), findsOneWidget);
      });
    }

    for (final fence in ['', 'text', 'json']) {
      testWidgets('("$fence") is as tall as its lines, nothing scrolling '
          'down in it', (tester) async {
        final code = [for (var i = 0; i < 80; i++) 'line $i'].join('\n');
        await pumpMarkdownInPage(tester, '```$fence\n$code\n```');
        final card = find.byType(MarkdownCodeBlock);
        expect(
          tester.getSize(card).height,
          greaterThan(CodeCitationCard.maxCodeHeight * 2),
        );
        expect(sidewaysOnly(tester, card), isTrue);
      });
    }

    testWidgets('copies its code', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await pumpMarkdown(tester, '```\nnpm install\nnpm test\n```');
      await tester.tap(find.byIcon(Codicons.copy));
      await tester.pump();
      expect(copied, 'npm install\nnpm test');
      expect(find.byIcon(Codicons.check), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(find.byIcon(Codicons.copy), findsOneWidget);
    });

    for (final fence in ['', 'text']) {
      testWidgets(
        'of plain text ("$fence") hides copy button backdrop until hovered '
        'or copied',
        (tester) async {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            (call) async => null,
          );
          addTearDown(
            () => tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(SystemChannels.platform, null),
          );
          await pumpMarkdown(tester, '```$fence\n${'x' * 120}\n```');
          final card = find.byType(MarkdownCodeBlock);
          BoxDecoration backdrop() =>
              tester
                      .widget<DecoratedBox>(
                        find
                            .ancestor(
                              of: find.byType(CodeBlockIconButton),
                              matching: find.byType(DecoratedBox),
                            )
                            .first,
                      )
                      .decoration
                  as BoxDecoration;
          final expectedOpaque = Color.alphaBlend(
            themeColors['textCodeBlock.background'],
            themeColors['editor.background'],
          );

          // At rest: no opaque backdrop covers the code.
          expect(backdrop().color, Colors.transparent);

          // While hovered: opaque backdrop hides text under the button.
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer();
          addTearDown(mouse.removePointer);
          await mouse.moveTo(tester.getCenter(card));
          await tester.pump();
          expect(backdrop().color, expectedOpaque);

          // After copying and leaving: backdrop stays while checkmark shows.
          await tester.tap(find.byIcon(Codicons.copy));
          await tester.pump();
          await mouse.moveTo(const Offset(-10, -10));
          await tester.pump();
          expect(find.byIcon(Codicons.check), findsOneWidget);
          expect(backdrop().color, expectedOpaque);

          // Once the copied indicator resets: backdrop is transparent again.
          await tester.pump(const Duration(seconds: 2));
          expect(backdrop().color, Colors.transparent);
        },
      );
    }

    testWidgets('a quote is a card that copies its markdown source', (
      tester,
    ) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await pumpMarkdown(tester, '> A **demo** plan.\n>\n> Not run.');
      expect(find.byType(MarkdownQuoteBlock), findsOneWidget);
      final quoteContainer = tester.widget<Container>(
        find
            .descendant(
              of: find.byType(MarkdownQuoteBlock),
              matching: find.byWidgetPredicate(
                (w) => w is Container && w.decoration is BoxDecoration,
              ),
            )
            .first,
      );
      final decoration = quoteContainer.decoration! as BoxDecoration;
      expect(decoration.color, isNull);
      expect(decoration.border, isNotNull);
      await tester.tap(find.byIcon(Codicons.copy));
      await tester.pump();
      expect(copied, 'A **demo** plan.\n\nNot run.');
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets(
      'quote copy preserves ordered lists, line breaks, and inline markdown',
      (tester) async {
        String? copied;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String;
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        const raw =
            '> /goal 完成一次本地功能验收。\n'
            '>\n'
            '> 1. **准备环境。** 核对 `dev` 基线。\n'
            '>\n'
            '> 2. **运行测试。** 用 `Edge` 验证页面。\n'
            '>\n'
            '> 3. **记录结果。** 保留日志并清理临时资源。';
        await pumpMarkdown(tester, raw);
        await tester.tap(find.byIcon(Codicons.copy));
        await tester.pump();
        expect(
          copied,
          '/goal 完成一次本地功能验收。\n'
          '\n'
          '1. **准备环境。** 核对 `dev` 基线。\n'
          '\n'
          '2. **运行测试。** 用 `Edge` 验证页面。\n'
          '\n'
          '3. **记录结果。** 保留日志并清理临时资源。',
        );
        // Plain-text extraction for selection fallback remains intact.
        expect(
          MarkdownView.copyText(raw),
          '/goal 完成一次本地功能验收。\n'
          '1. 准备环境。 核对 dev 基线。\n'
          '2. 运行测试。 用 Edge 验证页面。\n'
          '3. 记录结果。 保留日志并清理临时资源。',
        );
        await tester.pump(const Duration(seconds: 2));
      },
    );

    testWidgets('nested quotes each copy their own unquoted markdown source', (
      tester,
    ) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await pumpMarkdown(
        tester,
        '>\n> Outer **text**\n>\n> > Inner `code`\n> > - item 1\n> > - item 2\n>',
      );
      final quotes = tester
          .widgetList<MarkdownQuoteBlock>(find.byType(MarkdownQuoteBlock))
          .toList();
      expect(quotes, hasLength(2));
      expect(
        quotes[0].text,
        'Outer **text**\n\n> Inner `code`\n> - item 1\n> - item 2',
      );
      expect(quotes[1].text, 'Inner `code`\n- item 1\n- item 2');
      // Tap the outer quote's copy button (the second copy icon in paint order
      // belongs to the outer stack, which is placed after its child subtree).
      final outerCopy = find.descendant(
        of: find.byWidget(quotes[0]),
        matching: find.byIcon(Codicons.copy),
      );
      await tester.tap(outerCopy.last);
      await tester.pump();
      expect(
        copied,
        'Outer **text**\n\n> Inner `code`\n> - item 1\n> - item 2',
      );
      await tester.pump(const Duration(seconds: 2));
    });

    for (final fence in ['dart', '10:49:lib/main.dart']) {
      testWidgets('code in $fence can be drag-copied after scrolling', (
        tester,
      ) async {
        String? copied;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String;
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        final code = [
          for (var i = 0; i < 40; i++) '  line_$i = ${'long_value_' * 20};',
        ].join('\n');
        final page = ScrollController();
        addTearDown(page.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Shortcuts(
                shortcuts: const {
                  SingleActivator(LogicalKeyboardKey.keyC, control: true):
                      CopySelectionTextIntent.copy,
                  SingleActivator(LogicalKeyboardKey.keyC, meta: true):
                      CopySelectionTextIntent.copy,
                },
                child: SelectionArea(
                  // The page scrolls, not the code.
                  child: SingleChildScrollView(
                    controller: page,
                    child: SizedBox(
                      width: 350,
                      child: MarkdownView('```$fence\n$code\n```'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final views = tester.widgetList<SingleChildScrollView>(
          find.byType(SingleChildScrollView),
        );
        final horizontal = views
            .singleWhere((view) => view.scrollDirection == Axis.horizontal)
            .controller!;
        page.jumpTo(18 * 12);
        horizontal.jumpTo(100);
        await tester.pumpAndSettle();
        final finder = find.byWidgetPredicate(
          (widget) => widget is RichText && widget.text.toPlainText() == code,
        );
        final paragraph = tester.renderObject<RenderParagraph>(finder);
        final lineStart = code.indexOf('  line_14');
        // In what shows: past its edge, the code scrolls on toward the drag.
        final selection = TextSelection(
          baseOffset: lineStart + 20,
          extentOffset: lineStart + 27,
        );
        final rect = paragraph.getBoxesForSelection(selection).single.toRect();
        final start = paragraph.localToGlobal(
          Offset(rect.left + 0.5, rect.center.dy),
        );
        final end = paragraph.localToGlobal(
          Offset(rect.right - 0.5, rect.center.dy),
        );
        for (final reverse in [false, true]) {
          copied = null;
          final mouse = await tester.startGesture(
            reverse ? end : start,
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          await mouse.moveTo(reverse ? start : end);
          await tester.pump();
          await mouse.up();
          await tester.pump();
          final modifier = reverse
              ? LogicalKeyboardKey.metaLeft
              : LogicalKeyboardKey.controlLeft;
          await tester.sendKeyDownEvent(modifier);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
          await tester.sendKeyUpEvent(modifier);
          await tester.pump();
          expect(copied, code.substring(selection.start, selection.end));
        }
      });
    }

    /// The paragraphs of the code shown.
    List<RichText> paragraphs(WidgetTester tester) => tester
        .widgetList<RichText>(
          find.descendant(
            of: find.byType(TableSelection),
            matching: find.byType(RichText),
          ),
        )
        .toList();

    testWidgets('written on, lays out only its last lines again', (
      tester,
    ) async {
      final lines = [for (var i = 0; i < 90; i++) 'line_$i = $i;'];
      await pumpMarkdownInPage(tester, '```py\n${lines.join('\n')}');
      final before = paragraphs(tester);
      expect(before, hasLength(3));
      expect(
        before.map((text) => text.text.toPlainText()).join('\n'),
        lines.join('\n'),
      );

      lines.add('line_90 = 90;');
      await pumpMarkdownInPage(tester, '```py\n${lines.join('\n')}');
      final after = paragraphs(tester);
      // The same widgets: not built nor laid out again.
      expect(after[0], same(before[0]));
      expect(after[1], same(before[1]));
      expect(after[2], isNot(same(before[2])));
      expect(
        after.map((text) => text.text.toPlainText()).join('\n'),
        lines.join('\n'),
      );
    });

    testWidgets('copies a line to a line across its paragraphs', (
      tester,
    ) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      // Tall enough for the lines dragged over.
      tester.view
        ..physicalSize = const Size(800, 2400)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final lines = [for (var i = 0; i < 90; i++) 'line_$i = $i;'];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Shortcuts(
              shortcuts: const {
                SingleActivator(LogicalKeyboardKey.keyC, control: true):
                    CopySelectionTextIntent.copy,
              },
              child: SelectionArea(
                child: SingleChildScrollView(
                  child: MarkdownView('```dart\n${lines.join('\n')}\n```'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final shown = paragraphs(tester);
      expect(shown, hasLength(3));
      // From line 38 to 42, the first paragraph's last lines to the next's.
      final first = tester.renderObject<RenderParagraph>(
        find.byWidget(shown[0]),
      );
      final second = tester.renderObject<RenderParagraph>(
        find.byWidget(shown[1]),
      );
      final from = first.getOffsetForCaret(
        TextPosition(offset: lines.take(38).join('\n').length + 1),
        Rect.zero,
      );
      final to = second.getOffsetForCaret(
        TextPosition(offset: lines.skip(40).take(3).join('\n').length),
        Rect.zero,
      );
      final mouse = await tester.startGesture(
        first.localToGlobal(from + const Offset(0.5, 4)),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await mouse.moveTo(second.localToGlobal(to + const Offset(-0.5, 4)));
      await tester.pump();
      await mouse.up();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(copied, lines.sublist(38, 43).join('\n'));
    });

    testWidgets('is colored by its language', (tester) async {
      const red = TextStyle(color: Color(0xFFFF0000));
      final asked = <(String, String)>[];
      await pumpMarkdown(
        tester,
        '```py\nx = 1\n```',
        colorizeBlock: (language, code) async {
          asked.add((language, code));
          return [
            [TextSpan(text: code, style: red)],
          ];
        },
      );
      await tester.pump();
      expect(asked, [('py', 'x = 1')]);
      final colored = <String?>[];
      for (final text in tester.widgetList<RichText>(find.byType(RichText))) {
        text.text.visitChildren((span) {
          if (span is TextSpan && span.style == red) colored.add(span.text);
          return true;
        });
      }
      expect(colored, ['x = 1']);
    });

    testWidgets('another theme colors it again', (tester) async {
      final themes = WorkbenchThemeService.instance;
      await tester.runAsync(themes.initialize);
      var asked = 0;
      Future<List<List<TextSpan>>?> colorize(String language, String code) {
        asked++;
        return Future.value([
          [TextSpan(text: code)],
        ]);
      }

      Future<void> pump() =>
          pumpMarkdown(tester, '```py\nx = 1\n```', colorizeBlock: colorize);
      await pump();
      await tester.pump();
      await pump();
      await tester.pump();
      expect(asked, 1);
      await tester.runAsync(() => themes.setColorTheme('Bao Light'));
      await pump();
      await tester.pump();
      expect(asked, 2);
    });

    testWidgets('without a language is left plain', (tester) async {
      var asked = false;
      await pumpMarkdown(
        tester,
        '```\nx = 1\n```',
        colorizeBlock: (language, code) async {
          asked = true;
          return null;
        },
      );
      await tester.pump();
      expect(asked, isFalse);
    });
  });

  group('wider than there is room for', () {
    /// The sideways scroll view in [of].
    ScrollPosition sideways(WidgetTester tester, Finder of) => tester
        .stateList<ScrollableState>(
          find.descendant(of: of, matching: find.byType(Scrollable)),
        )
        .singleWhere((scroll) => scroll.position.axis == Axis.horizontal)
        .position;

    /// Near [over]'s top left: its center may be off the screen.
    Future<void> hover(WidgetTester tester, Finder over) async {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(
        location: tester.getTopLeft(over) + const Offset(20, 10),
      );
      addTearDown(mouse.removePointer);
      await tester.pump();
    }

    /// Right-clicks near [over]'s top left: its center may be off the screen.
    Future<void> rightClick(WidgetTester tester, Finder over) async {
      await tester.tapAt(
        tester.getTopLeft(over) + const Offset(20, 10),
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
    }

    Future<void> toggleWrap(WidgetTester tester, Finder over) async {
      await rightClick(tester, over);
      await tester.tap(find.text('Word Wrap'));
      await tester.pumpAndSettle();
    }

    final wrapIcon = find.byIcon(Codicons.wordWrap);
    final wrapMenu = find.text('Word Wrap');
    final long = List.filled(60, 'word').join(' ');

    testWidgets('no word-wrap icon button is shown on code blocks or tables', (
      tester,
    ) async {
      await pumpMarkdownInPage(
        tester,
        '```sh\necho $long\n```\n\n```\n$long\n```\n\n'
        '```1:1:a.txt\n$long\n```\n\n'
        '| a | b |\n| --- | --- |\n| $long | $long |\n',
      );
      await tester.pump();
      expect(wrapIcon, findsNothing);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer();
      addTearDown(mouse.removePointer);
      for (final target in [
        find.byType(MarkdownCodeBlock).first,
        find.byType(MarkdownCodeBlock).last,
        find.byType(CodeCitationCard),
        find.byType(Table),
      ]) {
        await mouse.moveTo(tester.getTopLeft(target) + const Offset(20, 10));
        await tester.pump();
        expect(wrapIcon, findsNothing);
      }
    });

    testWidgets('a code block offers Word Wrap in its right-click menu, and '
        'wraps', (tester) async {
      await pumpMarkdownInPage(tester, '```sh\necho $long\nshort\n```');
      await tester.pump();
      final card = find.byType(MarkdownCodeBlock);
      expect(wrapIcon, findsNothing);
      expect(sideways(tester, card).maxScrollExtent, greaterThan(0));
      final height = tester.getSize(card).height;

      await rightClick(tester, card);
      expect(wrapMenu, findsOneWidget);
      expect(find.byIcon(Codicons.menuSelection), findsNothing);
      await tester.tap(wrapMenu);
      await tester.pumpAndSettle();
      expect(sideways(tester, card).maxScrollExtent, 0);
      expect(tester.getSize(card).height, greaterThan(height));

      // Still offered and checked, to scroll sideways again.
      await rightClick(tester, card);
      expect(wrapMenu, findsOneWidget);
      expect(find.byIcon(Codicons.menuSelection), findsOneWidget);
      await tester.tap(wrapMenu);
      await tester.pumpAndSettle();
      expect(sideways(tester, card).maxScrollExtent, greaterThan(0));
      expect(tester.getSize(card).height, height);
    });

    testWidgets('one that fits does not offer Word Wrap', (tester) async {
      await pumpMarkdownInPage(tester, '```sh\necho hi\n```');
      await tester.pump();
      final card = find.byType(MarkdownCodeBlock);
      await rightClick(tester, card);
      expect(wrapMenu, findsNothing);
    });

    testWidgets('a collapsed code block does not offer Word Wrap', (
      tester,
    ) async {
      await pumpMarkdownInPage(tester, '```sh\necho $long\n```');
      await tester.pump();
      final card = find.byType(MarkdownCodeBlock);
      await tester.tap(find.byIcon(Codicons.chevronDown));
      await tester.pump();
      await rightClick(tester, card);
      expect(wrapMenu, findsNothing);
      // Unfolded again, it offers Word Wrap.
      await tester.tap(find.byIcon(Codicons.chevronRight));
      await tester.pump();
      await rightClick(tester, card);
      expect(wrapMenu, findsOneWidget);
    });

    testWidgets('plain text offers Word Wrap in its right-click menu', (
      tester,
    ) async {
      await pumpMarkdownInPage(tester, '```\n$long\n```');
      await tester.pump();
      final card = find.byType(MarkdownCodeBlock);
      expect(wrapIcon, findsNothing);
      await toggleWrap(tester, card);
      expect(sideways(tester, card).maxScrollExtent, 0);
    });

    /// The code's paragraphs, as find marks them: its line numbers left out.
    List<RenderParagraph> codeParagraphs(WidgetTester tester) => tester
        .renderObjectList<RenderParagraph>(
          find.descendant(
            of: find.byType(ChatFindMarks),
            matching: find.byType(RichText),
          ),
        )
        .toList();

    testWidgets('a citation wrapped keeps each number beside its line', (
      tester,
    ) async {
      // Numbers of more than one digit, each on one row.
      final code = '$long\nb\nc';
      await pumpMarkdownInPage(tester, '```98:100:a.txt\n$code\n```');
      await tester.pump();
      final card = find.byType(CodeCitationCard);
      await toggleWrap(tester, card);
      expect(sideways(tester, card).maxScrollExtent, 0);
      final paragraph = codeParagraphs(tester).single;
      // Where line [offset] starts, on the screen.
      double top(int offset) => paragraph
          .localToGlobal(
            paragraph.getOffsetForCaret(
              TextPosition(offset: offset),
              Rect.zero,
            ),
          )
          .dy;
      final row = tester.getSize(find.text('98')).height;
      for (final (number, line) in [('98', 0), ('99', 1), ('100', 2)]) {
        final start = code.split('\n').take(line).join('\n').length;
        expect(
          tester.getTopLeft(find.text(number)).dy,
          moreOrLessEquals(top(line == 0 ? 0 : start + 1)),
        );
        expect(tester.getSize(find.text(number)).height, row);
      }
      // The wrapped first line pushes the second down past one row.
      expect(
        tester.getTopLeft(find.text('99')).dy -
            tester.getTopLeft(find.text('98')).dy,
        greaterThan(row * 1.5),
      );
    });

    // Find, copy and the selection all go by the code's paragraphs: wrapped,
    // they are the very ones, their text whole, only laid out narrower.
    testWidgets('a citation wrapped keeps its paragraphs as they were', (
      tester,
    ) async {
      final lines = [long, '', for (var i = 0; i < 45; i++) 'line_$i'];
      await pumpMarkdownInPage(
        tester,
        '```1:${lines.length}:a.txt\n${lines.join('\n')}\n```',
      );
      await tester.pump();
      final before = codeParagraphs(tester);
      expect(before, hasLength(2));
      String text(List<RenderParagraph> shown) =>
          shown.map((paragraph) => paragraph.text.toPlainText()).join('\n');
      expect(text(before), lines.join('\n'));

      final card = find.byType(CodeCitationCard);
      for (final wrapped in [true, false]) {
        await toggleWrap(tester, card);
        // It did wrap, and back: a number of its own beside each line.
        expect(find.text('3'), wrapped ? findsOneWidget : findsNothing);
        expect(
          sideways(tester, card).maxScrollExtent,
          wrapped ? 0 : greaterThan(0),
        );
        final after = codeParagraphs(tester);
        expect(after, hasLength(2));
        for (var j = 0; j < 2; j++) {
          expect(after[j], same(before[j]));
        }
        expect(text(after), lines.join('\n'));
        // A search across lines still finds them in one paragraph.
        expect(
          RegExp(r'line_0\s+line_1').hasMatch(after[0].text.toPlainText()),
          isTrue,
        );
        if (!wrapped) continue;
        // The second paragraph's numbers beside their lines too.
        final second = after[1];
        for (final (number, offset) in [
          ('41', 0),
          ('42', lines[40].length + 1),
        ]) {
          expect(
            tester.getTopLeft(find.text(number)).dy,
            moreOrLessEquals(
              second
                  .localToGlobal(
                    second.getOffsetForCaret(
                      TextPosition(offset: offset),
                      Rect.zero,
                    ),
                  )
                  .dy,
            ),
          );
        }
      }
    });

    testWidgets('a citation wrapped, written on, builds only its new numbers', (
      tester,
    ) async {
      final lines = [long, for (var i = 0; i < 50; i++) 'line_$i'];
      Future<void> pump() => pumpMarkdownInPage(
        tester,
        '```1:${lines.length}:a.txt\n${lines.join('\n')}',
      );
      await pump();
      await tester.pump();
      await toggleWrap(tester, find.byType(CodeCitationCard));
      Widget number(String text) => tester.widget<Text>(find.text(text));
      final before = [
        for (final n in ['1', '41', '51']) number(n),
      ];

      lines.add('line_50');
      await pump();
      final after = [
        for (final n in ['1', '41', '51']) number(n),
      ];
      for (var i = 0; i < before.length; i++) {
        expect(after[i], same(before[i]));
      }
      expect(find.text('52'), findsOneWidget);
    });

    testWidgets('a citation wrapped copies its blank lines', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final code = '$long\nfirst\n\nlast';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Shortcuts(
              shortcuts: const {
                SingleActivator(LogicalKeyboardKey.keyC, control: true):
                    CopySelectionTextIntent.copy,
              },
              child: SelectionArea(
                child: CodeCitationScope(
                  root: '/p',
                  child: SingleChildScrollView(
                    child: MarkdownView('```1:4:a.txt\n$code\n```'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await toggleWrap(tester, find.byType(CodeCitationCard));
      final paragraph = codeParagraphs(tester).single;
      Offset at(int offset) => paragraph.localToGlobal(
        paragraph.getOffsetForCaret(TextPosition(offset: offset), Rect.zero),
      );
      final from = code.indexOf('first');
      final mouse = await tester.startGesture(
        at(from) + const Offset(0.5, 4),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await mouse.moveTo(at(code.length) + const Offset(-0.5, 4));
      await tester.pump();
      await mouse.up();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(copied, 'first\n\nlast');
    });

    testWidgets('a table offers Word Wrap in its right-click menu, and fits '
        'the width', (tester) async {
      await pumpMarkdownInPage(
        tester,
        '| a | b |\n| --- | --- |\n| $long | $long |\n',
      );
      await tester.pump();
      final table = find.byType(Table);
      await hover(tester, table);
      expect(wrapIcon, findsNothing);

      await rightClick(tester, table);
      expect(wrapMenu, findsOneWidget);
      expect(find.byIcon(Codicons.menuSelection), findsNothing);
      await tester.tap(wrapMenu);
      await tester.pumpAndSettle();
      expect(sideways(tester, find.byType(MarkdownView)).maxScrollExtent, 0);
      expect(
        tester.getSize(table).width,
        lessThanOrEqualTo(tester.getSize(find.byType(MarkdownView)).width),
      );

      // Still offered and checked, to unwrap back to sideways scroll.
      await rightClick(tester, table);
      expect(wrapMenu, findsOneWidget);
      expect(find.byIcon(Codicons.menuSelection), findsOneWidget);
      await tester.tap(wrapMenu);
      await tester.pumpAndSettle();
      expect(
        sideways(tester, find.byType(MarkdownView)).maxScrollExtent,
        greaterThan(0),
      );
    });

    testWidgets('a wrapped table with a long unbreakable token keeps all '
        'columns within the width', (tester) async {
      final token = 'a' * 160;
      await pumpMarkdownInPage(
        tester,
        '| path | note |\n| --- | --- |\n| $token | tail |\n',
      );
      await tester.pump();
      final table = find.byType(Table);
      await toggleWrap(tester, table);
      final viewRect = tester.getRect(find.byType(MarkdownView));
      expect(sideways(tester, find.byType(MarkdownView)).maxScrollExtent, 0);
      expect(tester.getSize(table).width, lessThanOrEqualTo(viewRect.width));
      expect(
        tester.getRect(find.text('tail')).right,
        lessThanOrEqualTo(viewRect.right),
      );
    });

    testWidgets('a table that fits does not offer Word Wrap', (tester) async {
      await pumpMarkdownInPage(tester, '| a | b |\n| --- | --- |\n| 1 | 2 |\n');
      await tester.pump();
      await rightClick(tester, find.byType(Table));
      expect(wrapMenu, findsNothing);
    });
  });
}
