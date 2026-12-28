// This is a generated file - do not edit.
//
// Generated from baocode/v3/envelope.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;

import 'package:fixnum/fixnum.dart' as $fixnum;
import 'package:protobuf/protobuf.dart' as $pb;

import 'envelope.pbenum.dart';

export 'package:protobuf/protobuf.dart' show GeneratedMessageGenericExtensions;

export 'envelope.pbenum.dart';

/// ProtocolError carries structured error details attached to an envelope or RPC
/// response.
class ProtocolError extends $pb.GeneratedMessage {
  factory ProtocolError({
    ErrorCode? code,
    $core.String? message,
    $core.Iterable<$core.MapEntry<$core.String, $core.String>>? details,
    $core.bool? retryable,
    $core.int? retryAfterMs,
    $core.String? requiredCapability,
  }) {
    final result = ProtocolError._();
    if (code != null) result.code = code;
    if (message != null) result.message = message;
    if (details != null) result.details.addEntries(details);
    if (retryable != null) result.retryable = retryable;
    if (retryAfterMs != null) result.retryAfterMs = retryAfterMs;
    if (requiredCapability != null)
      result.requiredCapability = requiredCapability;
    return result;
  }

  ProtocolError._();

  factory ProtocolError.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ProtocolError()..mergeFromBuffer(data, registry);
  factory ProtocolError.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ProtocolError()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ProtocolError',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ProtocolError.$_createMessage)
    ..aE<ErrorCode>(1, _omitFieldNames ? '' : 'code',
        enumValues: ErrorCode.values)
    ..aOS(2, _omitFieldNames ? '' : 'message')
    ..m<$core.String, $core.String>(3, _omitFieldNames ? '' : 'details',
        entryClassName: 'ProtocolError.DetailsEntry',
        keyFieldType: $pb.PbFieldType.OS,
        valueFieldType: $pb.PbFieldType.OS,
        packageName: const $pb.PackageName('baocode.v3'))
    ..aOB(4, _omitFieldNames ? '' : 'retryable')
    ..aI(5, _omitFieldNames ? '' : 'retryAfterMs',
        fieldType: $pb.PbFieldType.OU3)
    ..aOS(6, _omitFieldNames ? '' : 'requiredCapability')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ProtocolError clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ProtocolError copyWith(void Function(ProtocolError) updates) =>
      super.copyWith((message) => updates(message as ProtocolError))
          as ProtocolError;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ProtocolError() / ProtocolError.new instead')
  static ProtocolError create() => ProtocolError._();
  static $pb.GeneratedMessage $_createMessage() => ProtocolError._();
  @$core.override
  ProtocolError createEmptyInstance() => ProtocolError._();
  @$core.pragma('dart2js:noInline')
  static ProtocolError getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ProtocolError>(
          ProtocolError.$_createMessage);
  static ProtocolError? _defaultInstance;

