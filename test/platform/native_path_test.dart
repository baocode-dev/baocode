import 'package:baocode/chat/side_panel/file_link_menu.dart';
import 'package:baocode/ide/ide_notifications.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/platform/native_path.dart';
import 'package:baocode/workspace/window_controls.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _window = MethodChannel('baocode/window');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('shell path normalization (#1342)', () {
    test('fileUriToPath decodes file URIs even with unencoded `#`', () {
      expect(fileUriToPath('file:///D:/#proj/sample.md'), 'D:/#proj/sample.md');
      expect(
        fileUriToPath('file:///D:/%23proj/sample.md'),
        'D:/#proj/sample.md',
      );
      expect(
        fileUriToPath('file://localhost/D:/#proj/sample.md'),
        'D:/#proj/sample.md',
      );
      expect(
        fileUriToPath('file://server/share/a%20b/#proj/c.md'),
        '//server/share/a b/#proj/c.md',
      );
      expect(
        fileUriToPath('file:///Users/me/%23proj/sample.md'),
        '/Users/me/#proj/sample.md',
      );
      expect(fileUriToPath('https://example.com/a'), isNull);
      expect(fileUriToPath('D:/#proj/sample.md'), isNull);
    });

    test('normalizeLocalShellPath converts Windows paths to backslashes', () {
      final win = p.windows;
      expect(
        normalizeLocalShellPath('D:/#proj/sample.md', paths: win),
        r'D:\#proj\sample.md',
      );
      expect(
        normalizeLocalShellPath(r'D:\#proj\sample.md', paths: win),
        r'D:\#proj\sample.md',
      );
      expect(
        normalizeLocalShellPath('file:///D:/#proj/sample.md', paths: win),
        r'D:\#proj\sample.md',
      );
      expect(
        normalizeLocalShellPath('file:///D:/%23proj/sample.md', paths: win),
        r'D:\#proj\sample.md',
      );
      expect(
        normalizeLocalShellPath('/d/#proj/sample.md', paths: win),
        r'D:\#proj\sample.md',
      );
      expect(
        normalizeLocalShellPath('D:/#proj/../#proj/sample.md', paths: win),
        r'D:\#proj\sample.md',
      );
      expect(
        normalizeLocalShellPath(
          'file://server/share/a%20b/#proj/c.md',
          paths: win,
        ),
        r'\\server\share\a b\#proj\c.md',
      );
      expect(
        normalizeLocalShellPath('/Users/me/#proj/sample.md', paths: p.posix),
        '/Users/me/#proj/sample.md',
      );
    });

    test('normalizeExternalTarget leaves non-file URLs untouched', () {
      expect(
        normalizeExternalTarget(
          'https://example.com/a/b#section',
          paths: p.windows,
        ),
        'https://example.com/a/b#section',
      );
      expect(
        normalizeExternalTarget('mailto:a@b.c', paths: p.windows),
        'mailto:a@b.c',
      );
      expect(
        normalizeExternalTarget('baocode://file/D:/a.dart', paths: p.windows),
        'baocode://file/D:/a.dart',
      );
      expect(
        normalizeExternalTarget('D:/#proj/sample.md', paths: p.windows),
        r'D:\#proj\sample.md',
      );
      expect(
        normalizeExternalTarget('file:///D:/#proj/sample.md', paths: p.windows),
        r'D:\#proj\sample.md',
      );
    });
  });

  group('WindowControls shell methods on Windows', () {
    late List<MethodCall> calls;
    Object? answer;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      calls = [];
      answer = true;
      messenger.setMockMethodCallHandler(_window, (call) async {
        calls.add(call);
        return answer;
      });
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(_window, null);
    });

    test('revealInFileManager normalizes forward slashes and `#`', () async {
      expect(
        await WindowControls.revealInFileManager('D:/#proj/sample.md'),
        isTrue,
      );
      expect(calls.single.method, 'revealInFinder');
      expect(calls.single.arguments, r'D:\#proj\sample.md');

      calls.clear();
      expect(
        await WindowControls.revealInFileManager('file:///D:/#proj/sample.md'),
        isTrue,
      );
      expect(calls.single.arguments, r'D:\#proj\sample.md');

      answer = false;
      expect(
        await WindowControls.revealInFileManager('D:/#proj/missing.md'),
        isFalse,
      );
    });

    test(
      'openExternal normalizes local paths and preserves web URLs',
      () async {
        expect(await WindowControls.openExternal('D:/#proj/sample.md'), isTrue);
        expect(calls.single.method, 'open');
        expect(calls.single.arguments, {'target': r'D:\#proj\sample.md'});

        calls.clear();
        expect(
          await WindowControls.openExternal('https://example.com/a#b'),
          isTrue,
        );
        expect(calls.single.arguments, {'target': 'https://example.com/a#b'});
      },
    );
  });

  group('FileLinkMenu on Windows (#1342)', () {
    testWidgets('copies native Windows path and notifies when reveal fails', (
      tester,
    ) async {
      final notifications = IdeNotifications();
      addTearDown(notifications.dispose);

      String? clipboardText;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboardText = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      final windowCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_window, (call) async {
        windowCalls.add(call);
        if (call.method == 'revealInFinder') return false;
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(_window, null));

      late BuildContext hostContext;
      await tester.pumpWidget(
        MaterialApp(
          home: IdeNotificationsScope(
            notifications: notifications,
            child: Builder(
              builder: (context) {
                hostContext = context;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      );

      final menu = FileLinkMenu(
        path: 'D:/#proj/sample.md',
        root: 'D:/#proj',
        paths: p.windows,
        onOpen: () {},
      );

      // Copy Path outputs native backslash path.
      final copyShow = menu.show(hostContext, const Offset(40, 40));
      await tester.pumpAndSettle();
      await tester.tap(find.text(englishLocalizations.tabCopyPath));
      await tester.pumpAndSettle();
      await copyShow;
      expect(clipboardText, r'D:\#proj\sample.md');

      // Reveal in File Explorer sends normalized path and notifies on failure.
      final revealShow = menu.show(hostContext, const Offset(40, 40));
      await tester.pumpAndSettle();
      await tester.tap(find.text(englishLocalizations.revealInFileManager));
      await tester.pumpAndSettle();
      await revealShow;
      await tester.pump();

      expect(
        windowCalls.where((c) => c.method == 'revealInFinder').single.arguments,
        r'D:\#proj\sample.md',
      );
      expect(notifications.notifications, hasLength(1));
      expect(notifications.notifications.single.severity, IdeSeverity.error);
      expect(
        notifications.notifications.single.message,
        englishLocalizations.revealFailed('sample.md'),
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });
}
