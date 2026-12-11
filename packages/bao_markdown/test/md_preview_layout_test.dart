import 'package:bao_markdown/bao_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _style = MarkdownEditorStyle(
  text: TextStyle(fontSize: 14, height: 1.5, color: Color(0xFF000000)),
);

List<String> _visibleRichTexts(WidgetTester tester) => [
  for (final rich in tester.widgetList<RichText>(find.byType(RichText)))
    rich.text.toPlainText().replaceAll('\u200B', ''),
];

void main() {
  testWidgets(
    'hides block and inline HTML comments without altering markdown source',
    (tester) async {
      const source =
          '<!-- Written by BaoCode -->\n'
          '# Title\n'
          'Visible <!-- secret note --> text';
      final controller = MarkdownController(text: source);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownEditor(
              controller: controller,
              style: _style,
              hideHtmlComments: true,
            ),
          ),
        ),
      );
      await tester.pump();

      final texts = _visibleRichTexts(tester);
      expect(texts.join('\n'), isNot(contains('Written by BaoCode')));
      expect(texts.join('\n'), isNot(contains('secret note')));
      expect(texts, contains('Title'));
      expect(texts, contains('Visible  text'));
      expect(controller.text, source);
    },
  );

  testWidgets(
    'hides YAML front matter and its trailing blank line in preview mode',
    (tester) async {
      const source =
          '---\n'
          'name: demo-rule\n'
          'description: hidden metadata\n'
          '---\n'
          '\n'
          'Visible body text';
      final controller = MarkdownController(text: source);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownEditor(
              controller: controller,
              style: _style,
              hideFrontMatter: true,
            ),
          ),
        ),
      );
      await tester.pump();

      final texts = _visibleRichTexts(tester);
      expect(texts.join('\n'), isNot(contains('demo-rule')));
      expect(texts.join('\n'), isNot(contains('hidden metadata')));
      expect(texts, contains('Visible body text'));
      expect(controller.text, source);
    },
  );
}
