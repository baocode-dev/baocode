import 'dart:math' as math;

import 'package:baocode/chat/marked_message_hue.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:flutter/material.dart' hide ColorScheme;
import 'package:flutter_test/flutter_test.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final (light, dark) = la > lb ? (la, lb) : (lb, la);
  return (light + 0.05) / (dark + 0.05);
}

void main() {
  tearDown(() => MarkedMessageHue.current.value = MarkedMessageHue.split);

  test('the setting parses and round-trips, defaulting to split', () {
    expect(MarkedMessageHue.parse(null), MarkedMessageHue.split);
    expect(MarkedMessageHue.parse('nonsense'), MarkedMessageHue.split);
    expect(MarkedMessageHue.split.setting, isNull);
    for (final hue in MarkedMessageHue.values) {
      expect(MarkedMessageHue.parse(hue.setting), hue);
    }
  });

  testWidgets('every built-in theme and option keeps the mark clear of the '
      'accent and readable on the background', (tester) async {
    final service = WorkbenchThemeService();
    WorkbenchThemeService.instance = service;
    await service.initialize();
    expect(service.colorThemes, isNotEmpty);
    for (final theme in service.colorThemes) {
      await service.setColorTheme(theme.id);
      await tester.pump();
      final accent = AppColors.accent;
      final background = AppColors.code;
      for (final hue in MarkedMessageHue.values) {
        MarkedMessageHue.current.value = hue;
        final mark = AppColors.mark;
        expect(
          _contrast(mark, background),
          greaterThanOrEqualTo(3.0),
          reason: '${theme.id}, ${hue.name}: $mark on $background',
        );
        final turned =
            (HSLColor.fromColor(mark).hue - HSLColor.fromColor(accent).hue) %
            360;
        final distance = math.min(turned, 360 - turned);
        expect(
          distance,
          closeTo(hue.degrees, 2.5),
          reason: '${theme.id}, ${hue.name}: $mark vs $accent',
        );
      }
    }
  });
}
