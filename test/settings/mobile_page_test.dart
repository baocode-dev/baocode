import 'dart:async';

import 'package:bao_link/bao_link.dart';
import 'package:bao_screen/bao_screen.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/link/link_host.dart';
import 'package:baocode/link/phone_downloads.dart';
import 'package:baocode/link/qr_view.dart';
import 'package:baocode/link/screen_host_service.dart';
import 'package:baocode/settings/pages/mobile_page.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../link/fake_link_platform.dart';

class _TestBaoScreenHost extends BaoScreenHost {
  _TestBaoScreenHost({
    this.permissions = const ScreenPermissions(
      screen: false,
      input: false,
      platform: 'macos',
    ),
  }) : super.base();

  ScreenPermissions permissions;
  final StreamController<ScreenPermissions> permissionsController =
      StreamController<ScreenPermissions>.broadcast();
  final List<({bool screen, bool input})> requestedPermissions = [];
  final List<ScreenPermissionKind> openedSettings = [];

  @override
  Stream<EncodedVideoFrame> get frames => const Stream.empty();

  @override
  Stream<ScreenPermissions> get permissionsChanged =>
      permissionsController.stream;

  @override
  Future<ScreenPermissions> checkPermissions() async => permissions;

  @override
  Future<ScreenPermissions> requestPermissions({
    bool screen = true,
    bool input = false,
  }) async {
    requestedPermissions.add((screen: screen, input: input));
    return permissions;
  }

  @override
  Future<bool> openPermissionSettings(ScreenPermissionKind kind) async {
    openedSettings.add(kind);
    return true;
  }

  @override
  Future<List<ScreenDisplay>> listDisplays() async => const [];

  @override
  Future<ScreenCaptureResult> startCapture({
    required int displayId,
    required int maxWidth,
    required int maxHeight,
    required int fps,
    required int bitrateKbps,
  }) async => const ScreenCaptureResult(ok: true);

  @override
  Future<bool> updateCapture({
    int? displayId,
    int? maxWidth,
    int? maxHeight,
    int? fps,
    int? bitrateKbps,
    bool? forceIdr,
  }) async => true;

  @override
  Future<void> stopCapture() async {}

  @override
  Future<bool> injectInput(Uint8List payload) async => true;

  @override
  Future<String?> readClipboard() async => '';

  @override
  Future<bool> writeClipboard(String text) async => true;

  @override
  Future<void> dispose() async {
    await permissionsController.close();
  }
}

/// The code to pair with: not the phone app's downloads beside it.
final _pairCode = find.byWidgetPredicate(
  (widget) => widget is QrView && !widget.data.startsWith(phoneDownloadSite),
);

