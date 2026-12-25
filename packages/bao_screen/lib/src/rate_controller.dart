import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'models.dart';

/// Decision returned by [ScreenRateController.tryAcquireSendSlot] before a
/// frame is transmitted over the link channel.
enum FrameSendDecision {
  /// Send slot acquired; caller must invoke `onSendComplete` or `onSendFailed`.
  send,

  /// Previous frame is still in flight; drop this frame to prevent queueing.
  dropBusy,

  /// A previous frame was dropped and the decoder reference chain is broken;
  /// drop non-IDR frames until a fresh IDR keyframe arrives.
  dropAwaitingIdr,
}

/// Reason a [RateAdjustment] was produced by [ScreenRateController].
enum RateAdjustmentReason {
  /// Network send took longer than the congestion threshold (AIMD step-down).
  congestion,

  /// Sustained smooth delivery allowed stepping back toward target quality.
  recovery,

  /// A frame was dropped and an IDR keyframe is needed to restore clean video.
  idrRecovery,

  /// Operating mode, network path, or client stream configuration changed.
  reconfigure,
}

/// Action the host capture pipeline should apply to the native encoder.
@immutable
class RateAdjustment {
  const RateAdjustment({
    required this.profile,
    required this.forceIdr,
    required this.reason,
  });

  final ScreenStreamProfile profile;
  final bool forceIdr;
  final RateAdjustmentReason reason;

  @override
  bool operator ==(Object other) =>
      other is RateAdjustment &&
      other.profile == profile &&
      other.forceIdr == forceIdr &&
      other.reason == reason;

  @override
  int get hashCode => Object.hash(profile, forceIdr, reason);

  @override
  String toString() =>
      'RateAdjustment($profile, forceIdr: $forceIdr, reason: ${reason.name})';
}

/// Demand-driven backpressure gate and AIMD bitrate/fps controller.
///
/// Enforces a strict in-flight frame budget (`maxInFlight = 1`) so encoded
/// H.264 frames never pile up behind a slow QUIC stream. When congestion is
/// detected (`sendDuration > slowSendThreshold`), bitrate and fps step down
/// multiplicatively and an IDR keyframe is requested on recovery. Smooth
/// delivery gradually steps bitrate and fps back up toward the mode/path
/// preset ceiling.
class ScreenRateController {
  ScreenRateController({
    ScreenMode mode = ScreenMode.preview,
    ScreenLinkPath path = ScreenLinkPath.relay,
    this.maxInFlight = 1,
    this.slowSendThreshold = const Duration(milliseconds: 600),
    this.smoothSendThreshold = const Duration(milliseconds: 120),
    this.stepUpSmoothFrames = 15,
    this.minBitrateKbps = 150,
    this.minFps = 3,
  }) : assert(maxInFlight >= 1),
       assert(stepUpSmoothFrames >= 1),
       _mode = mode,
       _path = path,
       _targetProfile = ScreenStreamProfile.preset(mode, path),
       _currentProfile = ScreenStreamProfile.preset(mode, path);

  /// Maximum number of frames permitted to be in flight concurrently.
  final int maxInFlight;

  /// Send duration above which the link is considered congested.
  final Duration slowSendThreshold;

  /// Send duration at or below which delivery counts toward AIMD recovery.
  final Duration smoothSendThreshold;

  /// Consecutive smooth deliveries required before stepping bitrate/fps up.
  final int stepUpSmoothFrames;

  /// Absolute floor for adaptive bitrate step-downs.
  final int minBitrateKbps;

  /// Absolute floor for adaptive fps step-downs.
  final int minFps;

  ScreenMode _mode;
  ScreenLinkPath _path;
  ScreenStreamProfile _targetProfile;
  ScreenStreamProfile _currentProfile;
  ScreenStreamConfig? _clientOverride;

  int _inFlight = 0;
  int _sentFrames = 0;
  int _droppedFrames = 0;
  int _smoothStreak = 0;
  bool _awaitingIdr = false;
  bool _idrRequestPending = false;
  bool _idrRequestedSinceDrop = false;
  int? _lastAckedSeq;
  int? _lastRttMs;

