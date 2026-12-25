import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/browser/browser_bridge.dart';
import 'package:baocode/browser/browser_tools.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeTab {
  _FakeTab({
    required this.tabId,
    required this.title,
    required this.url,
    required this.buttonName,
    required this.bodyText,
  });

  final int tabId;
  String title;
  String url;
  String buttonName;
  String bodyText;
  int clicks = 0;

  Map<String, Object?> describe() => {
    'tabId': tabId,
    'windowId': 1,
    'title': title,
    'url': url,
    'active': true,
    'loading': false,
  };
}

/// Simulates a connected Chromium extension instance over the native-messaging
/// bridge socket, recording every request and CDP command routed to it.
class _MockBrowserPeer {
  _MockBrowserPeer._(this.name, this.socket, {required int firstTabId})
    : _nextTabId = firstTabId {
    socket.listen(_onData);
  }

  final String name;
  final Socket socket;
  final Map<int, _FakeTab> tabs = {};
  final List<(String, Map<String, Object?>)> receivedRequests = [];
  final List<(int, String, Map<String, Object?>)> receivedCdp = [];
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  int _nextTabId;

  static Future<_MockBrowserPeer> connect({
    required String label,
    required String browser,
    String? executable,
    String? profileToken,
    int firstTabId = 100,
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
      said = written;
    } else {
      socket = await Socket.connect(
        InternetAddress(
          BrowserBridge.socketPath,
          type: InternetAddressType.unix,
        ),
        0,
      );
    }
    final peer = _MockBrowserPeer._(label, socket, firstTabId: firstTabId);
    peer._send({
      'type': 'hello',
      'origin': 'chrome-extension://${BrowserBridge.extensionIds.first}/',
      'path': ?executable,
      'token': ?said,
    });
    peer._send({
      'type': 'hello',
      'browser': browser,
      'version': '0.2.1',
      'protocol': BrowserBridge.protocol,
      'capabilities': const ['cdp.session', 'call', 'subscribe', 'configure'],
      'fileAccess': true,
      'profileToken': profileToken,
    });
    await socket.flush();
    return peer;
  }

  void addTab(_FakeTab tab, {bool emitEvent = false}) {
    tabs[tab.tabId] = tab;
    if (emitEvent) {
      emit('tab', {'tab': tab.describe()});
    }
  }

  void unshareTab(int tabId) {
    tabs.remove(tabId);
    emit('unshared', {'tabId': tabId});
  }

  void emit(String event, Map<String, Object?> fields) {
    _send({'type': 'event', 'event': event, ...fields});
  }

  void emitNetworkGet(int tabId, String requestId, String url, int status) {
    final now = DateTime.now().millisecondsSinceEpoch / 1000;
    emit('cdp', {
      'tabId': tabId,
      'method': 'Network.requestWillBeSent',
      'params': {
        'requestId': requestId,
        'request': {
          'url': url,
          'method': 'GET',
          'headers': const <String, Object?>{},
        },
        'timestamp': now,
        'wallTime': now,
        'type': 'Fetch',
      },
    });
    emit('cdp', {
      'tabId': tabId,
      'method': 'Network.responseReceived',
      'params': {
        'requestId': requestId,
        'type': 'Fetch',
        'timestamp': now + 0.01,
        'response': {
          'url': url,
          'status': status,
          'statusText': 'OK',
          'mimeType': 'application/json',
          'headers': const <String, Object?>{},
        },
      },
    });
    emit('cdp', {
      'tabId': tabId,
      'method': 'Network.loadingFinished',
      'params': {
        'requestId': requestId,
        'timestamp': now + 0.02,
        'encodedDataLength': 42,
      },
    });
  }

  void emitConsoleLog(int tabId, String message) {
    emit('cdp', {
      'tabId': tabId,
      'method': 'Runtime.consoleAPICalled',
      'params': {
        'type': 'log',
        'timestamp': DateTime.now().millisecondsSinceEpoch,
        'args': [
          {'type': 'string', 'value': message},
        ],
      },
    });
  }

