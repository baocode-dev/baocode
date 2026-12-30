import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bao_link/bao_link.dart';
import 'package:bao_link/v3.dart';
import 'package:bao_screen/bao_screen.dart';
import 'package:baocode/link/link_host.dart';
import 'package:baocode/link/screen_host_service.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_link_platform.dart';

class _FakeBaoScreenHost extends BaoScreenHost {
  _FakeBaoScreenHost({
    this.permissions = const ScreenPermissions(
      screen: true,
      input: true,
      platform: 'macos',
    ),
  }) : super.base();

  ScreenPermissions permissions;
  List<ScreenDisplay> displays = const [
    ScreenDisplay(
      id: 0,
      name: 'Built-in Retina Display',
      width: 1512,
      height: 982,
      scale: 2.0,
      primary: true,
    ),
    ScreenDisplay(
      id: 1,
      name: 'Studio Display',
      width: 2560,
      height: 1440,
      scale: 2.0,
      x: 1512,
      active: true,
    ),
  ];
  String clipboardText = 'hello from desktop';

  final StreamController<EncodedVideoFrame> framesController =
      StreamController<EncodedVideoFrame>.broadcast();
  final StreamController<bool> localInputYieldController =
      StreamController<bool>.broadcast();
  final StreamController<ScreenPermissions> permissionsController =
      StreamController<ScreenPermissions>.broadcast();

  final List<({bool screen, bool input})> requestedPermissions = [];
  final List<Map<String, Object?>> startCalls = [];
  ScreenCaptureResult? startCaptureResultOverride;
  final List<Map<String, Object?>> updateCalls = [];
  int stopCalls = 0;
  final List<Uint8List> injectedInputs = [];
  final List<ScreenPermissionKind> openedSettings = [];

  VirtualDisplayStatus virtualDisplayStatus = VirtualDisplayStatus.unsupported;
  final List<bool> virtualDisplayToggleCalls = [];
  final List<String> virtualDisplayInstallDirs = [];
  int virtualDisplayUninstallCalls = 0;
  void Function(bool enabled)? onSetVirtualDisplayEnabled;

  List<ScreenDisplayMode> displayModes = const [
    ScreenDisplayMode(width: 2560, height: 1440, refreshHz: 60, current: true),
    ScreenDisplayMode(width: 1920, height: 1080, refreshHz: 60),
    ScreenDisplayMode(width: 1366, height: 768, refreshHz: 60),
  ];
  final List<({int displayId, int width, int height})> setResolutionCalls = [];
  bool setResolutionResult = true;

  @override
  Future<List<ScreenDisplayMode>> listDisplayModes(int displayId) async =>
      displayModes;

  @override
  Future<bool> setDisplayResolution({
    required int displayId,
    required int width,
    required int height,
  }) async {
    setResolutionCalls.add((
      displayId: displayId,
      width: width,
      height: height,
    ));
    if (!setResolutionResult) return false;
    displayModes = [
      for (final m in displayModes)
        ScreenDisplayMode(
          width: m.width,
          height: m.height,
          scale: m.scale,
          refreshHz: m.refreshHz,
          current: m.width == width && m.height == height,
        ),
    ];
    displays = [
      for (final d in displays)
        if (d.id == displayId) d.copyWith(width: width, height: height) else d,
    ];
    return true;
  }

  @override
  Future<VirtualDisplayStatus> getVirtualDisplayStatus() async =>
      virtualDisplayStatus;

  @override
  Future<VirtualDisplayActionResult> installVirtualDisplay({
    required String driverDir,
  }) async {
    virtualDisplayInstallDirs.add(driverDir);
    virtualDisplayStatus = const VirtualDisplayStatus(
      supported: true,
      installed: true,
      serviceRunning: true,
      enabled: false,
    );
    return const VirtualDisplayActionResult(ok: true);
  }

  @override
  Future<VirtualDisplayActionResult> uninstallVirtualDisplay() async {
    virtualDisplayUninstallCalls++;
    virtualDisplayStatus = const VirtualDisplayStatus(
      supported: true,
      installed: false,
      serviceRunning: false,
      enabled: false,
    );
    return const VirtualDisplayActionResult(ok: true);
  }

  @override
  Future<VirtualDisplayActionResult> setVirtualDisplayEnabled(
    bool enabled,
  ) async {
    virtualDisplayToggleCalls.add(enabled);
    virtualDisplayStatus = VirtualDisplayStatus(
      supported: true,
      installed: virtualDisplayStatus.installed,
      serviceRunning: virtualDisplayStatus.serviceRunning,
      enabled: enabled,
    );
    onSetVirtualDisplayEnabled?.call(enabled);
    return const VirtualDisplayActionResult(ok: true);
  }

  @override
  Stream<EncodedVideoFrame> get frames => framesController.stream;

  @override
  Stream<bool> get localInputYielding => localInputYieldController.stream;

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
  Future<List<ScreenDisplay>> listDisplays() async => displays;

  @override
  Future<ScreenCaptureResult> startCapture({
    required int displayId,
    required int maxWidth,
    required int maxHeight,
    required int fps,
    required int bitrateKbps,
  }) async {
    startCalls.add({
      'displayId': displayId,
      'maxWidth': maxWidth,
      'maxHeight': maxHeight,
      'fps': fps,
      'bitrateKbps': bitrateKbps,
    });
    if (startCaptureResultOverride case final override?) {
      return override;
    }
    return ScreenCaptureResult(ok: true, width: maxWidth, height: maxHeight);
  }

  @override
  Future<bool> updateCapture({
    int? displayId,
    int? maxWidth,
    int? maxHeight,
    int? fps,
    int? bitrateKbps,
    bool? forceIdr,
  }) async {
    updateCalls.add({
      'displayId': ?displayId,
      'maxWidth': ?maxWidth,
      'maxHeight': ?maxHeight,
      'fps': ?fps,
      'bitrateKbps': ?bitrateKbps,
      'forceIdr': ?forceIdr,
    });
    return true;
  }

  @override
  Future<void> stopCapture() async {
    stopCalls++;
  }

  @override
  Future<bool> injectInput(Uint8List payload) async {
    injectedInputs.add(Uint8List.fromList(payload));
    return true;
  }

  @override
  Future<String?> readClipboard() async => clipboardText;

  @override
  Future<bool> writeClipboard(String text) async {
    clipboardText = text;
    return true;
  }

  @override
  Future<void> dispose() async {
    await framesController.close();
    await localInputYieldController.close();
    await permissionsController.close();
  }
}

/// Wraps a [LinkConnection] so tests can pause `sendRaw` on server-accepted
/// streams to verify `maxInFlight = 1` backpressure without unbounded queueing.
class _GatedConnection implements LinkConnection {
  _GatedConnection(this._inner);

  final LinkConnection _inner;
  Completer<void>? rawSendGate;

  @override
  String get remote => _inner.remote;

  @override
  Future<LinkStream> open() => _inner.open();

  @override
  Stream<LinkStream> get incoming =>
      _inner.incoming.map((stream) => _GatedStream(stream, () => rawSendGate));

  @override
  Future<String> get closed => _inner.closed;

  @override
  bool get isClosed => _inner.isClosed;

  @override
  Future<LinkPath> path() => _inner.path();

  @override
  Stream<LinkPath> get paths => _inner.paths;

