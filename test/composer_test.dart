import 'dart:io';
import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bao_markdown/bao_markdown.dart';
import 'package:baocode/chat/widgets/activity_row.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:baocode/chat/widgets/markdown_view.dart';
import 'package:baocode/workspace/window_controls.dart';
import 'package:baocode/main.dart';
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/widgets/edge_fade_mask.dart';
import 'package:baocode/chat/widgets/live_selectable_text.dart';
import 'package:baocode/chat/widgets/shimmer_text.dart';
import 'package:baocode/chat/widgets/thinking_section.dart';
import 'package:baocode/chat/widgets/chat_item_view.dart';
import 'package:baocode/chat/widgets/user_message_bubble.dart';
import 'package:baocode/chat/chat_find.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart' show KernelContext;
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/composer/composer.dart';
import 'package:baocode/chat/composer/composer_caret.dart';
import 'package:baocode/chat/composer/composer_controller.dart';
import 'package:baocode/chat/composer/composer_embeds.dart';
import 'package:baocode/chat/composer/composer_files.dart';
import 'package:baocode/chat/composer/composer_picker.dart';
import 'package:baocode/chat/floating/floating_layer.dart';
import 'package:baocode/chat/composer/suggestion_menu.dart';
import 'package:baocode/chat/panels/activity_strip.dart';
import 'package:baocode/chat/panels/interaction_panel.dart';
import 'package:baocode/chat/panels/context_usage_panel.dart';
import 'package:baocode/keybindings/keybinding_service.dart';
import 'package:baocode/platform/native_md_clipboard.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/thickness_border.dart';

Future<ChatSession> pumpScreen(
  WidgetTester tester, {
  int historyCount = 16,
  bool embedded = false,
}) async {
  final session = ChatSession(historyCount: historyCount);
  addTearDown(session.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      home: ChatScreen(session: session, embedded: embedded),
    ),
  );
  await tester.pump();
  return session;
}

/// The editor of the composer (of the one composer there is).
Finder composerEditor() => find.descendant(
  of: find.byType(ChatComposer),
  matching: find.byType(MarkdownEditor),
);

ComposerController composerController(WidgetTester tester) =>
    tester.widget<MarkdownEditor>(composerEditor()).controller
        as ComposerController;

/// Types [text] at the end of the composer through the text input channel.
Future<void> typeText(WidgetTester tester, String text) =>
    typeInto(tester, composerEditor(), text);

/// Types [text] at the end of [editor] (a [MarkdownEditor]'s finder)
/// through the text input channel, as an input method does: into what the
/// platform was told of the text.
Future<void> typeInto(WidgetTester tester, Finder editor, String text) async {
  final state = tester.state<MarkdownEditorState>(editor);
  final controller = state.controller;
  controller.selection = TextSelection.collapsed(offset: controller.length);
  final told = state.currentTextEditingValue!;
  final at = told.selection.extentOffset;
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: told.text.replaceRange(at, at, text),
      selection: TextSelection.collapsed(offset: at + text.length),
    ),
  );
  await tester.pump();
}

