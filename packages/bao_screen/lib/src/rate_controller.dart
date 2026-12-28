import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'models.dart';

/// Decision returned by [ScreenRateController.tryAcquireSendSlot] before a
/// frame is transmitted over the link channel.
enum FrameSendDecision {
  /// Send slot acquired; caller must invoke `onSendComplete` or `onSendFailed`.
  send,

  /// Local transport send call is still pending; drop this frame to prevent
  /// queueing inside the Dart/native bridge.
  dropBusy,

  /// End-to-end unacknowledged frame window reached `maxInFlightFrames`; drop
  /// this frame to bound queueing latency.
  dropInFlightLimit,

  /// A previous frame was dropped or the client requested a keyframe, so the
  /// decoder reference chain is broken; drop non-IDR frames until a fresh IDR
  /// arrives.
  dropAwaitingIdr,
}

/// Reason a [RateAdjustment] was produced by [ScreenRateController].
enum RateAdjustmentReason {
  /// End-to-end RTT inflation, ACK timeout, in-flight drop pressure, or slow
  /// local send triggered an AIMD step-down (never forces an IDR spike).
  congestion,

  /// Sustained low queueing delay allowed stepping back toward target quality.
  recovery,

  /// Reference chain recovery IDR requested once in-flight pressure drained to
  /// a safe watermark and backoff cooldown elapsed.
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

/// Closed-loop `FrameAck`-driven rate controller and backpressure gate.
///
/// Tracks two separate quantities:
/// - Local transport send concurrency (`maxInFlight`), preventing pile-up in
///   the Dart-to-native send queue.
/// - End-to-end unacknowledged frames (`inFlightFrames`, derived from sent
///   sequence numbers and cumulative `0x12 FrameAck` packets) plus RTT queueing
///   inflation (`smoothedRttMs - minRttMs`) and ACK stalls.
///
/// Congestion steps bitrate and fps down multiplicatively **without** forcing
/// an IDR keyframe (avoiding IDR avalanche on weak links). Recovery IDRs are
/// emitted only when the reference chain is broken or the client sends an
/// explicit `needIdr`, and only after `inFlightFrames` drains to
/// `idrSafeInFlight` and `idrCooldown` has elapsed, encoded at the lowered
/// target bitrate.
///
/// For legacy clients that never send `FrameAck`, end-to-end window capping,
/// ACK timeouts, and fast-`sendRaw` ramp-ups stay disabled so old clients are
/// not falsely stalled or inflated.
class ScreenRateController {
  ScreenRateController({
    ScreenMode mode = ScreenMode.preview,
    ScreenLinkPath path = ScreenLinkPath.relay,
    this.maxInFlight = 1,
    this.maxInFlightFrames = 2,
    this.idrSafeInFlight = 1,
    this.slowSendThreshold = const Duration(milliseconds: 600),
    this.congestionRttInflationThreshold = const Duration(milliseconds: 80),
    this.smoothRttInflationThreshold = const Duration(milliseconds: 25),
    this.ackTimeout = const Duration(milliseconds: 600),
    this.maxAdaptiveAckTimeout = const Duration(milliseconds: 2500),
    this.stepDownCooldown = const Duration(milliseconds: 400),
    this.idrCooldown = const Duration(milliseconds: 1500),
    this.minRttWindow = const Duration(seconds: 30),
    this.rttSmoothingAlpha = 0.25,
    this.stepUpSmoothFrames = 15,
    this.minBitrateKbps = 150,
    this.minFps = 3,
    int Function()? clockMs,
  }) : assert(maxInFlight >= 1),
       assert(maxInFlightFrames >= 1),
       assert(idrSafeInFlight >= 0),
       assert(stepUpSmoothFrames >= 1),
       assert(rttSmoothingAlpha > 0 && rttSmoothingAlpha <= 1),
       _mode = mode,
       _path = path,
       _targetProfile = ScreenStreamProfile.preset(mode, path),
       _currentProfile = ScreenStreamProfile.preset(mode, path),
       _clockMs = clockMs ?? _defaultClockMs();