  @override
  void close([int code = 0]) => _inner.close(code);
}

class _GatedStream implements LinkStream {
  _GatedStream(this._inner, this._gate);

  final LinkStream _inner;
  final Completer<void>? Function() _gate;

  @override
  Stream<Uint8List> get messages => _inner.messages;

  @override
  Future<void> send(Uint8List message) => _inner.send(message);

  @override
  Future<void> sendRaw(Uint8List message) async {
    final gate = _gate();
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    await _inner.sendRaw(message);
  }

  @override
  Future<void> finish() => _inner.finish();

  @override
  void reset() => _inner.reset();
}

Future<(LinkPeer, LinkPeer, MemoryLinkConnection, MemoryLinkConnection)>
_peerPair({LinkPath path = const LinkPath(LinkPathKind.lan)}) async {
  final (clientConn, serverConn) = MemoryLinkConnection.pair(
    a: 'phone-1',
    b: 'desktop-1',
    path: path,
  );
  final acceptFuture = LinkPeer.accept(serverConn);
  final clientPeer = await LinkPeer.connect(clientConn);
  final serverPeer = await acceptFuture;
  return (clientPeer, serverPeer, clientConn, serverConn);
}

EncodedVideoFrame _frame({
  required bool idr,
  int width = 720,
  int height = 406,
  int tsMs = 100,
  List<int> nal = const [0, 0, 0, 1, 0x65, 1, 2, 3],
}) => EncodedVideoFrame(
  flags: idr
      ? (EncodedVideoFrame.flagIdr | EncodedVideoFrame.flagHasSpsPps)
      : 0,
  width: width,
  height: height,
  tsMs: tsMs,
  nalBytes: Uint8List.fromList(nal),
);

