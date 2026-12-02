import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/theme/pixel_snapped_text_scaler.dart';

void main() {
  test('rounds each size to a whole device pixel', () {
    const scaler = PixelSnappedTextScaler(TextScaler.noScaling, 1.25);
    // 13 * 1.25 = 16.25 px rounds to 16 px.
    expect(scaler.scale(13), 16 / 1.25);
    // 14 * 1.25 = 17.5 px rounds to 18 px.
    expect(scaler.scale(14), 18 / 1.25);
    expect(scaler.scale(12) * 1.25, 15);
  });

  test('snaps after the base scale', () {
    const scaler = PixelSnappedTextScaler(TextScaler.linear(1.1), 1.5);
    // 13 * 1.1 * 1.5 = 21.45 px rounds to 21 px.
    expect(scaler.scale(13) * 1.5, closeTo(21, 1e-9));
  });

  test('leaves sizes alone without a pixel ratio', () {
    const scaler = PixelSnappedTextScaler(TextScaler.linear(1.1), 0);
    expect(scaler.scale(13), closeTo(14.3, 1e-9));
  });

  test('equal for the same base and ratio', () {
    expect(
      const PixelSnappedTextScaler(TextScaler.linear(1.2), 2),
      PixelSnappedTextScaler(const TextScaler.linear(1.2), 2),
    );
    expect(
      const PixelSnappedTextScaler(TextScaler.linear(1.2), 2) ==
          const PixelSnappedTextScaler(TextScaler.linear(1.2), 1.5),
      isFalse,
    );
  });

  test('snaps explicit line heights to whole device pixels under Windows zoom', () {
    // 100% DPI + 90% UI zoom: dpr_eff = 0.9.
    const scaler90 = PixelSnappedTextScaler(TextScaler.noScaling, 0.9);
    final markdown = PixelSnappedTextScaler.snapLineHeight(
      const TextStyle(fontSize: 13.5, height: 1.6),
      scaler90,
    );
    final physicalMarkdown =
        scaler90.scale(markdown.fontSize!) * markdown.height! * 0.9;
    expect(physicalMarkdown, closeTo(physicalMarkdown.roundToDouble(), 1e-9));

    final code12 = PixelSnappedTextScaler.snapLineHeight(
      const TextStyle(fontSize: 12, height: 1.5),
      scaler90,
    );
    final physicalCode =
        scaler90.scale(code12.fontSize!) * code12.height! * 0.9;
    expect(physicalCode, closeTo(physicalCode.roundToDouble(), 1e-9));

    // 125% DPI + 90% UI zoom: dpr_eff = 1.125.
    const scaler1125 = PixelSnappedTextScaler(TextScaler.noScaling, 1.125);
    final thinking = PixelSnappedTextScaler.snapLineHeight(
      const TextStyle(fontSize: 13, height: 1.6),
      scaler1125,
    );
    final physicalThinking =
        scaler1125.scale(thinking.fontSize!) * thinking.height! * 1.125;
    expect(physicalThinking, closeTo(physicalThinking.roundToDouble(), 1e-9));

    // Non-snapping platforms leave styles untouched.
    const raw = TextStyle(fontSize: 13.5, height: 1.6);
    expect(
      PixelSnappedTextScaler.snapLineHeight(raw, TextScaler.noScaling),
      same(raw),
    );
    expect(PixelSnappedTextScaler.ratioFrom(TextScaler.noScaling), isNull);
    expect(PixelSnappedTextScaler.ratioFrom(scaler90), 0.9);
  });

  test('snapPixel and floorPixel land on the device pixel grid', () {
    expect(PixelSnappedTextScaler.snapPixel(10.4, 0.9) * 0.9, closeTo(9, 1e-9));
    expect(
      PixelSnappedTextScaler.floorPixel(500.4, 0.9) * 0.9,
      closeTo(450, 1e-9),
    );
    expect(PixelSnappedTextScaler.floorPixel(500.4, 0.9), lessThanOrEqualTo(500.4));
  });
}
