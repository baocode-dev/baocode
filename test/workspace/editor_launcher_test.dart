import 'package:baocode/l10n/app_localizations_vi.dart';
import 'package:baocode/l10n/app_localizations_zh.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/workspace/editor_launcher.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Winc is registered across platforms with verified launch targets', () {
    expect(Editor.winc.label, 'Winc');
    expect(Editor.winc.command, 'winc');
    expect(Editor.winc.macApp, 'Winc');
    expect(Editor.winc.windowsLabel, isNull);
    expect(Editor.winc.macOSOnly, isFalse);
    expect(Editor.winc.builtIn, isFalse);
    expect(Editor.winc.available, isTrue);
    expect(Editor.winc.platformLabel, 'Winc');
    expect(Editor.availableEditors, contains(Editor.winc));

    for (final l10n in [
      englishLocalizations,
      AppLocalizationsZh(),
      AppLocalizationsVi(),
    ]) {
      expect(Editor.winc.localizedPlatformLabel(l10n), 'Winc');
    }
  });
}
