import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/linux_code_fonts.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Linux provides CJK UI font fallbacks and loads resolved Fontconfig '
      'font once', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    // Before host resolution completes, the theme still lists common CJK
    // families so Linux never falls back to an empty list (#1632).
    expect(AppFonts.linuxFallbacks, LinuxCodeFonts.uiFallbacks);
    expect(
      buildAppTheme().textTheme.bodyMedium?.fontFamilyFallback,
      contains('Noto Sans CJK SC'),
    );
    expect(
      buildAppTheme().textTheme.bodyMedium?.fontFamilyFallback,
      contains('WenQuanYi Micro Hei'),
    );

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('baocode/window');
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'uiFallbackFonts');
      calls++;
      expect(call.arguments, LinuxCodeFonts.uiFallbacks);
      return {
        'installed': ['Noto Sans CJK SC', 'Droid Sans Fallback'],
        'files': ['assets/codicons/codicon.ttf'],
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await LinuxCodeFonts.loadUiFallbacks();
    // Safe to call repeatedly: queries the host only once.
    await LinuxCodeFonts.loadUiFallbacks();
    expect(calls, 1);

    final resolved = LinuxCodeFonts.resolvedUiFallbacks.value;
    expect(resolved, isNotNull);
    expect(resolved, hasLength(4));
    expect(resolved!.take(2), ['Noto Sans CJK SC', 'Droid Sans Fallback']);
    expect(resolved[2], startsWith('BaoCodeUiFallback'));
    expect(resolved.last, 'sans-serif');

    expect(AppFonts.linuxFallbacks, resolved);
    expect(buildAppTheme().textTheme.bodyMedium?.fontFamilyFallback, resolved);
    expect(AppFonts.monoFallbacks, contains(resolved[2]));

    // Other platforms keep their existing fallback behavior.
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(
      buildAppTheme().textTheme.bodyMedium?.fontFamilyFallback,
      AppFonts.windowsFallbacks,
    );
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    expect(buildAppTheme().textTheme.bodyMedium?.fontFamilyFallback, isNull);
  });
}
