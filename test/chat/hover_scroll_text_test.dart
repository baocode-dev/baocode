import 'package:baocode/chat/widgets/hover_scroll_text.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const long = 'A title far too long for the room it is given in the title bar';

  Future<void> pump(WidgetTester tester, String text) => tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: 120, child: HoverScrollText(text)),
      ),
    ),
  );

  ScrollController? scroll(WidgetTester tester) => tester
      .widgetList<SingleChildScrollView>(find.byType(SingleChildScrollView))
      .firstOrNull
      ?.controller;

  Future<TestGesture> hover(WidgetTester tester) async {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byType(HoverScrollText)));
    await tester.pump();
    return mouse;
  }

  testWidgets('too long, it is cut off until hovered, then scrolls to the '
      'rest and back to its start once left', (tester) async {
    await pump(tester, long);
    expect(
      tester.widget<Text>(find.text(long)).overflow,
      TextOverflow.ellipsis,
    );
    final mouse = await hover(tester);
    expect(scroll(tester), isNotNull);
    await tester.pump(HoverScrollText.pause);
    await tester.pump(const Duration(seconds: 2));
    expect(scroll(tester)!.offset, greaterThan(0));

    await mouse.moveTo(const Offset(500, 500));
    await tester.pump();
    expect(scroll(tester), isNull);
    expect(
      tester.widget<Text>(find.text(long)).overflow,
      TextOverflow.ellipsis,
    );
    await tester.pumpAndSettle();
  });

  testWidgets('one that fits does not scroll', (tester) async {
    await pump(tester, 'Short');
    await hover(tester);
    expect(scroll(tester), isNull);
  });

  testWidgets('external hovered flag starts and stops scrolling', (
    tester,
  ) async {
    Future<void> pumpHovered(bool hovered) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 120,
            child: HoverScrollText(long, hovered: hovered),
          ),
        ),
      ),
    );

    await pumpHovered(false);
    expect(scroll(tester), isNull);

    await pumpHovered(true);
    await tester.pump();
    expect(scroll(tester), isNotNull);
    await tester.pump(HoverScrollText.pause);
    await tester.pump(const Duration(seconds: 2));
    expect(scroll(tester)!.offset, greaterThan(0));

    await pumpHovered(false);
    await tester.pump();
    expect(scroll(tester), isNull);
    await tester.pumpAndSettle();
  });

  testWidgets('initialPause: Duration.zero begins scrolling immediately on hover', (
    tester,
  ) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 120,
            child: HoverScrollText(
              long,
              hovered: true,
              initialPause: Duration.zero,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(scroll(tester)!.offset, greaterThan(0));
  });

  testWidgets(
    'HoverScrollText.rich scrolls inline WidgetSpan on hover without resetting on rebuilds',
    (tester) async {
      Widget buildRich({required bool hovered, required Color color}) =>
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 120,
                child: HoverScrollText.rich(
                  TextSpan(
                    children: [
                      const TextSpan(
                        text: 'Long conversation title that overflows',
                      ),
                      const TextSpan(text: '  '),
                      WidgetSpan(
                        alignment: PlaceholderAlignment.middle,
                        child: SizedBox.square(
                          dimension: 14,
                          child: ColoredBox(color: color),
                        ),
                      ),
                      const TextSpan(text: ' baocode'),
                    ],
                  ),
                  text: 'Long conversation title that overflows\u0000baocode',
                  placeholderDimensions: const [
                    PlaceholderDimensions(
                      size: Size.square(14),
                      alignment: PlaceholderAlignment.middle,
                    ),
                  ],
                  hovered: hovered,
                  initialPause: Duration.zero,
                ),
              ),
            ),
          );

      await tester.pumpWidget(buildRich(hovered: false, color: Colors.blue));
      expect(scroll(tester), isNull);

      await tester.pumpWidget(buildRich(hovered: true, color: Colors.blue));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final offsetBeforeRebuild = scroll(tester)!.offset;
      expect(offsetBeforeRebuild, greaterThan(0));

      // Rebuilding with a fresh TextSpan/WidgetSpan carrying the same stable
      // content key keeps scrolling forward instead of jumping back to zero.
      await tester.pumpWidget(buildRich(hovered: true, color: Colors.red));
      await tester.pump(const Duration(milliseconds: 200));
      expect(scroll(tester)!.offset, greaterThan(offsetBeforeRebuild));

      await tester.pumpWidget(buildRich(hovered: false, color: Colors.red));
      await tester.pump();
      expect(scroll(tester), isNull);
    },
  );
}