  void _send(Map<String, Object?> message) {
    final body = utf8.encode(jsonEncode(message));
    final header = ByteData(4)..setUint32(0, body.length, Endian.little);
    socket
      ..add(header.buffer.asUint8List())
      ..add(body);
  }

  void _onData(Uint8List chunk) {
    _buffer.add(chunk);
    final bytes = _buffer.takeBytes();
    var offset = 0;
    while (bytes.length - offset >= 4) {
      final length = ByteData.sublistView(
        bytes,
        offset,
        offset + 4,
      ).getUint32(0, Endian.little);
      if (bytes.length - offset - 4 < length) break;
      final payload = utf8.decode(
        Uint8List.sublistView(bytes, offset + 4, offset + 4 + length),
      );
      offset += 4 + length;
      final msg = (jsonDecode(payload) as Map).cast<String, Object?>();
      _handle(msg);
    }
    if (offset < bytes.length) {
      _buffer.add(Uint8List.sublistView(bytes, offset));
    }
  }

  void _handle(Map<String, Object?> msg) {
    final id = msg['id'] as int?;
    if (id == null) return;
    final method = msg['method'] as String;
    final params = (msg['params'] as Map?)?.cast<String, Object?>() ?? const {};
    receivedRequests.add((method, params));
    try {
      final result = _dispatch(method, params);
      _send({'id': id, 'result': result});
    } on BrowserError catch (error) {
      _send({'id': id, 'error': error.message});
    }
  }

  Object? _dispatch(String method, Map<String, Object?> params) {
    switch (method) {
      case 'tabs.list':
        return [for (final tab in tabs.values) tab.describe()];
      case 'tabs.create':
        final tabId = _nextTabId++;
        final url = params['url'] as String? ?? 'about:blank';
        final created = _FakeTab(
          tabId: tabId,
          title: '$name Tab $tabId',
          url: url,
          buttonName: '$name Button',
          bodyText: 'Content in $name ($tabId)',
        );
        tabs[tabId] = created;
        return created.describe();
      case 'tabs.close':
        final tabId = params['tabId'] as int;
        if (tabs.remove(tabId) == null) {
          throw BrowserError('Tab $tabId is not shared with BaoCode.');
        }
        emit('closed', {'tabId': tabId});
        return null;
      case 'cdp':
        final tabId = params['tabId'] as int;
        final tab = tabs[tabId];
        if (tab == null) {
          throw BrowserError('Tab $tabId is not shared with BaoCode.');
        }
        final cdpMethod = params['method'] as String;
        final cdpParams =
            (params['params'] as Map?)?.cast<String, Object?>() ?? const {};
        receivedCdp.add((tabId, cdpMethod, cdpParams));
        return _dispatchCdp(tab, cdpMethod, cdpParams);
      default:
        return null;
    }
  }

  Map<String, Object?> _dispatchCdp(
    _FakeTab tab,
    String method,
    Map<String, Object?> params,
  ) {
    switch (method) {
      case 'Page.navigate':
        final url = params['url'] as String? ?? tab.url;
        tab
          ..url = url
          ..title = '$name: $url'
          ..bodyText = 'Loaded $url in $name';
        scheduleMicrotask(() {
          emit('cdp', {
            'tabId': tab.tabId,
            'method': 'Page.loadEventFired',
            'params': const <String, Object?>{},
          });
        });
        return {'frameId': 'main'};
      case 'Input.dispatchMouseEvent':
        if (params['type'] == 'mouseReleased') {
          tab
            ..clicks += 1
            ..title = '${tab.title} [clicked:${tab.clicks}]'
            ..bodyText = '${tab.bodyText} (clicked ${tab.clicks} in $name)';
        }
        return const {};
      case 'Network.getResponseBody':
        return {'body': '{"peer":"$name"}', 'base64Encoded': false};
      case 'Runtime.evaluate':
        final expr = params['expression'] as String? ?? '';
        return {
          'result': {'type': 'object', 'value': _eval(tab, expr)},
        };
      default:
        return const {};
    }
  }

