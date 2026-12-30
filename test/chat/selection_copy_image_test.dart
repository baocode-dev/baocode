import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:bao_editor/monaco/flutter/lines_diff.dart'
    show linesDiffInlineCharacters;
import 'package:bao_editor/textmate/textmate_syntax.dart';
import 'package:baocode/chat/chat_feed.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer_draft.dart';
import 'package:baocode/chat/edit_detail.dart';
import 'package:baocode/chat/selection/chat_selection.dart';
import 'package:baocode/chat/side_panel/file_open.dart';
import 'package:baocode/chat/step_folds.dart';
import 'package:baocode/chat/user_message_style.dart';
import 'package:baocode/chat/widgets/agent_message_block.dart';
import 'package:baocode/chat/widgets/code_citation.dart';
import 'package:baocode/chat/widgets/command_step.dart';
import 'package:baocode/chat/widgets/fold_line.dart';
import 'package:baocode/chat/widgets/markdown_view.dart';
import 'package:baocode/chat/widgets/mermaid_code_block.dart';
import 'package:baocode/chat/widgets/reply_image.dart';
import 'package:baocode/chat/widgets/scroll_edge_fade.dart';
import 'package:baocode/icons/icon_library.dart';
import 'package:baocode/icons/site_icons.dart';
import 'package:baocode/ide/ide_notifications.dart';
import 'package:baocode/ide/selection_bubble.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:super_sliver_list/super_sliver_list.dart';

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

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Locale? locale,
  IdeNotifications? notifications,
}) {
  Widget body = child;
  if (notifications != null) {
    body = IdeNotificationsScope(notifications: notifications, child: body);
  }
  return tester.pumpWidget(
    MaterialApp(
      locale: locale,
      theme: buildAppTheme(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: body),
    ),
  );
}

Uint8List _solidPng(int width, int height, int r, int g, int b) {
  final pic = img.Image(width: width, height: height);
  img.fill(pic, color: img.ColorRgba8(r, g, b, 255));
  return Uint8List.fromList(img.encodePng(pic));
}

Future<
  ({
    int width,
    int height,
    Color corner,
    bool hasInk,
    bool hasColor,
    bool hasForbiddenColor,
  })
>
_inspectPng(
  ImageAttachment image, {
  Color? targetColor,
  Color? forbiddenColor,
  int targetTolerance = 4,
}) async {
  final codec = await ui.instantiateImageCodec(image.bytes);
  final frame = await codec.getNextFrame();
  final decoded = frame.image;
  try {
    final pixels = (await decoded.toByteData())!;
    final corner = Color.fromARGB(
      pixels.getUint8(3),
      pixels.getUint8(0),
      pixels.getUint8(1),
      pixels.getUint8(2),
    );
    final tr = targetColor == null ? 0 : (targetColor.r * 255).round();
    final tg = targetColor == null ? 0 : (targetColor.g * 255).round();
    final tb = targetColor == null ? 0 : (targetColor.b * 255).round();
    int? fr, fg, fb;
    if (forbiddenColor != null) {
      final a = forbiddenColor.a;
      fr = ((forbiddenColor.r * a + corner.r * (1 - a)) * 255).round();
      fg = ((forbiddenColor.g * a + corner.g * (1 - a)) * 255).round();
      fb = ((forbiddenColor.b * a + corner.b * (1 - a)) * 255).round();
    }
    var hasInk = false;
    var hasColor = false;
    var hasForbiddenColor = false;
    for (var i = 0; i < pixels.lengthInBytes; i += 4) {
      final r = pixels.getUint8(i);
      final g = pixels.getUint8(i + 1);
      final b = pixels.getUint8(i + 2);
      final a = pixels.getUint8(i + 3);
      if (a != (corner.a * 255).round() ||
          r != (corner.r * 255).round() ||
          g != (corner.g * 255).round() ||
          b != (corner.b * 255).round()) {
        hasInk = true;
      }
      if (targetColor != null &&
          (r - tr).abs() <= targetTolerance &&
          (g - tg).abs() <= targetTolerance &&
          (b - tb).abs() <= targetTolerance) {
        hasColor = true;
      }
      if (fr != null &&
          (r - fr).abs() <= 3 &&
          (g - fg!).abs() <= 3 &&
          (b - fb!).abs() <= 3) {
        hasForbiddenColor = true;
      }
    }
    return (
      width: decoded.width,
      height: decoded.height,
      corner: corner,
      hasInk: hasInk,
      hasColor: hasColor,
      hasForbiddenColor: hasForbiddenColor,
    );
  } finally {
    decoded.dispose();
    codec.dispose();
  }
}

RenderParagraph _paragraphContaining(WidgetTester tester, String needle) =>
    tester.renderObject<RenderParagraph>(
      find
          .descendant(
            of: find.byType(SuperListView),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is RichText &&
                  widget.text.toPlainText().contains(needle),
            ),
          )
          .first,
    );

Offset _charCenter(RenderParagraph paragraph, int index) {
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: index, extentOffset: index + 1),
  );
  final box = boxes.first;
  return paragraph.localToGlobal(
    Offset((box.left + box.right) / 2, (box.top + box.bottom) / 2),
  );
}

Future<ImageAttachment> _waitForWrite(
  WidgetTester tester,
  Completer<ImageAttachment> written,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 6));
  while (!written.isCompleted && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(written.isCompleted, isTrue, reason: 'expected clipboard PNG write');
  return written.future;
}

