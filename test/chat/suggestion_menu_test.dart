// @mention suggestion menu sizing, middle path elision, and hover (#869).

import 'package:bao_markdown/bao_markdown.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer.dart';
import 'package:baocode/chat/composer/composer_embeds.dart';
import 'package:baocode/chat/composer/composer_mock_data.dart';
import 'package:baocode/chat/composer/suggestion_menu.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Finder _composerEditor() => find.descendant(
  of: find.byType(ChatComposer),
  matching: find.byType(MarkdownEditor),
);

Future<void> _typeInto(WidgetTester tester, Finder editor, String text) async {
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

Future<void> _pumpMenu(
  WidgetTester tester, {
  required List<Suggestion> suggestions,
  double maxWidth = SuggestionMenu.defaultMaxWidth,
  int highlighted = 0,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      localizationsDelegates: const [AppLocalizations.delegate],
      home: Scaffold(
        body: Center(
          child: SuggestionMenu(
            title: 'Files and conversations',
            matches: [
              for (final s in suggestions) SuggestionMatch(s, const []),
            ],
            highlighted: highlighted,
            maxWidth: maxWidth,
            onHighlight: (_) {},
            onSelect: (_) {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('keeps minWidth for short items and grows to fit longer paths '
      'without stretching to full width', (tester) async {
    await _pumpMenu(
      tester,
      suggestions: const [
        Suggestion(
          kind: SuggestionKind.file,
          label: 'main.dart',
          detail: 'lib',
        ),
      ],
    );
    expect(
      tester.getSize(find.byType(SuggestionMenu)).width,
      SuggestionMenu.minWidth,
    );

    const midPath = 'src/main/mid/agent';
    await _pumpMenu(
      tester,
      suggestions: const [
        Suggestion(
          kind: SuggestionKind.file,
          label: 'agent-config.yaml',
          detail: midPath,
        ),
      ],
    );
    final midWidth = tester.getSize(find.byType(SuggestionMenu)).width;
    expect(midWidth, greaterThan(SuggestionMenu.minWidth));
    expect(midWidth, lessThan(SuggestionMenu.defaultMaxWidth));
    // Full path is shown without elision and needs no hover tooltip.
    expect(find.text(midPath), findsOneWidget);
    expect(find.byType(IdeHover), findsNothing);
  });

  testWidgets('caps width at maxWidth, elides middle of overflowing file '
      'paths, and reveals full path on hover', (tester) async {
    const deepA =
        'packages/backend/services/src/main/resources/mid/agent/incremental';
    const deepB =
        'packages/backend/services/src/main/resources/mid/agent/billing';
    await _pumpMenu(
      tester,
      maxWidth: 520,
      suggestions: const [
        Suggestion(
          kind: SuggestionKind.file,
          label: 'config.yaml',
          detail: deepA,
        ),
        Suggestion(
          kind: SuggestionKind.file,
          label: 'config.yaml',
          detail: deepB,
        ),
      ],
    );

    expect(tester.getSize(find.byType(SuggestionMenu)).width, 520);
    // Both sibling rows keep their distinguishing trailing segments.
    expect(find.textContaining('incremental'), findsOneWidget);
    expect(find.textContaining('billing'), findsOneWidget);
    expect(find.textContaining('…'), findsNWidgets(2));
    expect(find.byType(IdeHover), findsNWidgets(2));

    // Hovering a truncated file row shows its full path.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.textContaining('incremental')));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.text('$deepA/config.yaml'), findsOneWidget);
  });

  testWidgets('moving the highlight does not change menu width', (
    tester,
  ) async {
    const items = [
      Suggestion(
        kind: SuggestionKind.file,
        label: 'agent-config.yaml',
        detail: 'src/main/resources/mid/agent/incremental',
      ),
      Suggestion(kind: SuggestionKind.file, label: 'main.dart', detail: 'lib'),
    ];
    await _pumpMenu(tester, suggestions: items, highlighted: 0);
    final w0 = tester.getSize(find.byType(SuggestionMenu)).width;
    await _pumpMenu(tester, suggestions: items, highlighted: 1);
    final w1 = tester.getSize(find.byType(SuggestionMenu)).width;
    expect(w1, w0);
  });

  testWidgets('commands keep end truncation and do not add path hover', (
    tester,
  ) async {
    const desc =
        'Reviews pending changes for bugs and design improvements across all '
        'modified files in the current branch with detailed diagnostics.';
    await _pumpMenu(
      tester,
      maxWidth: 420,
      suggestions: const [
        Suggestion(kind: SuggestionKind.command, label: 'review', detail: desc),
      ],
    );
    expect(tester.getSize(find.byType(SuggestionMenu)).width, 420);
    expect(find.text(desc), findsOneWidget);
    expect(find.byType(IdeHover), findsNothing);
  });

  testWidgets('elideMiddlePath preserves leading and trailing segments '
      'for both POSIX and Windows separators', (tester) async {
    const style = TextStyle(fontSize: 11.5);
    // In Flutter's Ahem test font each glyph is 1em (11.5px): 40 chars = 460px,
    // while `src/…/incremental` (17 chars) = 195.5px.
    final posix = elideMiddlePath(
      'src/main/resources/mid/agent/incremental',
      maxWidth: 240,
      style: style,
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
    );
    expect(posix.truncated, isTrue);
    expect(posix.text, startsWith('src/…/'));
    expect(posix.text, endsWith('incremental'));

    final win = elideMiddlePath(
      r'C:\Users\dev\projects\service\mid\agent\incremental',
      maxWidth: 240,
      style: style,
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
    );
    expect(win.truncated, isTrue);
    expect(win.text, startsWith(r'C:\…\'));
    expect(win.text, endsWith('incremental'));

    // When even `first/…/last` does not fit, falls back to `…/last`.
    final tight = elideMiddlePath(
      'src/main/resources/mid/agent/incremental',
      maxWidth: 180,
      style: style,
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
    );
    expect(tight.truncated, isTrue);
    expect(tight.text, '…/incremental');

    final unchanged = elideMiddlePath(
      'lib/chat',
      maxWidth: 300,
      style: style,
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
    );
    expect(unchanged.truncated, isFalse);
    expect(unchanged.text, 'lib/chat');
  });

  testWidgets('composer caps menu to defaultMaxWidth on wide boxes and to '
      'composer width on narrow boxes, keeping it within composer bounds', (
    tester,
  ) async {
    Future<void> pumpComposer({
      required double width,
      required List<Suggestion> files,
    }) async {
      final session = ChatSession(historyCount: 0);
      addTearDown(session.dispose);
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 24),
                child: SizedBox(
                  width: width,
                  child: ComposerVocabulary(
                    commands: const [],
                    suggestFiles: (_) async => files,
                    child: ChatComposer(session: session),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    const veryDeep = Suggestion(
      kind: SuggestionKind.file,
      label: 'agent-config.yaml',
      detail: 'packages/enterprise/backend/services/src/main/resources/mid/agent/incremental/v2',
    );

    // Wide composer (900px): grows up to defaultMaxWidth (600px), not full 900px,
    // and stays inside composer bounds even when `@` is near the right side.
    await pumpComposer(width: 900, files: const [veryDeep]);
    await tester.tap(_composerEditor());
    await tester.pump();
    await _typeInto(tester, _composerEditor(), '${'word ' * 16}@agent');
    await tester.pumpAndSettle();

    final wideMenu = tester.getRect(find.byType(SuggestionMenu));
    final wideBox = tester.getRect(find.byType(ChatComposer));
    expect(wideMenu.width, SuggestionMenu.defaultMaxWidth);
    expect(wideMenu.width, lessThan(wideBox.width));
    expect(wideMenu.left, greaterThanOrEqualTo(wideBox.left - 0.5));
    expect(wideMenu.right, lessThanOrEqualTo(wideBox.right + 0.5));

    // Narrow composer (440px): caps at composer width (440px).
    await pumpComposer(width: 440, files: const [veryDeep]);
    await tester.tap(_composerEditor());
    await tester.pump();
    await _typeInto(tester, _composerEditor(), '@agent');
    await tester.pumpAndSettle();

    final narrowMenu = tester.getRect(find.byType(SuggestionMenu));
    final narrowBox = tester.getRect(find.byType(ChatComposer));
    expect(narrowMenu.width, closeTo(440, 0.5));
    expect(narrowMenu.left, greaterThanOrEqualTo(narrowBox.left - 0.5));
    expect(narrowMenu.right, lessThanOrEqualTo(narrowBox.right + 0.5));
  });
}
