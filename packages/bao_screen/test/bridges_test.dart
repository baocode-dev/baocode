import 'package:bao_screen/bao_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const controlChannel = MethodChannel(BaoScreenChannels.control);

  tearDown(() {
    messenger.setMockMethodCallHandler(controlChannel, null);
    messenger.setMockMessageHandler(BaoScreenChannels.decodeFrame, null);
  });

  group('BaoScreenHost MethodChannel & BinaryCodec bridge', () {
    test(
      'invokes all host control methods with exact contract payloads',
      () async {
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(controlChannel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'checkPermissions':
              return {'screen': true, 'input': false, 'platform': 'macos'};
            case 'requestPermissions':
              return {'screen': true, 'input': true, 'platform': 'macos'};
            case 'openPermissionSettings':
              return true;
            case 'listDisplays':
              return [
                {
                  'id': 1,
                  'name': 'Main',
                  'width': 1920,
                  'height': 1080,
                  'scale': 2.0,
                  'x': 0,
                  'y': 0,
                  'primary': true,
                  'active': true,
                },
              ];
            case 'startCapture':
              return {'ok': true, 'width': 1280, 'height': 720};
            case 'updateCapture':
              return true;
            case 'stopCapture':
              return null;
            case 'injectInput':
              return true;
            case 'readClipboard':
              return 'copied from host';
            case 'writeClipboard':
              return true;
            default:
              return null;
          }
        });

        final host = BaoScreenHost();

        final perms = await host.checkPermissions();
        expect(
          perms,
          const ScreenPermissions(
            screen: true,
            input: false,
            platform: 'macos',
          ),
        );
        expect(perms.canView, isTrue);
        expect(perms.canControl, isFalse);

        final requested = await host.requestPermissions(
          screen: true,
          input: true,
        );
        expect(requested.canControl, isTrue);
        expect(calls.last.arguments, {'screen': true, 'input': true});

        expect(
          await host.openPermissionSettings(ScreenPermissionKind.input),
          isTrue,
        );
        expect(calls.last.arguments, {'kind': 'input'});

        final displays = await host.listDisplays();
        expect(displays.length, 1);
        expect(displays.first.name, 'Main');
        expect(displays.first.scale, 2.0);
        expect(displays.first.active, isTrue);

        final started = await host.startCapture(
          displayId: 1,
          maxWidth: 1280,
          maxHeight: 720,
          fps: 30,
          bitrateKbps: 2500,
        );
        expect(
          started,
          const ScreenCaptureResult(ok: true, width: 1280, height: 720),
        );
        expect(calls.last.arguments, {
          'displayId': 1,
          'maxWidth': 1280,
          'maxHeight': 720,
          'fps': 30,
          'bitrateKbps': 2500,
        });

        expect(
          await host.updateCapture(bitrateKbps: 1800, forceIdr: true),
          isTrue,
        );
        expect(calls.last.arguments, {'bitrateKbps': 1800, 'forceIdr': true});

        const event = UnicodeTextEvent(text: '你好');
        expect(await host.injectInputEvent(event), isTrue);
        expect(calls.last.method, 'injectInput');
        expect(calls.last.arguments, event.toNativePayload());

        expect(await host.readClipboard(), 'copied from host');
        expect(await host.writeClipboard('hello host'), isTrue);
        expect(calls.last.arguments, {'text': 'hello host'});

        await host.stopCapture();
        expect(calls.last.method, 'stopCapture');

        await host.dispose();
      },
    );

    test('decodes incoming encoded_frames BinaryCodec messages', () async {
      final host = BaoScreenHost();
      final received = <EncodedVideoFrame>[];
      final sub = host.frames.listen(received.add);

      final expected = EncodedVideoFrame(
        flags: EncodedVideoFrame.flagIdr | EncodedVideoFrame.flagHasSpsPps,
        width: 1440,
        height: 900,
        tsMs: 12345,
        nalBytes: Uint8List.fromList([0, 0, 0, 1, 0x67, 0x42, 0x00, 0x1F]),
      );
      final encoded = ScreenProtocol.encodeNativeEncodedFrame(expected);

      await messenger.handlePlatformMessage(
        BaoScreenChannels.encodedFrames,
        encoded,
        (_) {},
      );

      await Future<void>.delayed(Duration.zero);
      expect(received, [expected]);

      await sub.cancel();
      await host.dispose();
    });

    test('handles MissingPluginException gracefully', () async {
      final host = BaoScreenHost();
      expect(await host.checkPermissions(), ScreenPermissions.unsupported);
      expect(await host.listDisplays(), isEmpty);
      expect(
        await host.openPermissionSettings(ScreenPermissionKind.screen),
        isFalse,
      );
      final res = await host.startCapture(
        displayId: 0,
        maxWidth: 720,
        maxHeight: 720,
        fps: 10,
        bitrateKbps: 500,
      );
      expect(res.ok, isFalse);
      expect(res.error, 'unsupported');
      expect(await host.updateCapture(forceIdr: true), isFalse);
      expect(await host.injectInput(Uint8List(2)), isFalse);
      expect(await host.readClipboard(), isNull);
      expect(await host.writeClipboard('x'), isFalse);
      await host.stopCapture();
      await host.dispose();
    });
  });

  group('BaoScreenViewer MethodChannel & BinaryCodec bridge', () {
    test(
      'initializes texture, feeds decode_frame binary packets, and disposes',
      () async {
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(controlChannel, (call) async {
          calls.add(call);
          if (call.method == 'createViewer') {
            return {'viewerId': 42, 'textureId': 1001};
          }
          if (call.method == 'disposeViewer') {
            return null;
          }
          return null;
        });

        final decodedRequests = <({int viewerId, EncodedVideoFrame frame})>[];
        messenger.setMockMessageHandler(BaoScreenChannels.decodeFrame, (
          ByteData? message,
        ) async {
          if (message != null) {
            decodedRequests.add(
              ScreenProtocol.decodeNativeDecodeFrame(message),
            );
          }
          return null;
        });

        final viewer = BaoScreenViewer();
        expect(viewer.isInitialized, isFalse);

        final handle = await viewer.initialize();
        expect(handle, const ScreenViewerHandle(viewerId: 42, textureId: 1001));
        expect(viewer.viewerId, 42);
        expect(viewer.textureId, 1001);
        expect(viewer.isInitialized, isTrue);

        // Idempotent initialize does not call createViewer twice.
        expect(await viewer.initialize(), handle);
        expect(calls.where((c) => c.method == 'createViewer').length, 1);

        final frame = EncodedVideoFrame(
          flags: EncodedVideoFrame.flagIdr | EncodedVideoFrame.flagHasSpsPps,
          width: 1920,
          height: 1080,
          tsMs: 555666,
          nalBytes: Uint8List.fromList([0, 0, 0, 1, 0x65, 0xAA, 0xBB]),
        );
        await viewer.feedFrame(frame);
        expect(decodedRequests.length, 1);
        expect(decodedRequests.single.viewerId, 42);
        expect(decodedRequests.single.frame, frame);

        // Convenience feedPacket wrapper.
        final packet = VideoFramePacket.fromEncodedFrame(
          seq: 7,
          displayId: 1,
          frame: frame,
        );
        await viewer.feedPacket(packet);
        expect(decodedRequests.length, 2);
        expect(decodedRequests.last.frame, frame);

        await viewer.dispose();
        expect(viewer.isDisposed, isTrue);
        expect(viewer.isInitialized, isFalse);
        expect(calls.last.method, 'disposeViewer');
        expect(calls.last.arguments, {'viewerId': 42});

        // Second dispose is a no-op; feedFrame after dispose is ignored;
        // initialize after dispose throws StateError.
        await viewer.dispose();
        expect(calls.where((c) => c.method == 'disposeViewer').length, 1);
        await viewer.feedFrame(frame);
        expect(decodedRequests.length, 2);
        expect(viewer.initialize, throwsStateError);
      },
    );

    test(
      'invokes PiP methods and routes onPipEvent across multiple viewers',
      () async {
        final calls = <MethodCall>[];
        var nextViewerId = 10;
        messenger.setMockMethodCallHandler(controlChannel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'createViewer':
              final id = nextViewerId++;
              return {'viewerId': id, 'textureId': id + 100};
            case 'isPipSupported':
              return true;
            case 'startPip':
              return true;
            case 'stopPip':
            case 'setPipAutoOnBackground':
            case 'disposeViewer':
              return null;
            default:
              return null;
          }
        });

        final viewerA = BaoScreenViewer();
        final viewerB = BaoScreenViewer();
        await viewerA.initialize(); // viewerId 10
        await viewerB.initialize(); // viewerId 11

        expect(await viewerA.isPipSupported(), isTrue);
        expect(calls.last.method, 'isPipSupported');

        expect(await viewerA.startPip(10, autoOnBackground: true), isTrue);
        expect(calls.last.method, 'startPip');
        expect(calls.last.arguments, {
          'viewerId': 10,
          'autoOnBackground': true,
        });

        await viewerA.setPipAutoOnBackground(10, false);
        expect(calls.last.method, 'setPipAutoOnBackground');
        expect(calls.last.arguments, {'viewerId': 10, 'enabled': false});

        await viewerA.stopPip(10);
        expect(calls.last.method, 'stopPip');
        expect(calls.last.arguments, {'viewerId': 10});

        final eventsA = <BaoScreenPipEvent>[];
        final eventsB = <BaoScreenPipEvent>[];
        final subA = viewerA.pipEvents.listen(eventsA.add);
        final subB = viewerB.pipEvents.listen(eventsB.add);

        const codec = StandardMethodCodec();
        Future<void> emitNativePipEvent(Map<String, Object?> args) async {
          final encoded = codec.encodeMethodCall(
            MethodCall('onPipEvent', args),
          );
          await messenger.handlePlatformMessage(
            BaoScreenChannels.control,
            encoded,
            (_) {},
          );
        }

        await emitNativePipEvent({'viewerId': 10, 'state': 'started'});
        await emitNativePipEvent({'viewerId': 11, 'state': 'restored'});
        await emitNativePipEvent({
          'viewerId': 10,
          'state': 'failed',
          'error': 'audio_session_failed',
        });
        await emitNativePipEvent({'viewerId': 10, 'state': 'stopped'});
        // Unknown state and malformed payload are ignored safely.
        await emitNativePipEvent({'viewerId': 10, 'state': 'unknown_state'});
        await emitNativePipEvent({'state': 'started'});

        await Future<void>.delayed(Duration.zero);

        expect(eventsA, const [
          BaoScreenPipEvent(viewerId: 10, state: BaoScreenPipState.started),
          BaoScreenPipEvent(
            viewerId: 10,
            state: BaoScreenPipState.failed,
            error: 'audio_session_failed',
          ),
          BaoScreenPipEvent(viewerId: 10, state: BaoScreenPipState.stopped),
        ]);
        expect(eventsB, const [
          BaoScreenPipEvent(viewerId: 11, state: BaoScreenPipState.restored),
        ]);

        // Disposing viewerA does not break viewerB's PiP listener.
        await subA.cancel();
        await viewerA.dispose();
        expect(await viewerA.isPipSupported(), isFalse);
        expect(await viewerA.startPip(10), isFalse);
        await viewerA.stopPip(10);
        await viewerA.setPipAutoOnBackground(10, true);

        await emitNativePipEvent({'viewerId': 11, 'state': 'stopped'});
        await Future<void>.delayed(Duration.zero);
        expect(
          eventsB.last,
          const BaoScreenPipEvent(
            viewerId: 11,
            state: BaoScreenPipState.stopped,
          ),
        );

        await subB.cancel();
        await viewerB.dispose();
      },
    );

    test('PiP methods degrade gracefully on MissingPluginException and unimplemented PlatformException', () async {
      final viewer = BaoScreenViewer();

      // No mock handler -> MissingPluginException.
      expect(await viewer.isPipSupported(), isFalse);
      expect(await viewer.startPip(1, autoOnBackground: true), isFalse);
      await viewer.stopPip(1);
      await viewer.setPipAutoOnBackground(1, true);

      // PlatformException(code: 'unimplemented').
      messenger.setMockMethodCallHandler(controlChannel, (call) async {
        throw PlatformException(
          code: 'unimplemented',
          message: 'PiP not supported on this platform',
        );
      });
      expect(await viewer.isPipSupported(), isFalse);
      expect(await viewer.startPip(1), isFalse);
      await viewer.stopPip(1);
      await viewer.setPipAutoOnBackground(1, false);

      await viewer.dispose();
    });

    test('routes onLocalInputYield on BaoScreenHost alongside BaoScreenViewer onPipEvent', () async {
      messenger.setMockMethodCallHandler(controlChannel, (call) async {
        if (call.method == 'createViewer') {
          return {'viewerId': 7, 'textureId': 77};
        }
        return null;
      });

      final host = BaoScreenHost();
      final viewer = BaoScreenViewer();
      await viewer.initialize();

      final yieldStates = <bool>[];
      final permEvents = <ScreenPermissions>[];
      final pipEvents = <BaoScreenPipEvent>[];
      final yieldSub = host.localInputYielding.listen(yieldStates.add);
      final permSub = host.permissionsChanged.listen(permEvents.add);
      final pipSub = viewer.pipEvents.listen(pipEvents.add);

      const codec = StandardMethodCodec();
      Future<void> emitControl(String method, Map<String, Object?> args) {
        return messenger.handlePlatformMessage(
          BaoScreenChannels.control,
          codec.encodeMethodCall(MethodCall(method, args)),
          (_) {},
        );
      }

      await emitControl('onLocalInputYield', {'active': true});
      await emitControl('onPermissionsChanged', {
        'screen': true,
        'input': true,
        'platform': 'macos',
      });
      await emitControl('onPipEvent', {'viewerId': 7, 'state': 'started'});
      await emitControl('onLocalInputYield', {'active': false});
      await Future<void>.delayed(Duration.zero);

      expect(yieldStates, [true, false]);
      expect(permEvents, const [
        ScreenPermissions(screen: true, input: true, platform: 'macos'),
      ]);
      expect(pipEvents, const [
        BaoScreenPipEvent(viewerId: 7, state: BaoScreenPipState.started),
      ]);

      // ScreenHostStatus round-trips localInputActive cleanly.
      const status = ScreenHostStatus(
        displays: [],
        activeDisplay: 1,
        canControl: true,
        localInputActive: true,
      );
      expect(ScreenHostStatus.fromJson(status.toJson()), status);
      expect(
        ScreenHostStatus.fromJson(const {
          'displays': <Object?>[],
          'activeDisplay': 1,
          'canControl': true,
        }).localInputActive,
        isFalse,
      );

      await yieldSub.cancel();
      await permSub.cancel();
      await pipSub.cancel();
      await host.dispose();
      await viewer.dispose();
    });

    test('routes onDecodeEvent needIdr notifications per viewer', () async {
      var nextViewerId = 20;
      messenger.setMockMethodCallHandler(controlChannel, (call) async {
        if (call.method == 'createViewer') {
          final id = nextViewerId++;
          return {'viewerId': id, 'textureId': id + 100};
        }
        return null;
      });

      final viewerA = BaoScreenViewer();
      final viewerB = BaoScreenViewer();
      await viewerA.initialize(); // viewerId 20
      await viewerB.initialize(); // viewerId 21

      var needIdrA = 0;
      var needIdrB = 0;
      final subA = viewerA.needIdrEvents.listen((_) => needIdrA++);
      final subB = viewerB.needIdrEvents.listen((_) => needIdrB++);

      const codec = StandardMethodCodec();
      Future<void> emitDecodeEvent(Map<String, Object?> args) {
        return messenger.handlePlatformMessage(
          BaoScreenChannels.control,
          codec.encodeMethodCall(MethodCall('onDecodeEvent', args)),
          (_) {},
        );
      }

      await emitDecodeEvent({'viewerId': 20, 'type': 'needIdr'});
      await emitDecodeEvent({'viewerId': 21, 'type': 'needIdr'});
      // Broadcast without viewerId reaches both viewers; unknown type ignored.
      await emitDecodeEvent({'type': 'needIdr'});
      await emitDecodeEvent({'viewerId': 20, 'type': 'other'});
      await Future<void>.delayed(Duration.zero);

      expect(needIdrA, 2);
      expect(needIdrB, 2);

      await subA.cancel();
      await subB.cancel();
      await viewerA.dispose();
      await viewerB.dispose();
    });

    test('invokes privacy screen methods and routes dismissal callbacks',
        () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(controlChannel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'isPrivacyScreenSupported':
            return true;
          case 'setPrivacyScreen':
            final args = call.arguments as Map<Object?, Object?>;
            return args['enabled'] == true;
          default:
            return null;
        }
      });

      final host = BaoScreenHost();
      var dismissedCount = 0;
      final sub = host.privacyScreenDismissed.listen((_) => dismissedCount++);

      expect(await host.isPrivacyScreenSupported(), isTrue);
      expect(
        await host.setPrivacyScreen(
          enabled: true,
          config: const PrivacyScreenConfig(
            mode: PrivacyScreenMode.image,
            imagePath: '/tmp/bg.png',
            fit: PrivacyScreenFit.contain,
            title: 'Hidden',
          ),
          escapeHint: 'Press Esc 3x',
          preview: false,
        ),
        isTrue,
      );
      expect(calls.last.method, 'setPrivacyScreen');
      expect(calls.last.arguments, {
        'enabled': true,
        'mode': 'image',
        'imagePath': '/tmp/bg.png',
        'fit': 'contain',
        'title': 'Hidden',
        'escapeHint': 'Press Esc 3x',
        'preview': false,
      });

      const codec = StandardMethodCodec();
      await messenger.handlePlatformMessage(
        BaoScreenChannels.control,
        codec.encodeMethodCall(const MethodCall('onPrivacyScreenDismissed')),
        (_) {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(dismissedCount, 1);

      await sub.cancel();
      await host.dispose();
    });
  });
}