  ScreenMode get mode => _mode;
  ScreenLinkPath get path => _path;
  ScreenStreamProfile get targetProfile => _targetProfile;
  ScreenStreamProfile get currentProfile => _currentProfile;
  int get inFlight => _inFlight;
  bool get isBusy => _inFlight >= maxInFlight;
  int get sentFrames => _sentFrames;
  int get droppedFrames => _droppedFrames;
  bool get awaitingIdr => _awaitingIdr;
  int? get lastAckedSeq => _lastAckedSeq;
  int? get lastRttMs => _lastRttMs;

  /// Checks whether an incoming frame can enter the send pipeline.
  ///
  /// When [FrameSendDecision.send] is returned, the caller owns one in-flight
  /// slot and MUST eventually call [onSendComplete] or [onSendFailed].
  FrameSendDecision tryAcquireSendSlot({required bool isIdr}) {
    if (_inFlight >= maxInFlight) {
      _droppedFrames++;
      _markDrop();
      return FrameSendDecision.dropBusy;
    }
    if (_awaitingIdr && !isIdr) {
      _droppedFrames++;
      return FrameSendDecision.dropAwaitingIdr;
    }
    _inFlight++;
    if (isIdr) {
      _awaitingIdr = false;
      _idrRequestPending = false;
      _idrRequestedSinceDrop = false;
    }
    return FrameSendDecision.send;
  }

  /// Records completion of an in-flight frame send and returns a
  /// [RateAdjustment] if the encoder should reconfigure or emit an IDR frame.
  RateAdjustment? onSendComplete(Duration sendDuration) {
    if (_inFlight > 0) {
      _inFlight--;
    }
    _sentFrames++;

    if (sendDuration > slowSendThreshold) {
      _smoothStreak = 0;
      _stepDown();
      _awaitingIdr = true;
      _idrRequestPending = false;
      _idrRequestedSinceDrop = true;
      return RateAdjustment(
        profile: _currentProfile,
        forceIdr: true,
        reason: RateAdjustmentReason.congestion,
      );
    }

    if (_idrRequestPending) {
      _idrRequestPending = false;
      _idrRequestedSinceDrop = true;
      return RateAdjustment(
        profile: _currentProfile,
        forceIdr: true,
        reason: RateAdjustmentReason.idrRecovery,
      );
    }

    if (sendDuration <= smoothSendThreshold) {
      if (_currentProfile != _targetProfile) {
        _smoothStreak++;
        if (_smoothStreak >= stepUpSmoothFrames) {
          _smoothStreak = 0;
          _stepUp();
          return RateAdjustment(
            profile: _currentProfile,
            forceIdr: false,
            reason: RateAdjustmentReason.recovery,
          );
        }
      }
    } else {
      // Moderate latency: neither congesting nor smooth enough to step up.
      _smoothStreak = 0;
    }

    return null;
  }

  /// Releases the in-flight slot after a failed send and schedules IDR recovery.
  void onSendFailed() {
    if (_inFlight > 0) {
      _inFlight--;
    }
    _smoothStreak = 0;
    _markDrop();
  }

  /// Records a client `0x12 FrameAck` for telemetry/stats.
  void onAck({required int lastDecodedSeq, int? rttMs}) {
    _lastAckedSeq = lastDecodedSeq;
    if (rttMs != null && rttMs >= 0) {
      _lastRttMs = rttMs;
    }
  }

  /// Switches between `preview` and `control` modes and returns the new encoder
  /// adjustment (requesting an IDR keyframe for seamless resolution switch).
  RateAdjustment updateMode(ScreenMode mode) {
    _mode = mode;
    _clientOverride = null;
    return _recomputeTarget(forceIdr: true);
  }