  Object? _eval(_FakeTab tab, String expr) {
    if (expr == 'document.readyState') return 'complete';
    if (expr.contains('window.__bao.settling()')) {
      return ['complete', 600, tab.url];
    }
    final element = {
      'ref': 1,
      'kind': 'button',
      'name': tab.buttonName,
      'inView': true,
    };
    if (expr.contains('window.__bao.state()')) {
      return {
        'url': tab.url,
        'title': tab.title,
        'focus': null,
        'elements': [element],
        'lines': [tab.bodyText],
      };
    }
    if (expr.contains('window.__bao.overview(')) {
      return {
        'url': tab.url,
        'title': tab.title,
        'scrolled': 0,
        'scrollMax': 0,
        'elements': [element],
        'lines': [tab.bodyText],
      };
    }
    if (expr.contains('window.__bao.find(')) {
      return {'found': element};
    }
    if (expr.contains('window.__bao.point(')) {
      return {'x': 32, 'y': 24};
    }
    if (expr == 'window.__peerIdentity') {
      return '$name:${tab.tabId}';
    }
    return expr;
  }

  void close() => socket.destroy();
}

void main() {
  final bridge = BrowserBridge.instance;
  late Directory home;

  setUp(() {
    final temp = (Platform.isWindows ? Directory.systemTemp : Directory('/tmp'))
        .createTempSync('bao-multi-');
    addTearDown(() => temp.deleteSync(recursive: true));
    BrowserBridge.socketFolder = temp.path;
    home = Directory(p.join(temp.path, 'home'))..createSync(recursive: true);
    BrowserBridge.home = home.path;
    BrowserBridge.userDataPlatform = 'macos';
    BrowserTools.register();
    addTearDown(() async {
      BrowserTools.unregister();
      bridge.preferred = null;
      bridge.enabled = true;
      await bridge.stop();
      BrowserBridge.home = null;
      BrowserBridge.localAppData = null;
      BrowserBridge.userDataPlatform = null;
      BrowserBridge.socketFolder = null;
    });
  });

  Future<void> until(bool Function() done) async {
    final end = DateTime.now().add(const Duration(seconds: 5));
    while (!done() && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  var nextRpcId = 0;
  Future<(bool isError, String text)> callTool(
    String name,
    Map<String, Object?> args,
  ) async {
    final response = await ClaudeSdkTools.handle({
      'jsonrpc': '2.0',
      'id': ++nextRpcId,
      'method': 'tools/call',
      'params': {'name': name, 'arguments': args},
    }, const ClaudeSdkCall(cwd: '/'));
    final result = response['result'] as Map;
    final content = (result['content'] as List).cast<Map>();
    final text = content
        .where((c) => c['type'] == 'text')
        .map((c) => '${c['text']}')
        .join('\n');
    return (result['isError'] == true, text);
  }

  void writeChromeProfiles(
    Map<String, ({String name, String email, String token})> profiles,
  ) {
    final userData = Directory(
      p.join(home.path, 'Library', 'Application Support', 'Google', 'Chrome'),
    )..createSync(recursive: true);
    File(p.join(userData.path, 'Local State')).writeAsStringSync(
      jsonEncode({
        'profile': {
          'info_cache': {
            for (final MapEntry(:key, :value) in profiles.entries)
              key: {'name': value.name, 'user_name': value.email},
          },
        },
      }),
    );
    for (final MapEntry(key: dir, :value) in profiles.entries) {
      final leveldb = Directory(
        p.join(
          userData.path,
          dir,
          'IndexedDB',
          'chrome-extension_${BrowserBridge.extensionIds.first}_0.indexeddb.leveldb',
        ),
      )..createSync(recursive: true);
      File(p.join(leveldb.path, '000003.log'))
          .writeAsBytesSync(utf8.encode('idb-record:${value.token}'));
    }
  }

  test('lists tabs across multiple Chrome profiles & browsers, opens tabs in '
      'targeted profiles, and routes concurrent actions by tabId without cross-talk', () async {
    const tokenMain = '10101010202020203030303040404040';
    const tokenWork = '50505050606060607070707080808080';
    writeChromeProfiles({
      'Default': (name: '主号', email: '1995kaikai@gmail.com', token: tokenMain),
      'Profile 12': (name: '工作号', email: 'work@company.com', token: tokenWork),
    });

    const chromeExe =
        '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
    const edgeExe =
        '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge';

    await bridge.start();
    final chromeMain = await _MockBrowserPeer.connect(
      label: 'ChromeMain',
      browser: 'Google Chrome',
      executable: chromeExe,
      profileToken: tokenMain,
      firstTabId: 110,
    );
    addTearDown(chromeMain.close);
    chromeMain.addTab(
      _FakeTab(
        tabId: 101,
        title: 'Main Inbox',
        url: 'https://mail.google.com/main',
        buttonName: 'Main Send',
        bodyText: 'Hello from Main profile',
      ),
    );

    final chromeWork = await _MockBrowserPeer.connect(
      label: 'ChromeWork',
      browser: 'Google Chrome',
      executable: chromeExe,
      profileToken: tokenWork,
      firstTabId: 210,
    );
    addTearDown(chromeWork.close);
    chromeWork.addTab(
      _FakeTab(
        tabId: 202,
        title: 'Work Admin',
        url: 'https://admin.company.com/',
        buttonName: 'Work Deploy',
        bodyText: 'Hello from Work profile',
      ),
    );

    final edge = await _MockBrowserPeer.connect(
      label: 'Edge',
      browser: 'Microsoft Edge',
      executable: edgeExe,
      firstTabId: 310,
    );
    addTearDown(edge.close);
    edge.addTab(
      _FakeTab(
        tabId: 303,
        title: 'Edge Docs',
        url: 'https://docs.microsoft.com/',
        buttonName: 'Edge Read',
        bodyText: 'Hello from Edge browser',
      ),
    );

    await until(() => bridge.browsers.length == 3);
    await until(
      () => bridge.browsers.where((b) => b.profileDir != null).length == 2,
    );

    // Pin Chrome Main ('Default') as the preferred default connection.
    final mainConn = bridge.browsers.singleWhere(
      (b) => b.profileDir == 'Default',
    );
    bridge.preferred = mainConn.preferenceId;
    expect(bridge.active, same(mainConn));

    // 1. browser_tabs lists ALL connected browsers & profiles, marking default.
    final (tabsErr, tabsOut) = await callTool('browser_tabs', const {});
    expect(tabsErr, isFalse, reason: tabsOut);
    expect(
      tabsOut,
      contains('Google Chrome (主号 · 1995kaikai@gmail.com) (default):'),
    );
    expect(
      tabsOut,
      contains('[101] Main Inbox — https://mail.google.com/main'),
    );
    expect(tabsOut, contains('Google Chrome (工作号 · work@company.com):'));
    expect(tabsOut, contains('[202] Work Admin — https://admin.company.com/'));
    expect(tabsOut, contains('Microsoft Edge:'));
    expect(tabsOut, contains('[303] Edge Docs — https://docs.microsoft.com/'));

    // 2. browser_open targets specific profile by profile name, email, or
    // browser name; omitting `browser` uses the default connection.
    final (openWorkErr, openWorkOut) = await callTool('browser_open', {
      'url': 'https://work.internal/dashboard',
      'browser': '工作号',
    });
    expect(openWorkErr, isFalse, reason: openWorkOut);
    expect(openWorkOut, contains('[210]'));
    expect(
      openWorkOut,
      contains('Loaded https://work.internal/dashboard in ChromeWork'),
    );
    expect(chromeWork.tabs.containsKey(210), isTrue);
    expect(chromeMain.tabs.containsKey(210), isFalse);

    final (openEdgeErr, openEdgeOut) = await callTool('browser_open', {
      'url': 'https://edge.internal/portal',
      'browser': 'edge',
    });
    expect(openEdgeErr, isFalse, reason: openEdgeOut);
    expect(openEdgeOut, contains('[310]'));
    expect(edge.tabs.containsKey(310), isTrue);

    final (openDefaultErr, openDefaultOut) = await callTool('browser_open', {
      'url': 'https://main.internal/home',
    });
    expect(openDefaultErr, isFalse, reason: openDefaultOut);
    expect(openDefaultOut, contains('[110]'));
    expect(chromeMain.tabs.containsKey(110), isTrue);

    // Ambiguous browser query ("Google Chrome" matches both Chrome profiles)
    // fails cleanly rather than guessing the wrong account.
    final (ambigOpenErr, ambigOpenOut) = await callTool('browser_open', {
      'url': 'https://ambiguous.example.com/',
      'browser': 'Google Chrome',
    });
    expect(ambigOpenErr, isTrue);
    expect(ambigOpenOut, contains('Multiple connected browsers match'));
    expect(ambigOpenOut, contains('主号'));
    expect(ambigOpenOut, contains('工作号'));

    // 3. Concurrent operations across all 3 connections route strictly by
    // tabId without cross-talk, even while ChromeMain is `bridge.active`.
    final concurrentResults = await Future.wait([
      callTool('browser_snapshot', {'tabId': 101}),
      callTool('browser_snapshot', {'tabId': 202}),
      callTool('browser_snapshot', {'tabId': 303}),
      callTool('browser_click', {'tabId': 101, 'text': 'Main Send'}),
      callTool('browser_click', {'tabId': 202, 'text': 'Work Deploy'}),
      callTool('browser_click', {'tabId': 303, 'text': 'Edge Read'}),
      callTool('browser_evaluate', {
        'tabId': 210,
        'expression': 'window.__peerIdentity',
      }),
      callTool('browser_evaluate', {
        'tabId': 310,
        'expression': 'window.__peerIdentity',
      }),
    ]);
    for (final (isError, text) in concurrentResults) {
      expect(isError, isFalse, reason: text);
    }
    expect(concurrentResults[0].$2, contains('Hello from Main profile'));
    expect(concurrentResults[1].$2, contains('Hello from Work profile'));
    expect(concurrentResults[2].$2, contains('Hello from Edge browser'));
    expect(concurrentResults[3].$2, contains('Clicked button "Main Send"'));
    expect(concurrentResults[4].$2, contains('Clicked button "Work Deploy"'));
    expect(concurrentResults[5].$2, contains('Clicked button "Edge Read"'));
    expect(concurrentResults[6].$2, '"ChromeWork:210"');
    expect(concurrentResults[7].$2, '"Edge:310"');

    // Verify zero cross-talk at the wire protocol level.
    expect(
      chromeMain.receivedCdp.map((c) => c.$1).toSet(),
      isNot(contains(anyOf(202, 210, 303, 310))),
    );
    expect(
      chromeWork.receivedCdp.map((c) => c.$1).toSet(),
      isNot(contains(anyOf(101, 110, 303, 310))),
    );
    expect(
      edge.receivedCdp.map((c) => c.$1).toSet(),
      isNot(contains(anyOf(101, 110, 202, 210))),
    );

    // 4. browser_network and browser_console keep records isolated per
    // connection and route reads accurately by tabId.
    chromeMain.emitNetworkGet(101, 'req-main', 'https://api.main/v1', 200);
    chromeWork.emitNetworkGet(202, 'req-work', 'https://api.work/v1', 201);
    chromeMain.emitConsoleLog(101, 'main-only-log');
    chromeWork.emitConsoleLog(202, 'work-only-log');
    await Future<void>.delayed(const Duration(milliseconds: 30));

    final [netMain, netWork, logMain, logWork] = await Future.wait([
      callTool('browser_network', {'tabId': 101}),
      callTool('browser_network', {'tabId': 202}),
      callTool('browser_console', {'tabId': 101}),
      callTool('browser_console', {'tabId': 202}),
    ]);
    expect(netMain.$2, contains('https://api.main/v1'));
    expect(netMain.$2, isNot(contains('https://api.work/v1')));
    expect(netWork.$2, contains('https://api.work/v1'));
    expect(netWork.$2, isNot(contains('https://api.main/v1')));
    expect(logMain.$2, contains('main-only-log'));
    expect(logMain.$2, isNot(contains('work-only-log')));
    expect(logWork.$2, contains('work-only-log'));
    expect(logWork.$2, isNot(contains('main-only-log')));
  }, skip: Platform.isWindows);

  test('discovers uncached tabId ownership across browsers and disambiguates '
      'colliding tabIds via optional browser parameter', () async {
    await bridge.start();
    final chrome = await _MockBrowserPeer.connect(
      label: 'Chrome',
      browser: 'Google Chrome',
      executable:
          '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    );
    addTearDown(chrome.close);

    final edge = await _MockBrowserPeer.connect(
      label: 'Edge',
      browser: 'Microsoft Edge',
      executable:
          '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
    );
    addTearDown(edge.close);

    await until(() => bridge.browsers.length == 2);

    // Edge is the newest connection (default active), while tab 505 exists
    // only on Chrome and was added without calling browser_tabs first.
    chrome.addTab(
      _FakeTab(
        tabId: 505,
        title: 'Uncached Chrome Page',
        url: 'https://chrome.only/page',
        buttonName: 'OK',
        bodyText: 'Discovered on Chrome',
      ),
    );
    final (discErr, discOut) = await callTool('browser_snapshot', {
      'tabId': 505,
    });
    expect(discErr, isFalse, reason: discOut);
    expect(discOut, contains('Uncached Chrome Page'));
    expect(discOut, contains('Discovered on Chrome'));

    // Both Chrome and Edge processes happen to share numeric tabId 777.
    chrome.addTab(
      _FakeTab(
        tabId: 777,
        title: 'Chrome 777',
        url: 'https://chrome.local/777',
        buttonName: 'C',
        bodyText: 'From Chrome 777',
      ),
      emitEvent: true,
    );
    edge.addTab(
      _FakeTab(
        tabId: 777,
        title: 'Edge 777',
        url: 'https://edge.local/777',
        buttonName: 'E',
        bodyText: 'From Edge 777',
      ),
      emitEvent: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));

    // Without `browser`, calling tabId 777 prompts for disambiguation.
    final (ambigErr, ambigOut) = await callTool('browser_snapshot', {
      'tabId': 777,
    });
    expect(ambigErr, isTrue);
    expect(
      ambigOut,
      contains('Tab 777 is shared in multiple connected browsers'),
    );
    expect(ambigOut, contains('Google Chrome'));
    expect(ambigOut, contains('Microsoft Edge'));

    // Passing `browser` routes cleanly to each respective browser.
    final (c777Err, c777Out) = await callTool('browser_snapshot', {
      'tabId': 777,
      'browser': 'chrome',
    });
    expect(c777Err, isFalse, reason: c777Out);
    expect(c777Out, contains('From Chrome 777'));

    final (e777Err, e777Out) = await callTool('browser_snapshot', {
      'tabId': 777,
      'browser': 'edge',
    });
    expect(e777Err, isFalse, reason: e777Out);
    expect(e777Out, contains('From Edge 777'));

    // Once Edge unshares tab 777, tabId 777 routes unambiguously to Chrome.
    edge.unshareTab(777);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    final (afterUnshareErr, afterUnshareOut) = await callTool(
      'browser_snapshot',
      {'tabId': 777},
    );
    expect(afterUnshareErr, isFalse, reason: afterUnshareOut);
    expect(afterUnshareOut, contains('From Chrome 777'));

    // browser_close routes to Chrome and cleans up tab 777.
    final (closeErr, closeOut) = await callTool('browser_close', {
      'tabId': 777,
    });
    expect(closeErr, isFalse, reason: closeOut);
    expect(chrome.tabs.containsKey(777), isFalse);
  }, skip: Platform.isWindows);
}