  /// Maximum concurrent unfinished `sendRaw()` calls.
  final int maxInFlight;

  /// Hard cap on end-to-end unacknowledged frames once `FrameAck` is active.
  final int maxInFlightFrames;

  /// Maximum `inFlightFrames` allowed when emitting a recovery IDR keyframe.
  final int idrSafeInFlight;

  /// Fallback local send duration above which a send is treated as congested.
  final Duration slowSendThreshold;

  /// Queueing delay (`smoothedRtt - minRtt`) at or above which AIMD steps down.
  final Duration congestionRttInflationThreshold;

  /// Queueing delay at or below which ACK delivery counts toward recovery.
  final Duration smoothRttInflationThreshold;

  /// Base silence interval after which unacknowledged frames trigger step-down.
  final Duration ackTimeout;

  /// Upper bound for adaptive ACK timeout on high-RTT stable links.
  final Duration maxAdaptiveAckTimeout;

  /// Minimum interval between consecutive multiplicative step-downs.
  final Duration stepDownCooldown;

  /// Minimum backoff interval between consecutive recovery IDR requests (and
  /// after a congestion step-down for automatic drop-triggered IDRs).
  final Duration idrCooldown;

  /// Periodic window for refreshing the baseline `minRttMs` estimate.
  final Duration minRttWindow;

  /// EWMA smoothing factor for `smoothedRttMs`.
  final double rttSmoothingAlpha;

  /// Consecutive smooth ACK deliveries required before stepping bitrate/fps up.
  final int stepUpSmoothFrames;

  /// Absolute floor for adaptive bitrate step-downs.
  final int minBitrateKbps;

  /// Absolute floor for adaptive fps step-downs.
  final int minFps;

  static int Function() _defaultClockMs() {
    final watch = Stopwatch()..start();
    return () => watch.elapsedMilliseconds;
  }

  final int Function() _clockMs;

  ScreenMode _mode;
  ScreenLinkPath _path;
  ScreenStreamProfile _targetProfile;
  ScreenStreamProfile _currentProfile;
  ScreenStreamConfig? _clientOverride;

  int _sendInFlight = 0;
  int _sentFrames = 0;
  int _droppedFrames = 0;
  int _droppedSinceLastAck = 0;
  int _smoothStreak = 0;
  bool _awaitingIdr = false;
  bool _idrRequestPending = false;
  bool _idrRequestedSinceDrop = false;

  bool _ackObserved = false;
  int _lastSentSeq = 0;
  int? _lastAckedSeq;
  int? _lastAckAtMs;
  int? _lastRttMs;
  int? _minRttMs;
  int? _lastMinRttResetAtMs;
  double? _smoothedRttMs;
  double _rttInflationMs = 0;
  int? _lastCongestionAtMs;
  int? _lastIdrRequestAtMs;

  /// Unacknowledged frame sequence numbers mapped to local monotonic send time
  /// (milliseconds). Entries are pruned cumulatively on `FrameAck` or removed
  /// if a local send fails before leaving the host.
  final Map<int, int> _inFlightAckTimestampsMs = {};

  ScreenMode get mode => _mode;
  ScreenLinkPath get path => _path;
  ScreenStreamProfile get targetProfile => _targetProfile;
  ScreenStreamProfile get currentProfile => _currentProfile;

  /// Number of unfinished local `sendRaw()` calls.
  int get inFlight => _sendInFlight;

  /// True while local `sendRaw()` slots are saturated.
  bool get isBusy => _sendInFlight >= maxInFlight;

  /// Whether at least one `0x12 FrameAck` has been received from the client.
  bool get ackModeActive => _ackObserved;

  /// True end-to-end unacknowledged frames when `FrameAck` is active, or local
  /// unfinished `sendRaw()` calls for legacy clients that do not emit ACKs.
  int get inFlightFrames =>
      _ackObserved ? _inFlightAckTimestampsMs.length : _sendInFlight;