  /// Updates the active network path (`lan` / `direct` / `relay`) and adapts
  /// the target and current encoder profiles.
  RateAdjustment updatePath(ScreenLinkPath path) {
    final previousTarget = _targetProfile;
    _path = path;
    final dimensionsChanged =
        _effectiveTarget().maxWidth != previousTarget.maxWidth ||
        _effectiveTarget().maxHeight != previousTarget.maxHeight;
    return _recomputeTarget(forceIdr: dimensionsChanged);
  }

  /// Applies a client `0x11 StreamConfigJson` request, honoring optional
  /// mode changes and capping dimensions/fps/bitrate to safe bounds.
  RateAdjustment applyClientConfig(ScreenStreamConfig config) {
    if (config.mode != null) {
      _mode = config.mode!;
    }
    _clientOverride = config;
    return _recomputeTarget(forceIdr: config.forceIdr || config.mode != null);
  }

  /// Resets in-flight and delivery counters while preserving mode and path.
  void reset() {
    _inFlight = 0;
    _sentFrames = 0;
    _droppedFrames = 0;
    _smoothStreak = 0;
    _awaitingIdr = false;
    _idrRequestPending = false;
    _idrRequestedSinceDrop = false;
    _lastAckedSeq = null;
    _lastRttMs = null;
    _currentProfile = _targetProfile;
  }

  void _markDrop() {
    _awaitingIdr = true;
    if (!_idrRequestedSinceDrop) {
      _idrRequestPending = true;
    }
  }

  void _stepDown() {
    final nextBitrate = math.max(
      minBitrateKbps,
      (_currentProfile.bitrateKbps * 0.7).round(),
    );
    final nextFps = math.max(minFps, (_currentProfile.fps * 0.75).floor());
    _currentProfile = _currentProfile.copyWith(
      bitrateKbps: math.min(nextBitrate, _targetProfile.bitrateKbps),
      fps: math.min(nextFps, _targetProfile.fps),
    );
  }

  void _stepUp() {
    final bitrateDelta = math.max(
      100,
      (_targetProfile.bitrateKbps * 0.15).round(),
    );
    final nextBitrate = math.min(
      _targetProfile.bitrateKbps,
      _currentProfile.bitrateKbps + bitrateDelta,
    );
    final fpsDelta = math.max(1, (_targetProfile.fps * 0.2).ceil());
    final nextFps = math.min(
      _targetProfile.fps,
      _currentProfile.fps + fpsDelta,
    );
    _currentProfile = _currentProfile.copyWith(
      maxWidth: _targetProfile.maxWidth,
      maxHeight: _targetProfile.maxHeight,
      bitrateKbps: nextBitrate,
      fps: nextFps,
    );
  }

  ScreenStreamProfile _effectiveTarget() {
    final base = ScreenStreamProfile.preset(_mode, _path);
    final override = _clientOverride;
    if (override == null) return base;
    return ScreenStreamProfile(
      maxWidth: _clampPositive(override.maxWidth, base.maxWidth, 320, 3840),
      maxHeight: _clampPositive(override.maxHeight, base.maxHeight, 240, 2160),
      fps: _clampPositive(override.fps, base.fps, minFps, 60),
      bitrateKbps: _clampPositive(
        override.bitrateKbps,
        base.bitrateKbps,
        minBitrateKbps,
        12000,
      ),
    );
  }

  RateAdjustment _recomputeTarget({required bool forceIdr}) {
    _targetProfile = _effectiveTarget();
    _currentProfile = _targetProfile;
    _smoothStreak = 0;
    if (forceIdr) {
      _awaitingIdr = false;
      _idrRequestPending = false;
      _idrRequestedSinceDrop = true;
    }
    return RateAdjustment(
      profile: _currentProfile,
      forceIdr: forceIdr,
      reason: RateAdjustmentReason.reconfigure,
    );
  }

  static int _clampPositive(int? value, int fallback, int min, int max) {
    if (value == null || value <= 0) return fallback;
    if (value < min) return min;
    if (value > max) return max;
    return value;
  }
}
