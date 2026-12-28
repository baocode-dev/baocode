import 'package:bao_screen/bao_screen.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeClock {
  int nowMs = 0;
  int call() => nowMs;
  void advance(int ms) => nowMs += ms;
}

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
      final clock = _FakeClock();
      final controller = ScreenRateController(
        mode: ScreenMode.control,
        path: ScreenLinkPath.direct,
        clockMs: clock.call,
      );

      expect(
        controller.tryAcquireSendSlot(isIdr: true),
        FrameSendDecision.send,
      );
      controller.onFrameSent(1);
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
      controller.onFrameSent(2);
      expect(controller.awaitingIdr, isFalse);
      expect(
        controller.onSendComplete(const Duration(milliseconds: 30)),
        isNull,
      );
    });

    test('fast sendRaw (1ms) with inflating FrameAck RTT steps down without forcing IDR', () {
      final clock = _FakeClock();
      final controller = ScreenRateController(
        mode: ScreenMode.control,
        path: ScreenLinkPath.direct,
        maxInFlightFrames: 2,
        idrSafeInFlight: 1,
        idrCooldown: const Duration(milliseconds: 1500),
        clockMs: clock.call,
      );
      final initial = controller.currentProfile;

      // Baseline healthy frame (RTT = 30ms) enables closed-loop ACK mode.
      expect(
        controller.tryAcquireSendSlot(isIdr: true),
        FrameSendDecision.send,
      );
      controller.onFrameSent(1);
      expect(
        controller.onSendComplete(const Duration(milliseconds: 1)),
        isNull,
      );
      clock.advance(30);
      expect(controller.onAck(lastDecodedSeq: 1), isNull);
      expect(controller.ackModeActive, isTrue);
      expect(controller.minRttMs, 30);
      expect(controller.smoothedRttMs, 30);
      expect(controller.rttInflationMs, 0);

      // Two frames enter the pipe while sendRaw returns in 1ms each.
      expect(
        controller.tryAcquireSendSlot(isIdr: false),
        FrameSendDecision.send,
      );
      controller.onFrameSent(2);
      expect(
        controller.onSendComplete(const Duration(milliseconds: 1)),
        isNull,
      );
      clock.advance(20);
      expect(
        controller.tryAcquireSendSlot(isIdr: false),
        FrameSendDecision.send,
      );
      controller.onFrameSent(3);
      expect(
        controller.onSendComplete(const Duration(milliseconds: 1)),
        isNull,
      );
      expect(controller.inFlightFrames, 2);

      // Third frame hits hard end-to-end cap and is dropped to cap latency.
      expect(
        controller.tryAcquireSendSlot(isIdr: false),
        FrameSendDecision.dropInFlightLimit,
      );
      expect(controller.droppedFrames, 1);
      expect(controller.awaitingIdr, isTrue);

      // Delayed FrameAck arrives (260ms queueing inflation) -> steps down
      // bitrate and fps, and strictly does NOT force an IDR avalanche.
      clock.advance(240);
      final down = controller.onAck(lastDecodedSeq: 2);
      expect(down, isNotNull);
      expect(down!.reason, RateAdjustmentReason.congestion);
      expect(down.forceIdr, isFalse);
      expect(down.profile.bitrateKbps, lessThan(initial.bitrateKbps));
      expect(down.profile.fps, lessThan(initial.fps));
      expect(controller.rttInflationMs, greaterThan(0));
    });

    test('needIdr waits for safe in-flight watermark and cooldown, then emits at lowered bitrate', () {
      final clock = _FakeClock();
      final controller = ScreenRateController(
        mode: ScreenMode.control,
        path: ScreenLinkPath.direct,
        maxInFlightFrames: 3,
        idrSafeInFlight: 1,
        idrCooldown: const Duration(milliseconds: 1500),
        clockMs: clock.call,
      );
      final initialBitrate = controller.currentProfile.bitrateKbps;

      // Establish ACK mode with 30ms RTT baseline.
      controller.tryAcquireSendSlot(isIdr: true);
      controller.onFrameSent(1);
      controller.onSendComplete(const Duration(milliseconds: 1));
      clock.advance(30);
      controller.onAck(lastDecodedSeq: 1);

      // Fill window with 3 unacked frames.
      for (var seq = 2; seq <= 4; seq++) {
        expect(
          controller.tryAcquireSendSlot(isIdr: false),
          FrameSendDecision.send,
        );
        controller.onFrameSent(seq);
        controller.onSendComplete(const Duration(milliseconds: 1));
        clock.advance(10);
      }
      expect(controller.inFlightFrames, 3);

      // Explicit needIdr while inFlightFrames=3 > idrSafeInFlight=1 is deferred.
      expect(controller.requestIdr(), isNull);
      expect(controller.idrRequestPending, isTrue);

      // Recovery-only StreamConfigJson(forceIdr: true) also stays deferred.
      final configResp = controller.applyClientConfig(
        const ScreenStreamConfig(forceIdr: true),
      );
      expect(configResp.forceIdr, isFalse);
      expect(controller.idrRequestPending, isTrue);

      // Congestion step-down happens while draining frame 2.
      clock.advance(200);
      final congested = controller.onAck(lastDecodedSeq: 2, rttMs: 250);
      expect(congested, isNotNull);
      expect(congested!.reason, RateAdjustmentReason.congestion);
      expect(congested.forceIdr, isFalse);
      final loweredBitrate = congested.profile.bitrateKbps;
      expect(loweredBitrate, lessThan(initialBitrate));
      expect(controller.inFlightFrames, 2);

      // Drain frame 3 while still inside the 1.5s post-congestion cooldown ->
      // recovery IDR stays suppressed to avoid a secondary spike.
      clock.advance(450);
      expect(controller.onAck(lastDecodedSeq: 3, rttMs: 35), isNull);
      expect(controller.idrRequestPending, isTrue);

      // Once the 1.5s post-congestion cooldown elapses and inFlightFrames is
      // at a safe watermark, the pending recovery IDR emits once at the
      // lowered bitrate.
      clock.advance(1100);
      final idr1 = controller.onAck(lastDecodedSeq: 4, rttMs: 30);
      expect(idr1, isNotNull);
      expect(idr1!.reason, RateAdjustmentReason.idrRecovery);
      expect(idr1.forceIdr, isTrue);
      expect(idr1.profile.bitrateKbps, loweredBitrate);

      // A second needIdr immediately afterward is blocked by 1.5s cooldown.
      clock.advance(300);
      expect(controller.requestIdr(), isNull);
      expect(controller.idrRequestPending, isTrue);

      // Recovery-only StreamConfigJson preserves lowered bitrate during cooldown.
      final duringCooldown = controller.applyClientConfig(
        const ScreenStreamConfig(forceIdr: true),
      );
      expect(duringCooldown.forceIdr, isFalse);
      expect(duringCooldown.profile.bitrateKbps, loweredBitrate);

      // Once 1.5s cooldown elapses, the deferred single IDR fires at lowered bitrate.
      clock.advance(1250);
      final idr2 = controller.pollPendingIdr();
      expect(idr2, isNotNull);
      expect(idr2!.reason, RateAdjustmentReason.idrRecovery);
      expect(idr2.forceIdr, isTrue);
      expect(idr2.profile.bitrateKbps, loweredBitrate);
    });

    test('steps up smoothly after RTT recovers and stays low', () {
      final clock = _FakeClock();
      final controller = ScreenRateController(
        mode: ScreenMode.control,
        path: ScreenLinkPath.direct,
        stepUpSmoothFrames: 4,
        clockMs: clock.call,
      );
      final initial = controller.currentProfile;

      // Baseline ACK.
      controller.tryAcquireSendSlot(isIdr: true);
      controller.onFrameSent(1);
      controller.onSendComplete(const Duration(milliseconds: 1));
      clock.advance(30);
      controller.onAck(lastDecodedSeq: 1, rttMs: 30);

      // Spike triggers congestion step-down without IDR.
      clock.advance(50);
      controller.tryAcquireSendSlot(isIdr: false);
      controller.onFrameSent(2);
      controller.onSendComplete(const Duration(milliseconds: 1));
      final down = controller.onAck(lastDecodedSeq: 2, rttMs: 260);
      expect(down, isNotNull);
      expect(down!.forceIdr, isFalse);
      expect(down.profile.bitrateKbps, lessThan(initial.bitrateKbps));

      // Send smooth frames until EWMA settles and 4 consecutive smooth ACKs pass.
      RateAdjustment? recovery;
      for (var seq = 3; seq <= 20; seq++) {
        clock.advance(40);
        controller.tryAcquireSendSlot(isIdr: false);
        controller.onFrameSent(seq);
        controller.onSendComplete(const Duration(milliseconds: 1));
        final adj = controller.onAck(lastDecodedSeq: seq, rttMs: 30);
        if (adj?.reason == RateAdjustmentReason.recovery) {
          recovery = adj;
          break;
        }
      }
      expect(recovery, isNotNull);
      expect(recovery!.forceIdr, isFalse);
      expect(
        recovery.profile.bitrateKbps,
        greaterThan(down.profile.bitrateKbps),
      );

      // Continue smooth ACKs until fully restored to preset ceiling.
      for (var seq = 21; seq <= 80; seq++) {
        clock.advance(40);
        controller.tryAcquireSendSlot(isIdr: false);
        controller.onFrameSent(seq);
        controller.onSendComplete(const Duration(milliseconds: 1));
        controller.onAck(lastDecodedSeq: seq, rttMs: 30);
      }
      expect(controller.currentProfile, initial);
    });

    test(
      'triggers congestion step-down on ACK timeout without forcing IDR',
      () {
        final clock = _FakeClock();
        final controller = ScreenRateController(
          mode: ScreenMode.control,
          path: ScreenLinkPath.direct,
          ackTimeout: const Duration(milliseconds: 600),
          clockMs: clock.call,
        );
        final initial = controller.currentProfile;

        // Enable ACK mode.
        controller.tryAcquireSendSlot(isIdr: true);
        controller.onFrameSent(1);
        controller.onSendComplete(const Duration(milliseconds: 1));
        clock.advance(30);
        controller.onAck(lastDecodedSeq: 1, rttMs: 30);

        // Frame 2 leaves the host, then client goes silent.
        controller.tryAcquireSendSlot(isIdr: false);
        controller.onFrameSent(2);
        controller.onSendComplete(const Duration(milliseconds: 1));
        expect(controller.checkAckTimeout(), isNull);

        clock.advance(599);
        expect(controller.checkAckTimeout(), isNull);

        clock.advance(1);
        final timedOut = controller.checkAckTimeout();
        expect(timedOut, isNotNull);
        expect(timedOut!.reason, RateAdjustmentReason.congestion);
        expect(timedOut.forceIdr, isFalse);
        expect(timedOut.profile.bitrateKbps, lessThan(initial.bitrateKbps));
      },
    );

    test('stays compatible with legacy clients that never send FrameAck', () {
      final clock = _FakeClock();
      final controller = ScreenRateController(
        mode: ScreenMode.control,
        path: ScreenLinkPath.direct,
        maxInFlightFrames: 2,
        stepUpSmoothFrames: 2,
        clockMs: clock.call,
      );
      final initial = controller.currentProfile;

      // Multiple fast sendRaw frames without any FrameAck must NOT be dropped
      // by maxInFlightFrames and must NOT time out.
      for (var seq = 1; seq <= 10; seq++) {
        clock.advance(200);
        expect(
          controller.tryAcquireSendSlot(isIdr: seq == 1),
          FrameSendDecision.send,
        );
        controller.onFrameSent(seq);
        expect(
          controller.onSendComplete(const Duration(milliseconds: 1)),
          isNull,
        );
        expect(controller.checkAckTimeout(), isNull);
      }
      expect(controller.ackModeActive, isFalse);
      expect(controller.droppedFrames, 0);

      // A genuinely slow local send still steps down conservatively without IDR.
      expect(
        controller.tryAcquireSendSlot(isIdr: false),
        FrameSendDecision.send,
      );
      controller.onFrameSent(11);
      final slow = controller.onSendComplete(const Duration(milliseconds: 750));
      expect(slow, isNotNull);
      expect(slow!.reason, RateAdjustmentReason.congestion);
      expect(slow.forceIdr, isFalse);
      expect(slow.profile.bitrateKbps, lessThan(initial.bitrateKbps));

      // Subsequent fast 1ms sendRaw returns without FrameAck do NOT falsely ramp
      // bitrate back up.
      for (var seq = 12; seq <= 20; seq++) {
        expect(
          controller.tryAcquireSendSlot(isIdr: false),
          FrameSendDecision.send,
        );
        controller.onFrameSent(seq);
        expect(
          controller.onSendComplete(const Duration(milliseconds: 1)),
          isNull,
        );
      }
      expect(controller.currentProfile, slow.profile);
    });

    test('healthy full pipeline with 0ms RTT inflation does not step down', () {
      final clock = _FakeClock();
      final controller = ScreenRateController(
        mode: ScreenMode.control,
        path: ScreenLinkPath.lan,
        maxInFlightFrames: 2,
        clockMs: clock.call,
      );
      final initial = controller.currentProfile;

      // Keep 2 frames continuously in flight with steady 30ms RTT and no drops.
      controller.tryAcquireSendSlot(isIdr: true);
      controller.onFrameSent(1);
      controller.onSendComplete(const Duration(milliseconds: 1));
      controller.tryAcquireSendSlot(isIdr: false);
      controller.onFrameSent(2);
      controller.onSendComplete(const Duration(milliseconds: 1));

      for (var seq = 1; seq <= 10; seq++) {
        clock.advance(16);
        expect(controller.onAck(lastDecodedSeq: seq, rttMs: 30), isNull);
        expect(
          controller.tryAcquireSendSlot(isIdr: false),
          FrameSendDecision.send,
        );
        controller.onFrameSent(seq + 2);
        controller.onSendComplete(const Duration(milliseconds: 1));
      }
      expect(controller.currentProfile, initial);
      expect(controller.droppedFrames, 0);
    });

    test('idle desktop gap (>ackTimeout) before sending new frame does not false-timeout', () {
      final clock = _FakeClock();
      final controller = ScreenRateController(
        mode: ScreenMode.control,
        path: ScreenLinkPath.direct,
        ackTimeout: const Duration(milliseconds: 600),
        clockMs: clock.call,
      );
      final initial = controller.currentProfile;

      // Baseline healthy frame and ACK at t=30ms.
      controller.tryAcquireSendSlot(isIdr: true);
      controller.onFrameSent(1);
      controller.onSendComplete(const Duration(milliseconds: 1));
      clock.advance(30);
      controller.onAck(lastDecodedSeq: 1, rttMs: 30);

      // Desktop stays idle for 1 second (exceeds 600ms ackTimeout).
      clock.advance(1000);
      expect(controller.checkAckTimeout(), isNull);

      // Resume sending frames -> checkAckTimeout must measure from new frame
      // send time, not the 1s-old lastAckAtMs.
      controller.tryAcquireSendSlot(isIdr: false);
      controller.onFrameSent(2);
      controller.onSendComplete(const Duration(milliseconds: 1));
      clock.advance(16);
      expect(controller.checkAckTimeout(), isNull);
      expect(controller.currentProfile, initial);

      // Subsequent ACK arrives cleanly without triggering false congestion.
      clock.advance(14);
      expect(controller.onAck(lastDecodedSeq: 2), isNull);
      expect(controller.currentProfile, initial);
    });

    test('full window ACK timeout reclaims stale entries and breaks deadlock for recovery IDR', () {
      final clock = _FakeClock();
      final controller = ScreenRateController(
        mode: ScreenMode.control,
        path: ScreenLinkPath.direct,
        maxInFlightFrames: 2,
        idrSafeInFlight: 1,
        ackTimeout: const Duration(milliseconds: 600),
        idrCooldown: const Duration(milliseconds: 1500),
        clockMs: clock.call,
      );
      final initialBitrate = controller.currentProfile.bitrateKbps;

      // Enable ACK mode.
      controller.tryAcquireSendSlot(isIdr: true);
      controller.onFrameSent(1);
      controller.onSendComplete(const Duration(milliseconds: 1));
      clock.advance(30);
      controller.onAck(lastDecodedSeq: 1, rttMs: 30);

      // Fill window with 2 frames; client stalls and sends no ACKs.
      controller.tryAcquireSendSlot(isIdr: false);
      controller.onFrameSent(2);
      controller.onSendComplete(const Duration(milliseconds: 1));
      clock.advance(16);
      controller.tryAcquireSendSlot(isIdr: false);
      controller.onFrameSent(3);
      controller.onSendComplete(const Duration(milliseconds: 1));
      expect(controller.inFlightFrames, 2);

      // Frame 4 is dropped while window is full.
      expect(
        controller.tryAcquireSendSlot(isIdr: false),
        FrameSendDecision.dropInFlightLimit,
      );

      // Timeout fires -> steps down without IDR and reclaims stale entries.
      clock.advance(600);
      final timedOut = controller.checkAckTimeout();
      expect(timedOut, isNotNull);
      expect(timedOut!.reason, RateAdjustmentReason.congestion);
      expect(timedOut.forceIdr, isFalse);
      final loweredBitrate = timedOut.profile.bitrateKbps;
      expect(loweredBitrate, lessThan(initialBitrate));
      expect(controller.inFlightFrames, 0);

      // Still suppressed inside 1.5s post-congestion cooldown.
      clock.advance(500);
      expect(controller.pollPendingIdr(), isNull);

      // Once cooldown elapses, recovery IDR emits at lowered bitrate and is
      // accepted immediately by tryAcquireSendSlot.
      clock.advance(1050);
      final recovery = controller.pollPendingIdr();
      expect(recovery, isNotNull);
      expect(recovery!.reason, RateAdjustmentReason.idrRecovery);
      expect(recovery.forceIdr, isTrue);
      expect(recovery.profile.bitrateKbps, loweredBitrate);
      expect(
        controller.tryAcquireSendSlot(isIdr: true),
        FrameSendDecision.send,
      );
    });

    test('mode or dimension reconfigure clears stale in-flight window so IDR is not self-dropped', () {
      final clock = _FakeClock();
      final controller = ScreenRateController(
        mode: ScreenMode.preview,
        path: ScreenLinkPath.direct,
        maxInFlightFrames: 2,
        clockMs: clock.call,
      );

      controller.tryAcquireSendSlot(isIdr: true);
      controller.onFrameSent(1);
      controller.onSendComplete(const Duration(milliseconds: 1));
      clock.advance(20);
      controller.onAck(lastDecodedSeq: 1, rttMs: 20);

      // Saturate window at maxInFlightFrames = 2.
      controller.tryAcquireSendSlot(isIdr: false);
      controller.onFrameSent(2);
      controller.onSendComplete(const Duration(milliseconds: 1));
      controller.tryAcquireSendSlot(isIdr: false);
      controller.onFrameSent(3);
      controller.onSendComplete(const Duration(milliseconds: 1));
      expect(controller.inFlightFrames, 2);

      // Switching mode clears stale window so the reconfigure IDR sends.
      final reconfig = controller.updateMode(ScreenMode.control);
      expect(reconfig.forceIdr, isTrue);
      expect(controller.inFlightFrames, 0);
      expect(
        controller.tryAcquireSendSlot(isIdr: true),
        FrameSendDecision.send,
      );
      controller.onFrameSent(4);
      controller.onSendComplete(const Duration(milliseconds: 1));

      // Redundant same-mode forceIdr during congestion stays gated and
      // preserves lowered bitrate (legacy client compatibility).
      clock.advance(40);
      controller.tryAcquireSendSlot(isIdr: false);
      controller.onFrameSent(5);
      controller.onSendComplete(const Duration(milliseconds: 1));
      final down = controller.onAck(lastDecodedSeq: 5, rttMs: 260);
      expect(down, isNotNull);
      final lowered = down!.profile.bitrateKbps;

      final redundantMode = controller.applyClientConfig(
        const ScreenStreamConfig(mode: ScreenMode.control, forceIdr: true),
      );
      expect(redundantMode.forceIdr, isFalse);
      expect(redundantMode.profile.bitrateKbps, lowered);
    });

    test('clamps step-down to minBitrateKbps and minFps', () {
      final clock = _FakeClock();
      final controller = ScreenRateController(
        mode: ScreenMode.preview,
        path: ScreenLinkPath.relay,
        minBitrateKbps: 150,
        minFps: 3,
        stepDownCooldown: const Duration(milliseconds: 200),
        clockMs: clock.call,
      );

      for (var i = 0; i < 10; i++) {
        clock.advance(250);
        expect(
          controller.tryAcquireSendSlot(isIdr: true),
          FrameSendDecision.send,
        );
        controller.onFrameSent(i + 1);
        final adj = controller.onSendComplete(
          const Duration(milliseconds: 900),
        );
        expect(adj?.forceIdr ?? false, isFalse);
      }

      expect(controller.currentProfile.bitrateKbps, 150);
      expect(controller.currentProfile.fps, 3);
    });

    test('switches modes, paths, and applies client StreamConfig', () {
      final clock = _FakeClock();
      final controller = ScreenRateController(
        mode: ScreenMode.preview,
        path: ScreenLinkPath.lan,
        clockMs: clock.call,
      );
      expect(controller.currentProfile, ScreenStreamProfile.previewLan);

      final toControl = controller.updateMode(ScreenMode.control);
      expect(toControl.forceIdr, isTrue);
      expect(toControl.profile, ScreenStreamProfile.controlLan);

      controller.onAck(lastDecodedSeq: 55, rttMs: 22);
      expect(controller.lastAckedSeq, 55);
      expect(controller.lastRttMs, 22);
      expect(controller.minRttMs, 22);

      final toRelay = controller.updatePath(ScreenLinkPath.relay);
      expect(toRelay.forceIdr, isTrue);
      expect(toRelay.profile, ScreenStreamProfile.controlRelay);
      // Route switch resets RTT baseline for the new network path.
      expect(controller.minRttMs, isNull);
      expect(controller.smoothedRttMs, isNull);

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

      controller.reset();
      expect(controller.inFlight, 0);
      expect(controller.sentFrames, 0);
      expect(controller.droppedFrames, 0);
      expect(controller.lastAckedSeq, isNull);
      expect(controller.ackModeActive, isFalse);
    });
  });
}