  int get sentFrames => _sentFrames;
  int get droppedFrames => _droppedFrames;
  bool get awaitingIdr => _awaitingIdr;
  bool get idrRequestPending => _idrRequestPending;
  int get lastSentSeq => _lastSentSeq;
  int? get lastAckedSeq => _lastAckedSeq;
  int? get lastRttMs => _lastRttMs;
  int? get minRttMs => _minRttMs;
  double? get smoothedRttMs => _smoothedRttMs;
  double get rttInflationMs => _rttInflationMs;

  /// Checks whether an incoming frame can enter the send pipeline.
  ///
  /// When [FrameSendDecision.send] is returned, the caller owns one local send
  /// slot and MUST eventually call [onSendComplete] or [onSendFailed]. Callers
  /// should also call [onFrameSent] with the assigned wire sequence number.
  FrameSendDecision tryAcquireSendSlot({required bool isIdr}) {
    if (_sendInFlight >= maxInFlight) {
      _droppedFrames++;
      _droppedSinceLastAck++;
      _markDrop();
      return FrameSendDecision.dropBusy;
    }
    if (_ackObserved && _inFlightAckTimestampsMs.length >= maxInFlightFrames) {
      _droppedFrames++;
      _droppedSinceLastAck++;
      _markDrop();
      return FrameSendDecision.dropInFlightLimit;
    }
    if (_awaitingIdr && !isIdr) {
      _droppedFrames++;
      return FrameSendDecision.dropAwaitingIdr;
    }
    _sendInFlight++;
    if (isIdr) {
      _awaitingIdr = false;
      _idrRequestPending = false;
      _idrRequestedSinceDrop = false;
    }
    return FrameSendDecision.send;
  }

  /// Records the wire sequence number of a frame that acquired a send slot.
  void onFrameSent(int seq) {
    final nowMs = _clockMs();
    if (seq > _lastSentSeq) {
      _lastSentSeq = seq;
    }
    _inFlightAckTimestampsMs[seq] = nowMs;
    if (_inFlightAckTimestampsMs.length > 128) {
      _inFlightAckTimestampsMs.remove(_inFlightAckTimestampsMs.keys.first);
    }
  }

  /// Records completion of a local `sendRaw()` call.
  ///
  /// Fast `sendRaw()` completion never triggers an AIMD step-up on its own,
  /// because returning from the native send queue only proves enqueueing.
  /// Only a genuinely stalled local send (> [slowSendThreshold]) triggers a
  /// conservative step-down without forcing an IDR keyframe.
  RateAdjustment? onSendComplete(Duration sendDuration) {
    if (_sendInFlight > 0) {
      _sendInFlight--;
    }
    _sentFrames++;

    final nowMs = _clockMs();
    if (sendDuration > slowSendThreshold) {
      _smoothStreak = 0;
      if (_canStepDown(nowMs)) {
        _lastCongestionAtMs = nowMs;
        _stepDown();
        return RateAdjustment(
          profile: _currentProfile,
          forceIdr: false,
          reason: RateAdjustmentReason.congestion,
        );
      }
      return null;
    }

    return pollPendingIdr();
  }

  /// Releases the local send slot after a failed send, removes [seq] from the
  /// end-to-end in-flight map if provided, and schedules a gated recovery IDR.
  void onSendFailed({int? seq}) {
    if (_sendInFlight > 0) {
      _sendInFlight--;
    }
    if (seq != null) {
      _inFlightAckTimestampsMs.remove(seq);
    }
    _smoothStreak = 0;
    _markDrop();
  }

