import 'package:bao_markdown/bao_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'renders MarkdownController.mutedRange with muted style and clears cleanly',
    (tester) async {
      const baseColor = Color(0xFF111111);
      const mutedColor = Color(0xFF888888);
      final controller = MarkdownController(
        text: 'Hello streaming tail',
        plain: true,
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownEditor(
              controller: controller,
              style: const MarkdownEditorStyle(
                text: TextStyle(color: baseColor, fontSize: 14),
                muted: TextStyle(color: mutedColor),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Initially no muted spans.
      TextSpan firstSpan() =>
          tester.widget<RichText>(find.byType(RichText).first).text as TextSpan;

      List<(String, Color?)> leafRuns(TextSpan root) {
        final out = <(String, Color?)>[];
        void walk(InlineSpan span, Color? inherited) {
          if (span is TextSpan) {
            final color = span.style?.color ?? inherited;
            if (span.text != null && span.text!.isNotEmpty) {
              out.add((span.text!, color));
            }
            for (final child in span.children ?? const <InlineSpan>[]) {
              walk(child, color);
            }
          }
        }

        walk(root, root.style?.color);
        return out;
      }

      expect(leafRuns(firstSpan()), [('Hello streaming tail', baseColor)]);

      // Mark "tail" as muted (16..20).
      controller.mutedRange = const TextRange(start: 16, end: 20);
      await tester.pump();

      expect(leafRuns(firstSpan()), [
        ('Hello streaming ', baseColor),
        ('tail', mutedColor),
      ]);

      // Clear mutedRange without changing text -> restores normal foreground color.
      controller.mutedRange = null;
      await tester.pump();

      expect(leafRuns(firstSpan()), [('Hello streaming tail', baseColor)]);
    },
  );
}