void main() {
  test('rejects screenStream when allowView is disabled', () async {
    final fakeHost = _FakeBaoScreenHost();
    final service = ScreenHostService(host: fakeHost);
    addTearDown(() async {
      service.dispose();
      await fakeHost.dispose();
    });

    final (client, server, _, _) = await _peerPair();
    addTearDown(() async {
      await client.close();
      await server.close();
    });

    server.onChannel = (method, params, channel) =>
        service.handleChannel(server, 'iPhone', params, channel);

    await expectLater(
      client.openChannel(LinkMethods.screenStream, {'mode': 'preview'}),
      throwsA(
        isA<LinkRemoteException>().having((e) => e.code, 'code', 'disabled'),
      ),
    );
    expect(fakeHost.startCalls, isEmpty);
    expect(service.activeBanner.value, isNull);
  });

  test('rejects screenStream with permissionRequired when OS screen permission is missing', () async {
    final fakeHost = _FakeBaoScreenHost(
      permissions: const ScreenPermissions(
        screen: false,
        input: false,
        platform: 'macos',
      ),
    );
    final service = ScreenHostService(host: fakeHost)..setAllowView(true);
    addTearDown(() async {
      service.dispose();
      await fakeHost.dispose();
    });

    final (client, server, _, _) = await _peerPair();
    addTearDown(() async {
      await client.close();
      await server.close();
    });

    server.onChannel = (method, params, channel) =>
        service.handleChannel(server, 'iPhone', params, channel);

    LinkRemoteException? caught;
    try {
      await client.openChannel(LinkMethods.screenStream, {'mode': 'preview'});
    } on LinkRemoteException catch (e) {
      caught = e;
    }
    expect(caught, isNotNull);
    expect(caught!.code, 'permissionRequired');
    final decoded = jsonDecode(caught.message) as Map<String, Object?>;
    expect(decoded['screen'], isFalse);
    expect(decoded['input'], isFalse);
    expect(decoded['platform'], 'macos');
    expect(fakeHost.startCalls, isEmpty);
  });

  test('picks active display, streams frames, and reconfigures preview -> control seamlessly', () async {
    final fakeHost = _FakeBaoScreenHost();
    final service = ScreenHostService(host: fakeHost)
      ..configure(allowView: true, allowControl: true);
    addTearDown(() async {
      service.dispose();
      await fakeHost.dispose();
    });

    final (client, server, _, _) = await _peerPair();
    addTearDown(() async {
      await client.close();
      await server.close();
    });

    server.onChannel = (method, params, channel) =>
        service.handleChannel(server, 'Leo iPhone', params, channel);

    final channel = await client.openChannel(LinkMethods.screenStream, {
      'mode': 'preview',
      'display': 'active',
    });
    expect(channel.handshake['ok'], isTrue);
    expect(channel.handshake['codec'], 'h264');
    expect(channel.handshake['canControl'], isTrue);
    expect(channel.handshake['activeDisplay'], 1); // Studio Display (active)

    // Banner shows viewing (preview mode), not controlling yet.
    expect(service.activeBanner.value?.deviceName, 'Leo iPhone');
    expect(service.activeBanner.value?.displayName, 'Studio Display');
    expect(service.activeBanner.value?.controlling, isFalse);

    final received = <ScreenPacket>[];
    final sub = channel.incoming.listen(
      (bytes) => received.add(ScreenProtocol.decode(bytes)),
    );
    addTearDown(sub.cancel);

    await pumpEventQueue();
    expect(received.whereType<StatusJsonPacket>(), hasLength(1));
    expect(
      received.whereType<StatusJsonPacket>().first.status.mode,
      ScreenMode.preview,
    );

    // Emit a preview video frame.
    fakeHost.framesController.add(_frame(idr: true, tsMs: 42));
    await pumpEventQueue();
    final videoPackets = received.whereType<VideoFramePacket>().toList();
    expect(videoPackets, hasLength(1));
    expect(videoPackets.first.displayId, 1);
    expect(videoPackets.first.isIdr, isTrue);
    expect(videoPackets.first.isControlMode, isFalse);

    // Seamlessly upgrade preview -> control and switch display to 0.
    await channel.sendRaw(
      ScreenProtocol.encode(
        const StreamConfigPacket(
          config: ScreenStreamConfig(
            mode: ScreenMode.control,
            displayId: 0,
            forceIdr: true,
          ),
        ),
      ),
    );
    await pumpEventQueue();

    expect(fakeHost.updateCalls, isNotEmpty);
    final lastUpdate = fakeHost.updateCalls.last;
    expect(lastUpdate['displayId'], 0);
    expect(lastUpdate['maxWidth'], ScreenStreamProfile.controlLan.maxWidth);
    expect(lastUpdate['fps'], ScreenStreamProfile.controlLan.fps);
    expect(lastUpdate['forceIdr'], isTrue);

    expect(service.activeBanner.value?.controlling, isTrue);
    expect(service.activeBanner.value?.displayName, 'Built-in Retina Display');

    // Control-mode frame carries control flag and updated displayId.
    fakeHost.framesController.add(
      _frame(idr: true, width: 1920, height: 1200, tsMs: 84),
    );
    await pumpEventQueue();
    final controlFrame = received.whereType<VideoFramePacket>().last;
    expect(controlFrame.isControlMode, isTrue);
    expect(controlFrame.displayId, 0);

    // Updated StatusJsonPacket sent after reconfigure.
    final statuses = received.whereType<StatusJsonPacket>().toList();
    expect(statuses.length, greaterThanOrEqualTo(2));
    expect(statuses.last.status.mode, ScreenMode.control);
    expect(statuses.last.status.activeDisplay, 0);
  });

  test(
    'blocks input when allowControl=false and injects when allowed',
    () async {
      final fakeHost = _FakeBaoScreenHost();
      final service = ScreenHostService(host: fakeHost)
        ..configure(allowView: true, allowControl: false);
      addTearDown(() async {
        service.dispose();
        await fakeHost.dispose();
      });

      final (client, server, _, _) = await _peerPair();
      addTearDown(() async {
        await client.close();
        await server.close();
      });

      server.onChannel = (method, params, channel) =>
          service.handleChannel(server, 'iPhone', params, channel);

      final channel = await client.openChannel(LinkMethods.screenStream, {
        'mode': 'control',
      });
      expect(channel.handshake['canControl'], isFalse);
      expect(service.activeBanner.value?.controlling, isFalse);

      const click = PointerButtonEvent(
        displayId: 1,
        button: ScreenPointerButton.left,
        down: true,
        x: 0.5,
        y: 0.5,
      );
      await channel.sendRaw(
        ScreenProtocol.encode(const InputEventPacket(event: click)),
      );
      await pumpEventQueue();
      expect(fakeHost.injectedInputs, isEmpty);

      // Enable control dynamically -> banner updates & input is now injected.
      service.setAllowControl(true);
      await pumpEventQueue();
      expect(service.activeBanner.value?.controlling, isTrue);

      const textEvent = UnicodeTextEvent(text: '你好');
      await channel.sendRaw(
        ScreenProtocol.encode(const InputEventPacket(event: textEvent)),
      );
      await pumpEventQueue();
      expect(fakeHost.injectedInputs, hasLength(1));
      expect(fakeHost.injectedInputs.single, textEvent.toNativePayload());

      // Disable control dynamically -> subsequent inputs blocked again.
      service.setAllowControl(false);
      await pumpEventQueue();
      expect(service.activeBanner.value?.controlling, isFalse);

      await channel.sendRaw(
        ScreenProtocol.encode(const InputEventPacket(event: click)),
      );
      await pumpEventQueue();
      expect(fakeHost.injectedInputs, hasLength(1));
    },
  );

  test(
    'stopAll disconnects cleanly, stops capture, and clears banner',
    () async {
      final fakeHost = _FakeBaoScreenHost();
      final service = ScreenHostService(host: fakeHost)..setAllowView(true);
      addTearDown(() async {
        service.dispose();
        await fakeHost.dispose();
      });

      final (client, server, _, _) = await _peerPair();
      addTearDown(() async {
        await client.close();
        await server.close();
      });

      server.onChannel = (method, params, channel) =>
          service.handleChannel(server, 'iPhone', params, channel);

      final channel = await client.openChannel(LinkMethods.screenStream, {
        'mode': 'preview',
      });
      final sub = channel.incoming.listen((_) {}, onError: (Object _) {});
      addTearDown(sub.cancel);
      expect(service.isActive, isTrue);
      expect(service.capability().viewing, isTrue);
      expect(service.activeBanner.value, isNotNull);

      await service.stopAll();
      await channel.done.timeout(const Duration(seconds: 2));

      expect(channel.isClosed, isTrue);
      expect(fakeHost.stopCalls, 1);
      expect(service.isActive, isFalse);
      expect(service.capability().viewing, isFalse);
      expect(service.activeBanner.value, isNull);
    },
  );

  test('single active stream owner replaces previous viewer cleanly', () async {
    final fakeHost = _FakeBaoScreenHost();
    final service = ScreenHostService(host: fakeHost)..setAllowView(true);
    addTearDown(() async {
      service.dispose();
      await fakeHost.dispose();
    });

    final (client1, server1, _, _) = await _peerPair();
    final (client2, server2, _, _) = await _peerPair();
    addTearDown(() async {
      await client1.close();
      await server1.close();
      await client2.close();
      await server2.close();
    });

    server1.onChannel = (method, params, channel) =>
        service.handleChannel(server1, 'Phone 1', params, channel);
    server2.onChannel = (method, params, channel) =>
        service.handleChannel(server2, 'Phone 2', params, channel);

    final ch1 = await client1.openChannel(LinkMethods.screenStream, {
      'mode': 'preview',
    });
    final sub1 = ch1.incoming.listen((_) {}, onError: (Object _) {});
    addTearDown(sub1.cancel);
    expect(service.activeBanner.value?.deviceName, 'Phone 1');

    final ch2 = await client2.openChannel(LinkMethods.screenStream, {
      'mode': 'preview',
    });
    final sub2 = ch2.incoming.listen((_) {}, onError: (Object _) {});
    addTearDown(sub2.cancel);

    await ch1.done.timeout(const Duration(seconds: 2));
    expect(ch1.isClosed, isTrue);
    expect(ch2.isClosed, isFalse);
    expect(fakeHost.stopCalls, 1);
    expect(fakeHost.startCalls, hasLength(2));
    expect(service.activeBanner.value?.deviceName, 'Phone 2');
  });

  test(
    'adapts bitrate/fps dynamically when connection path switches lan -> relay',
    () async {
      final fakeHost = _FakeBaoScreenHost();
      final service = ScreenHostService(host: fakeHost)..setAllowView(true);
      addTearDown(() async {
        service.dispose();
        await fakeHost.dispose();
      });

      final (client, server, clientConn, _) = await _peerPair(
        path: const LinkPath(LinkPathKind.lan),
      );
      addTearDown(() async {
        await client.close();
        await server.close();
      });

      server.onChannel = (method, params, channel) =>
          service.handleChannel(server, 'iPhone', params, channel);

      await client.openChannel(LinkMethods.screenStream, {'mode': 'control'});
      expect(fakeHost.startCalls.single['bitrateKbps'], 6000);
      expect(fakeHost.startCalls.single['fps'], 60);

      await pumpEventQueue();
      clientConn.setPath(const LinkPath(LinkPathKind.relay));
      await pumpEventQueue();

      expect(fakeHost.updateCalls, isNotEmpty);
      expect(fakeHost.updateCalls.last['bitrateKbps'], 1500);
      expect(fakeHost.updateCalls.last['fps'], 24);
    },
  );

  test(
    'backpressure drops busy frames and recovers via IDR without stalling',
    () async {
      final fakeHost = _FakeBaoScreenHost();
      final service = ScreenHostService(host: fakeHost)..setAllowView(true);
      addTearDown(() async {
        service.dispose();
        await fakeHost.dispose();
      });

      final (clientConn, serverRawConn) = MemoryLinkConnection.pair(
        a: 'phone-1',
        b: 'desktop-1',
      );
      final gatedServerConn = _GatedConnection(serverRawConn);
      final acceptFuture = LinkPeer.accept(gatedServerConn);
      final client = await LinkPeer.connect(clientConn);
      final server = await acceptFuture;
      addTearDown(() async {
        await client.close();
        await server.close();
      });

      server.onChannel = (method, params, channel) =>
          service.handleChannel(server, 'iPhone', params, channel);

      final channel = await client.openChannel(LinkMethods.screenStream, {
        'mode': 'preview',
      });

      final received = <ScreenPacket>[];
      final sub = channel.incoming.listen(
        (bytes) => received.add(ScreenProtocol.decode(bytes)),
      );
      addTearDown(sub.cancel);
      await pumpEventQueue(); // Drain initial StatusJsonPacket.

      // Hold the sendRaw gate so frame 1 stays in flight.
      final gate = Completer<void>();
      gatedServerConn.rawSendGate = gate;

      fakeHost.framesController.add(_frame(idr: true, tsMs: 1));
      // These 3 P-frames arrive while frame 1 is still in flight -> dropped!
      fakeHost.framesController.add(_frame(idr: false, tsMs: 2));
      fakeHost.framesController.add(_frame(idr: false, tsMs: 3));
      fakeHost.framesController.add(_frame(idr: false, tsMs: 4));
      await pumpEventQueue();

      expect(received.whereType<VideoFramePacket>(), isEmpty);

      // Release gate -> frame 1 finishes and triggers forceIdr recovery.
      gatedServerConn.rawSendGate = null;
      gate.complete();
      await pumpEventQueue();

      expect(received.whereType<VideoFramePacket>(), hasLength(1));
      expect(received.whereType<VideoFramePacket>().first.tsMs, 1);
      expect(
        fakeHost.updateCalls.any((call) => call['forceIdr'] == true),
        isTrue,
      );

      // Non-IDR frame while awaiting IDR is dropped.
      fakeHost.framesController.add(_frame(idr: false, tsMs: 5));
      await pumpEventQueue();
      expect(received.whereType<VideoFramePacket>(), hasLength(1));

      // Fresh IDR frame resumes stream cleanly.
      fakeHost.framesController.add(_frame(idr: true, tsMs: 6));
      await pumpEventQueue();
      final videos = received.whereType<VideoFramePacket>().toList();
      expect(videos, hasLength(2));
      expect(videos.last.tsMs, 6);
    },
  );

  test('LinkHost persists toggles, broadcasts LinkState.screen, and handles screen RPCs', () async {
    final platform = FakeLinkPlatform();
    final fakeScreen = _FakeBaoScreenHost();
    final screenService = ScreenHostService(host: fakeScreen);
    final host = LinkHost(
      workspace: Workspace.mock(),
      platform: platform,
      screenHost: screenService,
    );
    addTearDown(() async {
      host.dispose();
      screenService.dispose();
      await fakeScreen.dispose();
    });

    await host.load();
    expect(host.allowScreenView, isFalse);
    expect(host.allowScreenControl, isFalse);

    // Pair a phone.
    final offer = (await host.beginPairing())!;
    final phone = LinkIdentity.generate();
    final conn = await platform.phone(phone).connect(offer.address);
    final peer = await LinkPeer.connect(conn);
    addTearDown(peer.close);
    await peer.call(LinkMethods.hello, {
      'name': 'Test iPhone',
      'system': 'iOS 26',
      'token': encodeKey(offer.token),
    });
    await peer.call(LinkMethods.confirm);

    // Initial state reports screen disabled.
    final initialState = LinkState.fromJson(
      (await peer.call(LinkMethods.state))! as Map<String, Object?>,
    );
    expect(initialState.screen?.enabled, isFalse);
    expect(initialState.screen?.canControl, isFalse);

    // Enabling allowScreenControl while allowScreenView is false stays false.
    host.setAllowScreenControl(true);
    expect(host.allowScreenControl, isFalse);

    // Listen for state broadcast when toggles change.
    final stateEvents = <LinkState>[];
    final eventSub = peer.events.listen((event) {
      if (event.name == LinkEvents.state &&
          event.data is Map<String, Object?>) {
        stateEvents.add(
          LinkState.fromJson(event.data! as Map<String, Object?>),
        );
      }
    });
    addTearDown(eventSub.cancel);

    host.setAllowScreenView(true);
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(host.allowScreenView, isTrue);
    expect(platform.kept['allowScreenView'], isTrue);
    expect(stateEvents, isNotEmpty);
    expect(stateEvents.last.screen?.enabled, isTrue);
    expect(stateEvents.last.screen?.canControl, isFalse);

    // Screen status RPC works.
    final status =
        (await peer.call(LinkMethods.screenStatus))! as Map<String, Object?>;
    expect(status['enabled'], isTrue);
    expect(status['canControl'], isFalse);
    expect(status['displays'], hasLength(2));

    // Clipboard read works when view is allowed; write rejected until control is enabled.
    final read =
        (await peer.call(LinkMethods.screenClipboardRead))!
            as Map<String, Object?>;
    expect(read['text'], 'hello from desktop');

    await expectLater(
      peer.call(LinkMethods.screenClipboardWrite, {'text': 'from phone'}),
      throwsA(
        isA<LinkRemoteException>().having((e) => e.code, 'code', 'disabled'),
      ),
    );

    // Enable control -> writeClipboard + paste injects Shortcut.paste!
    host.setAllowScreenControl(true);
    await pumpEventQueue();
    expect(host.allowScreenControl, isTrue);
    expect(platform.kept['allowScreenControl'], isTrue);

    final wrote =
        (await peer.call(LinkMethods.screenClipboardWrite, {
              'text': 'pasted from phone',
              'paste': true,
            }))!
            as Map<String, Object?>;
    expect(wrote['ok'], isTrue);
    expect(fakeScreen.clipboardText, 'pasted from phone');
    expect(fakeScreen.injectedInputs, hasLength(1));
    expect(
      ScreenInputEvent.fromNativePayload(fakeScreen.injectedInputs.single),
      const ShortcutEvent(shortcut: ScreenShortcut.paste),
    );

    // Reloading a second LinkHost restores persisted toggles.
    final reloadedService = ScreenHostService(host: fakeScreen);
    final reloaded = LinkHost(
      workspace: Workspace.mock(),
      platform: platform,
      screenHost: reloadedService,
    );
    addTearDown(() {
      reloaded.dispose();
      reloadedService.dispose();
    });
    await reloaded.load();
    expect(reloaded.allowScreenView, isTrue);
    expect(reloaded.allowScreenControl, isTrue);
  });

  test('local-first input yield suppresses remote input, keeps key-up, and notifies client', () async {
    final host = _FakeBaoScreenHost();
    final service = ScreenHostService(host: host);
    service.configure(allowView: true, allowControl: true);
    final (clientPeer, serverPeer, _, _) = await _peerPair();
    addTearDown(() async {
      await clientPeer.close();
      await serverPeer.close();
      service.dispose();
      await host.dispose();
    });

    serverPeer.onChannel = (method, params, channel) =>
        service.handleChannel(serverPeer, 'iPhone', params, channel);

    final clientChannel = await clientPeer.openChannel(
      LinkMethods.screenStream,
      {'mode': 'control'},
    );
    addTearDown(clientChannel.close);

    final statuses = <ScreenHostStatus>[];
    final statusSub = clientChannel.incoming.listen((bytes) {
      final packet = ScreenProtocol.decode(bytes);
      if (packet is StatusJsonPacket) {
        statuses.add(packet.status);
      }
    });
    addTearDown(statusSub.cancel);
    await pumpEventQueue();
    expect(statuses, isNotEmpty);
    expect(statuses.last.localInputActive, isFalse);

    // Local user starts operating mouse/keyboard -> yield begins.
    host.localInputYieldController.add(true);
    await pumpEventQueue();
    expect(statuses.last.localInputActive, isTrue);

    // Active pointer move, click, and key-down are suppressed.
    await clientChannel.sendRaw(
      ScreenProtocol.encode(
        const InputEventPacket(
          event: PointerMoveRelEvent(displayId: 1, dx: 0.1, dy: 0.05),
        ),
      ),
    );
    await clientChannel.sendRaw(
      ScreenProtocol.encode(
        const InputEventPacket(
          event: PointerButtonEvent(
            displayId: 1,
            button: ScreenPointerButton.left,
            down: true,
            x: -1,
            y: -1,
          ),
        ),
      ),
    );
    await clientChannel.sendRaw(
      ScreenProtocol.encode(
        const InputEventPacket(
          event: KeyCodeEvent(hidUsage: HidKeys.escape, down: true),
        ),
      ),
    );
    // Key-up is still forwarded so held remote keys never stick.
    await clientChannel.sendRaw(
      ScreenProtocol.encode(
        const InputEventPacket(
          event: KeyCodeEvent(hidUsage: HidKeys.escape, down: false),
        ),
      ),
    );
    await pumpEventQueue();

    expect(host.injectedInputs, hasLength(1));
    expect(
      ScreenInputEvent.fromNativePayload(host.injectedInputs.single),
      const KeyCodeEvent(hidUsage: HidKeys.escape, down: false),
    );

    // Local user goes idle -> yield ends and remote input resumes.
    host.localInputYieldController.add(false);
    await pumpEventQueue();
    expect(statuses.last.localInputActive, isFalse);

    await clientChannel.sendRaw(
      ScreenProtocol.encode(
        const InputEventPacket(
          event: PointerMoveRelEvent(displayId: 1, dx: 0.05, dy: 0.02),
        ),
      ),
    );
    await pumpEventQueue();
    expect(host.injectedInputs, hasLength(2));
  });

  test(
    'throws noDisplay when headless and virtual display is unavailable',
    () async {
      final host = _FakeBaoScreenHost()..displays = const [];
      final service = ScreenHostService(host: host)..setAllowView(true);
      addTearDown(() async {
        service.dispose();
        await host.dispose();
      });

      final (client, server, _, _) = await _peerPair();
      addTearDown(() async {
        await client.close();
        await server.close();
      });

      server.onChannel = (method, params, channel) =>
          service.handleChannel(server, 'iPhone', params, channel);

      await expectLater(
        client.openChannel(LinkMethods.screenStream, {'mode': 'preview'}),
        throwsA(
          isA<LinkRemoteException>().having((e) => e.code, 'code', 'noDisplay'),
        ),
      );
      expect(host.virtualDisplayToggleCalls, isEmpty);
    },
  );

  test(
    'maps native startCapture no_displays_found error to noDisplay',
    () async {
      final host = _FakeBaoScreenHost()
        ..startCaptureResultOverride = const ScreenCaptureResult(
          ok: false,
          error: 'no_displays_found',
        );
      final service = ScreenHostService(host: host)..setAllowView(true);
      addTearDown(() async {
        service.dispose();
        await host.dispose();
      });

      final (client, server, _, _) = await _peerPair();
      addTearDown(() async {
        await client.close();
        await server.close();
      });

      server.onChannel = (method, params, channel) =>
          service.handleChannel(server, 'iPhone', params, channel);

      await expectLater(
        client.openChannel(LinkMethods.screenStream, {'mode': 'preview'}),
        throwsA(
          isA<LinkRemoteException>().having((e) => e.code, 'code', 'noDisplay'),
        ),
      );
    },
  );

  test('auto-enables virtual display when headless and disables after session ends', () async {
    final host = _FakeBaoScreenHost()
      ..displays = const []
      ..virtualDisplayStatus = const VirtualDisplayStatus(
        supported: true,
        installed: true,
        serviceRunning: true,
        enabled: false,
      );
    host.onSetVirtualDisplayEnabled = (enabled) {
      host.displays = enabled
          ? const [
              ScreenDisplay(
                id: 9,
                name: 'Generic Monitor (VDD by MTT)',
                width: 1920,
                height: 1080,
                primary: true,
                active: true,
              ),
            ]
          : const [];
    };

    final service = ScreenHostService(
      host: host,
      virtualDisplayPollInterval: const Duration(milliseconds: 5),
      virtualDisplayReadyTimeout: const Duration(milliseconds: 200),
      virtualDisplayIdleDisableDelay: const Duration(milliseconds: 20),
    )..setAllowView(true);
    addTearDown(() async {
      service.dispose();
      await host.dispose();
    });

    final (client, server, _, _) = await _peerPair();
    addTearDown(() async {
      await client.close();
      await server.close();
    });

    server.onChannel = (method, params, channel) =>
        service.handleChannel(server, 'iPhone', params, channel);

    final channel = await client.openChannel(LinkMethods.screenStream, {
      'mode': 'control',
    });
    expect(host.virtualDisplayToggleCalls, [true]);
    expect(service.virtualDisplayOwned, isTrue);
    expect(host.startCalls.single['displayId'], 9);

    // Closing the session schedules automatic disable after idle delay.
    await channel.close();
    await Future<void>.delayed(const Duration(milliseconds: 60));

    expect(host.virtualDisplayToggleCalls, [true, false]);
    expect(service.virtualDisplayOwned, isFalse);
  });

  test(
    'does not touch virtual display when a physical monitor is already present',
    () async {
      final host = _FakeBaoScreenHost()
        ..virtualDisplayStatus = const VirtualDisplayStatus(
          supported: true,
          installed: true,
          serviceRunning: true,
          enabled: false,
        );
      final service = ScreenHostService(
        host: host,
        virtualDisplayIdleDisableDelay: const Duration(milliseconds: 10),
      )..setAllowView(true);
      addTearDown(() async {
        service.dispose();
        await host.dispose();
      });

      final (client, server, _, _) = await _peerPair();
      addTearDown(() async {
        await client.close();
        await server.close();
      });

      server.onChannel = (method, params, channel) =>
          service.handleChannel(server, 'iPhone', params, channel);

      final channel = await client.openChannel(LinkMethods.screenStream, {
        'mode': 'preview',
      });
      await channel.close();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(host.virtualDisplayToggleCalls, isEmpty);
      expect(service.virtualDisplayOwned, isFalse);
    },
  );

  test('reconcileVirtualDisplayOnStartup disables an orphaned enabled virtual '
      'display when idle', () async {
    final host = _FakeBaoScreenHost()
      ..virtualDisplayStatus = const VirtualDisplayStatus(
        supported: true,
        installed: true,
        serviceRunning: true,
        enabled: true,
      );
    final service = ScreenHostService(host: host);
    addTearDown(() async {
      service.dispose();
      await host.dispose();
    });

    final status = await service.reconcileVirtualDisplayOnStartup();

    expect(host.virtualDisplayToggleCalls, [false]);
    expect(status.enabled, isFalse);
    expect(service.virtualDisplayStatus?.enabled, isFalse);
  });

  test('reconcileVirtualDisplayOnStartup respects autoVirtualDisplay=false and '
      'active sessions', () async {
    final host = _FakeBaoScreenHost()
      ..virtualDisplayStatus = const VirtualDisplayStatus(
        supported: true,
        installed: true,
        serviceRunning: true,
        enabled: true,
      );
    final service = ScreenHostService(host: host)
      ..configure(allowView: true, autoVirtualDisplay: false);
    addTearDown(() async {
      service.dispose();
      await host.dispose();
    });

    final statusDisabled = await service.reconcileVirtualDisplayOnStartup();
    expect(host.virtualDisplayToggleCalls, isEmpty);
    expect(statusDisabled.enabled, isTrue);

    service.setAutoVirtualDisplay(true);
    final (client, server, _, _) = await _peerPair();
    addTearDown(() async {
      await client.close();
      await server.close();
    });
    server.onChannel = (method, params, channel) =>
        service.handleChannel(server, 'iPhone', params, channel);

    final channel = await client.openChannel(LinkMethods.screenStream, {
      'mode': 'preview',
    });
    addTearDown(channel.close);

    final statusActive = await service.reconcileVirtualDisplayOnStartup();
    expect(host.virtualDisplayToggleCalls, isEmpty);
    expect(statusActive.enabled, isTrue);
  });

  test('lists and switches physical display resolution, restarting capture and '
      'restoring original resolution when session closes', () async {
    final host = _FakeBaoScreenHost();
    final service = ScreenHostService(
      host: host,
      resolutionSettleDelay: Duration.zero,
    )..configure(allowView: true, allowControl: true);
    addTearDown(() async {
      service.dispose();
      await host.dispose();
    });

    final (client, server, _, _) = await _peerPair();
    addTearDown(() async {
      await client.close();
      await server.close();
    });

    server.onChannel = (method, params, channel) =>
        service.handleChannel(server, 'iPhone', params, channel);

    final channel = await client.openChannel(LinkMethods.screenStream, {
      'mode': 'control',
    });
    final sub = channel.incoming.listen((_) {}, onError: (Object _) {});
    addTearDown(sub.cancel);

    final modesResp = await service.listDisplayModes();
    expect(modesResp['displayId'], 1);
    final modes = modesResp['modes'] as List<Object?>;
    expect(modes, hasLength(3));

    // Switch from 2560x1440 to 1920x1080, then to 1366x768.
    final res1 = await service.setDisplayResolution(width: 1920, height: 1080);
    expect(res1['ok'], isTrue);
    expect(host.startCalls, hasLength(2));

    final res2 = await service.setDisplayResolution(width: 1366, height: 768);
    expect(res2['ok'], isTrue);
    expect(host.startCalls, hasLength(3));

    // Closing the session restores the ORIGINAL 2560x1440 (not 1920x1080).
    await channel.close();
    await pumpEventQueue();

    expect(host.setResolutionCalls, [
      (displayId: 1, width: 1920, height: 1080),
      (displayId: 1, width: 1366, height: 768),
      (displayId: 1, width: 2560, height: 1440),
    ]);
  });

  test('prompts missing Accessibility once on control session and upgrades '
      'live when OS grants permission', () async {
    final host = _FakeBaoScreenHost(
      permissions: const ScreenPermissions(
        screen: true,
        input: false,
        platform: 'macos',
      ),
    );
    final service = ScreenHostService(host: host)
      ..configure(allowView: true, allowControl: true);
    addTearDown(() async {
      service.dispose();
      await host.dispose();
    });

    final (client, server, _, _) = await _peerPair();
    addTearDown(() async {
      await client.close();
      await server.close();
    });

    server.onChannel = (method, params, channel) =>
        service.handleChannel(server, 'iPhone', params, channel);

    final channel = await client.openChannel(LinkMethods.screenStream, {
      'mode': 'control',
    });
    expect(channel.handshake['canControl'], isFalse);
    expect(service.activeBanner.value?.controlling, isFalse);

    final statuses = <StatusJsonPacket>[];
    final sub = channel.incoming.listen((bytes) {
      final packet = ScreenProtocol.decode(bytes);
      if (packet is StatusJsonPacket) statuses.add(packet);
    });
    addTearDown(sub.cancel);
    await pumpEventQueue();

    // Missing input permission triggered a one-time OS prompt automatically.
    expect(host.requestedPermissions, [(screen: false, input: true)]);
    expect(statuses.last.status.canControl, isFalse);

    // Native plugin pushes permission grant -> active session upgrades live
    // without reconnecting.
    const granted = ScreenPermissions(
      screen: true,
      input: true,
      platform: 'macos',
    );
    host.permissions = granted;
    host.permissionsController.add(granted);
    await pumpEventQueue();

    expect(service.permissions, granted);
    expect(service.capability().canControl, isTrue);
    expect(service.activeBanner.value?.controlling, isTrue);
    expect(statuses.last.status.canControl, isTrue);

    const textEvent = UnicodeTextEvent(text: 'ok');
    await channel.sendRaw(
      ScreenProtocol.encode(const InputEventPacket(event: textEvent)),
    );
    await pumpEventQueue();
    expect(host.injectedInputs, [textEvent.toNativePayload()]);
  });

  test('ensurePermissions skips requesting on unsupported platforms', () async {
    final host = _FakeBaoScreenHost(permissions: ScreenPermissions.unsupported);
    final service = ScreenHostService(host: host)
      ..configure(allowView: true, allowControl: true);
    addTearDown(() async {
      service.dispose();
      await host.dispose();
    });

    final result = await service.ensurePermissions(screen: true, input: true);

    expect(result, ScreenPermissions.unsupported);
    expect(host.requestedPermissions, isEmpty);
  });

  test('rechecks input permission on incoming input without replaying stale '
      'down events', () async {
    final host = _FakeBaoScreenHost(
      permissions: const ScreenPermissions(
        screen: true,
        input: false,
        platform: 'macos',
      ),
    );
    final service = ScreenHostService(host: host)
      ..configure(allowView: true, allowControl: true);
    addTearDown(() async {
      service.dispose();
      await host.dispose();
    });

    final (client, server, _, _) = await _peerPair();
    addTearDown(() async {
      await client.close();
      await server.close();
    });

    server.onChannel = (method, params, channel) =>
        service.handleChannel(server, 'iPhone', params, channel);

    final channel = await client.openChannel(LinkMethods.screenStream, {
      'mode': 'preview',
    });
    final sub = channel.incoming.listen((_) {}, onError: (Object _) {});
    addTearDown(sub.cancel);

    // User grants Accessibility in System Settings, then sends a stateful down
    // event before any push event arrives. Permission state refreshes, while
    // the stale down event is not replayed asynchronously (avoiding stuck
    // buttons/keys if the matching up was dropped).
    host.permissions = const ScreenPermissions(
      screen: true,
      input: true,
      platform: 'macos',
    );
    const click = PointerButtonEvent(
      displayId: 1,
      button: ScreenPointerButton.left,
      down: true,
      x: 0.4,
      y: 0.6,
    );
    await channel.sendRaw(
      ScreenProtocol.encode(const InputEventPacket(event: click)),
    );
    await pumpEventQueue();

    expect(service.permissions?.input, isTrue);
    expect(host.injectedInputs, isEmpty);

    // Subsequent input events after permission refresh are injected normally.
    const keyDown = KeyCodeEvent(hidUsage: 0x04, down: true);
    await channel.sendRaw(
      ScreenProtocol.encode(const InputEventPacket(event: keyDown)),
    );
    await pumpEventQueue();

    expect(host.injectedInputs, [keyDown.toNativePayload()]);
  });

  test(
    'applies video stream priority hook below control/interactive',
    () async {
      final fakeHost = _FakeBaoScreenHost();
      int? appliedPriority;
      final service = ScreenHostService(
        host: fakeHost,
        onApplyStreamPriority: (channel, priority) {
          appliedPriority = priority;
        },
      )..setAllowView(true);
      addTearDown(() async {
        service.dispose();
        await fakeHost.dispose();
      });

      final (client, server, _, _) = await _peerPair();
      addTearDown(() async {
        await client.close();
        await server.close();
      });

      server.onChannel = (method, params, channel) =>
          service.handleChannel(server, 'iPhone', params, channel);

      final channel = await client.openChannel(LinkMethods.screenStream, {
        'mode': 'preview',
      });
      addTearDown(channel.close);
      await pumpEventQueue();

      expect(appliedPriority, ScreenStreamPriority.video);
      expect(appliedPriority!, lessThan(ScreenStreamPriority.interactive));
      expect(appliedPriority!, lessThan(ScreenStreamPriority.control));
    },
  );

  test(
    'closed-loop FrameAck drops excess P-frames, steps down without IDR, and '
    'honors gated needIdr at lowered bitrate',
    () async {
      var nowMs = 0;
      final fakeHost = _FakeBaoScreenHost();
      final service = ScreenHostService(
        host: fakeHost,
        maxInFlightFrames: 2,
        idrSafeInFlight: 1,
        idrCooldown: const Duration(milliseconds: 1500),
        rateClockMs: () => nowMs,
      )..setAllowView(true);
      addTearDown(() async {
        service.dispose();
        await fakeHost.dispose();
      });

      final (client, server, _, _) = await _peerPair(
        path: const LinkPath(LinkPathKind.direct),
      );
      addTearDown(() async {
        await client.close();
        await server.close();
      });

      server.onChannel = (method, params, channel) =>
          service.handleChannel(server, 'iPhone', params, channel);

      final channel = await client.openChannel(LinkMethods.screenStream, {
        'mode': 'control',
      });
      final received = <ScreenPacket>[];
      final sub = channel.incoming.listen(
        (bytes) => received.add(ScreenProtocol.decode(bytes)),
      );
      addTearDown(sub.cancel);
      await pumpEventQueue();

      final initialBitrate = fakeHost.startCalls.single['bitrateKbps']! as int;

      // Frame 1 (IDR) arrives and is ACKed at 30ms RTT -> enables closed-loop.
      fakeHost.framesController.add(_frame(idr: true, tsMs: 1));
      await pumpEventQueue();
      nowMs = 30;
      await channel.sendRaw(
        ScreenProtocol.encode(
          const FrameAckPacket(lastDecodedSeq: 1, clientTsMs: 30),
        ),
      );
      await pumpEventQueue();

      // Frames 2 and 3 fill maxInFlightFrames=2 while sendRaw returns <1ms.
      fakeHost.framesController.add(_frame(idr: false, tsMs: 2));
      await pumpEventQueue();
      nowMs = 40;
      fakeHost.framesController.add(_frame(idr: false, tsMs: 3));
      await pumpEventQueue();

      // Frame 4 exceeds hard cap and must be dropped on the host.
      nowMs = 50;
      fakeHost.framesController.add(_frame(idr: false, tsMs: 4));
      await pumpEventQueue();

      final videosBeforeAck = received.whereType<VideoFramePacket>().toList();
      expect(videosBeforeAck.map((v) => v.seq), [1, 2, 3]);

      // Delayed ACK for frame 2 (250ms RTT) triggers step-down with NO IDR.
      nowMs = 280;
      await channel.sendRaw(
        ScreenProtocol.encode(
          const FrameAckPacket(lastDecodedSeq: 2, clientTsMs: 280),
        ),
      );
      await pumpEventQueue();

      // Explicit recovery-only StreamConfigJson(forceIdr: true) while congested
      // stays deferred and does NOT trigger an immediate IDR spike.
      await channel.sendRaw(
        ScreenProtocol.encode(
          const StreamConfigPacket(config: ScreenStreamConfig(forceIdr: true)),
        ),
      );
      await pumpEventQueue();

      expect(fakeHost.updateCalls, isNotEmpty);
      final congestionUpdate = fakeHost.updateCalls.last;
      expect(congestionUpdate['forceIdr'], isFalse);
      final loweredBitrate = congestionUpdate['bitrateKbps']! as int;
      expect(loweredBitrate, lessThan(initialBitrate));

      // Drain frame 3 right after congestion (inFlightFrames drops to 0, still
      // inside 1.5s post-congestion cooldown -> recovery IDR stays deferred).
      nowMs = 300;
      await channel.sendRaw(
        ScreenProtocol.encode(
          const FrameAckPacket(lastDecodedSeq: 3, clientTsMs: 300),
        ),
      );
      await pumpEventQueue();
      expect(
        fakeHost.updateCalls.where((call) => call['forceIdr'] == true),
        isEmpty,
      );

      // Still suppressed at +520ms post-congestion.
      nowMs = 800;
      await channel.sendRaw(
        ScreenProtocol.encode(
          const FrameAckPacket(lastDecodedSeq: 3, clientTsMs: 800),
        ),
      );
      await pumpEventQueue();
      expect(
        fakeHost.updateCalls.where((call) => call['forceIdr'] == true),
        isEmpty,
      );

      // Once 1.5s cooldown elapses after congestion and inFlightFrames <= 1,
      // the pending needIdr emits exactly once at the lowered bitrate.
      nowMs = 1800;
      await channel.sendRaw(
        ScreenProtocol.encode(
          const FrameAckPacket(lastDecodedSeq: 3, clientTsMs: 1800),
        ),
      );
      await pumpEventQueue();

      final idrCalls = fakeHost.updateCalls
          .where((call) => call['forceIdr'] == true)
          .toList();
      expect(idrCalls, hasLength(1));
      expect(idrCalls.single['bitrateKbps'], loweredBitrate);

      // Recovery-only StreamConfigJson(forceIdr: true) during 1.5s cooldown
      // must NOT emit another IDR or restore peak bitrate.
      nowMs = 2200;
      await channel.sendRaw(
        ScreenProtocol.encode(
          const StreamConfigPacket(config: ScreenStreamConfig(forceIdr: true)),
        ),
      );
      await pumpEventQueue();
      expect(
        fakeHost.updateCalls.where((call) => call['forceIdr'] == true),
        hasLength(1),
      );

      // After 1.5s cooldown expires, StreamConfigJson(forceIdr: true) emits a
      // single IDR still using the lowered bitrate.
      nowMs = 3400;
      await channel.sendRaw(
        ScreenProtocol.encode(
          const StreamConfigPacket(config: ScreenStreamConfig(forceIdr: true)),
        ),
      );
      await pumpEventQueue();
      final finalIdrCalls = fakeHost.updateCalls
          .where((call) => call['forceIdr'] == true)
          .toList();
      expect(finalIdrCalls, hasLength(2));
      expect(finalIdrCalls.last['bitrateKbps'], loweredBitrate);
    },
  );

  test(
    'legacy client without FrameAck continues streaming without window drops',
    () async {
      final fakeHost = _FakeBaoScreenHost();
      final service = ScreenHostService(host: fakeHost, maxInFlightFrames: 2)
        ..setAllowView(true);
      addTearDown(() async {
        service.dispose();
        await fakeHost.dispose();
      });

      final (client, server, _, _) = await _peerPair();
      addTearDown(() async {
        await client.close();
        await server.close();
      });

      server.onChannel = (method, params, channel) =>
          service.handleChannel(server, 'Old Phone', params, channel);

      final channel = await client.openChannel(LinkMethods.screenStream, {
        'mode': 'preview',
      });
      final received = <ScreenPacket>[];
      final sub = channel.incoming.listen(
        (bytes) => received.add(ScreenProtocol.decode(bytes)),
      );
      addTearDown(sub.cancel);
      await pumpEventQueue();

      // Send 5 frames without ever sending FrameAck -> all 5 arrive cleanly.
      for (var i = 1; i <= 5; i++) {
        fakeHost.framesController.add(_frame(idr: i == 1, tsMs: i * 10));
        await pumpEventQueue();
      }
      expect(received.whereType<VideoFramePacket>(), hasLength(5));
      expect(fakeHost.updateCalls, isEmpty);
    },
  );

  test('v2 handleChannel closes inputChannel when session is cancelled after onOpenInputChannel', () async {
    final fakeHost = _FakeBaoScreenHost();
    final inputReady = Completer<LinkChannel>();
    final openedInput = Completer<LinkChannel>();
    final service = ScreenHostService(
      host: fakeHost,
      onOpenInputChannel: (peer, videoChannel) => inputReady.future,
    )..setAllowView(true);
    addTearDown(() async {
      service.dispose();
      await fakeHost.dispose();
    });

    final (client, server, _, _) = await _peerPair();
    addTearDown(() async {
      await client.close();
      await server.close();
    });

    // Open a real secondary LinkChannel to return as the dedicated inputChannel.
    client.onChannel = (method, params, channel) async => {'ok': true};
    final serverInput = await server.openChannel('screenInput', const {});
    openedInput.complete(serverInput);

    server.onChannel = (method, params, channel) =>
        service.handleChannel(server, 'iPhone', params, channel);

    final openFut = client.openChannel(LinkMethods.screenStream, {
      'mode': 'control',
    });
    await pumpEventQueue();
    expect(fakeHost.startCalls, hasLength(1));

    // Cancel while onOpenInputChannel is still pending, then resolve it.
    service.setAllowView(false);
    inputReady.complete(await openedInput.future);

    await expectLater(
      openFut,
      throwsA(
        isA<LinkRemoteException>().having((e) => e.code, 'code', 'cancelled'),
      ),
    );
    await pumpEventQueue();
    expect(serverInput.isClosed, isTrue);
  });

  test('v3 handleV3StreamPair does not append error JSON after ok handshake reply was written', () async {
    final fakeHost = _FakeBaoScreenHost();
    late final ScreenHostService service;
    service = ScreenHostService(host: fakeHost)..setAllowView(true);
    addTearDown(() async {
      service.dispose();
      await fakeHost.dispose();
    });

    final (clientCtrlRaw, serverCtrlInner) = MemoryV3RawStream.pair();
    final (clientMediaRaw, serverMediaRaw) = MemoryV3RawStream.pair();
    final serverCtrlWrapped = _InterceptWriteV3RawStream(
      serverCtrlInner,
      afterWrite: (_) {
        // Simulate disabling viewing right after the ok JSON reply is sent.
        service.setAllowView(false);
      },
    );

    final clientChunks = <Uint8List>[];
    final sub = clientCtrlRaw.bytes.listen(
      clientChunks.add,
      onError: (Object _) {},
    );
    addTearDown(sub.cancel);

    await clientCtrlRaw.write(
      Uint8List.fromList(utf8.encode(jsonEncode({'mode': 'preview'}))),
    );

    await service.handleV3StreamPair(
      peerId: 'peer-post-write-cancel',
      deviceName: 'iPhone',
      controlStream: V3BufferedRawStream(serverCtrlWrapped),
      mediaStream: V3BufferedRawStream(serverMediaRaw),
    );
    await pumpEventQueue();

    // Client must have received only the ok handshake JSON, never a trailing
    // `{"error": ...}` frame after ok.
    expect(clientChunks, hasLength(1));
    final first = jsonDecode(utf8.decode(clientChunks.single)) as Map;
    expect(first['ok'], isTrue);
    expect(first.containsKey('error'), isFalse);
    expect(clientCtrlRaw.isClosed, isTrue);
    expect(clientMediaRaw.isClosed, isTrue);
  });

  test('v3 handleV3StreamPair reassembles split handshake JSON and preserves coalesced packet', () async {
    final fakeHost = _FakeBaoScreenHost();
    final service = ScreenHostService(host: fakeHost)
      ..setAllowView(true)
      ..setAllowControl(true);
    addTearDown(() async {
      service.dispose();
      await fakeHost.dispose();
    });

    final (clientCtrlRaw, serverCtrlRaw) = MemoryV3RawStream.pair();
    final (clientMediaRaw, serverMediaRaw) = MemoryV3RawStream.pair();
    final clientCtrlBuf = V3BufferedRawStream(clientCtrlRaw);
    addTearDown(() {
      clientCtrlBuf.reset();
      clientMediaRaw.reset();
    });

    final pairFuture = service.handleV3StreamPair(
      peerId: 'peer-split-handshake',
      deviceName: 'iPhone',
      controlStream: V3BufferedRawStream(serverCtrlRaw),
      mediaStream: V3BufferedRawStream(serverMediaRaw),
    );

    // Write handshake JSON split across two chunks, with a binary InputEvent
    // coalesced directly after the closing `}` of the second chunk.
    final part1 = utf8.encode('{"mode":"con');
    final part2 = utf8.encode('trol","display":"active"}');
    final coalescedInput = const ShortcutEvent(shortcut: ScreenShortcut.copy)
        .toWirePacket();

    await clientCtrlBuf.write(Uint8List.fromList(part1));
    await pumpEventQueue();
    await clientCtrlBuf.write(
      Uint8List.fromList([...part2, ...coalescedInput]),
    );

    await pairFuture;
    final replyBytes = await clientCtrlBuf.readNextChunk(
      timeout: const Duration(seconds: 2),
    );
    expect(replyBytes, isNotNull);
    final reply = jsonDecode(utf8.decode(replyBytes!)) as Map;
    expect(reply['ok'], isTrue);
    expect(reply['mode'], 'control');
    expect(reply['canControl'], isTrue);

    // Coalesced InputEventPacket after the JSON handshake was NOT lost.
    await pumpEventQueue();
    expect(fakeHost.injectedInputs, hasLength(1));
    expect(
      ScreenInputEvent.fromNativePayload(fakeHost.injectedInputs.single),
      const ShortcutEvent(shortcut: ScreenShortcut.copy),
    );
  });
}

class _InterceptWriteV3RawStream implements V3RawStream {
  _InterceptWriteV3RawStream(this._inner, {required this.afterWrite});

  final V3RawStream _inner;
  final void Function(Uint8List bytes) afterWrite;

  @override
  bool get isEarlyData => _inner.isEarlyData;

  @override
  bool get isClosed => _inner.isClosed;

  @override
  void setPriority(int priority) => _inner.setPriority(priority);

  @override
  Future<void> write(Uint8List bytes) async {
    await _inner.write(bytes);
    afterWrite(bytes);
  }

  @override
  Stream<Uint8List> get bytes => _inner.bytes;

  @override
  Future<void> finish() => _inner.finish();

  @override
  void reset() => _inner.reset();
}