void main() {
  testWidgets('the phone app to get first: the codes of the site\'s own '
      'downloads', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final host = LinkHost(
      workspace: Workspace.mock(),
      platform: FakeLinkPlatform(),
      wakeCheckInterval: Duration.zero,
    );
    addTearDown(host.dispose);
    await host.load();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MobileSettingsPage(host: host)),
      ),
    );
    await tester.pump();
    expect(find.text('Get the Phone App'), findsOneWidget);
    final codes = tester
        .widgetList<QrView>(find.byType(QrView))
        .map((code) => code.data);
    // The download page's links (site/download.html), which lead to the
    // release current when scanned.
    expect(codes, [
      'https://baocode.dev/dl/android',
      'https://baocode.dev/dl/ios',
    ]);
    expect(find.text('Android'), findsOneWidget);
    expect(find.text('iPhone and iPad'), findsOneWidget);
    // Shown before the switch to let phones in: the app comes first.
    expect(
      tester.getTopLeft(find.byType(QrView).first).dy,
      lessThan(tester.getTopLeft(find.text('Allow Phones to Connect')).dy),
    );
  });

  testWidgets('shows a code to pair with, then the safety code to compare', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final platform = FakeLinkPlatform();
    final host = LinkHost(
      workspace: Workspace.mock(),
      platform: platform,
      wakeCheckInterval: Duration.zero,
    );
    addTearDown(host.dispose);
    await host.load();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MobileSettingsPage(host: host)),
      ),
    );
    await tester.pump();
    expect(find.text('Off'), findsOneWidget);

    await tester.tap(find.text('Show QR Code'));
    await tester.pump();
    await tester.pump();
    expect(host.enabled, isTrue);
    expect(_pairCode, findsOneWidget);
    expect(
      find.text(
        'On, reachable through ${Uri.parse(defaultLinkRelays.first).host}',
      ),
      findsOneWidget,
    );

    // The code clicked: its link copied, for a phone that cannot scan it.
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.tap(_pairCode);
    await tester.pump();
    expect(copied, host.offer!.uri);
    expect(find.text('Copied'), findsOneWidget);

    // A phone scans it.
    final phone = LinkIdentity.generate();
    final offer = host.offer!;
    var answered = false;
    () async {
      final connection = await platform.phone(phone).connect(offer.address);
      final peer = await LinkPeer.connect(connection);
      await peer.call(LinkMethods.hello, {
        'name': 'iPhone',
        'token': encodeKey(offer.token),
      });
      answered = true;
    }();
    for (var i = 0; i < 20 && !answered; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(answered, isTrue);
    final code = safetyCode(offer.key, phone.publicKey);
    expect(find.text('Compare with iPhone'), findsOneWidget);
    expect(find.text(code.join('  ')), findsOneWidget);

    await tester.tap(find.text("Codes Don't Match"));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    expect(host.pending, isNull);
    expect(_pairCode, findsNothing);
    // The phone let go, once told.
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('a phone that found it nearby is allowed here', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final platform = FakeLinkPlatform();
    final host = LinkHost(
      workspace: Workspace.mock(),
      platform: platform,
      wakeCheckInterval: Duration.zero,
    );
    addTearDown(host.dispose);
    await host.load();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MobileSettingsPage(host: host)),
      ),
    );
    await tester.pump();
    expect(find.text('Find on the Local Network'), findsOneWidget);
    await tester.tap(find.text('Show QR Code'));
    await tester.pump();
    await tester.pump();

    final phone = LinkIdentity.generate();
    final key = host.offer!.key;
    final address = host.offer!.address;
    Object? confirmed;
    () async {
      final connection = await platform.phone(phone).connect(address);
      final peer = await LinkPeer.connect(connection);
      await peer.call(LinkMethods.hello, {'name': 'Pixel', 'request': true});
      confirmed = await peer.call(LinkMethods.confirm);
    }();
    for (var i = 0; i < 20 && host.pending?.needsApproval != true; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pump();
    expect(find.text('Pixel Wants to Pair'), findsOneWidget);
    expect(
      find.text(safetyCode(key, phone.publicKey).join('  ')),
      findsOneWidget,
    );
    await tester.tap(find.text('Allow'));
    for (var i = 0; i < 20 && confirmed == null; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(confirmed, isA<Map>());
    expect(host.phones.single.name, 'Pixel');
    await tester.pump();
    expect(find.text('Paired with Pixel.'), findsOneWidget);
    // The path is counted once it has settled.
    await tester.pump(const Duration(seconds: 16));
  });

  testWidgets('phones paired before the rebuild are shown to pair again', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final platform = FakeLinkPlatform()
      ..kept = {
        'version': 1,
        'identity': {'privateKey': 'AAAA', 'publicKey': 'AAAA'},
        'phones': [
          {'key': 'AAAA', 'name': 'Old iPhone', 'system': 'iOS 18'},
        ],
      };
    final host = LinkHost(
      workspace: Workspace.mock(),
      platform: platform,
      wakeCheckInterval: Duration.zero,
    );
    addTearDown(host.dispose);
    await host.load();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MobileSettingsPage(host: host)),
      ),
    );
    await tester.pump();
    expect(find.text('Old iPhone'), findsOneWidget);
    expect(find.textContaining('Needs pairing again'), findsOneWidget);
    await tester.tap(find.text('Pair Again'));
    await tester.pump();
    await tester.pump();
    expect(_pairCode, findsOneWidget);
    host.endPairing();
    await tester.pump();

    await tester.tap(find.text('Remove'));
    await tester.pump();
    expect(find.text('Old iPhone'), findsNothing);
    expect(find.text('No phone is paired yet.'), findsOneWidget);
  });

  testWidgets('the relays folded; open, how they are chosen, and those '
      'listed: added, moved and removed; a custom address only once Custom '
      'is picked', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final platform = FakeLinkPlatform();
    final host = LinkHost(
      workspace: Workspace.mock(),
      platform: platform,
      wakeCheckInterval: Duration.zero,
    );
    addTearDown(host.dispose);
    await host.load();
    await host.setEnabled(true);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MobileSettingsPage(host: host)),
      ),
    );
    await tester.pump();
    final hk1 = Uri.parse(defaultLinkRelays.first).host;
    // Folded: only how they are chosen.
    expect(find.text('Automatic'), findsOneWidget);
    await tester.tap(find.text('Relays'));
    await tester.pump();
    // Automatic: nothing more to choose.
    expect(find.text('Add Relay'), findsNothing);

    Future<void> pick(String now, String label) async {
      await tester.tap(find.text(now));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    Future<void> typeIn(String text) async {
      await tester.enterText(find.byType(TextField), text);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump();
    }

    Future<void> press(String tooltip, int index) async {
      await tester.tap(
        find
            .byWidgetPredicate(
              (widget) =>
                  widget is IdeActionButton && widget.tooltip == tooltip,
            )
            .at(index),
      );
      await tester.pump();
      await tester.pump();
    }

    // Listed: the one in use at first, shown in use; no address to type.
    await pick('Automatic', 'Your List');
    expect(host.relays, [defaultLinkRelays.first]);
    expect(find.text('1. $hk1'), findsOneWidget);
    expect(find.text('In use'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);

    // Custom, second: its address typed, added once it is one.
    await pick('Choose…', 'Custom');
    expect(find.byType(TextField), findsOneWidget);
    await typeIn('not an address');
    expect(find.textContaining('Not a relay address'), findsOneWidget);
    expect(host.relays, hasLength(1));
    await typeIn('relay.example.com:8443');
    expect(host.relays.last, 'https://relay.example.com:8443');
    expect(find.text('2. relay.example.com:8443'), findsOneWidget);
    expect(find.textContaining('Not a relay address'), findsNothing);
    expect(find.byType(TextField), findsNothing);

    // Moved up to the first: bound to it alone.
    await press('Move Up', 1);
    expect(host.relays, [
      'https://relay.example.com:8443',
      defaultLinkRelays.first,
    ]);
    expect(host.activeRelay, 'https://relay.example.com:8443');
    await tester.tap(find.text('Relays'));
    await tester.pump();
    expect(
      find.text('Your List · relay.example.com:8443 → $hk1'),
      findsOneWidget,
    );
    await tester.tap(find.text('Relays'));
    await tester.pump();

    // Removed down to one: that one cannot be.
    await press('Remove', 0);
    expect(host.relays, [defaultLinkRelays.first]);
    await press('Remove', 0);
    expect(host.relays, [defaultLinkRelays.first]);
  });

  testWidgets('direct only: no relay kept, its port typed and kept alone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final platform = FakeLinkPlatform();
    final host = LinkHost(
      workspace: Workspace.mock(),
      platform: platform,
      wakeCheckInterval: Duration.zero,
    );
    addTearDown(host.dispose);
    await host.load();
    await host.setEnabled(true);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MobileSettingsPage(host: host)),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Relays'));
    await tester.pump();

    Future<void> pick(String now, String label) async {
      await tester.tap(find.text(now));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    Future<void> typeIn(Finder field, String text) async {
      await tester.enterText(field, text);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump();
    }

    await pick('Automatic', 'Direct Only');
    expect(host.relayMode, LinkRelayMode.direct);
    expect(host.relays, isEmpty);
    expect(find.text('On, direct only'), findsOneWidget);
    // The port, public address, and where it can be reached: none yet, its
    // address is the LAN's alone.
    expect(find.text('Direct Port'), findsOneWidget);
    expect(find.text('Public Address or DDNS'), findsOneWidget);
    expect(find.text('Direct Address'), findsOneWidget);
    expect(find.text('Automatic Port Mapping'), findsOneWidget);
    expect(find.textContaining('No public address yet'), findsOneWidget);

    final portField = find.byType(TextField).first;
    final publicField = find.byType(TextField).at(1);

    await typeIn(portField, '51000');
    expect(host.linkPort, 51000);
    await typeIn(portField, '80');
    expect(host.linkPort, 51000);
    expect(find.textContaining('1024 to 65535'), findsOneWidget);

    // Invalid public address shows error; valid DDNS updates Direct Address.
    await typeIn(publicField, 'https://bad.example.com');
    expect(host.publicAddress, isNull);
    expect(find.textContaining('optional port (1–65535)'), findsOneWidget);

    await typeIn(publicField, 'my-mac.ddns.net');
    expect(host.publicAddress, 'my-mac.ddns.net');
    expect(find.text('my-mac.ddns.net:51000'), findsOneWidget);

    // Toggle automatic port mapping off and back on.
    expect(host.portmap, isTrue);
    await tester.ensureVisible(find.text('Automatic Port Mapping'));
    await tester.tap(find.text('Automatic Port Mapping'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(host.portmap, isFalse);
    expect(platform.boundPortmap, isFalse);

    // Switching back to Automatic keeps Public Address visible while portmap is off.
    await tester.ensureVisible(find.text('Direct Only'));
    await pick('Direct Only', 'Automatic');
    expect(host.relays, defaultLinkRelays);
    expect(find.text('Direct Port'), findsNothing);
    expect(find.text('Automatic Port Mapping'), findsOneWidget);
    expect(find.text('Public Address or DDNS'), findsOneWidget);

    // Clearing public address and re-enabling portmap hides the public address field in Automatic mode.
    await typeIn(find.byType(TextField), '');
    expect(host.publicAddress, isNull);
    await tester.ensureVisible(find.text('Automatic Port Mapping'));
    await tester.tap(find.text('Automatic Port Mapping'));
    await tester.pumpAndSettle();
    expect(host.portmap, isTrue);
    expect(find.text('Public Address or DDNS'), findsNothing);
  });

  testWidgets('remote screen toggles enforce view before control and persist', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final platform = FakeLinkPlatform();
    final fakeScreen = _TestBaoScreenHost(
      permissions: const ScreenPermissions(
        screen: true,
        input: true,
        platform: 'macos',
      ),
    );
    final screenService = ScreenHostService(host: fakeScreen);
    final host = LinkHost(
      workspace: Workspace.mock(),
      platform: platform,
      screenHost: screenService,
      wakeCheckInterval: Duration.zero,
    );
    addTearDown(() {
      host.dispose();
      screenService.dispose();
    });
    await host.load();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MobileSettingsPage(host: host)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Remote Screen & Control'), findsOneWidget);
    expect(host.allowScreenView, isFalse);
    expect(host.allowScreenControl, isFalse);

    // Control toggle is disabled while viewing is off.
    await tester.tap(find.text('Allow Remote Mouse & Keyboard'));
    await tester.pump();
    expect(host.allowScreenControl, isFalse);

    // Enable viewing first, then enable control.
    await tester.tap(find.text('Allow Screen Viewing'));
    await tester.pump();
    expect(host.allowScreenView, isTrue);
    expect(host.allowScreenControl, isFalse);

    await tester.tap(find.text('Allow Remote Mouse & Keyboard'));
    await tester.pump();
    expect(host.allowScreenControl, isTrue);

    // Disabling viewing also turns off remote control.
    await tester.tap(find.text('Allow Screen Viewing'));
    await tester.pump();
    expect(host.allowScreenView, isFalse);
    expect(host.allowScreenControl, isFalse);
  });

  testWidgets(
    'macOS permission rows open system settings and update when granted',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final fakeScreen = _TestBaoScreenHost(
        permissions: const ScreenPermissions(
          screen: false,
          input: false,
          platform: 'macos',
        ),
      );
      final screenService = ScreenHostService(host: fakeScreen);
      final host = LinkHost(
        workspace: Workspace.mock(),
        platform: FakeLinkPlatform(),
        screenHost: screenService,
        wakeCheckInterval: Duration.zero,
      );
      addTearDown(() {
        host.dispose();
        screenService.dispose();
      });
      await host.load();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: MobileSettingsPage(host: host)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Screen Recording Permission'), findsOneWidget);
      expect(find.text('Accessibility Permission'), findsOneWidget);
      expect(find.text('Open System Settings'), findsNWidgets(2));
      expect(find.text('Granted'), findsNothing);

      // Enabling toggles prompts for each missing OS permission.
      await tester.tap(find.text('Allow Screen Viewing'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Allow Remote Mouse & Keyboard'));
      await tester.pumpAndSettle();
      expect(fakeScreen.requestedPermissions, [
        (screen: true, input: false),
        (screen: false, input: true),
      ]);

      await tester.tap(find.text('Open System Settings').first);
      await tester.pump();
      await tester.tap(find.text('Open System Settings').last);
      await tester.pump();
      expect(fakeScreen.openedSettings, [
        ScreenPermissionKind.screen,
        ScreenPermissionKind.input,
      ]);

      // Native permission push updates rows automatically without clicking
      // Refresh Permissions.
      const granted = ScreenPermissions(
        screen: true,
        input: true,
        platform: 'macos',
      );
      fakeScreen.permissions = granted;
      fakeScreen.permissionsController.add(granted);
      await tester.pumpAndSettle();

      expect(find.text('Open System Settings'), findsNothing);
      expect(find.text('Granted'), findsNWidgets(2));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'displays v3 connected phone path and RTT from MeshSettingsBridge',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final desktopId = LinkIdentity.generate();
      final phoneId = LinkIdentity.generate();
      final platform = FakeLinkPlatform()
        ..kept = {
          'version': 2,
          'identity': desktopId.toJson(),
          'enabled': true,
          'phones': [
            PairedPhone(
              key: phoneId.publicKey,
              name: 'V3 iPhone',
              system: 'iOS 26.1',
              pairedAt: DateTime.utc(2026, 12, 1),
            ).toJson(),
          ],
        };
      final mesh = _FakeMeshSettingsBridge();
      final host = LinkHost(
        workspace: Workspace.mock(),
        platform: platform,
        wakeCheckInterval: Duration.zero,
      )..meshSettings = mesh;
      addTearDown(() {
        host.dispose();
        mesh.dispose();
      });
      await host.load();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: MobileSettingsPage(host: host)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('V3 iPhone'), findsOneWidget);
      expect(find.textContaining('Same network · 12 ms'), findsNothing);

      // Connect over Protocol v3 without any v2 LinkConnection.
      mesh.setConnected(
        phoneId.id,
        const LinkPath(LinkPathKind.lan, rtt: Duration(milliseconds: 12)),
      );
      await tester.pumpAndSettle();

      expect(host.isConnected(phoneId.id), isTrue);
      expect(find.textContaining('Same network · 12 ms'), findsOneWidget);

      // Disconnect over Protocol v3 -> row returns to offline.
      mesh.setDisconnected(phoneId.id);
      await tester.pumpAndSettle();

      expect(host.isConnected(phoneId.id), isFalse);
      expect(find.textContaining('Same network · 12 ms'), findsNothing);
    },
  );
}

class _FakeMeshSettingsBridge extends ChangeNotifier
    implements MeshSettingsBridge {
  final Map<String, LinkPath?> _paths = {};

  void setConnected(String peerId, [LinkPath? path]) {
    _paths[peerId.toLowerCase()] = path;
    notifyListeners();
  }

  void setDisconnected(String peerId) {
    _paths.remove(peerId.toLowerCase());
    notifyListeners();
  }

  @override
  String? get activePairingCode => null;

  @override
  int get connectedMeshPeerCount => _paths.length;

  @override
  List<MeshPeerPolicyEntry> get meshPolicyEntries => const [];

  @override
  Future<String?> generatePairingCode() async => null;

  @override
  void clearPairingCode() {}

  @override
  Future<void> revokeMeshPeer(String peerId) async {
    setDisconnected(peerId);
  }

  @override
  bool isPeerConnected(String peerId) =>
      _paths.containsKey(peerId.toLowerCase());

  @override
  LinkPath? peerPathOf(String peerId) => _paths[peerId.toLowerCase()];

  @override
  bool isPeerInForeground(String peerId) => isPeerConnected(peerId);

  @override
  void authorizePairedPhone(String peerId) {}

  @override
  Future<void> shutdown() async {}
}
