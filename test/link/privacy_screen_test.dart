import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_link/bao_link.dart';
import 'package:bao_screen/bao_screen.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/link/link_host.dart';
import 'package:baocode/link/privacy_screen_store.dart';
import 'package:baocode/link/privacy_screen_tools.dart';
import 'package:baocode/link/screen_host_service.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'fake_link_platform.dart';

class _PrivacyFakeScreenHost extends BaoScreenHost {
  _PrivacyFakeScreenHost() : super.base();

  bool privacySupported = true;
  bool startCaptureOk = true;
  final List<({bool enabled, PrivacyScreenConfig config, bool preview})>
  privacyCalls = [];

  final StreamController<EncodedVideoFrame> framesController =
      StreamController<EncodedVideoFrame>.broadcast();
  final StreamController<void> dismissedController =
      StreamController<void>.broadcast();

  @override
  Stream<EncodedVideoFrame> get frames => framesController.stream;

  @override
  Stream<void> get privacyScreenDismissed => dismissedController.stream;

  @override
  Future<ScreenPermissions> checkPermissions() async => const ScreenPermissions(
    screen: true,
    input: true,
    platform: 'macos',
  );

  @override
  Future<ScreenPermissions> requestPermissions({
    bool screen = true,
    bool input = false,
  }) => checkPermissions();

  @override
  Future<bool> openPermissionSettings(ScreenPermissionKind kind) async => true;

  @override
  Future<List<ScreenDisplay>> listDisplays() async => const [
    ScreenDisplay(
      id: 0,
      name: 'Built-in Retina Display',
      width: 1512,
      height: 982,
      scale: 2.0,
      primary: true,
      active: true,
    ),
  ];

  @override
  Future<ScreenCaptureResult> startCapture({
    required int displayId,
    required int maxWidth,
    required int maxHeight,
    required int fps,
    required int bitrateKbps,
  }) async => startCaptureOk
      ? const ScreenCaptureResult(ok: true, width: 1280, height: 720)
      : const ScreenCaptureResult(ok: false, error: 'capture_failed');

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
  Future<bool> isPrivacyScreenSupported() async => privacySupported;

  @override
  Future<bool> setPrivacyScreen({
    required bool enabled,
    PrivacyScreenConfig config = PrivacyScreenConfig.defaults,
    String? escapeHint,
    bool preview = false,
  }) async {
    privacyCalls.add((enabled: enabled, config: config, preview: preview));
    return enabled && privacySupported;
  }

  @override
  Future<void> dispose() async {
    await framesController.close();
    await dismissedController.close();
  }
}

Future<(LinkPeer, LinkPeer)> _peerPair() async {
  final (clientConn, serverConn) = MemoryLinkConnection.pair(
    a: 'phone-1',
    b: 'desktop-1',
    path: const LinkPath(LinkPathKind.lan),
  );
  final acceptFuture = LinkPeer.accept(serverConn);
  final clientPeer = await LinkPeer.connect(clientConn);
  final serverPeer = await acceptFuture;
  return (clientPeer, serverPeer);
}