  /// Records a client `0x12 FrameAck` packet and runs closed-loop AIMD control.
  ///
  /// If [rttMs] is omitted, RTT is derived from the timestamp recorded by
  /// [onFrameSent] for [lastDecodedSeq]. Setting [needIdr] schedules a
  /// cooldown- and watermark-gated recovery IDR at the current lowered bitrate.
  RateAdjustment? onAck({
    required int lastDecodedSeq,
    int? rttMs,
    bool needIdr = false,
  }) {
    final nowMs = _clockMs();
    final isStale = _lastAckedSeq != null && lastDecodedSeq < _lastAckedSeq!;
    if (isStale) {
      if (needIdr) {
        return requestIdr();
      }
      return null;
    }

    final isFreshProgress =
        _lastAckedSeq == null || lastDecodedSeq > _lastAckedSeq!;
    _ackObserved = true;
    _lastAckAtMs = nowMs;

    int? sentAtMs;
    if (isFreshProgress) {
      _lastAckedSeq = lastDecodedSeq;
      sentAtMs = _inFlightAckTimestampsMs.remove(lastDecodedSeq);
      _inFlightAckTimestampsMs.removeWhere((seq, _) => seq <= lastDecodedSeq);
    }

    int? sampleRttMs;
    if (rttMs != null &&
        rttMs >= 0 &&
        (isFreshProgress || _lastRttMs == null)) {
      sampleRttMs = rttMs;
    } else if (isFreshProgress && sentAtMs != null) {
      sampleRttMs = (nowMs - sentAtMs).clamp(0, 60000);
    }

    if (sampleRttMs != null) {
      _updateRttMetrics(sampleRttMs, nowMs);
    }

    final hadDrops = _droppedSinceLastAck > 0;
    if (isFreshProgress) {
      _droppedSinceLastAck = 0;
    }

    final inflationThreshold = congestionRttInflationThreshold.inMilliseconds;
    final sampleSpike =
        sampleRttMs != null &&
        _minRttMs != null &&
        (sampleRttMs - _minRttMs!) >= inflationThreshold * 1.5;
    final inflationCongested = _rttInflationMs >= inflationThreshold;
    final congested =
        isFreshProgress && (inflationCongested || sampleSpike || hadDrops);

    if (congested) {
      _smoothStreak = 0;
      if (needIdr) {
        _markDrop(forcePending: true);
      }
      if (_canStepDown(nowMs)) {
        _lastCongestionAtMs = nowMs;
        _stepDown();
        return RateAdjustment(
          profile: _currentProfile,
          forceIdr: false,
          reason: RateAdjustmentReason.congestion,
        );
      }
      return null;
    }

    if (needIdr) {
      final adj = requestIdr();
      if (adj != null) return adj;
    } else {
      final pending = pollPendingIdr();
      if (pending != null) return pending;
    }

    if (isFreshProgress && sampleRttMs != null) {
      final isSmooth =
          _rttInflationMs <= smoothRttInflationThreshold.inMilliseconds &&
          !hadDrops;
      if (isSmooth) {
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
        // Moderate queueing delay: neither congesting nor smooth enough to rise.
        _smoothStreak = 0;
      }
    }

    return null;
  }

  /// Checks whether unacknowledged frames have stalled past the adaptive ACK
  /// timeout. Always returns `null` for legacy clients that never sent an ACK.
  RateAdjustment? checkAckTimeout() {
    if (!_ackObserved || _inFlightAckTimestampsMs.isEmpty) {
      return null;
    }
    final lastAckAtMs = _lastAckAtMs;
    if (lastAckAtMs == null) {
      return null;
    }
    final nowMs = _clockMs();
    final timeoutMs = _adaptiveAckTimeoutMs();
    if (nowMs - lastAckAtMs < timeoutMs) {
      return null;
    }
    _smoothStreak = 0;
    if (!_canStepDown(nowMs)) {
      return null;
    }
    _lastCongestionAtMs = nowMs;
    _stepDown();
    return RateAdjustment(
      profile: _currentProfile,
      forceIdr: false,
      reason: RateAdjustmentReason.congestion,
    );
  }

