import 'package:bao_markdown/bao_markdown.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'two composers typed into give the focus to each other at once, and '
    'the keyboard\'s text goes to the focused one',
    (tester) async {
      final session = ChatSession(historyCount: 0);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: Column(
              children: [
                for (var i = 0; i < 2; i++)
                  Expanded(
                    child: ChatComposer(session: session, draft: session.draft),
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      final editors = tester
          .widgetList<MarkdownEditor>(find.byType(MarkdownEditor))
          .toList();
      final nodes = [for (final editor in editors) editor.focusNode!];
      nodes.first.requestFocus();
      await tester.pump();

      // Bound a regression: otherwise a loop of focus taken back and forth
      // in microtasks hangs the test runner too, preventing even its
      // timeout from running.
      var notifications = 0;
      void limitFocusLoop() {
        if (++notifications > 20) {
          for (final node in nodes) {
            node.canRequestFocus = false;
          }
        }
      }

      for (final node in nodes) {
        node.addListener(limitFocusLoop);
      }
      // Both edited, neither laid out again yet.
      for (final editor in editors) {
        editor.controller.replace(
          0,
          0,
          'a',
          selection: const TextSelection.collapsed(offset: 1),
        );
      }
      nodes.last.requestFocus();
      await tester.idle();
      for (final node in nodes) {
        node.removeListener(limitFocusLoop);
      }
      final settled = notifications <= 20;
      final focused = nodes.last.hasFocus;
      await tester.pump();
      var typed = false, refocused = false;
      if (settled) {
        final editor = tester.state<MarkdownEditorState>(
          find.byType(MarkdownEditor).last,
        );
        final told = editor.currentTextEditingValue!;
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: '${told.text}typed',
            selection: TextSelection.collapsed(offset: told.text.length + 5),
          ),
        );
        await tester.pump();
        typed = editors.last.controller.text.endsWith('typed');
        nodes.first.requestFocus();
        await tester.idle();
        refocused = nodes.first.hasFocus;
        await tester.pump();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      session.dispose();
      expect(
        settled,
        isTrue,
        reason: 'Focus must settle without the safety cap.',
      );
      expect(focused, isTrue);
      expect(typed, isTrue);
      expect(refocused, isTrue);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    }),
  );

  testWidgets(
    'ChatComposer pushes updated IME transform when gliding from start center to bottom before typing',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final session = ChatSession(historyCount: 0);
      final centered = ValueNotifier<bool>(true);
      addTearDown(() {
        centered.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: centered,
              builder: (context, isCentered, _) => Column(
                children: [
                  const Expanded(child: SizedBox.shrink()),
                  ChatComposer(session: session, draft: session.draft),
                  if (isCentered) const Expanded(child: SizedBox.shrink()),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      double? lastTransformY() {
        final calls = tester.testTextInput.log
            .where((c) => c.method == 'TextInput.setEditableSizeAndTransform')
            .toList();
        if (calls.isEmpty) return null;
        final args = calls.last.arguments as Map<Object?, Object?>;
        final matrix = (args['transform'] as List<Object?>).cast<num>();
        return matrix[13].toDouble();
      }

      final editorFinder = find.byType(MarkdownEditor);
      final editor = tester.widget<MarkdownEditor>(editorFinder);
      editor.focusNode!.requestFocus();
      await tester.pump();

      final centeredTop = tester.getTopLeft(editorFinder).dy;
      expect(centeredTop, inInclusiveRange(300, 500));
      expect(lastTransformY(), closeTo(centeredTop, 0.5));

      // Collapse bottom spacer (same geometry shift as New Chat -> Orchestrator
      // Mode) without changing text or selection.
      tester.testTextInput.log.clear();
      centered.value = false;
      await tester.pump();

      final bottomTop = tester.getTopLeft(editorFinder).dy;
      expect(bottomTop, greaterThan(centeredTop + 250));
      expect(lastTransformY(), closeTo(bottomTop, 0.5));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      session.dispose();
    },
  );
}
