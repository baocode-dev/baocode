import 'package:baocode/theme/theme_optical_widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a boundary can stop animating before its first visible frame', (
    tester,
  ) async {
    Widget card(bool visible, bool enabled) => Opacity(
      opacity: visible ? 1 : 0,
      child: OpticalRepaintBoundary(
        enabled: enabled,
        child: const SizedBox.square(dimension: 40),
      ),
    );
    await tester.pumpWidget(card(false, true));
    await tester.pumpWidget(card(true, false));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(card(true, true));
    await tester.pumpWidget(card(true, false));
    expect(tester.takeException(), isNull);
  });
}