  /// Registers an explicit client `needIdr` recovery request.
  ///
  /// Returns an [RateAdjustment] with `forceIdr: true` (at the current lowered
  /// bitrate) only when local sends are idle, `inFlightFrames` is at or below
  /// [idrSafeInFlight], and [idrCooldown] has elapsed since the previous
  /// recovery IDR request. Otherwise the request remains pending until safe.
  RateAdjustment? requestIdr() {
    _markDrop(forcePending: true);
    return _tryEmitRecoveryIdr(allowDuringPostCongestionCooldown: true);
  }

  /// Emits a deferred recovery IDR if one is pending and conditions are safe.
  RateAdjustment? pollPendingIdr() {
    return _tryEmitRecoveryIdr(allowDuringPostCongestionCooldown: false);
  }

  /// Switches between `preview` and `control` modes and returns the new encoder
  /// adjustment (requesting an IDR keyframe for seamless resolution switch).
  RateAdjustment updateMode(ScreenMode mode) {
    _mode = mode;
    _clientOverride = null;
    return _recomputeTarget(forceIdr: true, resetCurrent: true);
  }

  /// Updates the active network path (`lan` / `direct` / `relay`), resets the
  /// RTT baseline for the new route, and adapts the target encoder profile.
  RateAdjustment updatePath(ScreenLinkPath path) {
    final previousTarget = _targetProfile;
    _path = path;
    _resetRttBaseline();
    final dimensionsChanged =
        _effectiveTarget().maxWidth != previousTarget.maxWidth ||
        _effectiveTarget().maxHeight != previousTarget.maxHeight;
    return _recomputeTarget(forceIdr: dimensionsChanged, resetCurrent: true);
  }

  /// Applies a client `0x11 StreamConfigJson` request.
  ///
  /// Recovery-only requests (`needIdr: true` with no mode or profile change)
  /// preserve any active congestion step-down and obey the IDR cooldown and
  /// safe in-flight watermark.
  RateAdjustment applyClientConfig(ScreenStreamConfig config) {
    final modeChanged = config.mode != null;
    if (config.needIdr && !modeChanged && !config.hasProfileOverride) {
      final recovery = requestIdr();
      return recovery ??
          RateAdjustment(
            profile: _currentProfile,
            forceIdr: false,
            reason: RateAdjustmentReason.reconfigure,
          );
    }

    if (modeChanged) {
      _mode = config.mode!;
    }
    if (config.hasProfileOverride || modeChanged) {
      _clientOverride = config;
    }

    final previousTarget = _targetProfile;
    final nextTarget = _effectiveTarget();
    final dimensionsChanged =
        nextTarget.maxWidth != previousTarget.maxWidth ||
        nextTarget.maxHeight != previousTarget.maxHeight;
    final resetCurrent = modeChanged || dimensionsChanged;

    final immediateIdr = modeChanged || dimensionsChanged || config.forceIdr;
    if (immediateIdr) {
      return _recomputeTarget(forceIdr: true, resetCurrent: resetCurrent);
    }

    _targetProfile = nextTarget;
    if (resetCurrent) {
      _currentProfile = nextTarget;
    } else {
      _currentProfile = _currentProfile.copyWith(
        maxWidth: math.min(_currentProfile.maxWidth, nextTarget.maxWidth),
        maxHeight: math.min(_currentProfile.maxHeight, nextTarget.maxHeight),
        fps: math.min(_currentProfile.fps, nextTarget.fps),
        bitrateKbps: math.min(
          _currentProfile.bitrateKbps,
          nextTarget.bitrateKbps,
        ),
      );
    }
    _smoothStreak = 0;

    if (config.needIdr) {
      final recovery = requestIdr();
      if (recovery != null) return recovery;
    }

    return RateAdjustment(
      profile: _currentProfile,
      forceIdr: false,
      reason: RateAdjustmentReason.reconfigure,
    );
  }

