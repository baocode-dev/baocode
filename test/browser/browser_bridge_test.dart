import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/browser/browser_bridge.dart';
import 'package:baocode/l10n/app_localizations_en.dart';
import 'package:baocode/settings/pages/browser_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  final bridge = BrowserBridge.instance;
  late Directory home;
  late File manifest;

  setUp(() {
    // Short: a socket's path has a hundred bytes or so.
    final temp = (Platform.isWindows ? Directory.systemTemp : Directory('/tmp'))
        .createTempSync('bao-');
    addTearDown(() => temp.deleteSync(recursive: true));
    BrowserBridge.socketFolder = temp.path;
    home = Directory(p.join(temp.path, 'home'));
    BrowserBridge.home = home.path;
    manifest = File(
      p.join(
        home.path,
        Platform.isLinux
            ? '.config/google-chrome/NativeMessagingHosts'
            : 'Library/Application Support/Google/Chrome/NativeMessagingHosts',
        '${BrowserBridge.hostName}.json',
      ),
    )..createSync(recursive: true);
    addTearDown(() async {
      bridge.enabled = true;
      bridge.preferred = null;
      await bridge.stop();
      BrowserBridge.home = null;
      BrowserBridge.localAppData = null;
      BrowserBridge.userDataPlatform = null;
      BrowserBridge.socketFolder = null;
    });
  });

  void send(Socket socket, Map<String, Object?> message) {
    final body = utf8.encode(jsonEncode(message));
    socket
      ..add(
        (ByteData(
          4,
        )..setUint32(0, body.length, Endian.little)).buffer.asUint8List(),
      )
      ..add(body);
  }

  /// A host of the browser's, as host.c is: its hello with the extension's
  /// origin, then the extension's. Over loopback, as host.cpp is: at the
  /// port the bridge's file says, the token in its hello ([token] instead,
  /// when given).
  Future<Socket> connect(
    Map<String, Object?> hello, {
    String? token,
    String? path,
  }) async {
    final Socket socket;
    String? said;
    if (BrowserBridge.loopback) {
      final [port, written] = File(BrowserBridge.portPath)
          .readAsStringSync()
          .split(' ');
      socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        int.parse(port),
      );
      said = token ?? written;
    } else {
      socket = await Socket.connect(
        InternetAddress(
          BrowserBridge.socketPath,
          type: InternetAddressType.unix,
        ),
        0,
      );
    }
    send(socket, {
      'type': 'hello',
      'origin': 'chrome-extension://${BrowserBridge.extensionIds.first}/',
      'path': ?path,
      'token': ?said,
    });
    send(socket, {'type': 'hello', ...hello});
    await socket.flush();
    return socket;
  }

  Future<void> until(bool Function() done) async {
    final end = DateTime.now().add(const Duration(seconds: 5));
    while (!done() && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test('an extension of another protocol is kept apart, and said so', () async {
    await bridge.start();
    final current = await connect({
      'browser': 'Google Chrome',
      'version': '0.1.0',
    });
    addTearDown(current.destroy);
    await until(() => bridge.browsers.isNotEmpty);
    expect(bridge.browsers.single.browser, 'Google Chrome');
    expect(bridge.browsers.single.protocol, BrowserBridge.protocol);

    final newer = await connect({
      'browser': 'Microsoft Edge',
      'version': '9.0.0',
      'protocol': BrowserBridge.protocol + 1,
    });
    addTearDown(newer.destroy);
    await until(() => bridge.mismatched.isNotEmpty);
    expect(bridge.browsers.single.browser, 'Google Chrome');
    expect(bridge.mismatched.single.browser, 'Microsoft Edge');

    final l10n = AppLocalizationsEn();
    expect(BrowserSettingsPage.status(l10n, bridge), [
      (
        l10n.browserSettingsConnected('Google Chrome'),
        l10n.browserSettingsExtensionVersion('0.1.0'),
        bridge.browsers.single,
      ),
      (
        l10n.browserSettingsIncompatible('Microsoft Edge'),
        l10n.browserSettingsAppOld,
        null,
      ),
    ]);
  }, skip: Platform.isWindows);

  test('an extension not let reach local files is said so', () async {
    await bridge.start();
    final host = await connect({
      'browser': 'Google Chrome',
      'version': '0.2.0',
      'fileAccess': false,
    });
    addTearDown(host.destroy);
    await until(() => bridge.browsers.isNotEmpty);
    expect(bridge.browsers.single.fileAccess, isFalse);

    final l10n = AppLocalizationsEn();
    expect(
      BrowserSettingsPage.status(l10n, bridge),
      contains((
        l10n.browserSettingsNoFileAccess,
        'Google Chrome: ${l10n.browserSettingsNoFileAccessDescription}',
        null,
      )),
    );
  }, skip: Platform.isWindows);

  test(
    'a browser says which it is, and the one chosen is the one used',
    () async {
      addTearDown(() => bridge.preferred = null);
      await bridge.start();
      const chromePath =
          r'C:\Program Files\Google\Chrome\Application\chrome.exe';
      const centPath = r'E:\soft_ware\cent\CentBrowser\Application\chrome.exe';
      final chrome = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.1',
        'engine': 'Chromium 157.0.8103.52',
      }, path: chromePath);
      addTearDown(chrome.destroy);
      final cent = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.1',
        'engine': 'Chromium 116.0.5845.188',
      }, path: centPath);
      addTearDown(cent.destroy);
      await until(() => bridge.browsers.length == 2);

      // The path says which browser a borrowed name hides: Cent Browser's
      // extension says Google Chrome too.
      final byPath = {
        for (final browser in bridge.browsers) browser.executable: browser,
      };
      expect(byPath[chromePath]?.displayName, 'Google Chrome');
      expect(byPath[centPath]?.displayName, 'Cent Browser');
      expect(byPath[centPath]?.engine, 'Chromium 116.0.5845.188');

      // None chosen: the last connected, as before.
      expect(bridge.active, bridge.browsers.first);

      // Chosen: that one, while it is connected.
      bridge.preferred = centPath;
      expect(bridge.active, byPath[centPath]);
      expect(bridge.isActive(byPath[centPath]!), isTrue);
      expect(bridge.isActive(byPath[chromePath]!), isFalse);

      // The same path, whatever the slashes or the case.
      bridge.preferred =
          r'e:/SOFT_ware/CENT/CentBrowser/Application/chrome.exe';
      expect(bridge.active, byPath[centPath]);

      // Chosen but not connected: the last connected meantime, and the
      // settings say so.
      bridge.preferred = r'C:\nowhere\chrome.exe';
      expect(bridge.chosen, isNull);
      expect(bridge.active, bridge.browsers.first);
      final l10n = AppLocalizationsEn();
      expect(
        BrowserSettingsPage.status(l10n, bridge),
        contains((
          l10n.browserSettingsChosenMissing,
          l10n.browserSettingsChosenMissingDescription(
            r'C:\nowhere\chrome.exe',
            bridge.browsers.first.displayName,
          ),
          null,
        )),
      );
    },
    skip: Platform.isWindows,
  );

  test('a big answer, in many chunks, is read whole', () async {
    await bridge.start();
    final host = await connect({
      'browser': 'Google Chrome',
      'version': '0.1.0',
    });
    addTearDown(host.destroy);
    final asked = BytesBuilder();
    host.listen(asked.add);
    await until(() => bridge.browsers.isNotEmpty);

    final big = 'x' * (20 << 20);
    final answer = bridge.browsers.single.request('screenshot');
    int length() => asked.length < 4
        ? 1 << 30
        : ByteData.sublistView(asked.toBytes()).getUint32(0, Endian.little);
    await until(() => asked.length >= 4 + length());
    final request = asked.toBytes();
    final {'id': id} = jsonDecode(
      utf8.decode(request.sublist(4, 4 + length())),
    );
    final body = utf8.encode(jsonEncode({'id': id, 'result': big}));
    final message = Uint8List(4 + body.length)
      ..buffer.asByteData().setUint32(0, body.length, Endian.little)
      ..setRange(4, 4 + body.length, body);
    // The header itself split, then the rest as a socket hands it on.
    for (var at = 0; at < message.length; at += at == 0 ? 2 : 64 << 10) {
      final end = at == 0 ? 2 : at + (64 << 10);
      host.add(
        Uint8List.sublistView(message, at, end.clamp(0, message.length)),
      );
    }
    await host.flush();

    expect(await answer, big);
  }, skip: Platform.isWindows);

  test('on Linux, a browser from Snap or Flatpak is said to be kept out', () {
    final l10n = AppLocalizationsEn();
    final sandboxed = (
      l10n.browserSettingsSandboxed,
      l10n.browserSettingsSandboxedDescription,
      null,
    );
    expect(bridge.sandboxedBrowsers, isFalse);
    expect(
      BrowserSettingsPage.status(l10n, bridge),
      isNot(contains(sandboxed)),
    );

    Directory(p.join(home.path, 'snap', 'chromium'))
        .createSync(recursive: true);
    expect(bridge.sandboxedBrowsers, isTrue);
    expect(BrowserSettingsPage.status(l10n, bridge), contains(sandboxed));
  }, skip: !Platform.isLinux);

  test('Linux host folders include Helium', () {
    final folders = BrowserBridge.linuxHostFolders(home.path);
    expect(folders, contains(p.join(home.path, '.config', 'net.imput.helium')));
  });

  test('turned off, it lets the browsers go and takes the host away; on, it '
      'listens again', () async {
    await bridge.start();
    final socket = await connect({'browser': 'Google Chrome'});
    addTearDown(socket.destroy);
    await until(() => bridge.browsers.isNotEmpty);
    expect(bridge.used, isTrue);

    var told = 0;
    void listener() => told++;
    bridge.addListener(listener);
    addTearDown(() => bridge.removeListener(listener));

    final settings = ValueNotifier<Object?>(false);
    bridge.follow(settings, () => settings.value);
    expect(bridge.enabled, isFalse);
    expect(told, greaterThan(0));
    expect(bridge.used, isFalse, reason: 'no tools, no side panel page');
    await until(() => bridge.browsers.isEmpty);
    expect(bridge.browsers, isEmpty);
    await until(() => !manifest.existsSync());
    expect(manifest.existsSync(), isFalse);
    expect(File(BrowserBridge.socketPath).existsSync(), isFalse);

    settings.value = null;
    expect(bridge.enabled, isTrue);
    await until(() => File(BrowserBridge.socketPath).existsSync());
    final again = await connect({'browser': 'Google Chrome'});
    addTearDown(again.destroy);
    await until(() => bridge.browsers.isNotEmpty);
    expect(bridge.used, isTrue);
  }, skip: Platform.isWindows);

  group('over loopback (Windows)', () {
    setUp(() {
      final was = BrowserBridge.loopback;
      BrowserBridge.loopback = true;
      addTearDown(() => BrowserBridge.loopback = was);
    });

    test('a host saying the token is let in; the port\'s file goes with '
        'the bridge', () async {
      await bridge.start();
      expect(
        File(BrowserBridge.portPath).readAsStringSync(),
        matches(RegExp(r'^\d+ [0-9a-f]{64}$')),
      );
      final socket = await connect({'browser': 'Microsoft Edge'});
      addTearDown(socket.destroy);
      await until(() => bridge.browsers.isNotEmpty);
      expect(bridge.browsers.single.browser, 'Microsoft Edge');

      await bridge.stop();
      expect(File(BrowserBridge.portPath).existsSync(), isFalse);
      expect(bridge.browsers, isEmpty);
    });

    test('a connection without the token is let go, never listed', () async {
      await bridge.start();
      final wrong = await connect({'browser': 'Google Chrome'}, token: 'abc');
      addTearDown(wrong.destroy);
      final none = await Socket.connect(
        InternetAddress.loopbackIPv4,
        int.parse(
          File(BrowserBridge.portPath).readAsStringSync().split(' ').first,
        ),
      );
      addTearDown(none.destroy);
      send(none, {'type': 'hello', 'browser': 'Google Chrome'});
      await none.flush();

      // Each ends as the bridge lets it go.
      await wrong.drain<void>().timeout(const Duration(seconds: 5));
      await none.drain<void>().timeout(const Duration(seconds: 5));
      expect(bridge.browsers, isEmpty);
      expect(bridge.mismatched, isEmpty);
    });

    test(
      'creates a missing folder before writing the lock and port files',
      () async {
        final nested = p.join(BrowserBridge.socketFolder!, 'nested', 'BaoCode');
        BrowserBridge.socketFolder = nested;
        await bridge.start();
        expect(Directory(nested).existsSync(), isTrue);
        expect(
          File(BrowserBridge.portPath).readAsStringSync(),
          matches(RegExp(r'^\d+ [0-9a-f]{64}$')),
        );
      },
    );

    test('default Windows portPath uses LocalAppData\\BaoCode, not TEMP', () {
      final previous = BrowserBridge.socketFolder;
      BrowserBridge.socketFolder = null;
      addTearDown(() => BrowserBridge.socketFolder = previous);
      final path = BrowserBridge.portPath;
      expect(path.toLowerCase(), endsWith(r'\baocode\baocode-browser.port'));
      expect(
        p.dirname(path).toLowerCase(),
        isNot(equals(Directory.systemTemp.path.toLowerCase())),
      );
    }, skip: !Platform.isWindows);
  });

  test('the Windows manifest names the host beside it, for the extension '
      'alone', () {
    final manifest = jsonDecode(
      File('windows/BrowserBridge/dev.baocode.browser.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect(manifest, {
      'name': BrowserBridge.hostName,
      'description': 'BaoCode',
      'path': 'baocode-browser-host.exe',
      'type': 'stdio',
      'allowed_origins': [
        for (final id in BrowserBridge.extensionIds) 'chrome-extension://$id/',
      ],
    });
  });

  test('the extension manifest asks for no extra permissions', () {
    final manifest = jsonDecode(
      File('browser_extension/manifest.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect(manifest['permissions'], const [
      'nativeMessaging',
      'debugger',
      'activeTab',
      'tabs',
      'tabGroups',
      'alarms',
    ]);
  });

  group('zero-permission profile resolution and per-profile preferred choice', () {
    void writeFakeProfileToken(
      String userDataDir,
      String profileDir,
      String token, {
      String fileName = '000003.log',
      bool utf16 = false,
    }) {
      final leveldb = Directory(
        p.join(
          userDataDir,
          profileDir,
          'IndexedDB',
          'chrome-extension_${BrowserBridge.extensionIds.first}_0.indexeddb.leveldb',
        ),
      )..createSync(recursive: true);
      final encoded = utf16
          ? Uint8List.fromList([
              for (final unit in token.codeUnits) ...[
                unit & 0xFF,
                (unit >> 8) & 0xFF,
              ],
            ])
          : Uint8List.fromList(utf8.encode(token));
      // Wrap inside realistic binary LevelDB record padding.
      final payload = Uint8List.fromList([
        0x00,
        0x1f,
        0x01,
        ...utf8.encode('meta\x00token"'),
        ...encoded,
        0x00,
        0xff,
      ]);
      File(p.join(leveldb.path, fileName)).writeAsBytesSync(payload);
    }

    test('resolves profileDir, profileName, profileEmail on macOS User Data, '
        'distinguishes multiple profiles in preferred choice, and falls back '
        'gracefully when profileToken is absent or unmatched', () async {
      BrowserBridge.userDataPlatform = 'macos';
      final userData = Directory(
        p.join(home.path, 'Library', 'Application Support', 'Google', 'Chrome'),
      )..createSync(recursive: true);
      File(p.join(userData.path, 'Local State')).writeAsStringSync(
        jsonEncode({
          'profile': {
            'info_cache': {
              'Default': {'name': '主号', 'user_name': '1995kaikai@gmail.com'},
              'Profile 12': {'name': '工作号', 'user_name': ''},
            },
          },
        }),
      );
      const tokenMain = 'a1b2c3d4e5f60718293a4b5c6d7e8f90';
      const tokenWork = 'f0e1d2c3b4a5968778695a4b3c2d1e0f';
      writeFakeProfileToken(userData.path, 'Default', tokenMain);
      writeFakeProfileToken(
        userData.path,
        'Profile 12',
        tokenWork,
        fileName: '000009.ldb',
        utf16: true,
      );

      const chromeExe =
          '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
      await bridge.start();
      final mainSock = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.1',
        'profileToken': tokenMain,
      }, path: chromeExe);
      addTearDown(mainSock.destroy);

      final workSock = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.1',
        'profileToken': tokenWork,
      }, path: chromeExe);
      addTearDown(workSock.destroy);

      final legacySock = await connect(
        {'browser': 'Microsoft Edge', 'version': '0.2.1'},
        path: '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
      );
      addTearDown(legacySock.destroy);

      final unmatchedSock = await connect({
        'browser': 'Brave',
        'version': '0.2.1',
        'profileToken': '00000000000000000000000000000000',
      }, path: '/Applications/Brave Browser.app/Contents/MacOS/Brave Browser');
      addTearDown(unmatchedSock.destroy);

      await until(() => bridge.browsers.length == 4);
      await until(
        () => bridge.browsers.where((b) => b.profileDir != null).length == 2,
      );

      final mainConn = bridge.browsers.singleWhere(
        (b) => b.profileDir == 'Default',
      );
      final workConn = bridge.browsers.singleWhere(
        (b) => b.profileDir == 'Profile 12',
      );
      final legacyConn = bridge.browsers.singleWhere(
        (b) => b.browserName == 'Microsoft Edge',
      );
      final unmatchedConn = bridge.browsers.singleWhere(
        (b) => b.browserName == 'Brave',
      );

      expect(mainConn.profileName, '主号');
      expect(mainConn.profileEmail, '1995kaikai@gmail.com');
      expect(mainConn.displayName, 'Google Chrome (主号 · 1995kaikai@gmail.com)');
      expect(mainConn.preferenceId, '$chromeExe|Default');

      expect(workConn.profileName, '工作号');
      expect(workConn.profileEmail, isNull);
      expect(workConn.displayName, 'Google Chrome (工作号)');
      expect(workConn.preferenceId, '$chromeExe|Profile 12');

      // Older 0.2.1 extension without profileToken, or unmatched token:
      // smoothly falls back to plain displayName.
      expect(legacyConn.profileDir, isNull);
      expect(legacyConn.profileName, isNull);
      expect(legacyConn.profileEmail, isNull);
      expect(legacyConn.displayName, 'Microsoft Edge');
      expect(unmatchedConn.profileDir, isNull);
      expect(unmatchedConn.displayName, 'Brave');

      // Choosing a specific Chrome profile selects that profile alone, even
      // though both Chrome profiles share the exact same executable path.
      bridge.preferred = mainConn.preferenceId;
      expect(bridge.chosen, same(mainConn));
      expect(bridge.active, same(mainConn));
      expect(bridge.isActive(mainConn), isTrue);
      expect(bridge.isActive(workConn), isFalse);

      bridge.preferred = workConn.preferenceId;
      expect(bridge.chosen, same(workConn));
      expect(bridge.active, same(workConn));
      expect(bridge.isActive(workConn), isTrue);
      expect(bridge.isActive(mainConn), isFalse);

      // Backward compatibility: legacy settings.json storing only the
      // executable path still matches Chrome.
      bridge.preferred = chromeExe;
      expect(bridge.chosen?.executable, chromeExe);

      // Missing profile shows clean human-readable preferredLabel in status.
      bridge.preferred = '$chromeExe|Profile 99';
      expect(bridge.chosen, isNull);
      final l10n = AppLocalizationsEn();
      final rows = BrowserSettingsPage.status(l10n, bridge);
      expect(
        rows,
        contains((
          l10n.browserSettingsChosenMissing,
          l10n.browserSettingsChosenMissingDescription(
            '$chromeExe (Profile 99)',
            bridge.labelOf(bridge.active!),
          ),
          null,
        )),
      );
    }, skip: Platform.isWindows);

    test('resolves Linux User Data profiles and falls back to Preferences when '
        'Local State lacks info_cache', () async {
      BrowserBridge.userDataPlatform = 'linux';
      final userData = Directory(p.join(home.path, '.config', 'google-chrome'))
        ..createSync(recursive: true);
      File(p.join(userData.path, 'Local State')).writeAsStringSync(
        jsonEncode({
          'profile': {
            'info_cache': {
              'Default': {'name': 'Linux 主号', 'user_name': 'dev@linux.org'},
            },
          },
        }),
      );
      // Profile 2 is absent from Local State, testing Preferences fallback.
      File(p.join(userData.path, 'Profile 2', 'Preferences'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'profile': {'name': 'Linux 测试'},
            'account_info': [
              {'email': 'qa@linux.org'},
            ],
          }),
        );

      const token1 = '11112222333344445555666677778888';
      const token2 = '88887777666655554444333322221111';
      writeFakeProfileToken(userData.path, 'Default', token1);
      writeFakeProfileToken(userData.path, 'Profile 2', token2);

      await bridge.start();
      final s1 = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.1',
        'profileToken': token1,
      }, path: '/opt/google/chrome/google-chrome');
      addTearDown(s1.destroy);
      final s2 = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.1',
        'profileToken': token2,
      }, path: '/opt/google/chrome/google-chrome');
      addTearDown(s2.destroy);

      await until(
        () => bridge.browsers.where((b) => b.profileDir != null).length == 2,
      );
      final p1 = bridge.browsers.singleWhere((b) => b.profileDir == 'Default');
      final p2 = bridge.browsers.singleWhere(
        (b) => b.profileDir == 'Profile 2',
      );
      expect(p1.profileName, 'Linux 主号');
      expect(p1.profileEmail, 'dev@linux.org');
      expect(p1.displayName, 'Google Chrome (Linux 主号 · dev@linux.org)');
      expect(p2.profileName, 'Linux 测试');
      expect(p2.profileEmail, 'qa@linux.org');
      expect(p2.displayName, 'Google Chrome (Linux 测试 · qa@linux.org)');
    }, skip: Platform.isWindows);

    test('resolves Linux Helium User Data profile and display name', () async {
      BrowserBridge.userDataPlatform = 'linux';
      final userData = Directory(
        p.join(home.path, '.config', 'net.imput.helium'),
      )..createSync(recursive: true);
      File(p.join(userData.path, 'Local State')).writeAsStringSync(
        jsonEncode({
          'profile': {
            'info_cache': {
              'Default': {'name': 'Work', 'user_name': 'dev@helium.example'},
            },
          },
        }),
      );

      const token = 'aaaa1111bbbb2222cccc3333dddd4444';
      writeFakeProfileToken(userData.path, 'Default', token);

      await bridge.start();
      final sock = await connect({
        'browser': 'Chromium',
        'version': '0.2.1',
        'profileToken': token,
      }, path: '/opt/imput/helium/helium');
      addTearDown(sock.destroy);

      await until(
        () => bridge.browsers.where((b) => b.profileDir != null).length == 1,
      );
      final conn = bridge.browsers.single;
      expect(conn.browserName, 'Helium');
      expect(conn.profileDir, 'Default');
      expect(conn.profileName, 'Work');
      expect(conn.profileEmail, 'dev@helium.example');
      expect(conn.displayName, 'Helium (Work · dev@helium.example)');
    }, skip: Platform.isWindows);

    test('resolves Windows LocalAppData User Data profiles', () async {
      BrowserBridge.userDataPlatform = 'windows';
      final localAppData = Directory(p.join(home.path, 'LocalAppData'))
        ..createSync(recursive: true);
      BrowserBridge.localAppData = localAppData.path;
      final userData = Directory(
        p.join(localAppData.path, 'Google', 'Chrome', 'User Data'),
      )..createSync(recursive: true);
      File(p.join(userData.path, 'Local State')).writeAsStringSync(
        jsonEncode({
          'profile': {
            'info_cache': {
              'Default': {'name': 'Win 主号', 'user_name': 'win.main@gmail.com'},
              'Profile 5': {'name': 'Win 小号', 'user_name': 'win.sub@gmail.com'},
            },
          },
        }),
      );
      const tokenA = 'aaaa1111bbbb2222cccc3333dddd4444';
      const tokenB = '4444dddd3333cccc2222bbbb1111aaaa';
      writeFakeProfileToken(userData.path, 'Default', tokenA);
      writeFakeProfileToken(userData.path, 'Profile 5', tokenB);

      const winChromeExe =
          r'C:\Program Files\Google\Chrome\Application\chrome.exe';
      await bridge.start();
      final sA = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.1',
        'profileToken': tokenA,
      }, path: winChromeExe);
      addTearDown(sA.destroy);
      final sB = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.1',
        'profileToken': tokenB,
      }, path: winChromeExe);
      addTearDown(sB.destroy);

      await until(
        () => bridge.browsers.where((b) => b.profileDir != null).length == 2,
      );
      final pA = bridge.browsers.singleWhere((b) => b.profileDir == 'Default');
      final pB = bridge.browsers.singleWhere(
        (b) => b.profileDir == 'Profile 5',
      );
      expect(pA.profileName, 'Win 主号');
      expect(pA.profileEmail, 'win.main@gmail.com');
      expect(pA.displayName, 'Google Chrome (Win 主号 · win.main@gmail.com)');
      expect(pB.profileName, 'Win 小号');
      expect(pB.profileEmail, 'win.sub@gmail.com');
      expect(pB.displayName, 'Google Chrome (Win 小号 · win.sub@gmail.com)');
    }, skip: Platform.isWindows);

    test('reconnecting with the same profileToken replaces the stale socket '
        'instead of duplicating the connection', () async {
      const token = '99998888777766665555444433332222';
      await bridge.start();
      final first = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.1',
        'profileToken': token,
      });
      addTearDown(first.destroy);
      await until(() => bridge.browsers.length == 1);
      final firstConn = bridge.browsers.single;

      final second = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.1',
        'profileToken': token,
      });
      addTearDown(second.destroy);
      await until(
        () =>
            bridge.browsers.length == 1 &&
            !identical(bridge.browsers.single, firstConn),
      );
      expect(bridge.browsers, hasLength(1));
      expect(bridge.browsers.single.profileToken, token);
    }, skip: Platform.isWindows);

    test('cloned profiles sharing profileToken stay distinct via profileProbe '
        'while same-profile reconnects still replace the stale socket', () async {
      BrowserBridge.userDataPlatform = 'macos';
      final userData = Directory(
        p.join(home.path, 'Library', 'Application Support', 'Google', 'Chrome'),
      )..createSync(recursive: true);
      File(p.join(userData.path, 'Local State')).writeAsStringSync(
        jsonEncode({
          'profile': {
            'info_cache': {
              'Default': {'name': 'dayou'},
              'Profile 1': {'name': 'Krish', 'user_name': 'krr1599@k.shanl.in'},
            },
          },
        }),
      );
      const sharedToken = 'deadbeefcafebabe0123456789abcdef';
      const probeA1 = '10102020303040405050606070708080';
      const probeA2 = '90908080707060605050404030302020';
      const probeB = 'a0b0c0d0e0f0112233445566778899aa';
      writeFakeProfileToken(
        userData.path,
        'Default',
        sharedToken,
        fileName: '000003.log',
      );
      writeFakeProfileToken(
        userData.path,
        'Default',
        probeA1,
        fileName: '000005.log',
      );
      writeFakeProfileToken(
        userData.path,
        'Profile 1',
        sharedToken,
        fileName: '000003.log',
      );
      // Also verify SQLite IndexedDB backing store lookup (`.sqlite-wal`).
      final sqliteDir = Directory(
        p.join(userData.path, 'Profile 1', 'IndexedDB'),
      )..createSync(recursive: true);
      File(
        p.join(
          sqliteDir.path,
          'chrome-extension_${BrowserBridge.extensionIds.first}_0.indexeddb.sqlite-wal',
        ),
      ).writeAsBytesSync(utf8.encode(probeB));

      const chromeExe =
          '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
      await bridge.start();
      final sockA1 = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.2',
        'profileToken': sharedToken,
        'profileProbe': probeA1,
      }, path: chromeExe);
      addTearDown(sockA1.destroy);
      final sockB = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.2',
        'profileToken': sharedToken,
        'profileProbe': probeB,
      }, path: chromeExe);
      addTearDown(sockB.destroy);

      await until(
        () => bridge.browsers.where((b) => b.profileDir != null).length == 2,
      );
      expect(bridge.browsers, hasLength(2));
      final connA1 = bridge.browsers.singleWhere(
        (b) => b.profileDir == 'Default',
      );
      final connB = bridge.browsers.singleWhere(
        (b) => b.profileDir == 'Profile 1',
      );
      expect(connA1.displayName, 'Google Chrome (dayou)');
      expect(connB.displayName, 'Google Chrome (Krish · krr1599@k.shanl.in)');

      // Reconnecting Default replaces connA1 without touching connB.
      writeFakeProfileToken(
        userData.path,
        'Default',
        probeA2,
        fileName: '000007.log',
      );
      final sockA2 = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.2',
        'profileToken': sharedToken,
        'profileProbe': probeA2,
      }, path: chromeExe);
      addTearDown(sockA2.destroy);
      await until(
        () =>
            bridge.browsers.length == 2 &&
            bridge.browsers.any(
              (b) => b.profileDir == 'Default' && !identical(b, connA1),
            ),
      );
      expect(bridge.browsers.any((b) => identical(b, connB)), isTrue);
    }, skip: Platform.isWindows);

    test('ambiguous profileToken without profileProbe stays unresolved instead '
        'of mislabeling a cloned profile', () async {
      BrowserBridge.userDataPlatform = 'macos';
      final userData = Directory(
        p.join(home.path, 'Library', 'Application Support', 'Google', 'Chrome'),
      )..createSync(recursive: true);
      File(p.join(userData.path, 'Local State')).writeAsStringSync(
        jsonEncode({
          'profile': {
            'info_cache': {
              'Default': {'name': 'First'},
              'Profile 1': {'name': 'Second'},
            },
          },
        }),
      );
      const dupToken = 'feedface00112233445566778899aabb';
      writeFakeProfileToken(userData.path, 'Default', dupToken);
      writeFakeProfileToken(userData.path, 'Profile 1', dupToken);

      await bridge.start();
      final sock = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.1',
        'profileToken': dupToken,
      }, path: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome');
      addTearDown(sock.destroy);
      await until(() => bridge.browsers.length == 1);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(bridge.browsers.single.profileDir, isNull);
    }, skip: Platform.isWindows);

    test('select() switches legacy 0.2.1 instances sharing an executable and '
        'persists unmatched profileToken without exposing the raw token', () async {
      const chromeExe =
          '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
      await bridge.start();
      final legacy1 = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.1',
      }, path: chromeExe);
      addTearDown(legacy1.destroy);
      await until(() => bridge.browsers.length == 1);
      final conn1 = bridge.browsers.single;

      final legacy2 = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.1',
      }, path: chromeExe);
      addTearDown(legacy2.destroy);
      await until(() => bridge.browsers.length == 2);
      final conn2 = bridge.browsers.firstWhere((b) => !identical(b, conn1));
      expect(bridge.active, same(conn2));

      // Selecting conn1 activates it despite identical executable paths, and
      // re-applying the same preferred string from settings.json preserves it.
      final persisted = bridge.select(conn1);
      expect(persisted, chromeExe);
      expect(bridge.active, same(conn1));
      bridge.preferred = chromeExe;
      expect(bridge.active, same(conn1));

      // Unmatched profileToken (e.g. custom --user-data-dir) persists via
      // `token:<id>` while keeping preferredLabel free of the raw hex token.
      const customToken = '1234abcd5678ef901234abcd5678ef90';
      final custom = await connect({
        'browser': 'Google Chrome',
        'version': '0.2.2',
        'profileToken': customToken,
      }, path: chromeExe);
      addTearDown(custom.destroy);
      await until(() => bridge.browsers.length == 3);
      final customConn = bridge.browsers.singleWhere(
        (b) => b.profileToken == customToken,
      );
      expect(bridge.select(customConn), '$chromeExe|token:$customToken');
      expect(bridge.active, same(customConn));
      expect(bridge.preferredLabel, chromeExe);
    }, skip: Platform.isWindows);
  });
}