/// Runs short UI transitions to completion without waiting on repeating
/// animations (the live status shimmer never settles).
Future<void> settleAnimations(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

Future<void> pressKey(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
}

Matcher isSelection(int base, int extent) => isA<TextSelection>()
    .having((s) => s.baseOffset, 'base', base)
    .having((s) => s.extentOffset, 'extent', extent);

void main() {
  testWidgets('the answers sit inset from the user\'s messages by their '
      'corner radius', (tester) async {
    // Tall enough for a message of the user's and an answer to show.
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpScreen(tester);
    final items = tester.widgetList<ChatItemView>(find.byType(ChatItemView));
    double width(bool user) => tester
        .getSize(
          find.byWidget(
            items.firstWhere((view) => (view.item is UserMessageItem) == user),
          ),
        )
        .width;
    expect(width(false), width(true) - 2 * UserMessageBubble.radius);
  });

  testWidgets('in the IDE the conversation spans its pane, not centered in '
      'it', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Rect composer() => tester.getRect(find.byType(ChatComposer).last);

    await pumpScreen(tester);
    expect(composer().left, greaterThan(300));

    await pumpScreen(tester, embedded: true);
    expect(composer().left, lessThanOrEqualTo(24));
    expect(composer().width, greaterThanOrEqualTo(1400 - 2 * 24));
  });

  testWidgets('@ opens the files of the project, narrowed by what follows', (
    tester,
  ) async {
    await pumpScreen(tester);
    await typeText(tester, 'look at @pub');
    await settleAnimations(tester);
    expect(find.byType(SuggestionMenu), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SuggestionMenu),
        matching: find.text('pubspec.yaml'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(SuggestionMenu),
        matching: find.text('main.dart'),
      ),
      findsNothing,
    );
  });

  testWidgets('escape dismisses the menu until the trigger changes', (
    tester,
  ) async {
    await pumpScreen(tester);
    await typeText(tester, '/pl');
    expect(find.byType(SuggestionMenu), findsOneWidget);

    await pressKey(tester, LogicalKeyboardKey.escape);
    await settleAnimations(tester);
    expect(find.byType(SuggestionMenu), findsNothing);

    await typeText(tester, 'a');
    await settleAnimations(tester);
    expect(find.byType(SuggestionMenu), findsNothing);
  });

  testWidgets('shift+enter inserts a newline, enter sends', (tester) async {
    final session = await pumpScreen(tester);
    await typeText(tester, 'hello');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(session.itemCount, 16);

    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(session.itemCount, greaterThan(16));
    final sent = session.itemAt(16) as UserMessageItem;
    expect(sent.text, 'hello');
    expect(composerController(tester).shownText, '');
    expect(session.isStreaming, isTrue);

    await tester.tap(find.byTooltip('Stop (Ctrl+Escape)'));
    await tester.pump(const Duration(seconds: 3));
    expect(session.isStreaming, isFalse);
  });

  testWidgets('full mock turn drives the panels', (tester) async {
    final session = await pumpScreen(tester);
    await typeText(tester, 'build the composer');
    await pressKey(tester, LogicalKeyboardKey.enter);

    for (var i = 0; i < 200 && session.pendingInteraction == null; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(InteractionPanel), findsOneWidget);

    // Single choice advances, multi choice toggles then submits.
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1, character: '1');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2, character: '2');
    await tester.pump();
    await pressKey(tester, LogicalKeyboardKey.enter);
    await settleAnimations(tester);
    expect(find.byType(InteractionPanel), findsNothing);

    for (var i = 0; i < 80 && session.isStreaming; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(ActivityStrip), findsOneWidget);
    expect(find.text('3 files changed'), findsOneWidget);
    expect(find.textContaining('Running ·'), findsOneWidget);

    // Done, the task leaves; the changes stay.
    await tester.pump(const Duration(seconds: 5));
    expect(find.textContaining('Running ·'), findsNothing);
    expect(find.text('3 files changed'), findsOneWidget);

    await tester.tap(find.text('Keep all'));
    await settleAnimations(tester);
    expect(find.text('3 files changed'), findsNothing);
  });

  group('thinking', () {
    Finder liveThought() => find.byType(ThinkingSection).last;
    ThinkingSection section(WidgetTester tester) =>
        tester.widget<ThinkingSection>(liveThought());
    EdgeFadeMask liveMask(WidgetTester tester) => tester.widget<EdgeFadeMask>(
      find.descendant(of: liveThought(), matching: find.byType(EdgeFadeMask)),
    );

    testWidgets('a short thought, expanded, keeps to the left of its column', (
      tester,
    ) async {
      // As the history lays out an item: centered, at most the column wide.
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              key: const Key('column'),
              constraints: const BoxConstraints(maxWidth: 400),
              child: ThinkingSection(
                text: '先确认需求涉及的文件。',
                seconds: 2,
                expanded: true,
                onToggle: () {},
              ),
            ),
          ),
        ),
      );
      final column = tester.getRect(find.byKey(const Key('column')));
      final rect = tester.getRect(find.byType(ThinkingSection));
      expect(rect.left, column.left);
      expect(rect.width, 400);
      expect(
        tester.getTopLeft(find.text('先确认需求涉及的文件。')).dx,
        lessThan(column.left + 20),
      );
    });

    testWidgets('keeps a selection in place while its text streams', (
      tester,
    ) async {
      var text = List.generate(12, (i) => '第$i行思考内容，一些文字。').join();
      String? copied;
      late StateSetter setText;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SelectionArea(
              onSelectionChanged: (content) => copied = content?.plainText,
              child: SizedBox(
                width: 300,
                child: StatefulBuilder(
                  builder: (context, setState) {
                    setText = setState;
                    return ThinkingSection(
                      text: text,
                      seconds: null,
                      expanded: true,
                      onToggle: () {},
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).last)
          .position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();

      final live = find.byType(LiveSelectableText);
      RenderLiveSelectableText render() => tester.renderObject(live);
      final rect = tester.getRect(live);
      final drag = await tester.startGesture(
        rect.topLeft + const Offset(80, 60),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await drag.moveTo(rect.topLeft + const Offset(200, 90));
      await tester.pump();
      await drag.up();
      await tester.pump(const Duration(milliseconds: 500));

      String? selected() => render().selection?.textInside(render().text);
      final before = selected();
      expect(before, hasLength(greaterThan(10)));
      expect(copied, before);

      // The text keeps streaming and following; every frame keeps the same
      // characters selected.
      final scrolled = position.pixels;
      for (var i = 0; i < 4; i++) {
        setText(() => text += '追加的一句新内容追加的一句新内容');
        await tester.pump();
        expect(render().text, text);
        expect(selected(), before);
        await tester.pump();
        expect(selected(), before);
        expect(copied, before);
      }
      expect(position.pixels, greaterThan(scrolled));
      expect(position.pixels, position.maxScrollExtent);
    });

    testWidgets(
      'streams closed by default, opens into a capped box on tap, and stays closed when untouched',
      (tester) async {
        final session = await pumpScreen(tester);
        await typeText(tester, 'build the composer');
        await pressKey(tester, LogicalKeyboardKey.enter);
        await tester.pump(const Duration(milliseconds: 600));

        // Streaming: closed by default, its time so far in the header, from 1s.
        expect(section(tester).seconds, isNull);
        expect(section(tester).expanded, isFalse);
        final header = find.descendant(
          of: liveThought(),
          matching: find.textContaining(RegExp(r'^Thinking [1-9]\d*s$')),
        );
        expect(header, findsOneWidget);

        // Tap to inspect while streaming: chevron follows title, capped box
        // follows newest lines with a top fade mask.
        await tester.tap(header);
        await tester.pump(const Duration(milliseconds: 200));
        expect(section(tester).expanded, isTrue);
        final title = tester.getRect(header);
        final chevron = tester.getRect(
          find.descendant(
            of: liveThought(),
            matching: find.byIcon(Icons.chevron_right_rounded),
          ),
        );
        expect(chevron.left - title.right, lessThan(8));

        final box = find.descendant(
          of: liveThought(),
          matching: find.byType(SingleChildScrollView),
        );
        ScrollPosition position() => tester
            .state<ScrollableState>(
              find.descendant(of: box, matching: find.byType(Scrollable)),
            )
            .position;
        for (var i = 0; i < 150 && position().maxScrollExtent < 40; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(section(tester).seconds, isNull);
        expect(tester.getSize(box).height, lessThanOrEqualTo(13 * 1.6 * 7));
        expect(position().pixels, position().maxScrollExtent);
        expect(position().pixels, greaterThan(0));
        expect(liveMask(tester).top, isTrue);

        // Close again before it finishes: settles closed with its duration.
        await tester.tap(header);
        await tester.pump(const Duration(milliseconds: 100));
        for (var i = 0; i < 150 && section(tester).seconds == null; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await settleAnimations(tester);
        expect(section(tester).expanded, isFalse);
        expect(
          find.descendant(
            of: liveThought(),
            matching: find.textContaining(
              RegExp(r'^Thought (\d+s|briefly)$'),
              findRichText: true,
            ),
          ),
          findsOneWidget,
        );
        session.stop();
        await tester.pump(const Duration(seconds: 1));
      },
    );

    testWidgets('the user can open and close it while it streams', (
      tester,
    ) async {
      final session = await pumpScreen(tester);
      await typeText(tester, 'build the composer');
      await pressKey(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 600));
      final header = find.descendant(
        of: liveThought(),
        matching: find.textContaining('Thinking'),
      );

      expect(section(tester).seconds, isNull);
      expect(section(tester).expanded, isFalse);

      await tester.tap(header);
      await tester.pump(const Duration(milliseconds: 100));
      expect(section(tester).seconds, isNull);
      expect(section(tester).expanded, isTrue);

      await tester.tap(header);
      await tester.pump(const Duration(milliseconds: 100));
      expect(section(tester).expanded, isFalse);

      await tester.tap(header);
      await tester.pump(const Duration(milliseconds: 100));
      expect(section(tester).expanded, isTrue);

      // Opened by the user, it stays open once done.
      for (var i = 0; i < 150 && section(tester).seconds == null; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(section(tester).seconds, isNotNull);
      expect(section(tester).expanded, isTrue);
      session.stop();
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('stopping mid-thought settles it', (tester) async {
      final session = await pumpScreen(tester);
      await typeText(tester, 'build the composer');
      await pressKey(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 800));
      session.stop();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(ShimmerText), findsNothing);
      // Single-step stopped work is folded (#1766); expand it to inspect the
      // settled thought section.
      final workLine = find.textContaining('Stopped after', findRichText: true);
      if (workLine.evaluate().isNotEmpty) {
        await tester.tap(workLine.last);
        await tester.pump();
      }
      expect(section(tester).seconds, isNotNull);
      expect(find.byType(ShimmerText), findsNothing);
    });
  });

  testWidgets('context panel opens from the ring', (tester) async {
    ClaudeCodeKernel.forgetAccount();
    await pumpScreen(tester);
    final ring = find.byTooltip('Context usage');
    await tester.tap(ring);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(ContextUsagePanel), findsOneWidget);
    // The plan's limits, asked for as it opens, before anything is sent.
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Plan usage'), findsOneWidget);
    expect(find.text('Weekly Opus limit'), findsOneWidget);
    // A circle, not squeezed by the taller box it sits in.
    final ringSize = tester.getSize(
      find.descendant(of: ring, matching: find.byType(CustomPaint)).last,
    );
    expect(ringSize, const Size.square(13));
    // Nothing to press but close: compacting is `/compact`.
    expect(
      find.descendant(
        of: find.byType(ContextUsagePanel),
        matching: find.text('Compact'),
      ),
      findsNothing,
    );
    // The ring shows no number, even while its panel is open.
    expect(
      find.descendant(
        of: find.byType(ChatComposer),
        matching: find.textContaining('%'),
      ),
      findsNothing,
    );

    await tester.tap(ring);
    await settleAnimations(tester);
    expect(find.byType(ContextUsagePanel), findsNothing);
  });

  testWidgets('history stays pinned to the bottom as panels open', (
    tester,
  ) async {
    await pumpScreen(tester);
    final position = tester
        .widget<SuperListView>(find.byType(SuperListView))
        .controller!
        .position;
    expect(position.pixels, position.maxScrollExtent);

    final ring = find.byTooltip('Context usage');
    await tester.tap(ring);
    // Every frame of the resize animation, not just the last one.
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      expect(position.pixels, position.maxScrollExtent);
    }
  });

  testWidgets('caret is text-height, centered on the line, never clipped', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    await pumpScreen(tester);
    await tester.pump();
    final caret = tester.state<ComposerCaretState>(find.byType(ComposerCaret));

    void expectCentered(int offset) {
      final rect = caret.caretRect!;
      // The line's box: its text's paragraph, 1.5 times the font's size.
      final paragraph = tester.renderObject<RenderParagraph>(
        find
            .descendant(
              of: find.descendant(
                of: composerEditor(),
                matching: find.byType(MdLineBox),
              ),
              matching: find.byType(RichText),
            )
            .first,
      );
      final caretBox = tester.renderObject<RenderBox>(
        find.byType(ComposerCaret),
      );
      // Its line's box, as high as its highest glyph (matching MdText._lineBox,
      // which also measures the zero-width space on empty lines).
      var line = paragraph.getFullHeightForCaret(TextPosition(offset: offset));
      var top = paragraph
          .getOffsetForCaret(TextPosition(offset: offset), Rect.zero)
          .dy;
      final plainLen = paragraph.text.toPlainText().length;
      if (plainLen > 0) {
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: plainLen),
          boxHeightStyle: ui.BoxHeightStyle.max,
        );
        if (boxes.isNotEmpty) {
          top = boxes.first.top;
          line = boxes.first.bottom - boxes.first.top;
        }
      }
      final lineTop = caretBox
          .globalToLocal(paragraph.localToGlobal(Offset(0, top)))
          .dy;
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.height, lessThan(line));
      expect(rect.center.dy, moreOrLessEquals(lineTop + line / 2));
    }

    expectCentered(0);
    await typeText(tester, 'Plan');
    await tester.pump();
    expectCentered(4);
    expect(caret.caretRect!.left, greaterThan(10));

    // Blinks off when idle, solid again on the next edit.
    await tester.pump(const Duration(milliseconds: 600));
    expect(caret.caretRect, isNull);
    await typeText(tester, 's');
    await tester.pump();
    expect(caret.caretRect, isNotNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('focused, the input does not draw on every frame: its caret '
      'blinks by timers, no animation, on Apple platforms too', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    await pumpScreen(tester);
    await typeText(tester, 'Plan');
    // What typing set off (the send button's coming in) done.
    await tester.pump(const Duration(milliseconds: 500));
    // Over a few of the caret's blinks: no animation, only its timers.
    var animating = 0;
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (SchedulerBinding.instance.transientCallbackCount > 0) animating++;
    }
    expect(animating, 0);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('tokens never change the line height', (tester) async {
    await pumpScreen(tester);
    double height() => tester.getSize(find.byType(ChatComposer)).height;
    final empty = height();

    // A line holding only a token and a trailing space used to lay out
    // taller than the same line with text after it.
    await typeText(tester, '/rev');
    await pressKey(tester, LogicalKeyboardKey.enter);
    await tester.pump();
    expect(height(), empty);
    await typeText(tester, '1');
    await tester
        .state<ChatComposerState>(find.byType(ChatComposer))
        .insertFiles(const [ComposerFile('/work/lib/chat/chat_screen.dart')]);
    await tester.pump();
    expect(height(), empty);
    await typeText(tester, 'x');
    await tester.pump();
    expect(height(), empty);

    // Deleting the space after a token leaves a token-only line, which
    // Flutter lays out taller; a trailing space is kept after the caret.
    final controller = composerController(tester);
    controller.clear();
    await typeText(tester, '/rev');
    await pressKey(tester, LogicalKeyboardKey.enter);
    controller.replace(
      controller.offsetOfShown(1),
      controller.offsetOfShown(2),
      '',
      selection: TextSelection.collapsed(offset: controller.offsetOfShown(1)),
    );
    await tester.pump();
    expect(height(), empty);
    expect(controller.shownOffset(controller.selection.baseOffset), 1);
    expect(controller.shownText, '\uFFFC ');
  });

  testWidgets('files put in the draft from outside (Open with BaoCode) go '
      'in as if pasted: before the composer shows, and while it does', (
    tester,
  ) async {
    final session = ChatSession(historyCount: 16)
      ..draft.insertFiles(const [ComposerFile('/work/a.dart')]);
    addTearDown(session.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: ChatScreen(session: session),
      ),
    );
    await tester.pump();
    final controller = composerController(tester);
    expect(controller.shownText, '\uFFFC ');
    expect(session.draft.pendingFiles, isEmpty);

    session.draft.insertFiles(const [ComposerFile('/work/b.dart')]);
    await tester.pump();
    expect(controller.shownText, '\uFFFC \uFFFC ');
    expect(session.draft.pendingFiles, isEmpty);
  });

  testWidgets('code put in the draft (Add Selection to Chat) goes in as '
      'tags of its lines, after what is typed', (tester) async {
    final session = ChatSession(
      historyCount: 16,
      kernelContext: const KernelContext(cwd: '/work'),
    );
    addTearDown(session.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: ChatScreen(session: session),
      ),
    );
    await tester.pump();
    await typeText(tester, 'why');
    final controller = composerController(tester);
    controller.selection = const TextSelection.collapsed(offset: 0);

    const code = CodeReference(
      path: '/work/lib/a.dart',
      start: 3,
      end: 5,
      code: 'a\nb\nc',
    );
    session.draft.insertCode(const [code]);
    await tester.pump();
    expect(session.draft.pendingCode, isEmpty);
    expect(controller.shownText, 'why \uFFFC ');
    expect(controller.selection.baseOffset, controller.length);
    expect(
      composerEmbedsIn(controller.text).single.embed,
      ComposerCodeEmbed.of(code.withPath('lib/a.dart')),
    );
  });

  testWidgets('text quoted from the conversation goes in as tags after what '
      'is typed; By the Way makes the message a /btw, once', (tester) async {
    ComposerMessage? asked;
    final session = ChatSession(historyCount: 16);
    addTearDown(session.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: ChatScreen(
          session: session,
          onSideQuestion: (message) => asked = message,
        ),
      ),
    );
    await tester.pump();
    await typeText(tester, 'why');
    final controller = composerController(tester);

    session.draft.insertQuote('line one\nline two');
    await tester.pump();
    expect(session.draft.pendingQuotes, isEmpty);
    expect(composerPlainText(controller.text), 'why [Quote #1] ');

    session.draft.insertQuote('more', aside: true);
    await tester.pump();
    expect(
      composerPlainText(controller.text),
      '/btw why [Quote #1] [Quote #2] ',
    );
    // The caret after the tags, for the question.
    expect(controller.selection.baseOffset, controller.length);

    session.draft.insertQuote('again', aside: true);
    await tester.pump();
    expect(
      composerPlainText(controller.text),
      '/btw why [Quote #1] [Quote #2] [Quote #3] ',
    );

    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(session.itemCount, 16, reason: 'asked beside, not here');
    expect(
      asked?.text,
      'why [Quote #1] [Quote #2] [Quote #3]'
      '${codeAppendix(const [PastedText(number: 1, text: 'line one\nline two', quoted: true), PastedText(number: 2, text: 'more', quoted: true), PastedText(number: 3, text: 'again', quoted: true)])}',
    );
  });

  testWidgets('accepting a suggestion inserts exactly one space', (
    tester,
  ) async {
    await pumpScreen(tester);
    await typeText(tester, '/rev');
    await pressKey(tester, LogicalKeyboardKey.enter);
    final controller = composerController(tester);
    expect(controller.shownText, '\uFFFC ');
    expect(controller.shownOffset(controller.selection.baseOffset), 2);
  });

  testWidgets('a right click opens the system menu: cut, copy, paste, '
      'select all', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final messenger = tester.binding.defaultBinaryMessenger;
    final menus = <List<Map<Object?, Object?>>>[];
    final replies = ['selectAll', 'copy', 'paste'];
    messenger.setMockMethodCallHandler(const MethodChannel('baocode/window'), (
      call,
    ) async {
      switch (call.method) {
        case 'canPaste':
          return true;
        case 'showContextMenu':
          final arguments = call.arguments as Map<Object?, Object?>;
          menus.add((arguments['items'] as List).cast());
          return replies.removeAt(0);
      }
      return null;
    });
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
        case 'Clipboard.getData':
          return {'text': 'pasted'};
      }
      return null;
    });
    try {
      await pumpScreen(tester);
      await typeText(tester, 'hello world');
      final controller = composerController(tester);
      Future<void> rightClick() async {
        await tester.tapAt(
          tester.getCenter(composerEditor()),
          buttons: kSecondaryMouseButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await tester.pump();
      }

      Map<Object?, bool> enabled(List<Map<Object?, Object?>> items) => {
        for (final item in items) ?item['id']: item['enabled'] == true,
      };

      await rightClick();
      expect(enabled(menus.last), {
        'cut': false,
        'copy': false,
        'paste': true,
        'selectAll': true,
      });
      expect(controller.selection, isSelection(0, 11));

      // On the selection: it stays, and is copied.
      await rightClick();
      expect(enabled(menus.last)['copy'], isTrue);
      expect(copied, 'hello world');
      expect(controller.selection, isSelection(0, 11));

      await rightClick();
      expect(controller.shownText, 'pasted');
      expect(menus, hasLength(3));
    } finally {
      messenger.setMockMethodCallHandler(
        const MethodChannel('baocode/window'),
        null,
      );
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('the Edit menu acts where the focus is: the composer, or '
      'the conversation', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
      }
      return null;
    });
    try {
      WindowControls.handleEditCommands();
      await pumpScreen(tester);

      /// The menu item [command] chosen, as the window sends it.
      Future<void> menu(String command) async {
        await messenger.handlePlatformMessage(
          'baocode/window',
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('editCommand', command),
          ),
          (_) {},
        );
        await tester.pump();
      }

      await typeText(tester, 'hello world');
      await menu('selectAll');
      expect(composerController(tester).selection, isSelection(0, 11));
      await menu('copy');
      expect(copied, 'hello world');

      // In the conversation, once clicked: all of it. (Its last reply: in
      // view, clear of the message stuck to the top.)
      final reply = find
          .descendant(
            of: find.byType(MarkdownView),
            matching: find.byType(RichText),
          )
          .last;
      final click = await tester.startGesture(
        tester.getCenter(reply),
        kind: PointerDeviceKind.mouse,
      );
      await click.up();
      await tester.pump(const Duration(milliseconds: 500));
      await menu('selectAll');
      await menu('copy');
      expect(copied, contains('第 1 轮'));
      expect(copied!.length, greaterThan(200));
    } finally {
      messenger.setMockMethodCallHandler(
        const MethodChannel('baocode/window'),
        null,
      );
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      debugDefaultTargetPlatformOverride = null;
    }
  });

  group('paste', () {
    /// Puts [text] on the (mock) clipboard and pastes it into the composer.
    Future<void> paste(WidgetTester tester, String text) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => switch (call.method) {
          'Clipboard.getData' => {'text': text},
          _ => null,
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.state<MarkdownEditorState>(composerEditor()).paste();
      await tester.pump();
    }

    /// The composer's content, tokens as their sent text in brackets.
    String content(WidgetTester tester) => [
      for (final piece in composerPieces(composerController(tester).text))
        switch (piece) {
          final ComposerEmbed embed => '[${embed.plainText}]',
          final text => '$text',
        },
    ].join();

    testWidgets('turns known mentions and a leading command into tokens', (
      tester,
    ) async {
      await pumpScreen(tester);
      await paste(tester, '/plan 看一下 @lib/main.dart 和 @pubspec.yaml 里的用法');
      expect(
        content(tester),
        '[/plan] 看一下 [@lib/main.dart] 和 [@pubspec.yaml] 里的用法',
      );
      // Caret after the pasted text; no menu from the @s in it.
      final controller = composerController(tester);
      expect(controller.selection.baseOffset, controller.length);
      expect(find.byType(SuggestionMenu), findsNothing);
    });

    testWidgets('leaves other @words and a mid-message /command as text', (
      tester,
    ) async {
      await pumpScreen(tester);
      await typeText(tester, 'try ');
      await paste(tester, '/plan with @override and a@lib/main.dart');
      expect(content(tester), 'try /plan with @override and a@lib/main.dart');
    });

    testWidgets('replaces the selection', (tester) async {
      await pumpScreen(tester);
      await typeText(tester, 'see here');
      composerController(tester).selection = const TextSelection(
        baseOffset: 4,
        extentOffset: 8,
      );
      await paste(tester, '@README.md');
      expect(content(tester), 'see [@README.md] ');
    });

    testWidgets('a composition in a URL stays where it is typed', (
      tester,
    ) async {
      await pumpScreen(tester);
      // #99: an editor's rule that found links put the text replacing
      // another before it, not in its place: the composition went in the
      // URL ahead of the caret, and the candidate picked left it there.
      const url = 'fetch("http://a.b/baf/attachment/download")';
      await paste(tester, url);
      final at = url.indexOf('/download');
      String typed(String text) =>
          url.substring(0, at) + text + url.substring(at);
      // An inline emoji suggestion after the caret, as in the other test.
      for (final (composition, caret) in [
        ('ni', 2),
        ('ni〔表情：👋〕', 2),
        ('ni hc〔表情：👋〕', 5),
      ]) {
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: typed(composition),
            selection: TextSelection.collapsed(offset: at + caret),
            composing: TextRange(start: at, end: at + composition.length),
          ),
        );
        await tester.pump();
        expect(content(tester), typed(composition));
      }
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: typed('你好'),
          selection: TextSelection.collapsed(offset: at + 2),
        ),
      );
      await tester.pump();
      expect(content(tester), typed('你好'));
    });

    testWidgets('keeps a tag before a composition whose caret is not at its '
        'end', (tester) async {
      await pumpScreen(tester);
      await paste(tester, '@lib/main.dart');
      // As a Windows input method reports an inline emoji suggestion: the
      // composition `ni hc〔表情：👋〕`, the caret after `hc`.
      const composition = 'ni hc〔表情：👋〕';
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '￼ $composition',
          selection: TextSelection.collapsed(offset: 7),
          composing: TextRange(start: 2, end: 2 + composition.length),
        ),
      );
      await tester.pump();
      expect(content(tester), '[@lib/main.dart] $composition');
      // The candidate picked ends the composition.
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '￼ 你好',
          selection: TextSelection.collapsed(offset: 4),
        ),
      );
      await tester.pump();
      expect(content(tester), '[@lib/main.dart] 你好');
    });

    testWidgets('Shift+Cmd+V pastes the raw text, past the long-paste tag', (
      tester,
    ) async {
      KeybindingService.instance = KeybindingService();
      addTearDown(() => KeybindingService.instance = KeybindingService());
      await pumpScreen(tester);
      final long = List.generate(30, (i) => 'line $i').join('\n');
      tester.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async =>
              call.method == 'Clipboard.getData' ? {'text': long} : null,
        )
        // The pasteboard's own channel: no images, as the composer's paste
        // asks it (else the ask never answers under the test binding).
        ..setMockMethodCallHandler(
          const MethodChannel('baocode/window'),
          (call) async => null,
        );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger
          ..setMockMethodCallHandler(SystemChannels.platform, null)
          ..setMockMethodCallHandler(
            const MethodChannel('baocode/window'),
            null,
          );
      });

      // The plain paste still tags it (too long for the text).
      await tester.state<MarkdownEditorState>(composerEditor()).paste();
      await tester.pump();
      expect(composerController(tester).embeds, hasLength(1));

      // The shortcut pastes the raw text in, with no tag.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV, character: 'V');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      await tester.pump();
      expect(find.byType(SuggestionMenu), findsNothing);
      expect(
        composerController(tester).embeds,
        hasLength(1),
        reason: 'only the first (plain) paste is a tag',
      );
      expect(composerController(tester).text, contains('line 29'));
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('a long paste copies as its text, for other apps, and pastes '
        'back from the clipboard as a tag numbered on', (tester) async {
      MdClipboard.instance = const NativeMdClipboard();
      addTearDown(() => MdClipboard.instance = const MdClipboard());
      await pumpScreen(tester);
      final long = List.generate(30, (i) => 'line $i').join('\n');
      // The clipboard as the host has it: its text, and the app's own copy
      // beside it.
      String? text = long;
      String? copy;
      tester.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async =>
              call.method == 'Clipboard.getData' ? {'text': text} : null,
        )
        ..setMockMethodCallHandler(const MethodChannel('baocode/window'), (
          call,
        ) async {
          switch (call.method) {
            case 'writePasteboardMarkdown':
              final arguments = call.arguments as Map;
              text = arguments['text'] as String;
              copy = arguments['copy'] as String;
              return true;
            case 'readPasteboardMarkdown':
              return copy;
          }
          return null;
        });
      addTearDown(() {
        tester.binding.defaultBinaryMessenger
          ..setMockMethodCallHandler(SystemChannels.platform, null)
          ..setMockMethodCallHandler(
            const MethodChannel('baocode/window'),
            null,
          );
      });
      final editor = tester.state<MarkdownEditorState>(composerEditor());
      final controller = composerController(tester);

      await editor.paste();
      await tester.pump();
      await typeText(tester, 'read it');
      expect(content(tester), '[[Pasted text #1 +29 lines]] read it');

      controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: controller.length,
      );
      await editor.copy();
      expect(text, '$long read it', reason: 'the tag as what was pasted');

      controller.selection = TextSelection.collapsed(offset: controller.length);
      await editor.paste();
      await tester.pump();
      expect(
        content(tester),
        '[[Pasted text #1 +29 lines]] read it'
        '[[Pasted text #2 +29 lines]] read it',
      );
      expect(
        [
          for (final (:embed, start: _, end: _) in controller.embeds)
            ComposerPastedTextEmbed.decode(embed.data).text,
        ],
        [long, long],
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  });

  testWidgets(
    'double-clicking a word in the composer selects only that word and triple-clicking selects the line',
    (tester) async {
      await pumpScreen(tester);
      await typeText(tester, '第123次打开GitHub看看foo_bar\n下一行hello world');
      final editor = tester.state<MarkdownEditorState>(composerEditor());
      final controller = editor.controller;
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      Future<void> click(Offset position) async {
        await mouse.down(position);
        await mouse.up();
        await tester.pump(const Duration(milliseconds: 100));
      }

      String selected() => controller.selection.textInside(controller.text);
      for (final word in ['123', 'GitHub', 'foo_bar', 'hello', 'world']) {
        final start = controller.text.indexOf(word);
        final position = editor.caretRect(start + 1)!.center;
        await click(position);
        expect(selected(), isEmpty, reason: 'single click on $word');
        await click(position);
        expect(selected(), word, reason: 'double click on $word');
        await tester.pump(const Duration(milliseconds: 500));
      }
      // Double-clicking a Chinese character selects that character (not the
      // whole line), including when clicking its right half.
      final hanStart = controller.text.indexOf('打');
      final hanRightHalf =
          editor.caretRect(hanStart + 1)!.center - const Offset(1, 0);
      await click(hanRightHalf);
      expect(selected(), isEmpty);
      await click(hanRightHalf);
      expect(selected(), '打');
      // With a selection already active, double-clicking another word selects
      // that new word cleanly.
      await tester.pump(const Duration(milliseconds: 500));
      final githubPos = editor
          .caretRect(controller.text.indexOf('GitHub') + 1)!
          .center;
      await click(githubPos);
      await click(githubPos);
      expect(selected(), 'GitHub');
      // Clearing selection with a single click and double-clicking again still
      // selects only the clicked word (never the whole draft).
      await tester.pump(const Duration(milliseconds: 500));
      await click(githubPos);
      expect(selected(), isEmpty);
      await tester.pump(const Duration(milliseconds: 500));
      // Clicking the right half of the last digit in "123" still selects "123".
      final lastDigit = editor.caretRect(4)!.center - const Offset(1, 0);
      await click(lastDigit);
      await click(lastDigit);
      expect(selected(), '123');
      // Triple-clicking selects only the current line (not the whole draft).
      await click(lastDigit);
      expect(selected(), '第123次打开GitHub看看foo_bar');
      await tester.pump(const Duration(milliseconds: 500));
      // Select-all shortcut (Ctrl+A on Windows/Linux, Cmd+A on macOS) still
      // selects the entire draft.
      final modifier = defaultTargetPlatform == TargetPlatform.macOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(modifier);
      await tester.pump();
      expect(selected(), '第123次打开GitHub看看foo_bar\n下一行hello world');
    },
    variant: TargetPlatformVariant.desktop(),
  );

  testWidgets('a double-click that moves a pixel or two still selects a word', (
    tester,
  ) async {
    await pumpScreen(tester);
    await typeText(tester, 'hello world');
    final editor = tester.state<MarkdownEditorState>(composerEditor());
    final position = editor
        .caretRect(editor.controller.text.indexOf('world') + 2)!
        .center;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    // Past where a drag starts (> kPrecisePointerPanSlop = 2px).
    Future<void> click() async {
      await mouse.down(position);
      await tester.pump(const Duration(milliseconds: 40));
      await mouse.moveBy(const Offset(2, 1));
      await tester.pump(const Duration(milliseconds: 40));
      await mouse.up();
    }

    await click();
    await tester.pump(const Duration(milliseconds: 120));
    await click();
    await tester.pump(const Duration(milliseconds: 500));
    final controller = composerController(tester);
    expect(controller.selection.textInside(controller.text), 'world');
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('a mouse drag selection follows every move, unthrottled', (
    tester,
  ) async {
    await pumpScreen(tester);
    await typeText(tester, 'hello world, a line to select across');
    final controller = composerController(tester);
    final editor = composerEditor();
    final start = tester.getTopLeft(editor) + const Offset(2, 12);
    final gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    addTearDown(gesture.removePointer);
    var extent = 0;
    for (var dx = 20.0; dx <= 120; dx += 20) {
      await gesture.moveTo(start + Offset(dx, 0));
      // One frame: the selection follows each move, none held back.
      await tester.pump(const Duration(milliseconds: 8));
      final selection = controller.selection;
      expect(selection.baseOffset, 0, reason: 'dx $dx');
      expect(selection.extentOffset, greaterThan(extent), reason: 'dx $dx');
      extent = selection.extentOffset;
    }
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 100));
    expect(controller.selection.extentOffset, extent);
  });

  testWidgets('the command menu opens only at the end of a query', (
    tester,
  ) async {
    await pumpScreen(tester);
    await typeText(tester, '/revi');
    expect(find.byType(SuggestionMenu), findsOneWidget);
    composerController(tester).selection = const TextSelection.collapsed(
      offset: 3,
    );
    await settleAnimations(tester);
    expect(find.byType(SuggestionMenu), findsNothing);
  });

  testWidgets('text area keeps its resting height, grows, then scrolls', (
    tester,
  ) async {
    await pumpScreen(tester);
    double height() => tester.getSize(find.byType(ChatComposer)).height;
    final resting = height();

    // Two lines fit in the resting height.
    await typeText(tester, 'one\ntwo');
    expect(height(), resting);

    await typeText(tester, '\nthree\nfour');
    final grown = height();
    expect(grown, greaterThan(resting));

    // Far past the cap: height stops growing, content scrolls inside, and
    // the caret at the end stays in view.
    await typeText(tester, List.generate(30, (i) => '\nline $i').join());
    await tester.pump();
    final capped = height();
    await typeText(tester, '\nmore\nand more');
    // The caret scrolled to after the frame its line is laid out in.
    await settleAnimations(tester);
    expect(height(), capped);
    expect(capped, lessThan(resting + 13.5 * 1.5 * 10));

    final scroll = tester
        .widget<MarkdownEditor>(composerEditor())
        .scrollController!;
    expect(scroll.offset, greaterThan(0));
    expect(scroll.offset, scroll.position.maxScrollExtent);
    // One slim scrollbar, not a second default one from the scroll behavior.
    expect(
      find.descendant(
        of: find.byType(ChatComposer),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint &&
              widget.foregroundPainter is ScrollbarPainter,
        ),
      ),
      findsOneWidget,
    );
    final caret = tester.state<ComposerCaretState>(find.byType(ComposerCaret));
    final area = tester.getSize(find.byType(ComposerCaret));
    expect(caret.caretRect, isNotNull);
    expect(caret.caretRect!.bottom, lessThanOrEqualTo(area.height));
    expect(caret.caretRect!.top, greaterThanOrEqualTo(0));
  });

  testWidgets('mode picker opens on press, animates, and follows the mouse', (
    tester,
  ) async {
    await pumpScreen(tester);
    await settleAnimations(tester);
    final modePill = find.byType(ComposerPicker).first;
    final menuRow = find.text('Plan, edit and run code');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(modePill));

    // Opens on press, before release, fading in over the next frames.
    await mouse.down(tester.getCenter(modePill));
    await tester.pump();
    expect(menuRow, findsOneWidget);
    double opacity() => tester
        .widget<FadeTransition>(
          find
              .ancestor(of: menuRow, matching: find.byType(FadeTransition))
              .first,
        )
        .opacity
        .value;
    // Visible on the first frame, still animating in.
    expect(opacity(), inExclusiveRange(0, 1));
    await settleAnimations(tester);
    expect(opacity(), 1);

    // Press-drag-release onto an option picks it.
    await mouse.moveTo(tester.getCenter(find.text('Plan').last));
    await tester.pump();
    await mouse.up();
    await settleAnimations(tester);
    expect(menuRow, findsNothing);
    expect(
      find.descendant(of: modePill, matching: find.text('Plan')),
      findsOneWidget,
    );

    // Click opens it and it stays open; arrows and Enter choose without
    // taking focus from the composer.
    await mouse.down(tester.getCenter(modePill));
    await mouse.up();
    await settleAnimations(tester);
    expect(menuRow, findsOneWidget);
    final focus = tester.widget<MarkdownEditor>(composerEditor()).focusNode!;
    expect(focus.hasFocus, isTrue);
    await pressKey(tester, LogicalKeyboardKey.arrowDown); // Plan -> Swarm
    await pressKey(tester, LogicalKeyboardKey.arrowDown); // Swarm -> Agent
    await pressKey(tester, LogicalKeyboardKey.enter);
    await settleAnimations(tester);
    expect(menuRow, findsNothing);
    expect(
      find.descendant(of: modePill, matching: find.text('Agent')),
      findsOneWidget,
    );
    expect(focus.hasFocus, isTrue);
    expect(composerController(tester).shownText, '');

    // A click outside closes it.
    await mouse.down(tester.getCenter(modePill));
    await mouse.up();
    await settleAnimations(tester);
    await mouse.moveTo(const Offset(5, 5));
    await mouse.down(const Offset(5, 5));
    await mouse.up();
    await settleAnimations(tester);
    expect(menuRow, findsNothing);
    await mouse.removePointer();
  });

  testWidgets('Shift+Tab in the input goes through the modes', (tester) async {
    await pumpScreen(tester);
    await settleAnimations(tester);
    final focus = tester.widget<MarkdownEditor>(composerEditor()).focusNode!;
    expect(focus.hasFocus, isTrue);
    await typeText(tester, 'hi');
    final modePill = find.byType(ComposerPicker).first;
    Future<String> next() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      return tester
          .widgetList<Text>(
            find.descendant(of: modePill, matching: find.byType(Text)),
          )
          .first
          .data!;
    }

    expect(
      [await next(), await next(), await next(), await next()],
      ['Ask', 'Plan', 'Swarm', 'Agent'],
    );
    // The input keeps its focus and its text.
    expect(focus.hasFocus, isTrue);
    expect(composerController(tester).shownText, 'hi');
  });

  testWidgets('the suggestion menu shows on the next frame and fades out', (
    tester,
  ) async {
    await pumpScreen(tester);
    await settleAnimations(tester);
    await typeText(tester, '/');
    expect(find.byType(SuggestionMenu), findsOneWidget);
    await settleAnimations(tester);

    await pressKey(tester, LogicalKeyboardKey.escape);
    // Still fading out, then gone.
    await tester.pump(FloatingLayer.defaultExitDuration ~/ 2);
    expect(find.byType(SuggestionMenu), findsOneWidget);
    await settleAnimations(tester);
    expect(find.byType(SuggestionMenu), findsNothing);
  });

  /// Another conversation shows, then [session]'s again.
  Future<void> switchAwayAndBack(
    WidgetTester tester,
    ChatSession session, {
    ChatSession? other,
  }) async {
    Future<void> show(ChatSession session) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: ChatScreen(key: ObjectKey(session), session: session),
        ),
      );
      await tester.pump();
    }

    final away = other ?? ChatSession(historyCount: 0);
    if (other == null) addTearDown(away.dispose);
    await show(away);
    expect(composerController(tester).shownText, '');
    await show(session);
  }

  testWidgets('what is typed stays with its conversation until sent', (
    tester,
  ) async {
    final session = await pumpScreen(tester, historyCount: 0);
    await typeText(tester, 'half a thought');
    await switchAwayAndBack(tester, session);
    final controller = composerController(tester);
    expect(controller.shownText, 'half a thought');
    expect(controller.selection.baseOffset, 'half a thought'.length);

    await pressKey(tester, LogicalKeyboardKey.enter);
    await switchAwayAndBack(tester, session);
    expect(composerController(tester).shownText, '');
    session.stop();
    await tester.pump(const Duration(seconds: 5));
  });

  group('editing a sent message', () {
    Finder editorInHistory() => find.descendant(
      of: find.byType(ChatHistoryView),
      matching: find.byType(MarkdownEditor),
    );
    ComposerController editController(WidgetTester tester) =>
        tester.widget<MarkdownEditor>(editorInHistory()).controller
            as ComposerController;
    // The message in the list (not its copy stuck to the top).
    Finder inList(Finder finder) =>
        find.descendant(of: find.byType(SuperListView), matching: finder);
    Finder bubble(String text) => find.ancestor(
      of: inList(find.textContaining(text, findRichText: true)),
      matching: find.byType(UserMessageBubble),
    );
    // The history opens at the bottom; bring the message into view.
    Future<void> reveal(WidgetTester tester, String text) async {
      final message = find.descendant(
        of: find.byType(SuperListView),
        matching: find.textContaining(
          text,
          findRichText: true,
          skipOffstage: false,
        ),
        skipOffstage: false,
      );
      // Up the list until it is built: the list builds what is near the view.
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(SuperListView),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      while (message.evaluate().isEmpty &&
          position.pixels > position.minScrollExtent) {
        position.jumpTo(
          (position.pixels - 400).clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          ),
        );
        await tester.pump();
      }
      // Mid-view: at the top, the message's copy stuck there would cover it.
      await Scrollable.ensureVisible(tester.element(message), alignment: 0.5);
      await tester.pump();
    }

    testWidgets('history shows the message text only, mentions included', (
      tester,
    ) async {
      await pumpScreen(tester);
      await reveal(tester, '第 2 轮');
      final message = bubble('第 2 轮');
      expect(message, findsOneWidget);
      // No header of attachment pills; the mention in the text shows as
      // an inline tag.
      expect(
        find.descendant(of: message, matching: find.byType(Wrap)),
        findsNothing,
      );
      final chip = find.descendant(
        of: message,
        matching: find.byType(ComposerTokenChip),
      );
      expect(chip, findsOneWidget);
      expect(
        find.descendant(of: chip, matching: find.text('main.dart')),
        findsOneWidget,
      );
    });

    testWidgets('an edit left open stays open, with what was typed', (
      tester,
    ) async {
      final session = await pumpScreen(tester);
      await reveal(tester, '第 2 轮');
      await tester.tap(bubble('第 2 轮'));
      await tester.pump();
      final controller = editController(tester);
      controller.replace(controller.length, controller.length, ' 再加一句');
      await tester.pump();

      await switchAwayAndBack(tester, session);
      expect(editorInHistory(), findsOneWidget);
      expect(editController(tester).text, contains('再加一句'));
      // The composer below (after the history) has its own, empty.
      expect(
        tester.widget<MarkdownEditor>(composerEditor().last).controller.text,
        isNot(contains('再加一句')),
      );
    });

    testWidgets('an edit stays open while another conversation is visited '
        'from the sidebar', (tester) async {
      await tester.pumpWidget(BaoCodeApp(workspace: Workspace.mock()));
      await tester.pump();
      final title = find.descendant(
        of: find.byType(Sidebar),
        matching: find.text('Optimize virtual list scrolling'),
      );
      await tester.tap(title);
      await tester.pump();
      // Its last message, near the bottom where it opens.
      await reveal(tester, '第 12500 轮');
      await tester.tap(bubble('第 12500 轮'));
      await tester.pump();
      final controller = editController(tester);
      controller.replace(controller.length, controller.length, ' 补充');
      await tester.pump();

      await tester.tap(
        find.descendant(
          of: find.byType(Sidebar),
          matching: find.text('Sticky user message on scroll'),
        ),
      );
      await tester.pump();
      expect(editorInHistory(), findsNothing);
      await tester.tap(title);
      await tester.pump();
      expect(editorInHistory(), findsOneWidget);
      expect(editController(tester).text, contains('补充'));
    });

    testWidgets('a click opens a full composer in place, focused', (
      tester,
    ) async {
      final session = await pumpScreen(tester);
      const index = 8; // 第 2 轮
      final original = (session.itemAt(index) as UserMessageItem).text;

      await reveal(tester, '第 2 轮');
      await tester.tap(bubble('第 2 轮'));
      await tester.pump();
      expect(bubble('第 2 轮'), findsNothing);
      expect(editorInHistory(), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ChatHistoryView),
          matching: find.byType(ComposerPicker),
        ),
        findsNWidgets(3), // Mode, approvals, model.
      );
      expect(
        tester.widget<MarkdownEditor>(editorInHistory()).focusNode!.hasFocus,
        isTrue,
      );

      // Mentions come back as tokens; sending it unchanged yields the same
      // text: the message is its text.
      final tokens = [
        for (final (:embed, start: _, end: _) in editController(tester).embeds)
          if (embed.type == ComposerTokenEmbed.type) embed.plainText,
      ];
      expect(tokens, ['@lib/main.dart']);

      // Esc cancels: the editor goes back into the message.
      await pressKey(tester, LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 300));
      expect(editorInHistory(), findsNothing);
      expect(bubble('第 2 轮'), findsOneWidget);
      expect((session.itemAt(index) as UserMessageItem).text, original);

      // Unchanged resend: same text, the rest of the conversation replaced.
      await tester.tap(bubble('第 2 轮'));
      await tester.pump();
      await pressKey(tester, LogicalKeyboardKey.enter);
      expect(editorInHistory(), findsNothing);
      expect((session.itemAt(index) as UserMessageItem).text, original);
      bool rowLast() => switch (session.itemAt(session.itemCount - 1)) {
        LiveStatusItem(:final visible) => visible,
        _ => false,
      };
      // The message, and its answer begun: a thought, which says the agent
      // is at work itself; the status row after it, hidden.
      expect(session.itemCount, index + 3);
      expect(session.itemAt(index + 1), isA<ThinkingItem>());
      expect(rowLast(), isFalse);
      expect(session.isStreaming, isTrue);
      // Once the thought is done, the status row shows: as the answer grows it
      // moves down, and goes on where it was.
      Future<void> until(bool Function() done) async {
        for (var i = 0; i < 600 && !done(); i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(done(), isTrue);
      }

      await until(rowLast);
      final row = tester.element(find.byType(ActivityRow));
      final count = session.itemCount;
      await until(() => session.itemCount > count && rowLast());
      expect(tester.element(find.byType(ActivityRow)), same(row));
      session.stop();
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a message opened as another closes makes room for all of '
        'its editor', (tester) async {
      // Tall enough for all four turns: the one message's editor closes, in
      // view, as the other's opens.
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpScreen(tester, historyCount: 32);
      Rect editor() => tester.getRect(
        find.descendant(
          of: find.byType(ChatHistoryView),
          matching: find.byType(ChatComposer),
        ),
      );
      Rect row(int index) => tester.getRect(
        find.byWidgetPredicate(
          (widget) => widget is ChatFindRow && widget.index == index,
        ),
      );
      await tester.tap(bubble('第 4 轮'));
      await settleAnimations(tester);
      final height = editor().height;
      await tester.tap(bubble('第 2 轮'));
      await settleAnimations(tester);

      // The two messages are alike: their editors are as tall.
      expect(editor().height, height);
      // Its row is as tall as the editor, not as the message was: what
      // follows it is below the editor, not under it.
      expect(row(8).height, moreOrLessEquals(height));
      expect(row(9).top, greaterThan(editor().bottom));
    });

    testWidgets('an edited message replaces the rest of the conversation', (
      tester,
    ) async {
      final session = await pumpScreen(tester);
      const index = 8;
      await reveal(tester, '第 2 轮');
      await tester.tap(bubble('第 2 轮'));
      await tester.pump();
      final controller = editController(tester);
      final end = controller.length;
      controller.replace(
        end,
        end,
        ' 另外加上单元测试',
        selection: TextSelection.collapsed(offset: end + 9),
      );
      await tester.pump();
      await pressKey(tester, LogicalKeyboardKey.enter);

      final sent = session.itemAt(index) as UserMessageItem;
      expect(sent.text, endsWith('的计算换成惰性的。 另外加上单元测试'));
      expect(sent.text, contains('@lib/main.dart'));
      expect(session.itemCount, lessThan(16));
      expect(session.isStreaming, isTrue);
      session.stop();
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('text dragged over in the message editor is deleted as one', (
      tester,
    ) async {
      await pumpScreen(tester);
      await reveal(tester, '第 2 轮');
      await tester.tap(bubble('第 2 轮'));
      await tester.pump();
      final editor = editorInHistory();
      final controller = editController(tester);
      controller.replace(
        0,
        controller.length,
        'hello world',
        selection: const TextSelection.collapsed(offset: 11),
      );
      await tester.pump();
      final start = tester.getTopLeft(editor) + const Offset(14, 12);
      final drag = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await drag.moveTo(start + const Offset(40, 0));
      await tester.pump();
      await drag.moveTo(start + const Offset(200, 0));
      await tester.pump();
      await drag.up();
      await tester.pump();
      expect(controller.selection.isCollapsed, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      expect(controller.shownText, 'h');
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('double-clicking in the message editor selects a word', (
      tester,
    ) async {
      await pumpScreen(tester);
      await reveal(tester, '第 2 轮');
      await tester.tap(bubble('第 2 轮'));
      await tester.pump();
      final editorState = tester.state<MarkdownEditorState>(editorInHistory());
      final controller = editController(tester);
      controller.replace(
        0,
        controller.length,
        'hello world\nsecond line',
        selection: const TextSelection.collapsed(offset: 0),
      );
      await tester.pump();
      final position = editorState
          .caretRect(controller.text.indexOf('world') + 2)!
          .center;
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.down(position);
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 100));
      await mouse.down(position);
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(controller.selection.textInside(controller.text), 'world');
      // Triple-clicking selects only the current line.
      await mouse.down(position);
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.selection.textInside(controller.text), 'hello world');
    }, variant: TargetPlatformVariant.desktop());

    testWidgets(
      'inline edit composer mounts directly in focused state without a '
      'redundant post-focus rebuild',
      (tester) async {
        final session = await pumpScreen(tester);
        const index = 8; // 第 2 轮
        await reveal(tester, '第 2 轮');

        final isDark =
            Theme.of(tester.element(find.byType(ChatScreen))).brightness ==
            Brightness.dark;
        final focusedDecoration = ThicknessBorderDecoration.fromSurface(
          color: AppColors.bubbleFill,
          borderRadius: 12,
          isDark: isDark,
          emphasized: true,
          tint: AppColors.accent,
          tintStrength: 0.18,
        );
        final unfocusedDecoration = ThicknessBorderDecoration.fromSurface(
          color: AppColors.bubbleFill,
          borderRadius: 12,
          isDark: isDark,
          emphasized: false,
        );
        expect(focusedDecoration, isNot(equals(unfocusedDecoration)));

        var editComposerBuilds = 0;
        Decoration? firstBuildDecoration;
        bool? firstBuildPrimaryFocusWasInEditComposer;
        final previousCallback = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previousCallback?.call(element, builtOnce);
          final widget = element.widget;
          if (widget is ChatComposer && widget.onSubmit != null) {
            editComposerBuilds++;
          } else if (firstBuildDecoration == null &&
              widget is AnimatedContainer &&
              widget.decoration is ThicknessBorderDecoration &&
              element.findAncestorWidgetOfExactType<ChatComposer>()?.onSubmit !=
                  null) {
            firstBuildDecoration = widget.decoration;
            final primary = FocusManager.instance.primaryFocus;
            firstBuildPrimaryFocusWasInEditComposer =
                primary?.context
                    ?.findAncestorWidgetOfExactType<ChatComposer>()
                    ?.onSubmit !=
                null;
          }
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previousCallback);

        await tester.tap(bubble('第 2 轮'));
        await tester.pump();
        // Frame 1 paints directly in focused styling even before the post-frame
        // focus request runs.
        expect(firstBuildPrimaryFocusWasInEditComposer, isFalse);
        expect(firstBuildDecoration, equals(focusedDecoration));
        expect(editComposerBuilds, 1);
        expect(
          tester.widget<MarkdownEditor>(editorInHistory()).focusNode!.hasFocus,
          isTrue,
        );
        expect(session.editing?.index, index);

        // Drain two more frames (mid-morph) to catch any post-frame or
        // microtask setState triggered by focus acquisition.
        await tester.pump();
        expect(editComposerBuilds, 1);
        await tester.pump(const Duration(milliseconds: 16));
        expect(editComposerBuilds, 1);
        expect(
          tester.widget<MarkdownEditor>(editorInHistory()).focusNode!.hasFocus,
          isTrue,
        );
      },
    );

    testWidgets(
      'inline edit composer reverts to unfocused state when initial focus '
      'is denied',
      (tester) async {
        final session = ChatSession(historyCount: 0);
        addTearDown(session.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: ExcludeFocus(
                excluding: true,
                child: ChatComposer(
                  session: session,
                  initialText: 'Blocked focus edit',
                  onSubmit: (_) {},
                  onCancel: () {},
                ),
              ),
            ),
          ),
        );
        final isDark =
            Theme.of(tester.element(find.byType(ChatComposer))).brightness ==
            Brightness.dark;
        final unfocusedDecoration = ThicknessBorderDecoration.fromSurface(
          color: AppColors.bubbleFill,
          borderRadius: 12,
          isDark: isDark,
          emphasized: false,
        );

        // Drain the post-frame focus denial + fallback rebuild.
        await tester.pump();
        final editor = find.descendant(
          of: find.byType(ChatComposer),
          matching: find.byType(MarkdownEditor),
        );
        expect(
          tester.widget<MarkdownEditor>(editor).focusNode!.hasFocus,
          isFalse,
        );
        final box = tester.widget<AnimatedContainer>(
          find.descendant(
            of: find.byType(ChatComposer),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is AnimatedContainer &&
                  w.decoration is ThicknessBorderDecoration,
            ),
          ),
        );
        expect(box.decoration, equals(unfocusedDecoration));
      },
    );

    testWidgets('dragging across a message selects instead of editing', (
      tester,
    ) async {
      await pumpScreen(tester);
      await reveal(tester, '第 2 轮');
      final rect = tester.getRect(bubble('第 2 轮'));
      final drag = await tester.startGesture(
        rect.centerLeft + const Offset(16, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await drag.moveTo(rect.center);
      await tester.pump();
      await drag.up();
      await tester.pump();
      expect(editorInHistory(), findsNothing);
    });

    testWidgets('the editor is outside the history\'s selection: a drag in '
        'it selects its own text', (tester) async {
      await pumpScreen(tester);
      await reveal(tester, '第 2 轮');
      await tester.tap(bubble('第 2 轮'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      // Not in the history's selection, whose gestures, keys (⌘C with
      // nothing selected in the editor) and menu would be the editor's too.
      expect(
        find.ancestor(
          of: editorInHistory(),
          matching: find.byType(SelectionArea),
        ),
        findsNothing,
      );
      final controller = editController(tester);
      final state = tester.state<MarkdownEditorState>(editorInHistory());
      final from = state.caretRect(0)!.center;
      final to = state.caretRect(4)!.center;
      final drag = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await drag.moveTo(to);
      await tester.pump();
      await drag.up();
      await tester.pump();
      expect(
        controller.selection,
        const TextSelection(baseOffset: 0, extentOffset: 4),
      );
    });

    testWidgets('a message with inline tags copies as its text', (
      tester,
    ) async {
      final session = await pumpScreen(tester);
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
      await reveal(tester, '第 1 轮');
      final original = (session.itemAt(0) as UserMessageItem).text;
      expect(original, contains('@lib/main.dart 和 @pubspec.yaml'));
      final rect = tester.getRect(bubble('第 1 轮'));
      final corners = (
        rect.topLeft + const Offset(13, 12),
        rect.bottomRight - const Offset(13, 10),
      );
      for (final (from, to) in [corners, (corners.$2, corners.$1)]) {
        final drag = await tester.startGesture(
          from,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(to);
        await tester.pump();
        await drag.up();
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(copied, original.replaceAll('`', ''));
        await tester.pump(const Duration(milliseconds: 500));
      }
    });

    testWidgets('a turn\'s message sticks to the top, pushed off by the next', (
      tester,
    ) async {
      await pumpScreen(tester, historyCount: 24);
      // Turn 3, then turn 2 just above it.
      await reveal(tester, '第 3 轮');
      await reveal(tester, '第 2 轮');
      final list = tester.getRect(find.byType(SuperListView));
      final inset = chatGutter(list.width);
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(SuperListView),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      final stuck = find.descendant(
        of: find.byType(ChatHistoryView),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is UserMessageBubble &&
              widget.key == const ValueKey(('sticky', 8)),
        ),
      );

      // In place, near the top: its copy (built, ready) does not show.
      final own = tester.getTopLeft(bubble('第 2 轮')).dy - list.top;
      position.jumpTo(position.pixels + own - 40);
      await tester.pump();
      await tester.pump();
      expect(stuck, findsOneWidget);
      expect(stuck.hitTestable(), findsNothing);

      // Scrolled past: its copy at the top, in the same frame.
      position.jumpTo(position.pixels + 60);
      await tester.pump();
      expect(stuck.hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(stuck).dy, list.top + inset);
      final stuckAt = position.pixels;

      // The next message, arriving, pushes it up: the copy's fade ends at it.
      while (bubble('第 3 轮').evaluate().isEmpty ||
          tester.getTopLeft(bubble('第 3 轮')).dy > list.bottom) {
        position.jumpTo(position.pixels + 200);
        await tester.pump();
      }
      final next = tester.getTopLeft(bubble('第 3 轮')).dy;
      position.jumpTo(position.pixels + next - list.top - 40);
      await tester.pump();
      expect(
        tester.getTopLeft(bubble('第 3 轮')).dy,
        closeTo(list.top + 40, 0.01),
      );
      expect(tester.getTopLeft(stuck).dy, lessThan(list.top + inset));
      expect(tester.getBottomLeft(stuck).dy + 16, closeTo(list.top + 40, 0.01));

      // Clicked, it opens the message to edit, stuck to the top in its place.
      position.jumpTo(stuckAt);
      await tester.pump();
      await tester.tap(stuck);
      await tester.pump();
      await tester.pump();
      expect(stuck, findsNothing);
      expect(editController(tester).text, contains('第 2 轮'));
    });

    testWidgets('the editor sticks to the top while scrolled past', (
      tester,
    ) async {
      // Turns enough to scroll the message far past (their steps fold).
      await pumpScreen(tester, historyCount: 32);
      await reveal(tester, '第 2 轮');
      await tester.tap(bubble('第 2 轮'));
      await tester.pump();
      await tester.pump();
      // The editor opens over a moment.
      await tester.pump(const Duration(milliseconds: 300));
      final list = tester.getRect(find.byType(SuperListView));
      final inset = chatGutter(list.width);
      final composer = find.descendant(
        of: find.byType(ChatHistoryView),
        matching: find.byType(ChatComposer),
      );
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(SuperListView),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;

      // In place: where the message was (brought down from the very top).
      position.jumpTo(position.pixels - 120);
      await tester.pump();
      final start = position.pixels;
      final inPlace = tester.getTopLeft(composer).dy;
      expect(inPlace, greaterThan(list.top + inset));

      // Scrolled past: pinned just below the top of the list.
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
      expect(tester.getTopLeft(composer).dy, list.top + inset);
      // Still usable there: the wheel over it scrolls the list.
      final wheel = TestPointer(7, PointerDeviceKind.mouse);
      wheel.hover(tester.getCenter(composer));
      await tester.sendEventToBinding(wheel.scroll(const Offset(0, -30)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(position.pixels, lessThan(position.maxScrollExtent));

      // Back: in place again.
      position.jumpTo(start);
      await tester.pump();
      expect(tester.getTopLeft(composer).dy, inPlace);
    });

    testWidgets('a click outside the editor cancels, its menus do not', (
      tester,
    ) async {
      await pumpScreen(tester);
      await reveal(tester, '第 2 轮');
      await tester.tap(bubble('第 2 轮'));
      await tester.pump();
      await tester.pump();
      // The editor opens over a moment.
      await tester.pump(const Duration(milliseconds: 300));
      final editPicker = find
          .descendant(
            of: find.byType(ChatHistoryView),
            matching: find.byType(ComposerPicker),
          )
          .first;
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(editPicker));
      await mouse.down(tester.getCenter(editPicker));
      await mouse.up();
      await settleAnimations(tester);
      final plan = find.text('Research and plan, then build');
      await mouse.moveTo(tester.getCenter(plan));
      await mouse.down(tester.getCenter(plan));
      await mouse.up();
      await settleAnimations(tester);
      expect(editorInHistory(), findsOneWidget);
      expect(
        find.descendant(of: editPicker, matching: find.text('Plan')),
        findsOneWidget,
      );

      // The title bar is outside.
      await mouse.moveTo(const Offset(400, 10));
      await mouse.down(const Offset(400, 10));
      await mouse.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(editorInHistory(), findsNothing);
      expect(bubble('第 2 轮'), findsOneWidget);
      await mouse.removePointer();
    });

    testWidgets('a long message shows its first lines, all of it to edit', (
      tester,
    ) async {
      // Turn 3 carries a long request; turn 2 is short.
      final session = await pumpScreen(tester, historyCount: 24);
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
      final long = (session.itemAt(16) as UserMessageItem).text;
      expect(long, contains('7. 改完后简要说明取舍'));
      Finder expandIcon(Finder of) => find.descendant(
        of: of,
        matching: find.byIcon(Icons.keyboard_arrow_down_rounded),
      );

      await reveal(tester, '第 3 轮');
      final longBubble = bubble('第 3 轮');
      // Three lines of text, plus the bubble's padding and border (no expand chevron).
      expect(tester.getSize(longBubble).height, 13.5 * 1.5 * 3 + 10 + 11 + 2);
      expect(expandIcon(longBubble), findsNothing);

      // A short one is not cut: as tall as its text. (Its overlay is built
      // but not painted.)
      await reveal(tester, '第 2 轮');
      final shortBubble = bubble('第 2 轮');
      final text = find.descendant(
        of: shortBubble,
        matching: find.byType(RichText),
      );
      expect(
        tester.getSize(shortBubble).height,
        tester.getSize(text.first).height + 10 + 11 + 2,
      );

      // The hidden lines still copy. (Focusing the history below the
      // message: a click on it would edit it.)
      await tester.tapAt(
        tester.getBottomLeft(shortBubble) + const Offset(40, 40),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(copied, contains('7. 改完后简要说明取舍'));

      // Clicking edits the whole message.
      await reveal(tester, '第 3 轮');
      await tester.tapAt(
        tester.getTopLeft(bubble('第 3 轮')) + const Offset(20, 14),
      );
      await tester.pump();
      await tester.pump();
      // The editor opens over a moment.
      await tester.pump(const Duration(milliseconds: 300));
      expect(editController(tester).text, contains('7. 改完后简要说明取舍'));
    });

    testWidgets('a collapsed message shows no text below its fade', (
      tester,
    ) async {
      // Real glyphs (the test font's blocks sit well inside the line and
      // never reach the clip edge): CJK text reaches near the line's top.
      await tester.runAsync(() async {
        final font = File(
          '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
        );
        if (!font.existsSync()) return;
        await (FontLoader('Roboto')..addFont(
              Future.value(ByteData.sublistView(font.readAsBytesSync())),
            ))
            .load();
      });
      // 2x, like a Retina display, at fractional scroll offsets: the clip
      // edge lands mid-pixel.
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await pumpScreen(tester, historyCount: 24);
      await reveal(tester, '第 3 轮');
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
      final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
      for (var step = 0; step < 6; step++) {
        position.jumpTo(position.pixels - 0.3);
        await tester.pump();
        // From the (possibly partial) row at the clip edge, where the fade
        // has ended, to the bottom border: the bubble's own color only
        // (#262626; text is #CCCCCC).
        final rect = tester.getRect(bubble('第 3 轮'));
        final clipBottom = rect.bottom - 1 - 11;
        final band = Rect.fromLTRB(
          (rect.left + 12) * 2,
          (clipBottom * 2).floorToDouble(),
          (rect.right - 12) * 2,
          ((rect.bottom - 2) * 2).floorToDouble(),
        );
        final image = (await tester.runAsync(() => layer.toImage(band)))!;
        final bytes = (await tester.runAsync(
          () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
        ))!;
        // Skipping the expand icon, centered at the bottom.
        final width = band.width.toInt();
        final iconFrom = width ~/ 2 - 24;
        final iconTo = width ~/ 2 + 24;
        var brightest = 0;
        for (var i = 0; i < bytes.lengthInBytes; i += 4) {
          final x = (i ~/ 4) % width;
          if (x >= iconFrom && x < iconTo) continue;
          brightest = math.max(brightest, bytes.getUint8(i));
        }
        expect(brightest, lessThanOrEqualTo(0x28), reason: 'step $step');
      }
    });

    testWidgets(
      'a trackpad pan over a scrolling editor never reaches the list',
      (tester) async {
        await pumpScreen(tester, historyCount: 40);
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
        Future<void> pan(Offset at, double dy, {int steps = 10}) async {
          final pointer = TestPointer(9, PointerDeviceKind.trackpad);
          final start = tester.binding.clock.now().microsecondsSinceEpoch;
          Duration now() => Duration(
            microseconds:
                tester.binding.clock.now().microsecondsSinceEpoch - start,
          );
          await tester.sendEventToBinding(pointer.panZoomStart(at));
          for (var i = 1; i <= steps; i++) {
            await tester.sendEventToBinding(
              pointer.panZoomUpdate(
                at,
                pan: Offset(0, dy * i / steps),
                timeStamp: now(),
              ),
            );
            await tester.pump(const Duration(milliseconds: 16));
          }
          await tester.sendEventToBinding(pointer.panZoomEnd(timeStamp: now()));
          await tester.pump();
        }

        // A short message: the text area cannot scroll, so the list does.
        position.jumpTo(0);
        await tester.pump();
        await reveal(tester, '第 2 轮');
        position.jumpTo(position.pixels - 60);
        await tester.pump();
        await tester.tap(bubble('第 2 轮'));
        await tester.pump();
        await tester.pump();
        // The editor opens over a moment.
        await tester.pump(const Duration(milliseconds: 300));
        var before = position.pixels;
        await pan(tester.getCenter(editorInHistory()), -80);
        expect(position.pixels, greaterThan(before + 40));
        // The fingers lifted mid-move: it carries on.
        final lifted = position.pixels;
        await tester.pump(const Duration(milliseconds: 100));
        expect(position.pixels, isNot(lifted));
        await tester.pump(const Duration(seconds: 2));
        await pressKey(tester, LogicalKeyboardKey.escape);

        // A long one: its text area scrolls first, then the list.
        await reveal(tester, '第 3 轮');
        position.jumpTo(position.pixels - 60);
        await tester.pump();
        await tester.tapAt(
          tester.getTopLeft(bubble('第 3 轮')) + const Offset(20, 14),
        );
        await tester.pump();
        await tester.pump();
        // The editor opens over a moment.
        await tester.pump(const Duration(milliseconds: 300));
        final inner = tester
            .state<ChatComposerState>(
              find.descendant(
                of: find.byType(ChatHistoryView),
                matching: find.byType(ChatComposer),
              ),
            )
            .editorScrollPosition!;
        expect(inner.maxScrollExtent, greaterThan(0));
        inner.jumpTo(0);
        await tester.pump();
        // Its text area scrolls, and stops at its end: the list never moves,
        // not even with the next pan.
        before = position.pixels;
        await pan(tester.getCenter(editorInHistory()), -400, steps: 20);
        expect(inner.pixels, inner.maxScrollExtent);
        await tester.pump(const Duration(seconds: 2));
        await pan(tester.getCenter(editorInHistory()), -100);
        await tester.pump(const Duration(seconds: 2));
        expect(position.pixels, before);
        expect(inner.pixels, inner.maxScrollExtent);
      },
    );

    testWidgets("the editor's own scrolling leaves the history scrollbar", (
      tester,
    ) async {
      // In a pane of the IDE's, where the history has its scrollbar (in the
      // agents' window, its minimap stands in for it).
      await pumpScreen(tester, historyCount: 40, embedded: true);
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
      position.jumpTo(0);
      await tester.pump();
      await reveal(tester, '第 3 轮');
      await tester.tapAt(
        tester.getTopLeft(bubble('第 3 轮')) + const Offset(20, 14),
      );
      await tester.pump();
      await tester.pump();
      // The editor opens over a moment.
      await tester.pump(const Duration(milliseconds: 300));

      // Where the history scrollbar's thumb is, along its middle (4px in
      // from the right edge, 7px wide).
      final scrollbar = find
          .byWidgetPredicate(
            (widget) =>
                widget is CustomPaint &&
                widget.foregroundPainter is ScrollbarPainter,
          )
          .first;
      final list = tester.getRect(find.byType(ChatHistoryView));
      List<double> thumbRows() {
        final painter =
            tester.widget<CustomPaint>(scrollbar).foregroundPainter!
                as ScrollbarPainter;
        final origin = tester.getTopLeft(scrollbar);
        return [
          for (var y = list.top; y < list.bottom; y += 2)
            if (painter.hitTestOnlyThumbInteractive(
              Offset(list.right - 7, y) - origin,
              PointerDeviceKind.mouse,
            ))
              y,
        ];
      }

      await tester.pump(const Duration(milliseconds: 500));
      final before = thumbRows();
      expect(before, isNotEmpty);
      final inner = tester
          .state<ChatComposerState>(
            find.descendant(
              of: find.byType(ChatHistoryView),
              matching: find.byType(ChatComposer),
            ),
          )
          .editorScrollPosition!;
      expect(inner.maxScrollExtent, greaterThan(0));
      // The text area opens scrolled to the caret, at the end. Scrolling
      // it moves its own scrollbar only.
      expect(inner.pixels, inner.maxScrollExtent);
      inner.jumpTo(0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(thumbRows(), before);

      // A wheel over it scrolls it while it can, not the list.
      inner.jumpTo(inner.maxScrollExtent);
      await tester.pump();
      final wheel = TestPointer(8, PointerDeviceKind.mouse);
      wheel.hover(tester.getCenter(editorInHistory()));
      final listBefore = position.pixels;
      await tester.sendEventToBinding(wheel.scroll(const Offset(0, -10)));
      await tester.pump();
      expect(inner.pixels, lessThan(inner.maxScrollExtent));
      expect(position.pixels, listBefore);
      expect(thumbRows(), before);
    });
  });

  testWidgets('a finished thought shows without its trailing blank lines', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ThinkingSection(
            text: 'Checking the layout.\n\n',
            seconds: 2,
            expanded: true,
            onToggle: () {},
          ),
        ),
      ),
    );
    expect(find.text('Checking the layout.'), findsOneWidget);
    expect(find.text('Thought 2s', findRichText: true), findsOneWidget);
  });
}