  /// Resets in-flight and delivery counters while preserving mode and path.
  void reset() {
    _sendInFlight = 0;
    _sentFrames = 0;
    _droppedFrames = 0;
    _droppedSinceLastAck = 0;
    _smoothStreak = 0;
    _awaitingIdr = false;
    _idrRequestPending = false;
    _idrRequestedSinceDrop = false;
    _ackObserved = false;
    _lastSentSeq = 0;
    _lastAckedSeq = null;
    _lastAckAtMs = null;
    _lastCongestionAtMs = null;
    _lastIdrRequestAtMs = null;
    _inFlightAckTimestampsMs.clear();
    _resetRttBaseline();
    _currentProfile = _targetProfile;
  }

  void _resetRttBaseline() {
    _lastRttMs = null;
    _minRttMs = null;
    _lastMinRttResetAtMs = null;
    _smoothedRttMs = null;
    _rttInflationMs = 0;
  }

  void _updateRttMetrics(int sampleRttMs, int nowMs) {
    _lastRttMs = sampleRttMs;
    if (_minRttMs == null ||
        _lastMinRttResetAtMs == null ||
        nowMs - _lastMinRttResetAtMs! >= minRttWindow.inMilliseconds ||
        sampleRttMs < _minRttMs!) {
      _minRttMs = sampleRttMs;
      _lastMinRttResetAtMs = nowMs;
    }
    if (_smoothedRttMs == null) {
      _smoothedRttMs = sampleRttMs.toDouble();
    } else {
      _smoothedRttMs =
          _smoothedRttMs! * (1.0 - rttSmoothingAlpha) +
          sampleRttMs * rttSmoothingAlpha;
    }
    _rttInflationMs = math.max(0.0, _smoothedRttMs! - _minRttMs!);
  }

  int _adaptiveAckTimeoutMs() {
    final baseMs = ackTimeout.inMilliseconds;
    final smoothed = _smoothedRttMs;
    if (smoothed == null) return baseMs;
    final scaled = (smoothed * 3.0).round();
    return scaled.clamp(baseMs, maxAdaptiveAckTimeout.inMilliseconds);
  }

  bool _canStepDown(int nowMs) {
    if (_lastCongestionAtMs == null) return true;
    return nowMs - _lastCongestionAtMs! >= stepDownCooldown.inMilliseconds;
  }

  RateAdjustment? _tryEmitRecoveryIdr({
    required bool allowDuringPostCongestionCooldown,
  }) {
    if (!_idrRequestPending || isBusy) {
      return null;
    }
    if (_ackObserved && _inFlightAckTimestampsMs.length > idrSafeInFlight) {
      return null;
    }
    final nowMs = _clockMs();
    final idrCooldownMs = idrCooldown.inMilliseconds;
    if (_lastIdrRequestAtMs != null &&
        nowMs - _lastIdrRequestAtMs! < idrCooldownMs) {
      return null;
    }
    if (!allowDuringPostCongestionCooldown &&
        _lastCongestionAtMs != null &&
        nowMs - _lastCongestionAtMs! < idrCooldownMs) {
      return null;
    }
    _idrRequestPending = false;
    _idrRequestedSinceDrop = true;
    _lastIdrRequestAtMs = nowMs;
    return RateAdjustment(
      profile: _currentProfile,
      forceIdr: true,
      reason: RateAdjustmentReason.idrRecovery,
    );
  }

  void _markDrop({bool forcePending = false}) {
    _awaitingIdr = true;
    if (forcePending || !_idrRequestedSinceDrop) {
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

  RateAdjustment _recomputeTarget({
    required bool forceIdr,
    required bool resetCurrent,
  }) {
    _targetProfile = _effectiveTarget();
    if (resetCurrent) {
      _currentProfile = _targetProfile;
    }
    _smoothStreak = 0;
    if (forceIdr) {
      _awaitingIdr = false;
      _idrRequestPending = false;
      _idrRequestedSinceDrop = true;
      _lastIdrRequestAtMs = _clockMs();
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
