import 'package:bao_screen/bao_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ScreenStreamProfile presets', () {
    test('match plan table across preview/control x lan/direct/relay', () {
      expect(
        ScreenStreamProfile.preset(ScreenMode.preview, ScreenLinkPath.lan),
        const ScreenStreamProfile(
          maxWidth: 720,
          maxHeight: 720,
          fps: 10,
          bitrateKbps: 600,
        ),
      );
      expect(
        ScreenStreamProfile.preset(ScreenMode.preview, ScreenLinkPath.direct),
        const ScreenStreamProfile(
          maxWidth: 720,
          maxHeight: 720,
          fps: 8,
          bitrateKbps: 450,
        ),
      );
      expect(
        ScreenStreamProfile.preset(ScreenMode.preview, ScreenLinkPath.relay),
        const ScreenStreamProfile(
          maxWidth: 640,
          maxHeight: 640,
          fps: 5,
          bitrateKbps: 300,
        ),
      );
      expect(
        ScreenStreamProfile.preset(ScreenMode.control, ScreenLinkPath.lan),
        const ScreenStreamProfile(
          maxWidth: 1920,
          maxHeight: 1920,
          fps: 60,
          bitrateKbps: 6000,
        ),
      );
      expect(
        ScreenStreamProfile.preset(ScreenMode.control, ScreenLinkPath.direct),
        const ScreenStreamProfile(
          maxWidth: 1600,
          maxHeight: 1600,
          fps: 30,
          bitrateKbps: 3000,
        ),
      );
      expect(
        ScreenStreamProfile.preset(ScreenMode.control, ScreenLinkPath.relay),
        const ScreenStreamProfile(
          maxWidth: 1280,
          maxHeight: 1280,
          fps: 24,
          bitrateKbps: 1500,
        ),
      );
    });
  });

  group('ScreenRateController', () {
    test('enforces maxInFlight=1 backpressure and recovers cleanly via IDR', () {
      final controller = ScreenRateController(
        mode: ScreenMode.control,
        path: ScreenLinkPath.direct,
      );

      // First frame acquires the single in-flight slot.
      expect(
        controller.tryAcquireSendSlot(isIdr: true),
        FrameSendDecision.send,
      );
      expect(controller.inFlight, 1);
      expect(controller.isBusy, isTrue);

      // While busy, incoming P-frame is dropped immediately.
      expect(
        controller.tryAcquireSendSlot(isIdr: false),
        FrameSendDecision.dropBusy,
      );
      expect(controller.droppedFrames, 1);
      expect(controller.awaitingIdr, isTrue);

      // Completing the in-flight frame releases the slot and requests IDR once.
      final adj = controller.onSendComplete(const Duration(milliseconds: 40));
      expect(controller.inFlight, 0);
      expect(controller.sentFrames, 1);
      expect(adj, isNotNull);
      expect(adj!.forceIdr, isTrue);
      expect(adj.reason, RateAdjustmentReason.idrRecovery);

      // Non-IDR frames continue to be dropped while awaiting IDR so decoder
      // never receives broken P-frame references.
      expect(
        controller.tryAcquireSendSlot(isIdr: false),
        FrameSendDecision.dropAwaitingIdr,
      );
      expect(controller.droppedFrames, 2);

      // IDR frame is accepted and clears awaitingIdr.
      expect(
        controller.tryAcquireSendSlot(isIdr: true),
        FrameSendDecision.send,
      );
      expect(controller.awaitingIdr, isFalse);
      expect(
        controller.onSendComplete(const Duration(milliseconds: 30)),
        isNull,
      );
    });

    test('steps down on slow send (>600ms) and recovers gradually on smooth delivery', () {
      final controller = ScreenRateController(
        mode: ScreenMode.control,
        path: ScreenLinkPath.direct,
        stepUpSmoothFrames: 5,
      );
      final initial = controller.currentProfile;
      expect(initial.bitrateKbps, 3000);
      expect(initial.fps, 30);

      // Simulate severe congestion (750ms send).
      expect(
        controller.tryAcquireSendSlot(isIdr: true),
        FrameSendDecision.send,
      );
      final down1 = controller.onSendComplete(
        const Duration(milliseconds: 750),
      );
      expect(down1, isNotNull);
      expect(down1!.reason, RateAdjustmentReason.congestion);
      expect(down1.forceIdr, isTrue);
      expect(down1.profile.bitrateKbps, lessThan(initial.bitrateKbps));
      expect(down1.profile.fps, lessThan(initial.fps));

      // Deliver 4 smooth frames -> not yet stepped up (threshold is 5).
      for (var i = 0; i < 4; i++) {
        expect(
          controller.tryAcquireSendSlot(isIdr: i == 0),
          FrameSendDecision.send,
        );
        expect(
          controller.onSendComplete(const Duration(milliseconds: 40)),
          isNull,
        );
      }

      // 5th smooth frame triggers gradual AIMD step-up.
      expect(
        controller.tryAcquireSendSlot(isIdr: false),
        FrameSendDecision.send,
      );
      final up1 = controller.onSendComplete(const Duration(milliseconds: 40));
      expect(up1, isNotNull);
      expect(up1!.reason, RateAdjustmentReason.recovery);
      expect(up1.forceIdr, isFalse);
      expect(up1.profile.bitrateKbps, greaterThan(down1.profile.bitrateKbps));
      expect(up1.profile.fps, greaterThan(down1.profile.fps));

      // Continue smooth frames until fully restored to target ceiling.
      for (var round = 0; round < 5; round++) {
        for (var i = 0; i < 5; i++) {
          expect(
            controller.tryAcquireSendSlot(isIdr: false),
            FrameSendDecision.send,
          );
          controller.onSendComplete(const Duration(milliseconds: 35));
        }
      }
      expect(controller.currentProfile, initial);
    });

    test('clamps step-down to minBitrateKbps and minFps', () {
      final controller = ScreenRateController(
        mode: ScreenMode.preview,
        path: ScreenLinkPath.relay,
        minBitrateKbps: 150,
        minFps: 3,
      );

      for (var i = 0; i < 10; i++) {
        expect(
          controller.tryAcquireSendSlot(isIdr: true),
          FrameSendDecision.send,
        );
        controller.onSendComplete(const Duration(milliseconds: 900));
      }

      expect(controller.currentProfile.bitrateKbps, 150);
      expect(controller.currentProfile.fps, 3);
    });

    test('switches modes, paths, and applies client StreamConfig', () {
      final controller = ScreenRateController(
        mode: ScreenMode.preview,
        path: ScreenLinkPath.lan,
      );
      expect(controller.currentProfile, ScreenStreamProfile.previewLan);

      final toControl = controller.updateMode(ScreenMode.control);
      expect(toControl.forceIdr, isTrue);
      expect(toControl.profile, ScreenStreamProfile.controlLan);

      final toRelay = controller.updatePath(ScreenLinkPath.relay);
      expect(toRelay.forceIdr, isTrue);
      expect(toRelay.profile, ScreenStreamProfile.controlRelay);

      final clientReq = controller.applyClientConfig(
        const ScreenStreamConfig(
          mode: ScreenMode.control,
          maxWidth: 1024,
          maxHeight: 768,
          fps: 20,
          bitrateKbps: 1200,
          forceIdr: true,
        ),
      );
      expect(clientReq.forceIdr, isTrue);
      expect(
        clientReq.profile,
        const ScreenStreamProfile(
          maxWidth: 1024,
          maxHeight: 768,
          fps: 20,
          bitrateKbps: 1200,
        ),
      );

      controller.onAck(lastDecodedSeq: 55, rttMs: 22);
      expect(controller.lastAckedSeq, 55);
      expect(controller.lastRttMs, 22);

      controller.reset();
      expect(controller.inFlight, 0);
      expect(controller.sentFrames, 0);
      expect(controller.droppedFrames, 0);
      expect(controller.lastAckedSeq, isNull);
    });
  });
}