  @$pb.TagNumber(1)
  ErrorCode get code => $_getN(0);
  @$pb.TagNumber(1)
  set code(ErrorCode value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasCode() => $_has(0);
  @$pb.TagNumber(1)
  void clearCode() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get message => $_getSZ(1);
  @$pb.TagNumber(2)
  set message($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasMessage() => $_has(1);
  @$pb.TagNumber(2)
  void clearMessage() => $_clearField(2);

  /// Optional machine-readable detail payload (e.g. missing capability scope,
  /// expected vs actual revision, retry-after duration).
  @$pb.TagNumber(3)
  $pb.PbMap<$core.String, $core.String> get details => $_getMap(2);

  /// Whether the client may retry safely without mutating state.
  @$pb.TagNumber(4)
  $core.bool get retryable => $_getBF(3);
  @$pb.TagNumber(4)
  set retryable($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasRetryable() => $_has(3);
  @$pb.TagNumber(4)
  void clearRetryable() => $_clearField(4);

  /// Suggested backoff before retrying, in milliseconds (0 = no hint).
  @$pb.TagNumber(5)
  $core.int get retryAfterMs => $_getIZ(4);
  @$pb.TagNumber(5)
  set retryAfterMs($core.int value) => $_setUnsignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasRetryAfterMs() => $_has(4);
  @$pb.TagNumber(5)
  void clearRetryAfterMs() => $_clearField(5);

  /// When code == ERROR_CODE_PERMISSION_REQUIRED, identifies the capability
  /// scope that must be requested via CapabilityRequest.
  @$pb.TagNumber(6)
  $core.String get requiredCapability => $_getSZ(5);
  @$pb.TagNumber(6)
  set requiredCapability($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasRequiredCapability() => $_has(5);
  @$pb.TagNumber(6)
  void clearRequiredCapability() => $_clearField(6);
}

/// Ping represents the semantic equivalent of the 9-byte micro-control PING
/// frame on STREAM_KIND_CONTROL (see docs/protocol-v3.md Section 2.3):
///   [u32_be 9][flags=0x20][dict_id=0x00][0x01][u64_be monotonic_us]
/// Total size on wire: 15 bytes (6B header + 1B type tag + 8B timestamp).
class Ping extends $pb.GeneratedMessage {
  factory Ping({
    $fixnum.Int64? monotonicUs,
    $core.int? seq,
  }) {
    final result = Ping._();
    if (monotonicUs != null) result.monotonicUs = monotonicUs;
    if (seq != null) result.seq = seq;
    return result;
  }

  Ping._();

  factory Ping.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      Ping()..mergeFromBuffer(data, registry);
  factory Ping.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      Ping()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'Ping',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: Ping.$_createMessage)
    ..a<$fixnum.Int64>(
        1, _omitFieldNames ? '' : 'monotonicUs', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aI(2, _omitFieldNames ? '' : 'seq', fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Ping clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Ping copyWith(void Function(Ping) updates) =>
      super.copyWith((message) => updates(message as Ping)) as Ping;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use Ping() / Ping.new instead')
  static Ping create() => Ping._();
  static $pb.GeneratedMessage $_createMessage() => Ping._();
  @$core.override
  Ping createEmptyInstance() => Ping._();
  @$core.pragma('dart2js:noInline')
  static Ping getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<Ping>(Ping.$_createMessage);
  static Ping? _defaultInstance;

  /// Sender's monotonic clock timestamp in microseconds. Echoed verbatim in Pong
  /// so the sender computes exact RTT without wall-clock skew.
  @$pb.TagNumber(1)
  $fixnum.Int64 get monotonicUs => $_getI64(0);
  @$pb.TagNumber(1)
  set monotonicUs($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasMonotonicUs() => $_has(0);
  @$pb.TagNumber(1)
  void clearMonotonicUs() => $_clearField(1);

  /// Optional sequence number for packet-loss/reorder observability.
  @$pb.TagNumber(2)
  $core.int get seq => $_getIZ(1);
  @$pb.TagNumber(2)
  set seq($core.int value) => $_setUnsignedInt32(1, value);
  @$pb.TagNumber(2)
  $core.bool hasSeq() => $_has(1);
  @$pb.TagNumber(2)
  void clearSeq() => $_clearField(2);
}

/// Pong replies to Ping with the echoed sender timestamp. On the micro-control
/// fast path, msg_type is 0x02 followed by the 8-byte echoed monotonic_us.
class Pong extends $pb.GeneratedMessage {
  factory Pong({
    $fixnum.Int64? echoMonotonicUs,
    $core.int? seq,
    $core.int? serverDelayUs,
  }) {
    final result = Pong._();
    if (echoMonotonicUs != null) result.echoMonotonicUs = echoMonotonicUs;
    if (seq != null) result.seq = seq;
    if (serverDelayUs != null) result.serverDelayUs = serverDelayUs;
    return result;
  }

  Pong._();

  factory Pong.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      Pong()..mergeFromBuffer(data, registry);
  factory Pong.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      Pong()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'Pong',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: Pong.$_createMessage)
    ..a<$fixnum.Int64>(
        1, _omitFieldNames ? '' : 'echoMonotonicUs', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aI(2, _omitFieldNames ? '' : 'seq', fieldType: $pb.PbFieldType.OU3)
    ..aI(3, _omitFieldNames ? '' : 'serverDelayUs',
        fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Pong clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Pong copyWith(void Function(Pong) updates) =>
      super.copyWith((message) => updates(message as Pong)) as Pong;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use Pong() / Pong.new instead')
  static Pong create() => Pong._();
  static $pb.GeneratedMessage $_createMessage() => Pong._();
  @$core.override
  Pong createEmptyInstance() => Pong._();
  @$core.pragma('dart2js:noInline')
  static Pong getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<Pong>(Pong.$_createMessage);
  static Pong? _defaultInstance;

  /// Echoed verbatim from Ping.monotonic_us.
  @$pb.TagNumber(1)
  $fixnum.Int64 get echoMonotonicUs => $_getI64(0);
  @$pb.TagNumber(1)
  set echoMonotonicUs($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasEchoMonotonicUs() => $_has(0);
  @$pb.TagNumber(1)
  void clearEchoMonotonicUs() => $_clearField(1);

  /// Optional sequence number echoed from Ping.seq.
  @$pb.TagNumber(2)
  $core.int get seq => $_getIZ(1);
  @$pb.TagNumber(2)
  set seq($core.int value) => $_setUnsignedInt32(1, value);
  @$pb.TagNumber(2)
  $core.bool hasSeq() => $_has(1);
  @$pb.TagNumber(2)
  void clearSeq() => $_clearField(2);

  /// Optional responder processing delay in microseconds (receive to send).
  @$pb.TagNumber(3)
  $core.int get serverDelayUs => $_getIZ(2);
  @$pb.TagNumber(3)
  set serverDelayUs($core.int value) => $_setUnsignedInt32(2, value);
  @$pb.TagNumber(3)
  $core.bool hasServerDelayUs() => $_has(2);
  @$pb.TagNumber(3)
  void clearServerDelayUs() => $_clearField(3);
}

/// Cancel is a first-class control signal requesting immediate termination of an
/// in-flight RPC, push subscription, or blob transfer.
///
/// Always sent on STREAM_KIND_CONTROL (CRITICAL -> +100). If the target
/// operation owns a dedicated QUIC stream, the sender SHOULD also reset that
/// stream after sending Cancel.
class Cancel extends $pb.GeneratedMessage {
  factory Cancel({
    $fixnum.Int64? targetRequestId,
    $fixnum.Int64? targetSubscriptionId,
    $core.String? reason,
  }) {
    final result = Cancel._();
    if (targetRequestId != null) result.targetRequestId = targetRequestId;
    if (targetSubscriptionId != null)
      result.targetSubscriptionId = targetSubscriptionId;
    if (reason != null) result.reason = reason;
    return result;
  }

  Cancel._();

  factory Cancel.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      Cancel()..mergeFromBuffer(data, registry);
  factory Cancel.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      Cancel()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'Cancel',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: Cancel.$_createMessage)
    ..a<$fixnum.Int64>(
        1, _omitFieldNames ? '' : 'targetRequestId', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'targetSubscriptionId', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(3, _omitFieldNames ? '' : 'reason')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Cancel clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Cancel copyWith(void Function(Cancel) updates) =>
      super.copyWith((message) => updates(message as Cancel)) as Cancel;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use Cancel() / Cancel.new instead')
  static Cancel create() => Cancel._();
  static $pb.GeneratedMessage $_createMessage() => Cancel._();
  @$core.override
  Cancel createEmptyInstance() => Cancel._();
  @$core.pragma('dart2js:noInline')
  static Cancel getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<Cancel>(Cancel.$_createMessage);
  static Cancel? _defaultInstance;

  @$pb.TagNumber(1)
  $fixnum.Int64 get targetRequestId => $_getI64(0);
  @$pb.TagNumber(1)
  set targetRequestId($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasTargetRequestId() => $_has(0);
  @$pb.TagNumber(1)
  void clearTargetRequestId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get targetSubscriptionId => $_getI64(1);
  @$pb.TagNumber(2)
  set targetSubscriptionId($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTargetSubscriptionId() => $_has(1);
  @$pb.TagNumber(2)
  void clearTargetSubscriptionId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get reason => $_getSZ(2);
  @$pb.TagNumber(3)
  set reason($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasReason() => $_has(2);
  @$pb.TagNumber(3)
  void clearReason() => $_clearField(3);
}

/// Ack provides application-level delivery acknowledgment and flow-control
/// window updates on push streams and resumable control channels.
class Ack extends $pb.GeneratedMessage {
  factory Ack({
    $fixnum.Int64? subscriptionId,
    $fixnum.Int64? ackedSeq,
    $core.int? creditFrames,
    $fixnum.Int64? creditBytes,
    $core.int? rttMs,
  }) {
    final result = Ack._();
    if (subscriptionId != null) result.subscriptionId = subscriptionId;
    if (ackedSeq != null) result.ackedSeq = ackedSeq;
    if (creditFrames != null) result.creditFrames = creditFrames;
    if (creditBytes != null) result.creditBytes = creditBytes;
    if (rttMs != null) result.rttMs = rttMs;
    return result;
  }

  Ack._();

  factory Ack.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      Ack()..mergeFromBuffer(data, registry);
  factory Ack.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      Ack()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'Ack',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: Ack.$_createMessage)
    ..a<$fixnum.Int64>(
        1, _omitFieldNames ? '' : 'subscriptionId', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'ackedSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aI(3, _omitFieldNames ? '' : 'creditFrames',
        fieldType: $pb.PbFieldType.OU3)
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'creditBytes', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aI(5, _omitFieldNames ? '' : 'rttMs', fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Ack clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  Ack copyWith(void Function(Ack) updates) =>
      super.copyWith((message) => updates(message as Ack)) as Ack;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use Ack() / Ack.new instead')
  static Ack create() => Ack._();
  static $pb.GeneratedMessage $_createMessage() => Ack._();
  @$core.override
  Ack createEmptyInstance() => Ack._();
  @$core.pragma('dart2js:noInline')
  static Ack getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<Ack>(Ack.$_createMessage);
  static Ack? _defaultInstance;

  @$pb.TagNumber(1)
  $fixnum.Int64 get subscriptionId => $_getI64(0);
  @$pb.TagNumber(1)
  set subscriptionId($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSubscriptionId() => $_has(0);
  @$pb.TagNumber(1)
  void clearSubscriptionId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get ackedSeq => $_getI64(1);
  @$pb.TagNumber(2)
  set ackedSeq($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasAckedSeq() => $_has(1);
  @$pb.TagNumber(2)
  void clearAckedSeq() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.int get creditFrames => $_getIZ(2);
  @$pb.TagNumber(3)
  set creditFrames($core.int value) => $_setUnsignedInt32(2, value);
  @$pb.TagNumber(3)
  $core.bool hasCreditFrames() => $_has(2);
  @$pb.TagNumber(3)
  void clearCreditFrames() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get creditBytes => $_getI64(3);
  @$pb.TagNumber(4)
  set creditBytes($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasCreditBytes() => $_has(3);
  @$pb.TagNumber(4)
  void clearCreditBytes() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.int get rttMs => $_getIZ(4);
  @$pb.TagNumber(5)
  set rttMs($core.int value) => $_setUnsignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasRttMs() => $_has(4);
  @$pb.TagNumber(5)
  void clearRttMs() => $_clearField(5);
}

enum FrameEnvelope_Body { ping, pong, cancel, ack, error, payloadBytes, notSet }

/// FrameEnvelope wraps framed Protocol v3 messages carried over Control, Push,
/// and RPC streams.
///
/// Keep Control stream envelopes strictly <= 4 KiB encoded.
class FrameEnvelope extends $pb.GeneratedMessage {
  factory FrameEnvelope({
    $fixnum.Int64? requestId,
    $fixnum.Int64? replyTo,
    $fixnum.Int64? subscriptionId,
    $core.String? method,
    $core.bool? idempotent,
    $core.List<$core.int>? clientOpId,
    $fixnum.Int64? timestampMs,
    $core.bool? endOfStream,
    Ping? ping,
    Pong? pong,
    Cancel? cancel,
    Ack? ack,
    ProtocolError? error,
    $core.List<$core.int>? payloadBytes,
    $core.String? traceId,
  }) {
    final result = FrameEnvelope._();
    if (requestId != null) result.requestId = requestId;
    if (replyTo != null) result.replyTo = replyTo;
    if (subscriptionId != null) result.subscriptionId = subscriptionId;
    if (method != null) result.method = method;
    if (idempotent != null) result.idempotent = idempotent;
    if (clientOpId != null) result.clientOpId = clientOpId;
    if (timestampMs != null) result.timestampMs = timestampMs;
    if (endOfStream != null) result.endOfStream = endOfStream;
    if (ping != null) result.ping = ping;
    if (pong != null) result.pong = pong;
    if (cancel != null) result.cancel = cancel;
    if (ack != null) result.ack = ack;
    if (error != null) result.error = error;
    if (payloadBytes != null) result.payloadBytes = payloadBytes;
    if (traceId != null) result.traceId = traceId;
    return result;
  }

  FrameEnvelope._();

  factory FrameEnvelope.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      FrameEnvelope()..mergeFromBuffer(data, registry);
  factory FrameEnvelope.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      FrameEnvelope()..mergeFromJson(json, registry);

  static const $core.Map<$core.int, FrameEnvelope_Body>
      _FrameEnvelope_BodyByTag = {
    16: FrameEnvelope_Body.ping,
    17: FrameEnvelope_Body.pong,
    18: FrameEnvelope_Body.cancel,
    19: FrameEnvelope_Body.ack,
    20: FrameEnvelope_Body.error,
    21: FrameEnvelope_Body.payloadBytes,
    0: FrameEnvelope_Body.notSet
  };
  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'FrameEnvelope',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: FrameEnvelope.$_createMessage)
    ..oo(0, [16, 17, 18, 19, 20, 21])
    ..a<$fixnum.Int64>(
        1, _omitFieldNames ? '' : 'requestId', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(2, _omitFieldNames ? '' : 'replyTo', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        3, _omitFieldNames ? '' : 'subscriptionId', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(4, _omitFieldNames ? '' : 'method')
    ..aOB(5, _omitFieldNames ? '' : 'idempotent')
    ..a<$core.List<$core.int>>(
        6, _omitFieldNames ? '' : 'clientOpId', $pb.PbFieldType.OY)
    ..aInt64(7, _omitFieldNames ? '' : 'timestampMs')
    ..aOB(8, _omitFieldNames ? '' : 'endOfStream')
    ..aOM<Ping>(16, _omitFieldNames ? '' : 'ping',
        subBuilder: Ping.$_createMessage)
    ..aOM<Pong>(17, _omitFieldNames ? '' : 'pong',
        subBuilder: Pong.$_createMessage)
    ..aOM<Cancel>(18, _omitFieldNames ? '' : 'cancel',
        subBuilder: Cancel.$_createMessage)
    ..aOM<Ack>(19, _omitFieldNames ? '' : 'ack',
        subBuilder: Ack.$_createMessage)
    ..aOM<ProtocolError>(20, _omitFieldNames ? '' : 'error',
        subBuilder: ProtocolError.$_createMessage)
    ..a<$core.List<$core.int>>(
        21, _omitFieldNames ? '' : 'payloadBytes', $pb.PbFieldType.OY)
    ..aOS(30, _omitFieldNames ? '' : 'traceId')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  FrameEnvelope clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  FrameEnvelope copyWith(void Function(FrameEnvelope) updates) =>
      super.copyWith((message) => updates(message as FrameEnvelope))
          as FrameEnvelope;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use FrameEnvelope() / FrameEnvelope.new instead')
  static FrameEnvelope create() => FrameEnvelope._();
  static $pb.GeneratedMessage $_createMessage() => FrameEnvelope._();
  @$core.override
  FrameEnvelope createEmptyInstance() => FrameEnvelope._();
  @$core.pragma('dart2js:noInline')
  static FrameEnvelope getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<FrameEnvelope>(
          FrameEnvelope.$_createMessage);
  static FrameEnvelope? _defaultInstance;

  @$pb.TagNumber(16)
  @$pb.TagNumber(17)
  @$pb.TagNumber(18)
  @$pb.TagNumber(19)
  @$pb.TagNumber(20)
  @$pb.TagNumber(21)
  FrameEnvelope_Body whichBody() => _FrameEnvelope_BodyByTag[$_whichOneof(0)]!;
  @$pb.TagNumber(16)
  @$pb.TagNumber(17)
  @$pb.TagNumber(18)
  @$pb.TagNumber(19)
  @$pb.TagNumber(20)
  @$pb.TagNumber(21)
  void clearBody() => $_clearField($_whichOneof(0));

  /// Monotonic per-connection request identifier assigned by the initiator.
  /// 0 for unsolicited push events, Ping/Pong, or standalone Ack frames.
  @$pb.TagNumber(1)
  $fixnum.Int64 get requestId => $_getI64(0);
  @$pb.TagNumber(1)
  set requestId($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasRequestId() => $_has(0);
  @$pb.TagNumber(1)
  void clearRequestId() => $_clearField(1);

  /// Correlates a response or error frame with its initiating request_id.
  @$pb.TagNumber(2)
  $fixnum.Int64 get replyTo => $_getI64(1);
  @$pb.TagNumber(2)
  set replyTo($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasReplyTo() => $_has(1);
  @$pb.TagNumber(2)
  void clearReplyTo() => $_clearField(2);

  /// Optional subscription identifier for multiplexed push/event frames.
  @$pb.TagNumber(3)
  $fixnum.Int64 get subscriptionId => $_getI64(2);
  @$pb.TagNumber(3)
  set subscriptionId($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasSubscriptionId() => $_has(2);
  @$pb.TagNumber(3)
  void clearSubscriptionId() => $_clearField(3);

  /// Logical service method identifier for RPC dispatch (e.g. "catalog.sync",
  /// "session.open", "remote.openSession", "blob.stat"). Empty for control
  /// signals and responses.
  @$pb.TagNumber(4)
  $core.String get method => $_getSZ(3);
  @$pb.TagNumber(4)
  set method($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasMethod() => $_has(3);
  @$pb.TagNumber(4)
  void clearMethod() => $_clearField(4);

  /// Advisory hint only. SECURITY: Hosts MUST ignore this field when deciding
  /// QUIC 0-RTT early-data admission and rely solely on the TLS stack's actual
  /// early-data indicator plus a strict read-only method allowlist.
  @$pb.TagNumber(5)
  $core.bool get idempotent => $_getBF(4);
  @$pb.TagNumber(5)
  set idempotent($core.bool value) => $_setBool(4, value);
  @$pb.TagNumber(5)
  $core.bool hasIdempotent() => $_has(4);
  @$pb.TagNumber(5)
  void clearIdempotent() => $_clearField(5);

  /// SINGLE SOURCE OF TRUTH for end-to-end persistent idempotency on mutating
  /// RPC requests: client-generated UUIDv7 (16 raw bytes). Hosts key the SQLite
  /// idempotency ledger by (peer_device_id, FrameEnvelope.client_op_id).
  @$pb.TagNumber(6)
  $core.List<$core.int> get clientOpId => $_getN(5);
  @$pb.TagNumber(6)
  set clientOpId($core.List<$core.int> value) => $_setBytes(5, value);
  @$pb.TagNumber(6)
  $core.bool hasClientOpId() => $_has(5);
  @$pb.TagNumber(6)
  void clearClientOpId() => $_clearField(6);

  /// Unix epoch timestamp in milliseconds (UTC) when emitted, optional.
  @$pb.TagNumber(7)
  $fixnum.Int64 get timestampMs => $_getI64(6);
  @$pb.TagNumber(7)
  set timestampMs($fixnum.Int64 value) => $_setInt64(6, value);
  @$pb.TagNumber(7)
  $core.bool hasTimestampMs() => $_has(6);
  @$pb.TagNumber(7)
  void clearTimestampMs() => $_clearField(7);

  /// End-of-stream marker when multiple frames share a single logical RPC.
  @$pb.TagNumber(8)
  $core.bool get endOfStream => $_getBF(7);
  @$pb.TagNumber(8)
  set endOfStream($core.bool value) => $_setBool(7, value);
  @$pb.TagNumber(8)
  $core.bool hasEndOfStream() => $_has(7);
  @$pb.TagNumber(8)
  void clearEndOfStream() => $_clearField(8);

  @$pb.TagNumber(16)
  Ping get ping => $_getN(8);
  @$pb.TagNumber(16)
  set ping(Ping value) => $_setField(16, value);
  @$pb.TagNumber(16)
  $core.bool hasPing() => $_has(8);
  @$pb.TagNumber(16)
  void clearPing() => $_clearField(16);
  @$pb.TagNumber(16)
  Ping ensurePing() => $_ensure(8);

  @$pb.TagNumber(17)
  Pong get pong => $_getN(9);
  @$pb.TagNumber(17)
  set pong(Pong value) => $_setField(17, value);
  @$pb.TagNumber(17)
  $core.bool hasPong() => $_has(9);
  @$pb.TagNumber(17)
  void clearPong() => $_clearField(17);
  @$pb.TagNumber(17)
  Pong ensurePong() => $_ensure(9);

  @$pb.TagNumber(18)
  Cancel get cancel => $_getN(10);
  @$pb.TagNumber(18)
  set cancel(Cancel value) => $_setField(18, value);
  @$pb.TagNumber(18)
  $core.bool hasCancel() => $_has(10);
  @$pb.TagNumber(18)
  void clearCancel() => $_clearField(18);
  @$pb.TagNumber(18)
  Cancel ensureCancel() => $_ensure(10);

  @$pb.TagNumber(19)
  Ack get ack => $_getN(11);
  @$pb.TagNumber(19)
  set ack(Ack value) => $_setField(19, value);
  @$pb.TagNumber(19)
  $core.bool hasAck() => $_has(11);
  @$pb.TagNumber(19)
  void clearAck() => $_clearField(19);
  @$pb.TagNumber(19)
  Ack ensureAck() => $_ensure(11);

  @$pb.TagNumber(20)
  ProtocolError get error => $_getN(12);
  @$pb.TagNumber(20)
  set error(ProtocolError value) => $_setField(20, value);
  @$pb.TagNumber(20)
  $core.bool hasError() => $_has(12);
  @$pb.TagNumber(20)
  void clearError() => $_clearField(20);
  @$pb.TagNumber(20)
  ProtocolError ensureError() => $_ensure(12);

  @$pb.TagNumber(21)
  $core.List<$core.int> get payloadBytes => $_getN(13);
  @$pb.TagNumber(21)
  set payloadBytes($core.List<$core.int> value) => $_setBytes(13, value);
  @$pb.TagNumber(21)
  $core.bool hasPayloadBytes() => $_has(13);
  @$pb.TagNumber(21)
  void clearPayloadBytes() => $_clearField(21);

  /// Optional trace/attempt identifier for cross-endpoint waterfall correlation.
  @$pb.TagNumber(30)
  $core.String get traceId => $_getSZ(14);
  @$pb.TagNumber(30)
  set traceId($core.String value) => $_setString(14, value);
  @$pb.TagNumber(30)
  $core.bool hasTraceId() => $_has(14);
  @$pb.TagNumber(30)
  void clearTraceId() => $_clearField(30);
}

/// FrameStats summarizes transport and compression metrics emitted by the wire
/// layer for NetBench and diagnostic telemetry.
class FrameStats extends $pb.GeneratedMessage {
  factory FrameStats({
    StreamKind? streamKind,
    CompressionCodec? codec,
    DictionaryId? dictId,
    $fixnum.Int64? uncompressedBytes,
    $fixnum.Int64? wireBytes,
    $core.int? encodeUs,
    $core.int? decodeUs,
  }) {
    final result = FrameStats._();
    if (streamKind != null) result.streamKind = streamKind;
    if (codec != null) result.codec = codec;
    if (dictId != null) result.dictId = dictId;
    if (uncompressedBytes != null) result.uncompressedBytes = uncompressedBytes;
    if (wireBytes != null) result.wireBytes = wireBytes;
    if (encodeUs != null) result.encodeUs = encodeUs;
    if (decodeUs != null) result.decodeUs = decodeUs;
    return result;
  }

  FrameStats._();

  factory FrameStats.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      FrameStats()..mergeFromBuffer(data, registry);
  factory FrameStats.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      FrameStats()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'FrameStats',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: FrameStats.$_createMessage)
    ..aE<StreamKind>(1, _omitFieldNames ? '' : 'streamKind',
        enumValues: StreamKind.values)
    ..aE<CompressionCodec>(2, _omitFieldNames ? '' : 'codec',
        enumValues: CompressionCodec.values)
    ..aE<DictionaryId>(3, _omitFieldNames ? '' : 'dictId',
        enumValues: DictionaryId.values)
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'uncompressedBytes', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        5, _omitFieldNames ? '' : 'wireBytes', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aI(6, _omitFieldNames ? '' : 'encodeUs', fieldType: $pb.PbFieldType.OU3)
    ..aI(7, _omitFieldNames ? '' : 'decodeUs', fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  FrameStats clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  FrameStats copyWith(void Function(FrameStats) updates) =>
      super.copyWith((message) => updates(message as FrameStats)) as FrameStats;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use FrameStats() / FrameStats.new instead')
  static FrameStats create() => FrameStats._();
  static $pb.GeneratedMessage $_createMessage() => FrameStats._();
  @$core.override
  FrameStats createEmptyInstance() => FrameStats._();
  @$core.pragma('dart2js:noInline')
  static FrameStats getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<FrameStats>(FrameStats.$_createMessage);
  static FrameStats? _defaultInstance;

  @$pb.TagNumber(1)
  StreamKind get streamKind => $_getN(0);
  @$pb.TagNumber(1)
  set streamKind(StreamKind value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasStreamKind() => $_has(0);
  @$pb.TagNumber(1)
  void clearStreamKind() => $_clearField(1);

  @$pb.TagNumber(2)
  CompressionCodec get codec => $_getN(1);
  @$pb.TagNumber(2)
  set codec(CompressionCodec value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasCodec() => $_has(1);
  @$pb.TagNumber(2)
  void clearCodec() => $_clearField(2);

  @$pb.TagNumber(3)
  DictionaryId get dictId => $_getN(2);
  @$pb.TagNumber(3)
  set dictId(DictionaryId value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasDictId() => $_has(2);
  @$pb.TagNumber(3)
  void clearDictId() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get uncompressedBytes => $_getI64(3);
  @$pb.TagNumber(4)
  set uncompressedBytes($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasUncompressedBytes() => $_has(3);
  @$pb.TagNumber(4)
  void clearUncompressedBytes() => $_clearField(4);

  @$pb.TagNumber(5)
  $fixnum.Int64 get wireBytes => $_getI64(4);
  @$pb.TagNumber(5)
  set wireBytes($fixnum.Int64 value) => $_setInt64(4, value);
  @$pb.TagNumber(5)
  $core.bool hasWireBytes() => $_has(4);
  @$pb.TagNumber(5)
  void clearWireBytes() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.int get encodeUs => $_getIZ(5);
  @$pb.TagNumber(6)
  set encodeUs($core.int value) => $_setUnsignedInt32(5, value);
  @$pb.TagNumber(6)
  $core.bool hasEncodeUs() => $_has(5);
  @$pb.TagNumber(6)
  void clearEncodeUs() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.int get decodeUs => $_getIZ(6);
  @$pb.TagNumber(7)
  set decodeUs($core.int value) => $_setUnsignedInt32(6, value);
  @$pb.TagNumber(7)
  $core.bool hasDecodeUs() => $_has(6);
  @$pb.TagNumber(7)
  void clearDecodeUs() => $_clearField(7);
}

const $core.bool _omitFieldNames =
    $core.bool.fromEnvironment('protobuf.omit_field_names');
const $core.bool _omitMessageNames =
    $core.bool.fromEnvironment('protobuf.omit_message_names');