void main() {
  group('ScreenHostService privacy screen lifecycle', () {
    test('defaults to enabled, activates on session start, hides on stop',
        () async {
      final fakeHost = _PrivacyFakeScreenHost();
      final service = ScreenHostService(host: fakeHost);
      addTearDown(() async {
        service.dispose();
        await fakeHost.dispose();
      });

      expect(service.privacyScreenEnabled, isTrue);
      service.setAllowView(true);

      final (phonePeer, desktopPeer) = await _peerPair();
      addTearDown(() async {
        await desktopPeer.close();
        await phonePeer.close();
      });

      desktopPeer.onChannel = (method, params, channel) =>
          service.handleChannel(desktopPeer, 'Test Phone', params, channel);

      final channel = await phonePeer.openChannel(
        LinkMethods.screenStream,
        {'mode': 'preview'},
      );
      expect(channel.handshake['ok'], isTrue);
      expect(channel.handshake['privacyScreen'], isTrue);
      expect(channel.handshake['privacyScreenSupported'], isTrue);
      expect(service.privacyScreenActive, isTrue);
      expect(service.activeBanner.value?.privacyScreenActive, isTrue);
      expect(fakeHost.privacyCalls.last.enabled, isTrue);
      expect(fakeHost.privacyCalls.last.preview, isFalse);

      // Local user dismisses via Esc x 3.
      fakeHost.dismissedController.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(service.privacyScreenActive, isFalse);
      expect(service.activeBanner.value?.privacyScreenActive, isFalse);
      // Saved default stays true for future sessions.
      expect(service.privacyScreenEnabled, isTrue);

      // Re-enable live via remote StreamConfigPacket.
      await channel.sendRaw(
        ScreenProtocol.encode(
          const StreamConfigPacket(
            config: ScreenStreamConfig(privacyScreen: true),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(service.privacyScreenActive, isTrue);

      // Live visual config update re-applies privacy overlay immediately.
      final callsBefore = fakeHost.privacyCalls.length;
      service.setPrivacyScreenConfig(
        const PrivacyScreenConfig(
          mode: PrivacyScreenMode.builtin,
          title: 'Working Remotely',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fakeHost.privacyCalls.length, greaterThan(callsBefore));
      expect(fakeHost.privacyCalls.last.config.title, 'Working Remotely');

      // Stop tears down privacy screen cleanly.
      await service.stopAll();
      expect(service.privacyScreenActive, isFalse);
      expect(fakeHost.privacyCalls.last.enabled, isFalse);
    });

    test('rolls back privacy screen when startCapture fails', () async {
      final fakeHost = _PrivacyFakeScreenHost()..startCaptureOk = false;
      final service = ScreenHostService(host: fakeHost);
      addTearDown(() async {
        service.dispose();
        await fakeHost.dispose();
      });
      service.setAllowView(true);

      final (phonePeer, desktopPeer) = await _peerPair();
      addTearDown(() async {
        await desktopPeer.close();
        await phonePeer.close();
      });

      desktopPeer.onChannel = (method, params, channel) =>
          service.handleChannel(desktopPeer, 'Test Phone', params, channel);

      await expectLater(
        phonePeer.openChannel(LinkMethods.screenStream, {'mode': 'preview'}),
        throwsA(isA<LinkRemoteException>()),
      );
      expect(service.privacyScreenActive, isFalse);
      expect(fakeHost.privacyCalls.length, 2);
      expect(fakeHost.privacyCalls.first.enabled, isTrue);
      expect(fakeHost.privacyCalls.last.enabled, isFalse);
    });
  });

  group('LinkHost persistence & PrivacyScreenTools', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('baocode_privacy_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('persists privacyScreenEnabled (default true) and config in mobile.json',
        () async {
      final platform = FakeLinkPlatform();
      final fakeHost = _PrivacyFakeScreenHost();
      final link = LinkHost(
        workspace: Workspace(),
        platform: platform,
        screenHost: ScreenHostService(host: fakeHost),
      );
      addTearDown(link.dispose);

      await link.load();
      expect(link.privacyScreenEnabled, isTrue);
      expect(link.screenHost.privacyScreenEnabled, isTrue);

      link.setPrivacyScreenConfig(
        const PrivacyScreenConfig(
          mode: PrivacyScreenMode.image,
          imagePath: '/tmp/wallpaper.png',
          fit: PrivacyScreenFit.contain,
          prompt: 'minimalist dark night',
        ),
      );
      link.setPrivacyScreenEnabled(false);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final reloaded = LinkHost(
        workspace: Workspace(),
        platform: platform,
        screenHost: ScreenHostService(host: _PrivacyFakeScreenHost()),
      );
      addTearDown(reloaded.dispose);
      await reloaded.load();

      expect(reloaded.privacyScreenEnabled, isFalse);
      expect(reloaded.privacyScreenConfig.mode, PrivacyScreenMode.image);
      expect(reloaded.privacyScreenConfig.imagePath, '/tmp/wallpaper.png');
      expect(reloaded.privacyScreenConfig.fit, PrivacyScreenFit.contain);
      expect(reloaded.privacyScreenConfig.prompt, 'minimalist dark night');
    });

    test('PrivacyScreenTools supports get, set (html & image), reset, preview',
        () async {
      final storeDir = p.join(tempDir.path, 'privacy-screen');
      final store = PrivacyScreenStore(directory: storeDir);
      final fakeHost = _PrivacyFakeScreenHost();
      final link = LinkHost(
        workspace: Workspace(),
        platform: FakeLinkPlatform(),
        screenHost: ScreenHostService(host: fakeHost),
      );
      addTearDown(link.dispose);
      await link.load();

      final emptyProviders = ModelProviders(
        read: (_) => null,
        write: (_, _) async {},
      );
      final call = ClaudeSdkCall(cwd: tempDir.path);

      // get
      final gotRaw = await PrivacyScreenTools.runAction(
        {'action': 'get'},
        call: call,
        host: link,
        store: store,
        providers: emptyProviders,
      );
      final got = jsonDecode(gotRaw as String) as Map<String, Object?>;
      expect(got['enabled'], isTrue);
      expect(got['supported'], isTrue);

      // set HTML generated by agent
      final htmlResRaw = await PrivacyScreenTools.runAction(
        {
          'action': 'set',
          'html': '<html><body style="background:#000;color:#fff">Updating...</body></html>',
        },
        call: call,
        host: link,
        store: store,
        providers: emptyProviders,
      );
      final htmlRes = jsonDecode(htmlResRaw as String) as Map<String, Object?>;
      final cfg = htmlRes['config'] as Map<String, Object?>;
      expect(cfg['mode'], 'html');
      final savedHtmlPath = cfg['htmlPath'] as String;
      expect(File(savedHtmlPath).existsSync(), isTrue);
      expect(File(savedHtmlPath).readAsStringSync(), contains('Updating...'));

      // set custom image (minimal 1x1 PNG)
      final pngBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
      );
      final srcPng = File(p.join(tempDir.path, 'custom.png'));
      await srcPng.writeAsBytes(pngBytes);

      final imgResRaw = await PrivacyScreenTools.runAction(
        {'action': 'set', 'image_path': 'custom.png', 'fit': 'contain'},
        call: call,
        host: link,
        store: store,
        providers: emptyProviders,
      );
      final imgRes = jsonDecode(imgResRaw as String) as Map<String, Object?>;
      final imgCfg = imgRes['config'] as Map<String, Object?>;
      expect(imgCfg['mode'], 'image');
      expect(imgCfg['fit'], 'contain');
      expect(File(imgCfg['imagePath'] as String).existsSync(), isTrue);

      // preview
      final prevRaw = await PrivacyScreenTools.runAction(
        {'action': 'preview'},
        call: call,
        host: link,
        store: store,
        providers: emptyProviders,
      );
      final prev = jsonDecode(prevRaw as String) as Map<String, Object?>;
      expect(prev['previewing'], isTrue);
      expect(fakeHost.privacyCalls.last.preview, isTrue);

      // generate with no image model returns helpful error
      await expectLater(
        PrivacyScreenTools.runAction(
          {'action': 'generate', 'prompt': 'dark cyberpunk city'},
          call: call,
          host: link,
          store: store,
          providers: emptyProviders,
        ),
        throwsA(isA<PrivacyScreenStoreError>()),
      );

      // reset restores built-in mode
      final resetRaw = await PrivacyScreenTools.runAction(
        {'action': 'reset'},
        call: call,
        host: link,
        store: store,
        providers: emptyProviders,
      );
      final reset = jsonDecode(resetRaw as String) as Map<String, Object?>;
      expect((reset['config'] as Map<String, Object?>)['mode'], 'builtin');
    });
  });
}
