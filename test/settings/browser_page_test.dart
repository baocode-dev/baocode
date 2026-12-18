import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/browser/browser_bridge.dart';
import 'package:baocode/browser/browser_tools.dart' show BrowserHistory;
import 'package:baocode/settings/pages/browser_page.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory data;
  late UserSettings settings;

  setUp(() async {
    data = await Directory.systemTemp.createTemp('baocode-browser-page');
    settings = UserSettings(p.join(data.path, 'settings.json'));
    await settings.load();
    // Turned off, the host's manifests go: a test's own, not the user's.
    BrowserBridge.home = data.path;
    BrowserHistory.folderOverride = p.join(data.path, 'history');
  });

  tearDown(() async {
    BrowserBridge.instance.enabled = true;
    BrowserBridge.instance.preferred = null;
    BrowserBridge.home = null;
    BrowserBridge.localAppData = null;
    BrowserBridge.userDataPlatform = null;
    BrowserBridge.socketFolder = null;
    BrowserHistory.folderOverride = null;
    BrowserHistory.instance.detailed = false;
    settings.dispose();
    await data.delete(recursive: true);
  });

  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100; i++) {
      if (done()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    fail('timed out');
  }

  testWidgets(
    'the switch is kept in settings.json, and the extension is there to get',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BrowserSettingsPage(settings: settings)),
        ),
      );
      await tester.pump();
      expect(find.text('Chrome Web Store'), findsOneWidget);
      expect(find.text('Install Manually (Developer Mode)'), findsOneWidget);
      expect(find.text('Open Store'), findsOneWidget);
      expect(find.text('Download Zip'), findsOneWidget);
      if (!Platform.isMacOS) return;

      // Never connected: it says to get the extension.
      expect(find.text('No browser has connected yet'), findsOneWidget);

      await tester.tap(find.text('Let Agents Use the Browser'));
      await settle(tester, () => settings[BrowserBridge.settingKey] == false);
      expect(BrowserBridge.instance.enabled, isFalse);
      await tester.pump();
      expect(find.text('Status'), findsNothing);

      await tester.tap(find.text('Let Agents Use the Browser'));
      await settle(
        tester,
        () => !settings.values.containsKey(BrowserBridge.settingKey),
      );
      expect(BrowserBridge.instance.enabled, isTrue);
      await tester.pump();

      // The debugging history: kept with the browsers in use, detailed
      // when asked.
      expect(find.text('Debugging history'), findsOneWidget);
      expect(find.text('Using 0 B'), findsOneWidget);
      await tester.tap(find.text('Detailed history'));
      await settle(tester, () => settings[BrowserHistory.detailedKey] == true);
      expect(BrowserHistory.instance.detailed, isTrue);
      await tester.tap(find.text('Detailed history'));
      await settle(
        tester,
        () => !settings.values.containsKey(BrowserHistory.detailedKey),
      );
      expect(BrowserHistory.instance.detailed, isFalse);
    },
  );

  testWidgets('a history grown large is said over the pages, and cleared', (
    tester,
  ) async {
    // A gigabyte, sparse.
    final file = File(p.join(data.path, 'history', '2026-10-17', 'a.jsonl'))
      ..createSync(recursive: true);
    await tester.runAsync(() async {
      final open = file.openSync(mode: FileMode.write);
      open
        ..setPositionSync(BrowserHistory.warnSize)
        ..writeByteSync(10)
        ..closeSync();
    });
    final history = BrowserHistory.instance..start();
    await settle(tester, () => history.tooLarge);
    var opened = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              BrowserHistoryNotice(open: () => opened = true),
              const Expanded(child: SizedBox()),
            ],
          ),
        ),
      ),
    );
    expect(
      find.text("The browser's debugging history takes 1.0 GB"),
      findsOneWidget,
    );
    await tester.tap(find.text('Browser settings'));
    expect(opened, isTrue);

    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(find.text('Clear the debugging history?'), findsOneWidget);
    await tester.tap(find.text('Clear').last);
    await settle(tester, () => !history.tooLarge);
    await tester.pump();
    expect(file.existsSync(), isFalse);
    expect(find.text('Browser settings'), findsNothing);
  });

  testWidgets('shows multiple profiles of the same browser distinctly and persists '
      'the chosen profile in settings.json', (tester) async {
    if (Platform.isWindows) return;
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final socks = Directory('/tmp').createTempSync('bao-page-');
    addTearDown(() => socks.deleteSync(recursive: true));
    BrowserBridge.socketFolder = socks.path;
    BrowserBridge.userDataPlatform = 'macos';

    final userData = Directory(
      p.join(data.path, 'Library', 'Application Support', 'Google', 'Chrome'),
    )..createSync(recursive: true);
    File(p.join(userData.path, 'Local State')).writeAsStringSync(
      jsonEncode({
        'profile': {
          'info_cache': {
            'Default': {'name': '主号', 'user_name': 'main@gmail.com'},
            'Profile 12': {'name': '工作号', 'user_name': 'work@company.com'},
          },
        },
      }),
    );
    const tokenMain = 'aaaa0000bbbb1111cccc2222dddd3333';
    const tokenWork = '3333dddd2222cccc1111bbbb0000aaaa';
    for (final (dir, token) in [
      ('Default', tokenMain),
      ('Profile 12', tokenWork),
    ]) {
      final leveldb = Directory(
        p.join(
          userData.path,
          dir,
          'IndexedDB',
          'chrome-extension_${BrowserBridge.extensionIds.first}_0.indexeddb.leveldb',
        ),
      )..createSync(recursive: true);
      File(p.join(leveldb.path, '000003.log'))
          .writeAsBytesSync(utf8.encode(token));
    }

    const chromeExe =
        '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
    final bridge = BrowserBridge.instance;
    final peers = <Socket>[];
    await tester.runAsync(() async {
      await bridge.start();
      for (final token in [tokenMain, tokenWork]) {
        final sock = await Socket.connect(
          InternetAddress(
            BrowserBridge.socketPath,
            type: InternetAddressType.unix,
          ),
          0,
        );
        peers.add(sock);
        for (final msg in [
          {
            'type': 'hello',
            'origin': 'chrome-extension://${BrowserBridge.extensionIds.first}/',
            'path': chromeExe,
          },
          {
            'type': 'hello',
            'browser': 'Google Chrome',
            'version': '0.2.1',
            'profileToken': token,
          },
        ]) {
          final body = utf8.encode(jsonEncode(msg));
          final hdr = ByteData(4)..setUint32(0, body.length, Endian.little);
          sock
            ..add(hdr.buffer.asUint8List())
            ..add(body);
        }
        await sock.flush();
      }
      final end = DateTime.now().add(const Duration(seconds: 5));
      while (bridge.browsers.where((b) => b.profileDir != null).length < 2 &&
          DateTime.now().isBefore(end)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    addTearDown(() {
      for (final s in peers) {
        s.destroy();
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BrowserSettingsPage(settings: settings)),
      ),
    );
    await tester.pump();

    expect(
      find.text('Google Chrome (主号 · main@gmail.com) connected'),
      findsOneWidget,
    );
    expect(
      find.text('Google Chrome (工作号 · work@company.com) connected'),
      findsOneWidget,
    );
    expect(find.text('In Use'), findsOneWidget);
    expect(find.text('Use This Browser'), findsOneWidget);

    // Tap "Use This Browser" to switch default to the first-connected
    // profile ('Default') and persist `<executable>|Default` in settings.json.
    await tester.tap(find.text('Use This Browser'));
    await settle(
      tester,
      () => settings[BrowserBridge.preferredKey] == '$chromeExe|Default',
    );
    expect(bridge.preferred, '$chromeExe|Default');
    expect(bridge.active?.profileDir, 'Default');

    // Real sockets must close outside testWidgets' FakeAsync zone.
    await tester.runAsync(() async {
      for (final s in peers) {
        s.destroy();
      }
      await bridge.stop();
    });
  });
}
