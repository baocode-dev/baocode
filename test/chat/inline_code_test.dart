import 'package:baocode/chat/widgets/assistant_text.dart';
import 'package:baocode/chat/widgets/inline_code.dart';
import 'package:baocode/chat/widgets/markdown_view.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/workbench_theme.dart' as wt;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

const _selection = Color(0xFF00FF00);
const _hidden = Color(0x00000000);

void main() {
  test('finds where each code span is', () {
    const span = TextSpan(
      text: 'ab',
      children: [
        InlineCodeSpan(text: ' cd '),
        WidgetSpan(child: SizedBox()),
        TextSpan(children: [InlineCodeSpan(text: 'e')]),
      ],
    );
    expect(RenderInlineCodeBackdrop.codeRanges(span), const [
      TextSelection(baseOffset: 2, extentOffset: 6),
      TextSelection(baseOffset: 7, extentOffset: 8),
    ]);
  });

  testWidgets('a selection shows over inline code, whatever its background', (
    tester,
  ) async {
    const opaqueBg = Color(0xFF3C3C3C);
    expect(AppColors.inlineCodeBackground.a, inInclusiveRange(0.04, 0.15));
    expect(MarkdownView.codeStyle.backgroundColor, isNull);
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: DefaultSelectionStyle(
          selectionColor: _selection,
          child: SelectionArea(
            child: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: key,
                child: const InlineCodeText(
                  TextSpan(
                    // Glyphs not drawn: only what is under them.
                    style: TextStyle(color: _hidden, fontSize: 20),
                    children: [
                      TextSpan(text: 'ab'),
                      InlineCodeSpan(text: ' code ', background: opaqueBg),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    Future<Color> inCode() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final data = (await tester.runAsync(() async {
        final image = await boundary.toImage();
        return image.toByteData();
      }))!;
      // In the middle of " code ", which follows 2 glyphs of 20.
      final width = boundary.size.width.round();
      final at = (10 * width + 2 * 20 + 3 * 20) * 4;
      return Color.fromARGB(
        data.getUint8(at + 3),
        data.getUint8(at),
        data.getUint8(at + 1),
        data.getUint8(at + 2),
      );
    }

    expect((await inCode()).toARGB32(), opaqueBg.toARGB32());
    tester
        .state<SelectableRegionState>(find.byType(SelectableRegion))
        .selectAll();
    await tester.pump();
    expect((await inCode()).toARGB32(), _selection.toARGB32());
  });

  testWidgets('code put on the next line leaves no background behind for '
      'its leading space', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            key: key,
            // "abcd " fills the first line; the code goes on the second.
            child: const SizedBox(
              width: 100,
              child: InlineCodeText(
                TextSpan(
                  style: TextStyle(color: _hidden, fontSize: 20),
                  children: [
                    TextSpan(text: 'abcd'),
                    InlineCodeSpan(text: ' code '),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final data = (await tester.runAsync(() async {
      final image = await boundary.toImage();
      return image.toByteData();
    }))!;
    final width = boundary.size.width.round();
    int at(int x, int y) => data.getUint32((y * width + x) * 4);

    // The leading space, at the end of the first line.
    expect(at(4 * 20 + 10, 10), 0);
    // The code, on the second.
    expect(at(30, 30), isNot(0));
  });

  test(
    'mergeLineRects merges runs on the same line and keeps lines separate',
    () {
      // Leading monospace space, taller CJK fallback run, trailing monospace space
      // on line 1, plus a wrapped run on line 2 whose top slightly touches line 1.
      final merged = RenderInlineCodeBackdrop.mergeLineRects(const [
        Rect.fromLTRB(10, 2, 18, 16),
        Rect.fromLTRB(18, 0, 44, 18),
        Rect.fromLTRB(44, 2, 52, 16),
        Rect.fromLTRB(0, 17, 30, 35),
        Rect.fromLTRB(30, 19, 38, 33),
      ]);
      expect(merged, const [
        Rect.fromLTRB(10, 0, 52, 18),
        Rect.fromLTRB(0, 17, 38, 35),
      ]);
    },
  );

  testWidgets('mixed-size runs inside one InlineCodeSpan paint one unified '
      'rectangle with uniform height', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            key: key,
            child: const InlineCodeText(
              TextSpan(
                style: TextStyle(color: _hidden, fontSize: 20),
                children: [
                  InlineCodeSpan(
                    children: [
                      TextSpan(text: ' ', style: TextStyle(fontSize: 12)),
                      TextSpan(text: 'ab', style: TextStyle(fontSize: 24)),
                      TextSpan(text: ' ', style: TextStyle(fontSize: 12)),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final data = (await tester.runAsync(() async {
      final image = await boundary.toImage();
      return image.toByteData();
    }))!;
    final width = boundary.size.width.round();
    final height = boundary.size.height.round();
    int alphaAt(int x, int y) => data.getUint8((y * width + x) * 4 + 3);

    // Top row of the merged box (where the taller middle run reaches, well
    // above the shorter 12px leading/trailing spaces): should be painted over
    // the leading and trailing space columns too, not indented into 3 pills.
    final paintedRows = <int>[
      for (var y = 0; y < height; y++)
        if (alphaAt(width ~/ 2, y) > 0) y,
    ];
    expect(paintedRows, isNotEmpty);
    final nearTop = paintedRows.first + 4;
    expect(alphaAt(4, nearTop), greaterThan(0));
    expect(alphaAt(width - 5, nearTop), greaterThan(0));
  });

  testWidgets(
    'markdown inline code renders inside InlineCodeSpan chips while copyText stays clean',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: MarkdownView('合入 `main`（`730bb7b3`）与 <mark>高亮</mark>'),
          ),
        ),
      );
      expect(
        MarkdownView.copyText('合入 `main`（`730bb7b3`）'),
        '合入 main（730bb7b3）',
      );
      final bubbleSpan = inlineCodeSpan('跑 `git status` 检查', const TextStyle());
      final bubbleCode = bubbleSpan.children!
          .whereType<InlineCodeSpan>()
          .single;
      expect(bubbleCode.toPlainText().trim(), 'git status');

      final spans = <InlineSpan>[];
      void collect(InlineSpan span) {
        spans.add(span);
        if (span is TextSpan) span.children?.forEach(collect);
      }

      for (final widget in tester.widgetList<InlineCodeText>(
        find.byType(InlineCodeText),
      )) {
        collect(widget.span);
      }
      // Inline code wraps in InlineCodeSpan using compact side padding and
      // default chip backdrop; `<mark>` keeps its explicit highlight backdrop.
      final codeSpan = spans.whereType<InlineCodeSpan>().firstWhere(
        (s) => s.background == null && s.toPlainText().trim() == 'main',
      );
      expect(codeSpan.style?.color, AppColors.inlineCode);
      expect(codeSpan.children?.first, inlineCodePad);
      expect(codeSpan.children?.last, inlineCodePad);
      expect(
        spans.whereType<InlineCodeSpan>().where((s) => s.background != null),
        isNotEmpty,
      );
    },
  );

  test('AppColors.inlineCode adapts hue and subtle chip background with WCAG 4.5 contrast', () async {
    double contrast(Color a, Color b) {
      final la = a.computeLuminance();
      final lb = b.computeLuminance();
      final hi = la > lb ? la : lb;
      final lo = la > lb ? lb : la;
      return (hi + 0.05) / (lo + 0.05);
    }

    void expectChipReadable(String themeId) {
      expect(
        AppColors.inlineCodeBackground.a,
        inInclusiveRange(0.05, 0.12),
        reason: '$themeId chip background should stay subtle and translucent',
      );
      expect(
        AppColors.inlineCodeBorder.a,
        inInclusiveRange(0.07, 0.15),
        reason: '$themeId chip border should stay a subtle hairline',
      );
      final chipSurface = Color.alphaBlend(
        AppColors.inlineCodeBackground,
        AppColors.code.withValues(alpha: 1),
      );
      expect(
        contrast(AppColors.inlineCode, chipSurface),
        greaterThanOrEqualTo(4.5),
        reason: '$themeId inlineCode must keep >= 4.5 contrast over chip',
      );
    }

    final previous = wt.WorkbenchThemeService.instance;
    final themes = wt.WorkbenchThemeService()..restore(setting: 'Dark+');
    wt.WorkbenchThemeService.instance = themes;
    addTearDown(() {
      wt.WorkbenchThemeService.instance = previous;
      themes.dispose();
    });
    await themes.initialize();

    // Dark themes with blue links -> muted warm sand, readable contrast.
    for (final id in const ['Dark Modern', 'Obsidian Indigo']) {
      await themes.setColorTheme(id);
      final hsl = HSLColor.fromColor(AppColors.inlineCode);
      expect(hsl.hue, inInclusiveRange(15.0, 45.0));
      expectChipReadable(id);
    }

    // Light theme with blue links -> warm copper-brown, never olive-green (>40°).
    await themes.setColorTheme('Light Modern');
    final lightHsl = HSLColor.fromColor(AppColors.inlineCode);
    expect(lightHsl.hue, inInclusiveRange(15.0, 38.0));
    expectChipReadable('Light Modern');

    // Themes whose links are already warm shift inline code to muted slate-teal.
    for (final id in const ['Bao Dark', 'Bao Light', 'Solarized Light']) {
      await themes.setColorTheme(id);
      final hsl = HSLColor.fromColor(AppColors.inlineCode);
      expect(
        hsl.hue,
        inInclusiveRange(165.0, 220.0),
        reason:
            '$id has warm links so inlineCode should shift to cool slate-teal',
      );
      expectChipReadable(id);
    }
  });
}