void main() {
  tearDown(() {
    ReplyImageBranding.shown.value = true;
    debugWriteReplyImage = null;
  });

  group('resolveSelectionImageBlocks', () {
    test('snaps partial assistant selection to inclusive top-level blocks', () {
      const md =
          '# Title\n\nFirst paragraph.\n\n- Bullet A\n- Bullet B\n\n```dart\nfinal x = 1;\n```\n\nClosing note.';
      final items = <ChatItem>[const AssistantTextItem(md, finalReply: true)];
      final folds = StepFolds.of(items.length, (i) => items[i], live: false);

      final single = resolveSelectionImageBlocks(
        selected: [
          (index: 0, whole: false, blocks: {const MarkdownBlockSpan(1, 1)}),
        ],
        itemCount: items.length,
        itemAt: (i) => items[i],
        rowAt: (i) => folds.rowAt(i, items[i], (_) => false),
        isExpanded: (_) => false,
        isFoldOpen: (_) => false,
        summaryOf: (f) => FoldSummary.of(f.start, f.end, (i) => items[i]),
      );
      expect(single, hasLength(1));
      final singleBlock = single.single as AssistantMarkdownImageBlock;
      expect(singleBlock.blockRange, (start: 1, end: 1));

      final span = resolveSelectionImageBlocks(
        selected: [
          (
            index: 0,
            whole: false,
            blocks: {
              const MarkdownBlockSpan(1, 1),
              const MarkdownBlockSpan(3, 3),
            },
          ),
        ],
        itemCount: items.length,
        itemAt: (i) => items[i],
        rowAt: (i) => folds.rowAt(i, items[i], (_) => false),
        isExpanded: (_) => false,
        isFoldOpen: (_) => false,
        summaryOf: (f) => FoldSummary.of(f.start, f.end, (i) => items[i]),
      );
      expect(span, hasLength(1));
      final spanBlock = span.single as AssistantMarkdownImageBlock;
      expect(spanBlock.blockRange, (start: 1, end: 3));
    });

    test('resolves cross-turn assistant tail -> user bubble -> closed work fold -> assistant reply and skips hidden steps', () {
      final items = <ChatItem>[
        const UserMessageItem(
          text: 'Earlier turn',
          worked: Duration(seconds: 5),
        ),
        const AssistantTextItem(
          '- Item 1\n- Item 2\n\nTail summary paragraph.',
          finalReply: true,
        ),
        const UserMessageItem(
          text: 'Follow-up prompt',
          worked: Duration(minutes: 2, seconds: 32),
        ),
        const ToolCallItem(
          kind: ToolKind.read,
          target: 'a.dart',
          status: ToolStatus.succeeded,
        ),
        const ToolCallItem(
          kind: ToolKind.command,
          target: 'flutter test',
          status: ToolStatus.succeeded,
        ),
        const ThinkingItem(text: 'Reasoning', tokens: 120, seconds: 5),
        const AssistantTextItem('Final response paragraph.', finalReply: true),
      ];
      final folds = StepFolds.of(items.length, (i) => items[i], live: false);

      final blocks = resolveSelectionImageBlocks(
        selected: [
          (index: 1, whole: false, blocks: {const MarkdownBlockSpan(1, 1)}),
          (index: 2, whole: true, blocks: const {}),
          (index: 3, whole: true, blocks: const {}),
          (index: 4, whole: true, blocks: const {}),
          (index: 5, whole: true, blocks: const {}),
          (index: 6, whole: false, blocks: {const MarkdownBlockSpan(0, 0)}),
        ],
        itemCount: items.length,
        itemAt: (i) => items[i],
        rowAt: (i) => folds.rowAt(i, items[i], (_) => false),
        isExpanded: (_) => false,
        isFoldOpen: (_) => false,
        summaryOf: (f) => FoldSummary.of(f.start, f.end, (i) => items[i]),
      );

      expect(blocks, hasLength(4));
      expect(blocks[0], isA<AssistantMarkdownImageBlock>());
      expect((blocks[0] as AssistantMarkdownImageBlock).blockRange, (
        start: 1,
        end: 1,
      ));
      expect(blocks[1], isA<ChatItemImageBlock>());
      expect(
        ((blocks[1] as ChatItemImageBlock).item as UserMessageItem).text,
        'Follow-up prompt',
      );
      expect(blocks[2], isA<WorkFoldImageBlock>());
      expect(
        (blocks[2] as WorkFoldImageBlock).worked,
        const Duration(minutes: 2, seconds: 32),
      );
      expect(blocks[3], isA<AssistantMarkdownImageBlock>());
      expect((blocks[3] as AssistantMarkdownImageBlock).blockRange, (
        start: 0,
        end: 0,
      ));
    });

    test(
      'distinguishes work fold line vs item body on an expanded fold row',
      () {
        final items = <ChatItem>[
          const UserMessageItem(text: 'Prompt', worked: Duration(seconds: 12)),
          const ToolCallItem(
            kind: ToolKind.read,
            target: 'lib/a.dart',
            status: ToolStatus.succeeded,
          ),
          const AssistantTextItem('Done.', finalReply: true),
        ];
        final folds = StepFolds.of(items.length, (i) => items[i], live: false);

        final foldOnly = resolveSelectionImageBlocks(
          selected: const [
            (index: 1, whole: false, blocks: {ChatSelectionPart.workFold}),
          ],
          itemCount: items.length,
          itemAt: (i) => items[i],
          rowAt: (i) => folds.rowAt(i, items[i], (_) => true),
          isExpanded: (_) => false,
          isFoldOpen: (_) => true,
          summaryOf: (f) => FoldSummary.of(f.start, f.end, (i) => items[i]),
        );
        expect(foldOnly, hasLength(1));
        expect(foldOnly.single, isA<WorkFoldImageBlock>());

        final itemOnly = resolveSelectionImageBlocks(
          selected: const [
            (index: 1, whole: false, blocks: {ChatSelectionPart.itemBody}),
          ],
          itemCount: items.length,
          itemAt: (i) => items[i],
          rowAt: (i) => folds.rowAt(i, items[i], (_) => true),
          isExpanded: (_) => false,
          isFoldOpen: (_) => true,
          summaryOf: (f) => FoldSummary.of(f.start, f.end, (i) => items[i]),
        );
        expect(itemOnly, hasLength(1));
        expect(itemOnly.single, isA<ChatItemImageBlock>());
      },
    );

    test(
      'returns empty list for empty, blank, out-of-bounds, or hidden items',
      () {
        final items = <ChatItem>[
          const AssistantTextItem('   \n  '),
          const LiveStatusItem('Working', visible: false),
        ];
        final folds = StepFolds.of(items.length, (i) => items[i], live: false);
        final blocks = resolveSelectionImageBlocks(
          selected: const [
            (index: -1, whole: true, blocks: {}),
            (index: 0, whole: true, blocks: {}),
            (index: 1, whole: true, blocks: {}),
            (index: 99, whole: true, blocks: {}),
          ],
          itemCount: items.length,
          itemAt: (i) => items[i],
          rowAt: (i) => folds.rowAt(i, items[i], (_) => false),
          isExpanded: (_) => false,
          isFoldOpen: (_) => false,
          summaryOf: (f) => FoldSummary.of(f.start, f.end, (i) => items[i]),
        );
        expect(blocks, isEmpty);
      },
    );
  });

  group('Pre-flight volume circuit breaker', () {
    test('rejects selections exceeding block, char, or image ceilings', () {
      final tooManyBlocks = [
        for (var i = 0; i <= replyImageMaxBlocks; i++)
          const AssistantMarkdownImageBlock('Short line.'),
      ];
      expect(exceedsSelectionImageLimits(tooManyBlocks), isTrue);

      final tooManyChars = [
        AssistantMarkdownImageBlock('a' * (replyImageMaxChars + 1)),
      ];
      expect(exceedsSelectionImageLimits(tooManyChars), isTrue);

      // A small single-block slice inside a huge markdown document still passes.
      final hugeMd =
          'Small opening paragraph.\n\n${'x' * (replyImageMaxChars + 5000)}';
      expect(
        exceedsSelectionImageLimits([
          AssistantMarkdownImageBlock(hugeMd, blockRange: (start: 0, end: 0)),
        ]),
        isFalse,
      );

      final tinyPng = _solidPng(8, 8, 255, 0, 255);
      final tooManyImages = [
        ChatItemImageBlock(
          UserMessageItem(
            text: 'Images',
            images: [
              for (var i = 0; i <= replyImageMaxPrewarmImages; i++)
                ImageAttachment(
                  bytes: tinyPng,
                  mediaType: 'image/png',
                  number: i + 1,
                ),
            ],
          ),
        ),
      ];
      expect(exceedsSelectionImageLimits(tooManyImages), isTrue);
    });

    testWidgets(
      'renderSelectionBlocksImage short-circuits before prewarming oversized selections',
      (tester) async {
        late BuildContext captured;
        await _pump(
          tester,
          Builder(
            builder: (context) {
              captured = context;
              return const SizedBox.shrink();
            },
          ),
        );

        final hugeBlocks = [
          for (var i = 0; i <= replyImageMaxBlocks; i++)
            const AssistantMarkdownImageBlock('Block entry'),
        ];
        final image = await tester.runAsync(
          () => renderSelectionBlocksImage(captured, hugeBlocks),
        );
        expect(image, isNull);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Selection bubble Copy as Image in ChatHistoryView', () {
    testWidgets(
      'partial drag inside one paragraph snaps to that complete single block with zero selection highlight',
      (tester) async {
        tester.view
          ..physicalSize = const Size(960, 720)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        const p0 = 'Introductory heading paragraph that must be excluded.';
        const p1 =
            'Middle target paragraph with enough words to partially select.';
        const p2 = 'Trailing paragraph that must also be excluded from export.';
        const markdown = '# Heading\n\n$p0\n\n$p1\n\n$p2';
        expect(MarkdownView.topLevelBlockCount(markdown), 4);

        final written = Completer<ImageAttachment>();
        debugWriteReplyImage = (image) async {
          if (!written.isCompleted) written.complete(image);
          return true;
        };

        final feed = _Feed([
          const UserMessageItem(text: 'Explain', worked: Duration(seconds: 2)),
          const AssistantTextItem(markdown, finalReply: true),
        ]);
        addTearDown(feed.dispose);

        await _pump(
          tester,
          ChatHistoryView(feed: feed, onQuote: (_) {}, onQuoteAside: (_) {}),
        );
        await tester.pumpAndSettle();

        final target = _paragraphContaining(tester, p1);
        final drag = await tester.startGesture(
          _charCenter(target, 7),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(_charCenter(target, 18));
        await tester.pumpAndSettle();
        await drag.up();
        await tester.pumpAndSettle();

        final bubble = find.byType(SelectionBubble);
        expect(bubble, findsOneWidget);
        final copyImgBtn = find.descendant(
          of: bubble,
          matching: find.text('Copy as Image'),
        );
        expect(copyImgBtn, findsOneWidget);

        await tester.tap(copyImgBtn);
        await tester.pump();

        final exported = await _waitForWrite(tester, written);
        expect(exported.mediaType, 'image/png');

        await tester.pump();
        expect(
          find.descendant(of: bubble, matching: find.text('Copied')),
          findsOneWidget,
        );
        await tester.pump(const Duration(milliseconds: 950));
        await tester.pumpAndSettle();
        expect(bubble, findsNothing);

        final historyCtx = tester.element(find.byType(ChatHistoryView));
        final comparison = await tester.runAsync(() async {
          final full = await renderMarkdownReplyImage(
            historyCtx,
            markdown,
            contentWidth: 760,
          );
          final singleOnly = await renderSelectionBlocksImage(
            historyCtx,
            const [
              AssistantMarkdownImageBlock(
                markdown,
                blockRange: (start: 2, end: 2),
              ),
            ],
            contentWidth: 760,
          );
          return (
            exported: await _inspectPng(
              exported,
              forbiddenColor: AppColors.textSelection,
            ),
            full: await _inspectPng(full!),
            singleOnly: await _inspectPng(singleOnly!),
          );
        });

        expect(comparison!.exported.hasInk, isTrue);
        expect(comparison.exported.hasForbiddenColor, isFalse);
        expect(comparison.exported.height, comparison.singleOnly.height);
        expect(comparison.exported.height, lessThan(comparison.full.height));
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'partial selection inside a fenced code block alone snaps to the complete highlighted code block',
      (tester) async {
        tester.view
          ..physicalSize = const Size(960, 760)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        const highlightColor = Color(0xFF00E5FF);
        const markdown = '''
Excluded opening paragraph.

```dart
final firstLine = 1;
final secondLine = 2;
final thirdLine = 3;
```

Excluded closing paragraph.
''';
        expect(MarkdownView.topLevelBlockCount(markdown), 3);

        final written = Completer<ImageAttachment>();
        debugWriteReplyImage = (image) async {
          if (!written.isCompleted) written.complete(image);
          return true;
        };

        final feed = _Feed([
          const UserMessageItem(text: 'Code please'),
          const AssistantTextItem(markdown, finalReply: true),
        ]);
        addTearDown(feed.dispose);

        await _pump(
          tester,
          CodeCitationScope(
            colorizeBlock: (language, code) async => [
              for (final line in code.split('\n'))
                [
                  TextSpan(
                    text: line,
                    style: const TextStyle(color: highlightColor),
                  ),
                ],
            ],
            child: ChatHistoryView(feed: feed),
          ),
        );
        await tester.pumpAndSettle();

        final codeP = _paragraphContaining(tester, 'final secondLine');
        final drag = await tester.startGesture(
          _charCenter(codeP, 6),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(_charCenter(codeP, 14));
        await tester.pumpAndSettle();
        await drag.up();
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byType(SelectionBubble),
            matching: find.text('Copy as Image'),
          ),
        );
        await tester.pump();

        final exported = await _waitForWrite(tester, written);
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pumpAndSettle();

        final historyCtx = tester.element(find.byType(ChatHistoryView));
        final stats = await tester.runAsync(() async {
          final codeOnly = await renderSelectionBlocksImage(historyCtx, const [
            AssistantMarkdownImageBlock(
              markdown,
              blockRange: (start: 1, end: 1),
            ),
          ], contentWidth: 760);
          final full = await renderMarkdownReplyImage(
            historyCtx,
            markdown,
            contentWidth: 760,
          );
          return (
            exported: await _inspectPng(
              exported,
              targetColor: highlightColor,
              forbiddenColor: AppColors.textSelection,
            ),
            codeOnly: await _inspectPng(codeOnly!),
            full: await _inspectPng(full!),
          );
        });

        expect(stats!.exported.hasColor, isTrue);
        expect(stats.exported.hasForbiddenColor, isFalse);
        expect(stats.exported.height, stats.codeOnly.height);
        expect(stats.exported.height, lessThan(stats.full.height));
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'aligns selections spanning blockquote, table, Mermaid diagram, and math block cleanly',
      (tester) async {
        MermaidCodeBlock.clearCache();
        tester.view
          ..physicalSize = const Size(960, 960)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        const markdown = '''
Excluded prelude paragraph.

> Quoted highlight sentence inside blockquote.

| Name | Value |
| --- | --- |
| Alpha | 100 |
| Beta | 200 |

```mermaid
flowchart LR
  A[Input] --> B[Output]
```

\$\$
E = mc^2
\$\$

Excluded epilogue paragraph.
''';
        expect(MarkdownView.topLevelBlockCount(markdown), 6);

        final written = Completer<ImageAttachment>();
        debugWriteReplyImage = (image) async {
          if (!written.isCompleted) written.complete(image);
          return true;
        };

        final feed = _Feed([
          const UserMessageItem(text: 'Show rich blocks'),
          const AssistantTextItem(markdown, finalReply: true),
        ]);
        addTearDown(feed.dispose);

        await _pump(tester, ChatHistoryView(feed: feed));
        await tester.pumpAndSettle();

        final quoteP = _paragraphContaining(tester, 'Quoted highlight');
        final tableP = _paragraphContaining(tester, 'Beta');
        final drag = await tester.startGesture(
          _charCenter(quoteP, 3),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(_charCenter(tableP, 2));
        await tester.pumpAndSettle();
        await drag.up();
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byType(SelectionBubble),
            matching: find.text('Copy as Image'),
          ),
        );
        await tester.pump();

        final exported = await _waitForWrite(tester, written);
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pumpAndSettle();

        final historyCtx = tester.element(find.byType(ChatHistoryView));
        final stats = await tester.runAsync(() async {
          final quoteAndTable = await renderSelectionBlocksImage(
            historyCtx,
            const [
              AssistantMarkdownImageBlock(
                markdown,
                blockRange: (start: 1, end: 2),
              ),
            ],
            contentWidth: 760,
          );
          final mermaidAndMath = await renderSelectionBlocksImage(
            historyCtx,
            const [
              AssistantMarkdownImageBlock(
                markdown,
                blockRange: (start: 3, end: 4),
              ),
            ],
            contentWidth: 760,
          );
          return (
            exported: await _inspectPng(
              exported,
              forbiddenColor: AppColors.textSelection,
            ),
            quoteAndTable: await _inspectPng(quoteAndTable!),
            mermaidAndMath: await _inspectPng(mermaidAndMath!),
          );
        });

        expect(stats!.exported.hasInk, isTrue);
        expect(stats.exported.hasForbiddenColor, isFalse);
        expect(stats.exported.height, stats.quoteAndTable.height);
        expect(stats.mermaidAndMath.hasInk, isTrue);
        expect(MermaidCodeBlock.hasPendingRenders, isFalse);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'cross-turn drag (assistant tail + user bubble + work fold + assistant reply) exports clean multi-turn card in zh',
      (tester) async {
        tester.view
          ..physicalSize = const Size(980, 820)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        const reply1 = '''
- **模块 A**：已完成单元测试补全。
- **模块 B**：待配置校验通过后合并。

上述两项检查全部通过后，本周发布清单即可收口。
''';
        const userPrompt = '请问定时任务支持哪些触发模式，能否按表达式或延迟时间调度？';
        const reply2 =
            '`schedule-cli` 已支持 `--cron` 周期表达式与 `--in` 延迟触发，相关回归测试全部通过。';

        final written = Completer<ImageAttachment>();
        debugWriteReplyImage = (image) async {
          if (!written.isCompleted) written.complete(image);
          return true;
        };

        final feed = _Feed([
          const UserMessageItem(
            text: '先看下本周发布进度',
            worked: Duration(minutes: 4, seconds: 36),
          ),
          const AssistantTextItem(reply1, finalReply: true),
          const UserMessageItem(
            text: userPrompt,
            worked: Duration(minutes: 2, seconds: 32),
          ),
          const ToolCallItem(
            kind: ToolKind.read,
            target: 'a.dart',
            status: ToolStatus.succeeded,
          ),
          const ToolCallItem(
            kind: ToolKind.read,
            target: 'b.dart',
            status: ToolStatus.succeeded,
          ),
          const ToolCallItem(
            kind: ToolKind.command,
            target: 'flutter test',
            status: ToolStatus.succeeded,
          ),
          const ThinkingItem(
            text: 'Checked scheduler',
            tokens: 200,
            seconds: 5,
          ),
          const AssistantTextItem(reply2, finalReply: true),
        ]);
        addTearDown(feed.dispose);

        await _pump(
          tester,
          ChatHistoryView(feed: feed, onQuote: (_) {}, onQuoteAside: (_) {}),
          locale: const Locale('zh'),
        );
        await tester.pumpAndSettle();

        final startP = _paragraphContaining(tester, '上述两项检查全部通过');
        final endP = _paragraphContaining(tester, '周期表达式');

        final drag = await tester.startGesture(
          _charCenter(startP, 3),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(_charCenter(endP, 16));
        await tester.pumpAndSettle();
        await drag.up();
        await tester.pumpAndSettle();

        final copyImgBtn = find.descendant(
          of: find.byType(SelectionBubble),
          matching: find.text('复制为图片'),
        );
        expect(copyImgBtn, findsOneWidget);
        await tester.tap(copyImgBtn);
        await tester.pump();

        final exported = await _waitForWrite(tester, written);
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pumpAndSettle();

        final historyCtx = tester.element(find.byType(ChatHistoryView));
        final stats = await tester.runAsync(() async {
          final onlyReply2 = await renderMarkdownReplyImage(
            historyCtx,
            reply2,
            contentWidth: 760,
          );
          final withFullReply1 = await renderSelectionBlocksImage(historyCtx, [
            const AssistantMarkdownImageBlock(reply1),
            const ChatItemImageBlock(UserMessageItem(text: userPrompt)),
            WorkFoldImageBlock(
              worked: const Duration(minutes: 2, seconds: 32),
              edits: (files: 0, added: 0, removed: 0),
              tally: StepTally([for (var i = 3; i <= 6; i++) feed.itemAt(i)]),
            ),
            const AssistantMarkdownImageBlock(reply2),
          ], contentWidth: 760);
          return (
            exported: await _inspectPng(
              exported,
              targetColor: AppColors.bubbleFill,
              forbiddenColor: AppColors.textSelection,
            ),
            onlyReply2: await _inspectPng(onlyReply2!),
            withFullReply1: await _inspectPng(withFullReply1!),
          );
        });

        expect(stats!.exported.hasInk, isTrue);
        expect(stats.exported.hasForbiddenColor, isFalse);
        expect(stats.exported.height, greaterThan(stats.onlyReply2.height));
        expect(stats.exported.height, lessThan(stats.withFullReply1.height));
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'pure UserMessageBubble selection exports full un-collapsed multi-line user bubble',
      (tester) async {
        tester.view
          ..physicalSize = const Size(960, 720)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        const multiLinePrompt =
            'Line one of user message\nLine two of user message\nLine three of user message\nLine four of user message\nLine five of user message\nLine six of user message';

        final written = Completer<ImageAttachment>();
        debugWriteReplyImage = (image) async {
          if (!written.isCompleted) written.complete(image);
          return true;
        };

        final feed = _Feed([
          const UserMessageItem(text: multiLinePrompt),
          const AssistantTextItem('Not selected reply.'),
        ]);
        addTearDown(feed.dispose);

        await _pump(tester, ChatHistoryView(feed: feed));
        await tester.pumpAndSettle();

        final bubbleP = _paragraphContaining(tester, 'Line one of user');
        final drag = await tester.startGesture(
          _charCenter(bubbleP, 5),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(_charCenter(bubbleP, 12));
        await tester.pumpAndSettle();
        await drag.up();
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byType(SelectionBubble),
            matching: find.text('Copy as Image'),
          ),
        );
        await tester.pump();

        final exported = await _waitForWrite(tester, written);
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pumpAndSettle();

        final historyCtx = tester.element(find.byType(ChatHistoryView));
        final stats = await tester.runAsync(() async {
          final shortBubble = await renderSelectionBlocksImage(
            historyCtx,
            const [ChatItemImageBlock(UserMessageItem(text: 'Line one'))],
            contentWidth: 760,
          );
          return (
            exported: await _inspectPng(
              exported,
              forbiddenColor: AppColors.textSelection,
            ),
            shortBubble: await _inspectPng(shortBubble!),
          );
        });

        expect(stats!.exported.hasInk, isTrue);
        expect(stats.exported.hasForbiddenColor, isFalse);
        expect(
          stats.exported.height,
          greaterThan(stats.shortBubble.height + 160),
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'right-click context menu exports PNG on valid selection and warns on whitespace-only selection',
      (tester) async {
        tester.view
          ..physicalSize = const Size(960, 720)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final notifications = IdeNotifications();
        addTearDown(notifications.dispose);

        final written = Completer<ImageAttachment>();
        debugWriteReplyImage = (image) async {
          if (!written.isCompleted) written.complete(image);
          return true;
        };

        final feed = _Feed([
          const UserMessageItem(text: 'Ask'),
          const AssistantTextItem('Context   menu paragraph text.'),
        ]);
        addTearDown(feed.dispose);

        await _pump(
          tester,
          ChatHistoryView(feed: feed),
          notifications: notifications,
        );
        await tester.pumpAndSettle();

        // 1. Select only spaces ("   ") and invoke Copy as Image from right-click menu.
        final p = _paragraphContaining(tester, 'Context');
        final drag = await tester.startGesture(
          _charCenter(p, 7),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(_charCenter(p, 9));
        await tester.pumpAndSettle();
        await drag.up();
        await tester.pumpAndSettle();

        await tester.tapAt(
          _charCenter(p, 8),
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        expect(find.text('Copy as Image'), findsOneWidget);
        await tester.tap(find.text('Copy as Image'));
        await tester.pumpAndSettle();

        expect(written.isCompleted, isFalse);
        expect(notifications.notifications, hasLength(1));
        expect(
          notifications.notifications.single.severity,
          IdeSeverity.warning,
        );

        // 2. Right-click directly on a real word and copy as image cleanly.
        await tester.tapAt(_charCenter(p, 2), kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        await tester.tapAt(
          _charCenter(p, 15),
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Copy as Image'));
        await tester.pump();

        final exported = await _waitForWrite(tester, written);
        expect(exported.mediaType, 'image/png');
        expect(exported.bytes, isNotEmpty);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'expanded CommandStep and AgentMessageCard export full un-clipped body without command menu button',
      (tester) async {
        tester.view
          ..physicalSize = const Size(960, 860)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final longOutput = [
          for (var i = 1; i <= 40; i++) 'output line $i with diagnostic text',
        ].join('\n');
        const agentBody =
            'Expanded helper report line one.\n\nExpanded helper report line two with details.';

        final written = Completer<ImageAttachment>();
        debugWriteReplyImage = (image) async {
          if (!written.isCompleted) written.complete(image);
          return true;
        };

        final feed = _Feed([
          const UserMessageItem(text: 'Run check'),
          TerminalItem(
            command: 'echo diagnostics',
            description: 'Run diagnostics',
            output: longOutput,
            status: CommandStatus.succeeded,
          ),
          const AssistantTextItem('Intermediate check note.'),
          const UserMessageItem(text: agentBody, fromAgent: 'helper'),
          const AssistantTextItem('Summary finished.'),
        ]);
        addTearDown(feed.dispose);

        await _pump(tester, ChatHistoryView(feed: feed));
        await tester.pumpAndSettle();

        // Expand both the CommandStep and the AgentMessageCard in live view.
        await tester.tap(
          find.textContaining('Run diagnostics', findRichText: true),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('helper'));
        await tester.pumpAndSettle();

        // Verify live view shows the expanded agent body and command menu icon.
        expect(find.byIcon(Icons.more_horiz_rounded), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is RichText &&
                w.text.toPlainText().contains('Expanded helper report'),
          ),
          findsWidgets,
        );

        // Select from inside expanded CommandStep into expanded AgentMessageCard.
        final cmdP = _paragraphContaining(tester, 'output line 1');
        final agentP = _paragraphContaining(tester, 'Expanded helper report');
        final drag = await tester.startGesture(
          _charCenter(cmdP, 0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(_charCenter(agentP, 12));
        await tester.pumpAndSettle();
        await drag.up();
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byType(SelectionBubble),
            matching: find.text('Copy as Image'),
          ),
        );
        await tester.pump();

        final exported = await _waitForWrite(tester, written);
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pumpAndSettle();

        final historyCtx = tester.element(find.byType(ChatHistoryView));
        final stats = await tester.runAsync(() async {
          final collapsedBoth = await renderSelectionBlocksImage(historyCtx, [
            ChatItemImageBlock(feed.itemAt(1), expanded: false),
            const AssistantMarkdownImageBlock('Intermediate check note.'),
            ChatItemImageBlock(feed.itemAt(3), expanded: false),
          ], contentWidth: 760);
          final agentExpandedOnly = await renderSelectionBlocksImage(
            historyCtx,
            [ChatItemImageBlock(feed.itemAt(3), expanded: true)],
            contentWidth: 760,
          );
          final agentCollapsedOnly = await renderSelectionBlocksImage(
            historyCtx,
            [ChatItemImageBlock(feed.itemAt(3), expanded: false)],
            contentWidth: 760,
          );
          return (
            exported: await _inspectPng(exported),
            collapsedBoth: await _inspectPng(collapsedBoth!),
            agentExpandedOnly: await _inspectPng(agentExpandedOnly!),
            agentCollapsedOnly: await _inspectPng(agentCollapsedOnly!),
          );
        });

        // Un-clipped 40-line command output (40 * ~18px = ~720px logical -> >1400px
        // at 2x) far exceeds live StepBody's 240px maxHeight (480px at 2x).
        expect(stats!.exported.height, greaterThan(1200));
        expect(stats.exported.height, greaterThan(stats.collapsedBoth.height));
        // Expanded AgentMessageCard preserves its full body rather than collapsing.
        expect(
          stats.agentExpandedOnly.height,
          greaterThan(stats.agentCollapsedOnly.height + 40),
        );

        // Directly verify snapshot widget purity: no command menu button,
        // no maxHeight scroll clipping, and no ScrollEdgeFade.
        await _pump(
          tester,
          MarkdownSnapshotScope(
            child: CommandStep(
              command: 'echo diagnostics',
              description: 'Run diagnostics',
              output: longOutput,
              expanded: true,
            ),
          ),
        );
        await tester.pump();
        expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);
        expect(find.byType(SingleChildScrollView), findsNothing);
        expect(find.byType(ScrollEdgeFade), findsNothing);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'image-bearing tool steps and fold lines prewarm exact resized cache keys and paint real pixels',
      (tester) async {
        // Large 1200x800 solid magenta PNG: exceeds both contentImageMaxWidth
        // (480) and StepThumbnails (32x18), exercising exact ResizeImage keys.
        const magenta = Color(0xFFFF00FF);
        final magentaBytes = _solidPng(1200, 800, 255, 0, 255);
        final attachment = ImageAttachment(
          bytes: magentaBytes,
          mediaType: 'image/png',
          name: 'shot.png',
        );

        final existence = FileExistence(
          (path) async => path == '/workspace/shot.png',
        );
        addTearDown(existence.dispose);

        late BuildContext captured;
        await _pump(
          tester,
          FileOpenScope(
            root: '/workspace',
            onOpen: (_) {},
            existence: existence,
            readBytes: (path) async => path == '/workspace/shot.png'
                ? magentaBytes
                : (throw StateError('missing $path')),
            child: Builder(
              builder: (context) {
                captured = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        final results = await tester.runAsync(() async {
          // 1. Collapsed WorkFoldLine with inline image thumbnail (StepThumbnails).
          final foldInline = await renderSelectionBlocksImage(
            captured,
            [
              WorkFoldImageBlock(
                worked: const Duration(seconds: 8),
                edits: (files: 0, added: 0, removed: 0),
                images: [(image: attachment, file: null)],
                expanded: false,
              ),
            ],
            contentWidth: 640,
            branding: false,
          );
          // 2. Collapsed WorkFoldLine with file-backed thumbnail (StepFileThumbnails).
          final foldFile = await renderSelectionBlocksImage(
            captured,
            [
              const WorkFoldImageBlock(
                worked: Duration(seconds: 8),
                edits: (files: 0, added: 0, removed: 0),
                imageFiles: ['/workspace/shot.png'],
                expanded: false,
              ),
            ],
            contentWidth: 640,
            branding: false,
          );
          // 3. ImageStep (ToolKind.image) rendering full ContentImage resized to 480*2.
          final imageStep = await renderSelectionBlocksImage(
            captured,
            [
              ChatItemImageBlock(
                ToolCallItem(
                  kind: ToolKind.image,
                  tool: 'generate_image',
                  target: 'diagram',
                  status: ToolStatus.succeeded,
                  images: [attachment],
                ),
              ),
            ],
            contentWidth: 640,
            branding: false,
          );
          return (
            foldInline: await _inspectPng(
              foldInline!,
              targetColor: magenta,
              targetTolerance: 10,
            ),
            foldFile: await _inspectPng(
              foldFile!,
              targetColor: magenta,
              targetTolerance: 10,
            ),
            imageStep: await _inspectPng(
              imageStep!,
              targetColor: magenta,
              targetTolerance: 10,
            ),
          );
        });

        expect(
          results!.foldInline.hasColor,
          isTrue,
          reason: 'inline StepThumbnails must paint real prewarmed pixels',
        );
        expect(
          results.foldFile.hasColor,
          isTrue,
          reason:
              'file-backed StepFileThumbnails must paint real prewarmed pixels',
        );
        expect(
          results.imageStep.hasColor,
          isTrue,
          reason: 'ImageStep ContentImage must paint real pixels, not shimmer',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'switching selection or cancelling mid-render never overwrites clipboard with stale image and never swallows new clicks',
      (tester) async {
        tester.view
          ..physicalSize = const Size(960, 760)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        const colorA = Color(0xFFFF3B30);
        const colorB = Color(0xFF34C759);
        final gateA = Completer<List<List<TextSpan>>>();

        final written = <ImageAttachment>[];
        debugWriteReplyImage = (image) async {
          written.add(image);
          return true;
        };

        final notifications = IdeNotifications();
        addTearDown(notifications.dispose);

        const markdown = '''
```dart
final tokenAlpha = 1;
```

```dart
final tokenBeta = 2;
```
''';
        final feed = _Feed([
          const UserMessageItem(text: 'Compare blocks'),
          const AssistantTextItem(markdown, finalReply: true),
        ]);
        addTearDown(feed.dispose);

        var gateTriggered = false;
        await _pump(
          tester,
          CodeCitationScope(
            colorizeBlock: (language, code) {
              if (code.contains('tokenAlpha')) {
                if (!gateTriggered) {
                  gateTriggered = true;
                  // Return immediately for initial live chat paint; pause only
                  // on the offscreen snapshot render triggered below.
                  return Future.value([
                    [
                      TextSpan(
                        text: code,
                        style: const TextStyle(color: colorA),
                      ),
                    ],
                  ]);
                }
                return gateA.future;
              }
              return Future.value([
                [
                  TextSpan(
                    text: code,
                    style: const TextStyle(color: colorB),
                  ),
                ],
              ]);
            },
            child: ChatHistoryView(feed: feed),
          ),
          notifications: notifications,
        );
        await tester.pumpAndSettle();

        // 1. Select block A (tokenAlpha) and tap Copy as Image (pauses on gateA).
        final alphaP = _paragraphContaining(tester, 'tokenAlpha');
        final dragA = await tester.startGesture(
          _charCenter(alphaP, 0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await dragA.moveTo(_charCenter(alphaP, 12));
        await tester.pumpAndSettle();
        await dragA.up();
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byType(SelectionBubble),
            matching: find.text('Copy as Image'),
          ),
        );
        await tester.pump();
        expect(written, isEmpty);

        // 2. While A is still rendering, drag a new selection on block B
        //    (tokenBeta) and immediately tap Copy as Image.
        final betaP = _paragraphContaining(tester, 'tokenBeta');
        final dragB = await tester.startGesture(
          _charCenter(betaP, 0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await dragB.moveTo(_charCenter(betaP, 12));
        await tester.pumpAndSettle();
        await dragB.up();
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byType(SelectionBubble),
            matching: find.text('Copy as Image'),
          ),
        );
        await tester.pump();

        // Wait for B to finish and write to clipboard (must not be swallowed).
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (written.isEmpty && DateTime.now().isBefore(deadline)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(written, hasLength(1));

        // 3. Now release stale request A; it must NOT overwrite clipboard or notify.
        gateA.complete([
          [
            const TextSpan(
              text: 'final tokenAlpha = 1;',
              style: TextStyle(color: colorA),
            ),
          ],
        ]);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pumpAndSettle();

        expect(written, hasLength(1), reason: 'stale render must not write');
        expect(notifications.notifications, isEmpty);

        final inspected = await tester.runAsync(
          () => _inspectPng(written.single, targetColor: colorB),
        );
        expect(
          inspected!.hasColor,
          isTrue,
          reason: 'clipboard must hold selection B image, not stale A',
        );

        // 4. Cancel mid-render by dismissing bubble: stale render must not
        //    write to clipboard or notify when it finishes.
        final cancelGate = Completer<List<List<TextSpan>>>();
        final cancelFeed = _Feed([
          const UserMessageItem(text: 'Cancel test'),
          const AssistantTextItem('```dart\nfinal cancelToken = 3;\n```'),
        ]);
        addTearDown(cancelFeed.dispose);
        var cancelLiveDone = false;
        written.clear();
        const outsideKey = Key('outside-cancel');
        await _pump(
          tester,
          Column(
            children: [
              Expanded(
                child: CodeCitationScope(
                  colorizeBlock: (language, code) {
                    if (!cancelLiveDone) {
                      cancelLiveDone = true;
                      return Future.value([
                        [TextSpan(text: code)],
                      ]);
                    }
                    return cancelGate.future;
                  },
                  child: ChatHistoryView(feed: cancelFeed),
                ),
              ),
              const SizedBox(key: outsideKey, height: 60),
            ],
          ),
          notifications: notifications,
        );
        await tester.pumpAndSettle();

        final cancelP = _paragraphContaining(tester, 'cancelToken');
        final dragC = await tester.startGesture(
          _charCenter(cancelP, 0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await dragC.moveTo(_charCenter(cancelP, 11));
        await tester.pumpAndSettle();
        await dragC.up();
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byType(SelectionBubble),
            matching: find.text('Copy as Image'),
          ),
        );
        await tester.pump();

        // Dismiss bubble by clicking outside while render is still paused.
        await tester.tapAt(
          tester.getCenter(find.byKey(outsideKey)),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();

        cancelGate.complete([
          [const TextSpan(text: 'final cancelToken = 3;')],
        ]);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(written, isEmpty);
        expect(notifications.notifications, isEmpty);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'scrolled-off start endpoint still snaps to its exact markdown block range',
      (tester) async {
        tester.view
          ..physicalSize = const Size(960, 420)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        const firstReply =
            'Excluded top paragraph of early reply.\n\nSelected tail block of early reply.';
        final items = <ChatItem>[
          const UserMessageItem(text: 'Early question'),
          const AssistantTextItem(firstReply),
          for (var i = 0; i < 10; i++) ...[
            UserMessageItem(text: 'Spacer question $i'),
            AssistantTextItem(
              'Spacer reply $i line one.\n\nSpacer reply $i line two.',
            ),
          ],
          const UserMessageItem(text: 'Final question'),
          const AssistantTextItem(
            'Selected head block of final reply.\n\nExcluded bottom block of final reply.',
          ),
        ];

        final written = Completer<ImageAttachment>();
        debugWriteReplyImage = (image) async {
          if (!written.isCompleted) written.complete(image);
          return true;
        };

        final feed = _Feed(items);
        addTearDown(feed.dispose);

        await _pump(tester, ChatHistoryView(feed: feed));
        await tester.pumpAndSettle();

        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        scrollable.position.jumpTo(scrollable.position.minScrollExtent);
        await tester.pumpAndSettle();

        final startP = _paragraphContaining(
          tester,
          'Selected tail block of early reply',
        );
        final gesture = await tester.startGesture(
          _charCenter(startP, 10),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await gesture.moveTo(_charCenter(startP, 16));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is RichText &&
                w.text.toPlainText().contains('Selected tail block of early'),
          ),
          findsNothing,
        );

        final endP = _paragraphContaining(
          tester,
          'Selected head block of final reply',
        );
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.tapAt(
          _charCenter(endP, 12),
          kind: PointerDeviceKind.mouse,
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byType(SelectionBubble),
            matching: find.text('Copy as Image'),
          ),
        );
        await tester.pump();

        final exported = await _waitForWrite(tester, written);
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pumpAndSettle();

        final historyCtx = tester.element(find.byType(ChatHistoryView));
        final stats = await tester.runAsync(() async {
          final withFullEndpoints = await renderSelectionBlocksImage(
            historyCtx,
            [
              const AssistantMarkdownImageBlock(firstReply),
              for (var i = 2; i < items.length - 1; i++)
                switch (items[i]) {
                  AssistantTextItem(:final text) => AssistantMarkdownImageBlock(
                    text,
                  ),
                  final other => ChatItemImageBlock(other),
                },
              AssistantMarkdownImageBlock(
                (items.last as AssistantTextItem).text,
              ),
            ],
            contentWidth: 760,
          );
          return (
            exported: await _inspectPng(exported),
            withFullEndpoints: await _inspectPng(withFullEndpoints!),
          );
        });

        expect(stats!.exported.hasInk, isTrue);
        expect(stats.exported.height, lessThan(stats.withFullEndpoints.height));
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'guards against rapid double-tap on the same selection and notifies on clipboard write failure',
      (tester) async {
        tester.view
          ..physicalSize = const Size(960, 720)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final gate = Completer<bool>();
        var writes = 0;
        debugWriteReplyImage = (image) {
          writes++;
          return gate.future;
        };

        final notifications = IdeNotifications();
        addTearDown(notifications.dispose);

        final feed = _Feed([
          const UserMessageItem(text: 'Test'),
          const AssistantTextItem('Tap guard target sentence.'),
        ]);
        addTearDown(feed.dispose);

        await _pump(
          tester,
          ChatHistoryView(feed: feed),
          notifications: notifications,
        );
        await tester.pumpAndSettle();

        final p = _paragraphContaining(tester, 'Tap guard target');
        final drag = await tester.startGesture(
          _charCenter(p, 0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(_charCenter(p, 12));
        await tester.pumpAndSettle();
        await drag.up();
        await tester.pumpAndSettle();

        final copyImgBtn = find.descendant(
          of: find.byType(SelectionBubble),
          matching: find.text('Copy as Image'),
        );
        await tester.tap(copyImgBtn);
        await tester.tap(copyImgBtn);
        await tester.pump();

        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (writes == 0 && DateTime.now().isBefore(deadline)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(writes, 1);

        gate.complete(false);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pumpAndSettle();

        expect(find.byType(SelectionBubble), findsNothing);
        expect(notifications.notifications, hasLength(1));
        expect(
          notifications.notifications.single.severity,
          IdeSeverity.warning,
        );
        expect(
          notifications.notifications.single.message,
          'Could not copy selection as an image.',
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  });

  group('Dual-theme offscreen rendering (Bao Light & Obsidian Indigo)', () {
    testWidgets(
      'renders cross-turn selection cards cleanly in Bao Light and Obsidian Indigo',
      (tester) async {
        tester.view
          ..physicalSize = const Size(980, 760)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final themes = WorkbenchThemeService.instance;
        await tester.runAsync(themes.initialize);
        final previousTheme = themes.colorThemeId;
        final previousStyle = UserMessageStyle.current.value;
        UserMessageStyle.current.value = UserMessageStyle.bubble;
        addTearDown(() {
          UserMessageStyle.current.value = previousStyle;
          return tester.runAsync(() => themes.setColorTheme(previousTheme));
        });

        const reply1 = '''
- **任务 1**：完成配置读取模块重构。

以上改动验收完毕后即可准备发布说明。
''';
        const userPrompt = '定时任务触发后会自动保存执行日志吗？';
        const reply2 = '''
支持，执行记录会按时间顺序写入本地日志。

```dart
final blocks = resolveSelectionImageBlocks(
  selected: selection.selectedItemBlocks(),
  itemCount: feed.itemCount,
);
```

| 主题 | 背景色 | 选区高亮残留 |
| --- | --- | --- |
| Bao Light | 浅色编辑区 | 0 像素 |
| Obsidian Indigo | 深色曜石靛光 | 0 像素 |
''';

        final tally = StepTally([
          const ToolCallItem(
            kind: ToolKind.read,
            target: 'a.dart',
            status: ToolStatus.succeeded,
          ),
          const ToolCallItem(
            kind: ToolKind.command,
            target: 'flutter test',
            status: ToolStatus.succeeded,
          ),
          const ThinkingItem(text: 'Checked', tokens: 150, seconds: 5),
        ]);

        for (final themeName in ['Bao Light', 'Obsidian Indigo']) {
          await tester.runAsync(() => themes.setColorTheme(themeName));
          late BuildContext captured;
          await _pump(
            tester,
            Builder(
              builder: (context) {
                captured = context;
                return const SizedBox.shrink();
              },
            ),
            locale: const Locale('zh'),
          );
          await tester.pump();

          final blocks = <ReplyImageBlock>[
            const AssistantMarkdownImageBlock(
              reply1,
              blockRange: (start: 1, end: 1),
            ),
            const ChatItemImageBlock(UserMessageItem(text: userPrompt)),
            WorkFoldImageBlock(
              worked: const Duration(minutes: 1, seconds: 15),
              edits: (files: 0, added: 0, removed: 0),
              tally: tally,
            ),
            const AssistantMarkdownImageBlock(reply2),
          ];

          final image = await tester.runAsync(
            () => renderSelectionBlocksImage(
              captured,
              blocks,
              contentWidth: 720,
              branding: true,
            ),
          );
          expect(image, isNotNull);

          final expectedBg = themeColors['editor.background'].withValues(
            alpha: 1.0,
          );
          final inspected = await tester.runAsync(
            () => _inspectPng(image!, forbiddenColor: AppColors.textSelection),
          );
          expect(inspected!.corner, expectedBg);
          expect(inspected.hasInk, isTrue);
          expect(inspected.hasForbiddenColor, isFalse);
          expect(inspected.width, (720 + 56) * 2);
        }

        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  });

  group('Offscreen snapshot completeness (favicons, SVGs, animations, async assets)', () {
    Uint8List solidSvg(String hex) => Uint8List.fromList(
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
        '<rect x="0" y="0" width="24" height="24" fill="$hex"/></svg>',
      ),
    );

    testWidgets(
      'WorkFoldLine, StepsFoldLine, and WebFetch/WebSearch tool rows paint real SVG & PNG favicons from cold cache',
      (tester) async {
        final previousSiteIcons = SiteIcons.current;
        addTearDown(() => SiteIcons.current = previousSiteIcons);

        const svgColor = Color(0xFFFF00AA);
        const pngColor = Color(0xFF00EE55);
        final library = IconLibrary();
        await tester.runAsync(() async {
          await library.add(solidSvg('#FF00AA'), name: 'svg-site.example');
          await library.add(
            _solidPng(32, 32, 0, 238, 85),
            name: 'png-site.example',
          );
        });
        SiteIcons.current = SiteIcons(
          library: library,
          fetch: (_, _) async => null,
        );

        late BuildContext captured;
        await _pump(
          tester,
          Builder(
            builder: (context) {
              captured = context;
              return const SizedBox.shrink();
            },
          ),
          locale: const Locale('zh'),
        );
        await tester.pump();

        // Clear caches to simulate cold offscreen render (including 1x -> 2x DPR miss).
        svg.cache.clear();
        PaintingBinding.instance.imageCache.clear();

        final webIcons = <FoldWebIcon>[
          FoldWebSiteIcon(Uri.parse('https://svg-site.example/docs')),
          FoldWebSiteIcon(Uri.parse('https://png-site.example/home')),
          const FoldWebSearchIcon(),
          const FoldWebBrowserIcon(),
          FoldWebSiteIcon(Uri.parse('https://fallback.example')),
          for (var i = 0; i < 7; i++)
            FoldWebSiteIcon(Uri.parse('https://extra$i.example')),
        ];
        final tally = StepTally(const [
          ToolCallItem(
            kind: ToolKind.web,
            tool: 'WebFetch',
            target: 'https://svg-site.example/docs',
          ),
          ToolCallItem(kind: ToolKind.command, target: 'ls'),
          ThinkingItem(text: 'Reasoning', tokens: 60, seconds: 6),
        ]);

        final blocks = <ReplyImageBlock>[
          WorkFoldImageBlock(
            worked: const Duration(minutes: 1, seconds: 20),
            edits: (files: 0, added: 0, removed: 0),
            tally: tally,
            webIcons: webIcons,
          ),
          StepsFoldImageBlock(tally: tally, webIcons: webIcons),
          const ChatItemImageBlock(
            ToolCallItem(
              kind: ToolKind.web,
              tool: 'WebFetch',
              target: 'https://png-site.example/page',
            ),
          ),
          ChatItemImageBlock(
            ToolCallItem(
              kind: ToolKind.web,
              tool: 'WebSearch',
              target: 'query',
              output:
                  'Results: ${jsonEncode([
                    {'title': 'SVG', 'url': 'https://svg-site.example/1'},
                    {'title': 'PNG', 'url': 'https://png-site.example/2'},
                  ])}',
            ),
          ),
        ];

        final result = await tester.runAsync(() async {
          final image = await renderSelectionBlocksImage(
            captured,
            blocks,
            contentWidth: 720,
            branding: false,
          );
          expect(image, isNotNull);
          // Also verify fallback-only icons (globe & browser SVG) paint real ink
          // compared to an icon-less fold line of the same text.
          final globeOnly = await renderSelectionBlocksImage(
            captured,
            [
              WorkFoldImageBlock(
                worked: const Duration(minutes: 1, seconds: 20),
                edits: (files: 0, added: 0, removed: 0),
                tally: tally,
                webIcons: const [FoldWebSearchIcon(), FoldWebBrowserIcon()],
              ),
            ],
            contentWidth: 720,
            branding: false,
          );
          final noIcons = await renderSelectionBlocksImage(
            captured,
            [
              WorkFoldImageBlock(
                worked: const Duration(minutes: 1, seconds: 20),
                edits: (files: 0, added: 0, removed: 0),
                tally: tally,
              ),
            ],
            contentWidth: 720,
            branding: false,
          );
          Future<int> inkPixels(ImageAttachment pic) async {
            final codec = await ui.instantiateImageCodec(pic.bytes);
            final frame = await codec.getNextFrame();
            final decoded = frame.image;
            try {
              final data = (await decoded.toByteData())!;
              final bg = data.getUint32(0);
              var count = 0;
              for (var i = 0; i < data.lengthInBytes; i += 4) {
                if (data.getUint32(i) != bg) count++;
              }
              return count;
            } finally {
              decoded.dispose();
              codec.dispose();
            }
          }

          return (
            svg: await _inspectPng(
              image!,
              targetColor: svgColor,
              targetTolerance: 14,
            ),
            png: await _inspectPng(
              image,
              targetColor: pngColor,
              targetTolerance: 14,
            ),
            globeInk: await inkPixels(globeOnly!),
            noIconsInk: await inkPixels(noIcons!),
          );
        });

        expect(
          result!.svg.hasColor,
          isTrue,
          reason: 'SVG favicon pixels must be painted in offscreen snapshot',
        );
        expect(
          result.png.hasColor,
          isTrue,
          reason: 'PNG favicon pixels must be painted in offscreen snapshot',
        );
        expect(
          result.globeInk,
          greaterThan(result.noIconsInk + 200),
          reason:
              'Search globe and browser fallback badges must paint visible ink',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'SiteIcons async fetch settles into painted favicons and stalled hosts stay bounded',
      (tester) async {
        final previousSiteIcons = SiteIcons.current;
        addTearDown(() => SiteIcons.current = previousSiteIcons);

        const asyncColor = Color(0xFFFF6600);
        SiteIcons.current = SiteIcons(
          library: IconLibrary(),
          fetch: (site, take) async {
            if (site.host == 'fast.example') {
              await Future<void>.delayed(const Duration(milliseconds: 20));
              return take(_solidPng(24, 24, 255, 102, 0));
            }
            // Simulate an unreachable host that hangs forever.
            return Completer<IconImage?>().future;
          },
        );

        late BuildContext captured;
        await _pump(
          tester,
          Builder(
            builder: (context) {
              captured = context;
              return const SizedBox.shrink();
            },
          ),
        );
        await tester.pump();

        svg.cache.clear();
        PaintingBinding.instance.imageCache.clear();

        final sw = Stopwatch()..start();
        final inspected = await tester.runAsync(() async {
          final image = await renderSelectionBlocksImage(
            captured,
            [
              WorkFoldImageBlock(
                worked: const Duration(seconds: 12),
                edits: (files: 0, added: 0, removed: 0),
                webIcons: [
                  FoldWebSiteIcon(Uri.parse('https://fast.example/a')),
                  FoldWebSiteIcon(Uri.parse('https://stalled.example/b')),
                ],
              ),
            ],
            contentWidth: 640,
            branding: false,
          );
          expect(image, isNotNull);
          return _inspectPng(
            image!,
            targetColor: asyncColor,
            targetTolerance: 14,
          );
        });
        sw.stop();

        expect(inspected!.hasColor, isTrue);
        // Must respect prewarm bound rather than hanging on stalled.example.
        expect(sw.elapsedMilliseconds, lessThan(2500));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'LiveStatusItem (ActivityRow) and KernelSwitchBlock paint visible ink without animation-opacity freeze',
      (tester) async {
        late BuildContext captured;
        await _pump(
          tester,
          ChatKernelScope(
            kernelId: 'antigravity-acp',
            child: Builder(
              builder: (context) {
                captured = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        await tester.pump();

        svg.cache.clear();
        PaintingBinding.instance.imageCache.clear();

        final results = await tester.runAsync(() async {
          final activityImg = await renderSelectionBlocksImage(
            captured,
            const [
              ChatItemImageBlock(
                LiveStatusItem('Compacting conversation', visible: true),
              ),
            ],
            contentWidth: 600,
            branding: false,
          );
          final switchImg = await renderSelectionBlocksImage(
            captured,
            const [
              ChatItemImageBlock(
                KernelSwitchItem(
                  fromKernel: 'claude-code',
                  toKernel: 'antigravity-acp',
                ),
              ),
            ],
            contentWidth: 600,
            branding: false,
          );
          expect(activityImg, isNotNull);
          expect(switchImg, isNotNull);
          return (
            activity: await _inspectPng(activityImg!),
            kernelSwitch: await _inspectPng(switchImg!),
          );
        });

        // Previously ActivityRow._Reveal froze at opacity 0 and rendered zero ink.
        expect(results!.activity.hasInk, isTrue);
        expect(results.activity.height, greaterThan(48 * 2));
        expect(results.kernelSwitch.hasInk, isTrue);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'ChatHistoryView selection Copy as Image preserves WorkFoldLine site favicons and +7 badge',
      (tester) async {
        tester.view
          ..physicalSize = const Size(980, 820)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final previousSiteIcons = SiteIcons.current;
        addTearDown(() => SiteIcons.current = previousSiteIcons);

        const faviconColor = Color(0xFFE000CC);
        const pngFaviconColor = Color(0xFF00D084);
        final library = IconLibrary();
        await tester.runAsync(() async {
          await library.add(solidSvg('#E000CC'), name: 'site0.example');
          await library.add(
            _solidPng(32, 32, 0, 208, 132),
            name: 'site1.example',
          );
        });
        SiteIcons.current = SiteIcons(
          library: library,
          fetch: (_, _) async => null,
        );

        final written = Completer<ImageAttachment>();
        debugWriteReplyImage = (image) async {
          if (!written.isCompleted) written.complete(image);
          return true;
        };

        final items = <ChatItem>[
          const UserMessageItem(
            text: '上网搜一下 bestK 是谁',
            worked: Duration(minutes: 1, seconds: 20),
          ),
          for (var i = 0; i < 12; i++)
            ToolCallItem(
              kind: ToolKind.web,
              tool: 'WebFetch',
              target: 'https://site$i.example/page',
            ),
          const ThinkingItem(text: '整理搜索结果', tokens: 120, seconds: 6),
          const AssistantTextItem(
            'bestK 是一位活跃的开源贡献者，此处验证顶部折叠行的网站图标完整渲染。',
            finalReply: true,
          ),
        ];
        final feed = _Feed(items);
        addTearDown(feed.dispose);

        await _pump(
          tester,
          ChatHistoryView(feed: feed),
          locale: const Locale('zh'),
        );
        await tester.pumpAndSettle();
        expect(find.text('+7'), findsOneWidget);

        final userP = _paragraphContaining(tester, '上网搜一下');
        final replyP = _paragraphContaining(tester, '完整渲染');
        final drag = await tester.startGesture(
          _charCenter(userP, 0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(_charCenter(replyP, 12));
        await tester.pumpAndSettle();
        await drag.up();
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byType(SelectionBubble),
            matching: find.text('复制为图片'),
          ),
        );
        await tester.pump();

        final exported = await _waitForWrite(tester, written);
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pumpAndSettle();

        final stats = await tester.runAsync(() async {
          return (
            svgIcon: await _inspectPng(
              exported,
              targetColor: faviconColor,
              targetTolerance: 14,
            ),
            pngIcon: await _inspectPng(
              exported,
              targetColor: pngFaviconColor,
              targetTolerance: 14,
            ),
          );
        });

        expect(
          stats!.svgIcon.hasColor,
          isTrue,
          reason: 'SVG favicon must be visible in exported selection PNG',
        );
        expect(
          stats.pngIcon.hasColor,
          isTrue,
          reason: 'PNG favicon must be visible in exported selection PNG',
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    /// Extracts distinct non-default token foreground colors produced by
    /// [syntax] for [code] in [language].
    Future<List<Color>> tokenColorsFor(
      TextMateSyntax syntax,
      String language,
      String code,
    ) async {
      final lines = await syntax.colorize(language, code);
      expect(lines, isNotNull);
      final plainFg = themeColors['editor.foreground'].toARGB32();
      final bg = themeColors['editor.background'].toARGB32();
      final seen = <int>{};
      final colors = <Color>[];
      for (final line in lines!) {
        for (final span in line) {
          final text = span.text ?? '';
          if (text.trim().isEmpty) continue;
          final color = span.style?.color;
          if (color == null) continue;
          final argb = color.toARGB32();
          if (argb == plainFg || argb == bg) continue;
          if (seen.add(argb)) colors.add(color);
        }
      }
      return colors;
    }

    /// Returns the subset of [targets] whose RGB color appears in [image].
    Future<Set<int>> matchedColorsInPng(
      ImageAttachment image,
      Iterable<Color> targets, {
      int tolerance = 16,
    }) async {
      final targetList = [
        for (final c in targets)
          (
            argb: c.toARGB32(),
            r: (c.r * 255).round(),
            g: (c.g * 255).round(),
            b: (c.b * 255).round(),
          ),
      ];
      final found = <int>{};
      final codec = await ui.instantiateImageCodec(image.bytes);
      final frame = await codec.getNextFrame();
      final decoded = frame.image;
      try {
        final pixels = (await decoded.toByteData())!;
        for (var i = 0; i < pixels.lengthInBytes; i += 4) {
          final r = pixels.getUint8(i);
          final g = pixels.getUint8(i + 1);
          final b = pixels.getUint8(i + 2);
          for (final t in targetList) {
            if (found.contains(t.argb)) continue;
            if ((r - t.r).abs() <= tolerance &&
                (g - t.g).abs() <= tolerance &&
                (b - t.b).abs() <= tolerance) {
              found.add(t.argb);
            }
          }
          if (found.length == targetList.length) break;
        }
      } finally {
        decoded.dispose();
        codec.dispose();
      }
      return found;
    }

    testWidgets(
      'EditStep (compact expanded, card, and deleted-only) renders real TextMate syntax colors on modified and deleted lines',
      (tester) async {
        const diffItem = CodeDiffItem(
          fileName: 'schedules_view_test.dart',
          directory: 'test/scheduler',
          lines: [
            DiffLine(
              DiffLineType.context,
              360,
              "        // Verify scheduled prompt title",
            ),
            DiffLine(
              DiffLineType.context,
              361,
              "        final prompt = 'morning sync';",
            ),
            DiffLine(
              DiffLineType.context,
              362,
              "        expect(find.text(prompt), findsOneWidget);",
            ),
            DiffLine(
              DiffLineType.removed,
              363,
              "        const expectedCount = 42;",
            ),
            DiffLine(
              DiffLineType.removed,
              364,
              "        expect(tester.takeException(), isNull);",
            ),
            DiffLine(
              DiffLineType.removed,
              365,
              "        return Future<void>.value();",
            ),
            DiffLine(
              DiffLineType.added,
              363,
              "        const updatedCount = 99;",
            ),
            DiffLine(DiffLineType.context, 364, "      },"),
          ],
        );

        // Deleted-only diff to prove original-side `_diff.textMate` is awaited
        // independently of `_highlight`.
        const deletedOnlyDiff = CodeDiffItem(
          fileName: 'schedules_view_test.dart',
          directory: 'test/scheduler',
          lines: [
            DiffLine(
              DiffLineType.removed,
              363,
              "        // Removed assertion block",
            ),
            DiffLine(
              DiffLineType.removed,
              364,
              "        const label = 'removed token check';",
            ),
            DiffLine(DiffLineType.removed, 365, "        final count = 123;"),
            DiffLine(
              DiffLineType.removed,
              366,
              "        return Future<bool>.value(true);",
            ),
          ],
        );

        late TextMateSyntax syntax;
        late BuildContext highlightedCtx;
        late BuildContext plainCtx;

        await _pump(
          tester,
          Column(
            children: [
              CodeCitationScope(
                syntax: () => syntax,
                colorize: (p, c) => syntax.colorizeForPath(p, c),
                colorizeBlock: (l, c) => syntax.colorize(l, c, snippet: true),
                child: Builder(
                  builder: (context) {
                    highlightedCtx = context;
                    return const SizedBox.shrink();
                  },
                ),
              ),
              Builder(
                builder: (context) {
                  plainCtx = context;
                  return const SizedBox.shrink();
                },
              ),
            ],
          ),
          locale: const Locale('zh'),
        );
        await tester.pump();

        final previousEditDetail = EditDetail.current.value;
        addTearDown(() => EditDetail.current.value = previousEditDetail);

        final result = await tester.runAsync(() async {
          syntax = TextMateSyntax(themes: WorkbenchThemeService.instance);
          try {
            final fullSource = diffItem.lines.map((l) => l.text).join('\n');
            final deletedSource = deletedOnlyDiff.lines
                .map((l) => l.text)
                .join('\n');
            final fullColors = await tokenColorsFor(syntax, 'dart', fullSource);
            final deletedColors = await tokenColorsFor(
              syntax,
              'dart',
              deletedSource,
            );
            expect(fullColors.length, greaterThanOrEqualTo(3));
            expect(deletedColors.length, greaterThanOrEqualTo(3));

            // 1) Compact expanded mode (exact match for `已编辑 schedules_view_test.dart -5`).
            EditDetail.current.value = EditDetail.compact;
            final compactHighlighted = await renderSelectionBlocksImage(
              highlightedCtx,
              const [ChatItemImageBlock(diffItem, expanded: true)],
              contentWidth: 720,
              branding: false,
            );
            final compactPlain = await renderSelectionBlocksImage(
              plainCtx,
              const [ChatItemImageBlock(diffItem, expanded: true)],
              contentWidth: 720,
              branding: false,
            );

            // 2) Card mode.
            EditDetail.current.value = EditDetail.card;
            final cardHighlighted = await renderSelectionBlocksImage(
              highlightedCtx,
              const [ChatItemImageBlock(diffItem, expanded: false)],
              contentWidth: 720,
              branding: false,
            );

            // 3) Deleted-only diff (exercises `_diff.textMate` / `_DeletedCodePainter`).
            final deletedHighlighted = await renderSelectionBlocksImage(
              highlightedCtx,
              const [ChatItemImageBlock(deletedOnlyDiff, expanded: true)],
              contentWidth: 720,
              branding: false,
            );
            final deletedPlain = await renderSelectionBlocksImage(
              plainCtx,
              const [ChatItemImageBlock(deletedOnlyDiff, expanded: true)],
              contentWidth: 720,
              branding: false,
            );

            expect(compactHighlighted, isNotNull);
            expect(compactPlain, isNotNull);
            expect(cardHighlighted, isNotNull);
            expect(deletedHighlighted, isNotNull);
            expect(deletedPlain, isNotNull);

            return (
              compactMatched: await matchedColorsInPng(
                compactHighlighted!,
                fullColors,
              ),
              compactPlainMatched: await matchedColorsInPng(
                compactPlain!,
                fullColors,
              ),
              cardMatched: await matchedColorsInPng(
                cardHighlighted!,
                fullColors,
              ),
              deletedMatched: await matchedColorsInPng(
                deletedHighlighted!,
                deletedColors,
              ),
              deletedPlainMatched: await matchedColorsInPng(
                deletedPlain!,
                deletedColors,
              ),
            );
          } finally {
            syntax.dispose();
          }
        });

        expect(
          result!.compactMatched.difference(result.compactPlainMatched).length,
          greaterThanOrEqualTo(3),
          reason: 'Compact expanded EditStep PNG must paint multiple real TextMate token colors',
        );
        expect(
          result.cardMatched.difference(result.compactPlainMatched).length,
          greaterThanOrEqualTo(3),
          reason: 'Card EditStep PNG must paint multiple real TextMate token colors',
        );
        expect(
          result.deletedMatched.difference(result.deletedPlainMatched).length,
          greaterThanOrEqualTo(2),
          reason: 'Deleted diff lines must paint real TextMate token colors from original side',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Large CodeDiffItem (> linesDiffInlineCharacters) settles off-isolate diff mappings and syntax highlighting',
      (tester) async {
        // Exceed `linesDiffInlineCharacters` (2000 chars) so DiffEditorModel
        // runs `computeLinesDiffOnIsolate` asynchronously.
        final lines = <DiffLine>[
          for (var i = 1; i <= 26; i++)
            DiffLine(
              DiffLineType.context,
              i,
              "  final String contextEntry$i = 'unchanged_payload_${'a' * 30}';",
            ),
          const DiffLine(
            DiffLineType.removed,
            27,
            "  // Removed large-diff line",
          ),
          const DiffLine(
            DiffLineType.removed,
            28,
            "  const int oldTotal = 1024;",
          ),
          const DiffLine(
            DiffLineType.added,
            27,
            "  const int newTotal = 2048;",
          ),
        ];
        final totalChars = lines.fold<int>(0, (s, l) => s + l.text.length * 2);
        expect(totalChars, greaterThan(linesDiffInlineCharacters));
        final largeItem = CodeDiffItem(
          fileName: 'large_diff.dart',
          directory: 'lib',
          lines: lines,
        );

        late TextMateSyntax syntax;
        late BuildContext captured;
        await _pump(
          tester,
          CodeCitationScope(
            syntax: () => syntax,
            child: Builder(
              builder: (context) {
                captured = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        await tester.pump();

        final result = await tester.runAsync(() async {
          syntax = TextMateSyntax(themes: WorkbenchThemeService.instance);
          try {
            final colors = await tokenColorsFor(
              syntax,
              'dart',
              lines.map((l) => l.text).join('\n'),
            );
            expect(colors.length, greaterThanOrEqualTo(3));

            final image = await renderSelectionBlocksImage(
              captured,
              [ChatItemImageBlock(largeItem, expanded: true)],
              contentWidth: 720,
              branding: false,
            );
            expect(image, isNotNull);

            // Compute expected alpha-blended removed-line background on editor bg.
            final bg = themeColors['editor.background'].withValues(alpha: 1.0);
            final removedOverlay =
                themeColors.get('diffEditor.removedLineBackground') ??
                themeColors.get('diffEditor.removedTextBackground');
            final removedBg = removedOverlay == null
                ? null
                : Color.alphaBlend(removedOverlay, bg);

            return (
              matchedTokens: await matchedColorsInPng(image!, colors),
              hasRemovedBg: removedBg == null
                  ? true
                  : (await _inspectPng(
                      image,
                      targetColor: removedBg,
                      targetTolerance: 10,
                    )).hasColor,
            );
          } finally {
            syntax.dispose();
          }
        });

        expect(
          result!.matchedTokens.length,
          greaterThanOrEqualTo(3),
          reason: 'Large off-isolate diff must paint TextMate token colors',
        );
        expect(
          result.hasRemovedBg,
          isTrue,
          reason:
              'Large off-isolate diff mappings must settle before snapshotting',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'CodeDiffItem with unknown extension or null syntax settles promptly without hitting timeout',
      (tester) async {
        const unknownDiff = CodeDiffItem(
          fileName: 'notes.unknownext',
          directory: 'docs',
          lines: [
            DiffLine(DiffLineType.context, 1, 'plain line one'),
            DiffLine(DiffLineType.removed, 2, 'plain line old'),
            DiffLine(DiffLineType.added, 2, 'plain line new'),
          ],
        );

        late TextMateSyntax syntax;
        late BuildContext withSyntaxCtx;
        late BuildContext noSyntaxCtx;
        await _pump(
          tester,
          Column(
            children: [
              CodeCitationScope(
                syntax: () => syntax,
                child: Builder(
                  builder: (context) {
                    withSyntaxCtx = context;
                    return const SizedBox.shrink();
                  },
                ),
              ),
              Builder(
                builder: (context) {
                  noSyntaxCtx = context;
                  return const SizedBox.shrink();
                },
              ),
            ],
          ),
        );
        await tester.pump();

        final result = await tester.runAsync(() async {
          syntax = TextMateSyntax(themes: WorkbenchThemeService.instance);
          try {
            // Warm worker once so elapsed measures settle speed, not startup.
            await syntax.theme;
            final sw = Stopwatch()..start();
            final unknownImg = await renderSelectionBlocksImage(
              withSyntaxCtx,
              const [ChatItemImageBlock(unknownDiff, expanded: true)],
              contentWidth: 640,
              branding: false,
            );
            final nullSyntaxImg = await renderSelectionBlocksImage(
              noSyntaxCtx,
              const [ChatItemImageBlock(unknownDiff, expanded: true)],
              contentWidth: 640,
              branding: false,
            );
            sw.stop();
            return (
              elapsedMs: sw.elapsedMilliseconds,
              unknownOk:
                  unknownImg != null && (await _inspectPng(unknownImg)).hasInk,
              nullSyntaxOk:
                  nullSyntaxImg != null &&
                  (await _inspectPng(nullSyntaxImg)).hasInk,
            );
          } finally {
            syntax.dispose();
          }
        });

        expect(result!.unknownOk, isTrue);
        expect(result.nullSyntaxOk, isTrue);
        expect(
          result.elapsedMs,
          lessThan(2500),
          reason: 'Diffs without a TextMate grammar must settle immediately instead of stalling to _settleTimeout',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'ChatHistoryView selection Copy as Image preserves syntax highlighting on expanded EditStep diff card',
      (tester) async {
        tester.view
          ..physicalSize = const Size(980, 860)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final previousEditDetail = EditDetail.current.value;
        addTearDown(() => EditDetail.current.value = previousEditDetail);
        EditDetail.current.value = EditDetail.compact;

        final syntax = TextMateSyntax(themes: WorkbenchThemeService.instance);
        addTearDown(syntax.dispose);

        const diffItem = CodeDiffItem(
          fileName: 'schedules_view_test.dart',
          directory: 'test/scheduler',
          lines: [
            DiffLine(
              DiffLineType.context,
              360,
              "        // Verify dialog dismiss",
            ),
            DiffLine(
              DiffLineType.context,
              361,
              "        final title = 'morning_report';",
            ),
            DiffLine(DiffLineType.removed, 362, "        const retries = 5;"),
            DiffLine(
              DiffLineType.removed,
              363,
              "        return Future<void>.value();",
            ),
            DiffLine(DiffLineType.context, 362, "      },"),
          ],
        );

        final written = Completer<ImageAttachment>();
        debugWriteReplyImage = (image) async {
          if (!written.isCompleted) written.complete(image);
          return true;
        };

        final feed = _Feed([
          const UserMessageItem(text: '检查这个 diff'),
          diffItem,
          const AssistantTextItem('已完成 diff 清理。', finalReply: true),
        ]);
        addTearDown(feed.dispose);

        await _pump(
          tester,
          CodeCitationScope(
            syntax: () => syntax,
            colorize: (p, c) => syntax.colorizeForPath(p, c),
            colorizeBlock: (l, c) => syntax.colorize(l, c, snippet: true),
            child: ChatHistoryView(feed: feed),
          ),
          locale: const Locale('zh'),
        );
        await tester.pumpAndSettle();

        // Expand the compact EditStep header (`已编辑 schedules_view_test.dart -2`).
        await tester.tap(find.textContaining('schedules_view_test.dart').first);
        await tester.pumpAndSettle();

        final headerP = _paragraphContaining(
          tester,
          'schedules_view_test.dart',
        );
        final replyP = _paragraphContaining(tester, '已完成 diff 清理');
        final drag = await tester.startGesture(
          _charCenter(headerP, 0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(_charCenter(replyP, 6));
        await tester.pumpAndSettle();
        await drag.up();
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byType(SelectionBubble),
            matching: find.text('复制为图片'),
          ),
        );
        await tester.pump();

        final exported = await _waitForWrite(tester, written);
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pumpAndSettle();

        final colors = await tester.runAsync(() async {
          final checkSyntax = TextMateSyntax(
            themes: WorkbenchThemeService.instance,
          );
          try {
            final expected = await tokenColorsFor(
              checkSyntax,
              'dart',
              diffItem.lines.map((l) => l.text).join('\n'),
            );
            return (
              expected: expected,
              matched: await matchedColorsInPng(exported, expected),
            );
          } finally {
            checkSyntax.dispose();
          }
        });

        expect(colors!.expected.length, greaterThanOrEqualTo(3));
        expect(
          colors.matched.length,
          greaterThanOrEqualTo(3),
          reason: 'Selection Copy as Image PNG of expanded EditStep must contain real Dart syntax token colors',
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  });
}
