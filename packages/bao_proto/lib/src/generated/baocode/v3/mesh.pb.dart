// This is a generated file - do not edit.
//
// Generated from baocode/v3/mesh.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;

import 'package:fixnum/fixnum.dart' as $fixnum;
import 'package:protobuf/protobuf.dart' as $pb;

import 'envelope.pb.dart' as $1;
import 'handshake.pb.dart' as $0;
import 'mesh.pbenum.dart';

export 'package:protobuf/protobuf.dart' show GeneratedMessageGenericExtensions;

export 'mesh.pbenum.dart';

/// SignedEnvelope guarantees cross-language deterministic Ed25519 verification
/// without relying on non-deterministic Protobuf re-serialization.
///
/// Because peers reuse their QUIC/TLS Ed25519 identity key for application
/// signatures, every signature MUST use an explicit domain separation prefix:
///   input = utf8(domain) || u32_be(len(body)) || body
///   sig   = Ed25519.sign(signer_sk, input)
///
/// Canonical domain strings:
///   - RosterEvent       : "baocode/roster-event/v1"
///   - PresenceBeacon    : "baocode/presence-beacon/v1"
///   - GoingOfflineNotice: "baocode/going-offline/v1"
///   - ApprovalSignature : "baocode/approval-sig/v1"
class SignedEnvelope extends $pb.GeneratedMessage {
  factory SignedEnvelope({
    $core.String? domain,
    $core.List<$core.int>? signerId,
    $core.List<$core.int>? body,
    $core.List<$core.int>? sig,
  }) {
    final result = SignedEnvelope._();
    if (domain != null) result.domain = domain;
    if (signerId != null) result.signerId = signerId;
    if (body != null) result.body = body;
    if (sig != null) result.sig = sig;
    return result;
  }

  SignedEnvelope._();

  factory SignedEnvelope.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SignedEnvelope()..mergeFromBuffer(data, registry);
  factory SignedEnvelope.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SignedEnvelope()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SignedEnvelope',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SignedEnvelope.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'domain')
    ..a<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'signerId', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        3, _omitFieldNames ? '' : 'body', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'sig', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SignedEnvelope clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SignedEnvelope copyWith(void Function(SignedEnvelope) updates) =>
      super.copyWith((message) => updates(message as SignedEnvelope))
          as SignedEnvelope;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SignedEnvelope() / SignedEnvelope.new instead')
  static SignedEnvelope create() => SignedEnvelope._();
  static $pb.GeneratedMessage $_createMessage() => SignedEnvelope._();
  @$core.override
  SignedEnvelope createEmptyInstance() => SignedEnvelope._();
  @$core.pragma('dart2js:noInline')
  static SignedEnvelope getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<SignedEnvelope>(
          SignedEnvelope.$_createMessage);
  static SignedEnvelope? _defaultInstance;

  /// Explicit domain-separation prefix (MUST match expected message context).
  @$pb.TagNumber(1)
  $core.String get domain => $_getSZ(0);
  @$pb.TagNumber(1)
  set domain($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasDomain() => $_has(0);
  @$pb.TagNumber(1)
  void clearDomain() => $_clearField(1);

  /// 32-byte raw Ed25519 public key of the signer.
  @$pb.TagNumber(2)
  $core.List<$core.int> get signerId => $_getN(1);
  @$pb.TagNumber(2)
  set signerId($core.List<$core.int> value) => $_setBytes(1, value);
  @$pb.TagNumber(2)
  $core.bool hasSignerId() => $_has(1);
  @$pb.TagNumber(2)
  void clearSignerId() => $_clearField(2);

  /// Opaque serialized payload bytes verified verbatim (NEVER re-serialized
  /// before signature or digest verification).
  @$pb.TagNumber(3)
  $core.List<$core.int> get body => $_getN(2);
  @$pb.TagNumber(3)
  set body($core.List<$core.int> value) => $_setBytes(2, value);
  @$pb.TagNumber(3)
  $core.bool hasBody() => $_has(2);
  @$pb.TagNumber(3)
  void clearBody() => $_clearField(3);

  /// 64-byte Ed25519 signature over domain || u32_be(len(body)) || body.
  @$pb.TagNumber(4)
  $core.List<$core.int> get sig => $_getN(3);
  @$pb.TagNumber(4)
  set sig($core.List<$core.int> value) => $_setBytes(3, value);
  @$pb.TagNumber(4)
  $core.bool hasSig() => $_has(3);
  @$pb.TagNumber(4)
  void clearSig() => $_clearField(4);
}

/// DeviceRecord is the symmetric peer identity record replacing legacy
/// master/slave pairing entries (#1130).
class DeviceRecord extends $pb.GeneratedMessage {
  factory DeviceRecord({
    $core.List<$core.int>? deviceId,
    $0.ClientProfile? profile,
    GovernanceRole? governance,
    $core.String? osKind,
    $core.String? osVersion,
    $core.String? name,
    $core.String? appVersion,
    $core.int? protoVersion,
    $0.RelayHint? routes,
    $core.Iterable<$core.String>? capabilitiesOffered,
    $0.HostRunState? runState,
    $fixnum.Int64? lastSeenAtMs,
    $fixnum.Int64? routesUpdatedAtMs,
  }) {
    final result = DeviceRecord._();
    if (deviceId != null) result.deviceId = deviceId;
    if (profile != null) result.profile = profile;
    if (governance != null) result.governance = governance;
    if (osKind != null) result.osKind = osKind;
    if (osVersion != null) result.osVersion = osVersion;
    if (name != null) result.name = name;
    if (appVersion != null) result.appVersion = appVersion;
    if (protoVersion != null) result.protoVersion = protoVersion;
    if (routes != null) result.routes = routes;
    if (capabilitiesOffered != null)
      result.capabilitiesOffered.addAll(capabilitiesOffered);
    if (runState != null) result.runState = runState;
    if (lastSeenAtMs != null) result.lastSeenAtMs = lastSeenAtMs;
    if (routesUpdatedAtMs != null) result.routesUpdatedAtMs = routesUpdatedAtMs;
    return result;
  }

  DeviceRecord._();

  factory DeviceRecord.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      DeviceRecord()..mergeFromBuffer(data, registry);
  factory DeviceRecord.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      DeviceRecord()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'DeviceRecord',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: DeviceRecord.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'deviceId', $pb.PbFieldType.OY)
    ..aE<$0.ClientProfile>(2, _omitFieldNames ? '' : 'profile',
        enumValues: $0.ClientProfile.values)
    ..aE<GovernanceRole>(3, _omitFieldNames ? '' : 'governance',
        enumValues: GovernanceRole.values)
    ..aOS(4, _omitFieldNames ? '' : 'osKind')
    ..aOS(5, _omitFieldNames ? '' : 'osVersion')
    ..aOS(6, _omitFieldNames ? '' : 'name')
    ..aOS(7, _omitFieldNames ? '' : 'appVersion')
    ..aI(8, _omitFieldNames ? '' : 'protoVersion',
        fieldType: $pb.PbFieldType.OU3)
    ..aOM<$0.RelayHint>(9, _omitFieldNames ? '' : 'routes',
        subBuilder: $0.RelayHint.$_createMessage)
    ..pPS(10, _omitFieldNames ? '' : 'capabilitiesOffered')
    ..aE<$0.HostRunState>(11, _omitFieldNames ? '' : 'runState',
        enumValues: $0.HostRunState.values)
    ..aInt64(12, _omitFieldNames ? '' : 'lastSeenAtMs')
    ..aInt64(13, _omitFieldNames ? '' : 'routesUpdatedAtMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  DeviceRecord clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  DeviceRecord copyWith(void Function(DeviceRecord) updates) =>
      super.copyWith((message) => updates(message as DeviceRecord))
          as DeviceRecord;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use DeviceRecord() / DeviceRecord.new instead')
  static DeviceRecord create() => DeviceRecord._();
  static $pb.GeneratedMessage $_createMessage() => DeviceRecord._();
  @$core.override
  DeviceRecord createEmptyInstance() => DeviceRecord._();
  @$core.pragma('dart2js:noInline')
  static DeviceRecord getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<DeviceRecord>(
          DeviceRecord.$_createMessage);
  static DeviceRecord? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get deviceId => $_getN(0);
  @$pb.TagNumber(1)
  set deviceId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasDeviceId() => $_has(0);
  @$pb.TagNumber(1)
  void clearDeviceId() => $_clearField(1);

  @$pb.TagNumber(2)
  $0.ClientProfile get profile => $_getN(1);
  @$pb.TagNumber(2)
  set profile($0.ClientProfile value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasProfile() => $_has(1);
  @$pb.TagNumber(2)
  void clearProfile() => $_clearField(2);

  @$pb.TagNumber(3)
  GovernanceRole get governance => $_getN(2);
  @$pb.TagNumber(3)
  set governance(GovernanceRole value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasGovernance() => $_has(2);
  @$pb.TagNumber(3)
  void clearGovernance() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get osKind => $_getSZ(3);
  @$pb.TagNumber(4)
  set osKind($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasOsKind() => $_has(3);
  @$pb.TagNumber(4)
  void clearOsKind() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get osVersion => $_getSZ(4);
  @$pb.TagNumber(5)
  set osVersion($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasOsVersion() => $_has(4);
  @$pb.TagNumber(5)
  void clearOsVersion() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get name => $_getSZ(5);
  @$pb.TagNumber(6)
  set name($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasName() => $_has(5);
  @$pb.TagNumber(6)
  void clearName() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.String get appVersion => $_getSZ(6);
  @$pb.TagNumber(7)
  set appVersion($core.String value) => $_setString(6, value);
  @$pb.TagNumber(7)
  $core.bool hasAppVersion() => $_has(6);
  @$pb.TagNumber(7)
  void clearAppVersion() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.int get protoVersion => $_getIZ(7);
  @$pb.TagNumber(8)
  set protoVersion($core.int value) => $_setUnsignedInt32(7, value);
  @$pb.TagNumber(8)
  $core.bool hasProtoVersion() => $_has(7);
  @$pb.TagNumber(8)
  void clearProtoVersion() => $_clearField(8);

  @$pb.TagNumber(9)
  $0.RelayHint get routes => $_getN(8);
  @$pb.TagNumber(9)
  set routes($0.RelayHint value) => $_setField(9, value);
  @$pb.TagNumber(9)
  $core.bool hasRoutes() => $_has(8);
  @$pb.TagNumber(9)
  void clearRoutes() => $_clearField(9);
  @$pb.TagNumber(9)
  $0.RelayHint ensureRoutes() => $_ensure(8);

  @$pb.TagNumber(10)
  $pb.PbList<$core.String> get capabilitiesOffered => $_getList(9);

  @$pb.TagNumber(11)
  $0.HostRunState get runState => $_getN(10);
  @$pb.TagNumber(11)
  set runState($0.HostRunState value) => $_setField(11, value);
  @$pb.TagNumber(11)
  $core.bool hasRunState() => $_has(10);
  @$pb.TagNumber(11)
  void clearRunState() => $_clearField(11);

  @$pb.TagNumber(12)
  $fixnum.Int64 get lastSeenAtMs => $_getI64(11);
  @$pb.TagNumber(12)
  set lastSeenAtMs($fixnum.Int64 value) => $_setInt64(11, value);
  @$pb.TagNumber(12)
  $core.bool hasLastSeenAtMs() => $_has(11);
  @$pb.TagNumber(12)
  void clearLastSeenAtMs() => $_clearField(12);

  @$pb.TagNumber(13)
  $fixnum.Int64 get routesUpdatedAtMs => $_getI64(12);
  @$pb.TagNumber(13)
  set routesUpdatedAtMs($fixnum.Int64 value) => $_setInt64(12, value);
  @$pb.TagNumber(13)
  $core.bool hasRoutesUpdatedAtMs() => $_has(12);
  @$pb.TagNumber(13)
  void clearRoutesUpdatedAtMs() => $_clearField(13);
}

/// ApprovalBody is serialized into SignedEnvelope.body under domain
/// "baocode/approval-sig/v1".
class ApprovalBody extends $pb.GeneratedMessage {
  factory ApprovalBody({
    $core.List<$core.int>? approverDeviceId,
    $core.List<$core.int>? targetDeviceId,
    $core.List<$core.int>? groupId,
    $core.List<$core.int>? ticketId,
    $core.String? sasCode,
    $fixnum.Int64? approvedAtMs,
  }) {
    final result = ApprovalBody._();
    if (approverDeviceId != null) result.approverDeviceId = approverDeviceId;
    if (targetDeviceId != null) result.targetDeviceId = targetDeviceId;
    if (groupId != null) result.groupId = groupId;
    if (ticketId != null) result.ticketId = ticketId;
    if (sasCode != null) result.sasCode = sasCode;
    if (approvedAtMs != null) result.approvedAtMs = approvedAtMs;
    return result;
  }

  ApprovalBody._();

  factory ApprovalBody.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ApprovalBody()..mergeFromBuffer(data, registry);
  factory ApprovalBody.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ApprovalBody()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ApprovalBody',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ApprovalBody.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'approverDeviceId', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'targetDeviceId', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        3, _omitFieldNames ? '' : 'groupId', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'ticketId', $pb.PbFieldType.OY)
    ..aOS(5, _omitFieldNames ? '' : 'sasCode')
    ..aInt64(6, _omitFieldNames ? '' : 'approvedAtMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ApprovalBody clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ApprovalBody copyWith(void Function(ApprovalBody) updates) =>
      super.copyWith((message) => updates(message as ApprovalBody))
          as ApprovalBody;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ApprovalBody() / ApprovalBody.new instead')
  static ApprovalBody create() => ApprovalBody._();
  static $pb.GeneratedMessage $_createMessage() => ApprovalBody._();
  @$core.override
  ApprovalBody createEmptyInstance() => ApprovalBody._();
  @$core.pragma('dart2js:noInline')
  static ApprovalBody getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ApprovalBody>(
          ApprovalBody.$_createMessage);
  static ApprovalBody? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get approverDeviceId => $_getN(0);
  @$pb.TagNumber(1)
  set approverDeviceId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasApproverDeviceId() => $_has(0);
  @$pb.TagNumber(1)
  void clearApproverDeviceId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.List<$core.int> get targetDeviceId => $_getN(1);
  @$pb.TagNumber(2)
  set targetDeviceId($core.List<$core.int> value) => $_setBytes(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTargetDeviceId() => $_has(1);
  @$pb.TagNumber(2)
  void clearTargetDeviceId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.List<$core.int> get groupId => $_getN(2);
  @$pb.TagNumber(3)
  set groupId($core.List<$core.int> value) => $_setBytes(2, value);
  @$pb.TagNumber(3)
  $core.bool hasGroupId() => $_has(2);
  @$pb.TagNumber(3)
  void clearGroupId() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.List<$core.int> get ticketId => $_getN(3);
  @$pb.TagNumber(4)
  set ticketId($core.List<$core.int> value) => $_setBytes(3, value);
  @$pb.TagNumber(4)
  $core.bool hasTicketId() => $_has(3);
  @$pb.TagNumber(4)
  void clearTicketId() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get sasCode => $_getSZ(4);
  @$pb.TagNumber(5)
  set sasCode($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasSasCode() => $_has(4);
  @$pb.TagNumber(5)
  void clearSasCode() => $_clearField(5);

  @$pb.TagNumber(6)
  $fixnum.Int64 get approvedAtMs => $_getI64(5);
  @$pb.TagNumber(6)
  set approvedAtMs($fixnum.Int64 value) => $_setInt64(5, value);
  @$pb.TagNumber(6)
  $core.bool hasApprovedAtMs() => $_has(5);
  @$pb.TagNumber(6)
  void clearApprovedAtMs() => $_clearField(6);
}

/// ApprovalSignature proves an existing group admin explicitly approved adding
/// a new device (locally or remotely via paired mobile).
class ApprovalSignature extends $pb.GeneratedMessage {
  factory ApprovalSignature({
    SignedEnvelope? envelope,
  }) {
    final result = ApprovalSignature._();
    if (envelope != null) result.envelope = envelope;
    return result;
  }

  ApprovalSignature._();

  factory ApprovalSignature.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ApprovalSignature()..mergeFromBuffer(data, registry);
  factory ApprovalSignature.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ApprovalSignature()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ApprovalSignature',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ApprovalSignature.$_createMessage)
    ..aOM<SignedEnvelope>(1, _omitFieldNames ? '' : 'envelope',
        subBuilder: SignedEnvelope.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ApprovalSignature clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ApprovalSignature copyWith(void Function(ApprovalSignature) updates) =>
      super.copyWith((message) => updates(message as ApprovalSignature))
          as ApprovalSignature;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ApprovalSignature() / ApprovalSignature.new instead')
  static ApprovalSignature create() => ApprovalSignature._();
  static $pb.GeneratedMessage $_createMessage() => ApprovalSignature._();
  @$core.override
  ApprovalSignature createEmptyInstance() => ApprovalSignature._();
  @$core.pragma('dart2js:noInline')
  static ApprovalSignature getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ApprovalSignature>(
          ApprovalSignature.$_createMessage);
  static ApprovalSignature? _defaultInstance;

  @$pb.TagNumber(1)
  SignedEnvelope get envelope => $_getN(0);
  @$pb.TagNumber(1)
  set envelope(SignedEnvelope value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasEnvelope() => $_has(0);
  @$pb.TagNumber(1)
  void clearEnvelope() => $_clearField(1);
  @$pb.TagNumber(1)
  SignedEnvelope ensureEnvelope() => $_ensure(0);
}

enum RosterEventBody_OpPayload {
  groupCreate,
  memberAdd,
  memberRevoke,
  updateRoutes,
  notSet
}

/// RosterEventBody is serialized into SignedEnvelope.body under domain
/// "baocode/roster-event/v1".
class RosterEventBody extends $pb.GeneratedMessage {
  factory RosterEventBody({
    $core.List<$core.int>? groupId,
    $fixnum.Int64? seq,
    $core.Iterable<$core.List<$core.int>>? prevEventIds,
    $fixnum.Int64? tsMs,
    $core.List<$core.int>? actorId,
    RosterOpType? opType,
    GroupCreateOp? groupCreate,
    MemberAddOp? memberAdd,
    MemberRevokeOp? memberRevoke,
    MemberUpdateRoutesOp? updateRoutes,
  }) {
    final result = RosterEventBody._();
    if (groupId != null) result.groupId = groupId;
    if (seq != null) result.seq = seq;
    if (prevEventIds != null) result.prevEventIds.addAll(prevEventIds);
    if (tsMs != null) result.tsMs = tsMs;
    if (actorId != null) result.actorId = actorId;
    if (opType != null) result.opType = opType;
    if (groupCreate != null) result.groupCreate = groupCreate;
    if (memberAdd != null) result.memberAdd = memberAdd;
    if (memberRevoke != null) result.memberRevoke = memberRevoke;
    if (updateRoutes != null) result.updateRoutes = updateRoutes;
    return result;
  }

  RosterEventBody._();

  factory RosterEventBody.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RosterEventBody()..mergeFromBuffer(data, registry);
  factory RosterEventBody.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RosterEventBody()..mergeFromJson(json, registry);

  static const $core.Map<$core.int, RosterEventBody_OpPayload>
      _RosterEventBody_OpPayloadByTag = {
    10: RosterEventBody_OpPayload.groupCreate,
    11: RosterEventBody_OpPayload.memberAdd,
    12: RosterEventBody_OpPayload.memberRevoke,
    13: RosterEventBody_OpPayload.updateRoutes,
    0: RosterEventBody_OpPayload.notSet
  };
  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RosterEventBody',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RosterEventBody.$_createMessage)
    ..oo(0, [10, 11, 12, 13])
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'groupId', $pb.PbFieldType.OY)
    ..a<$fixnum.Int64>(2, _omitFieldNames ? '' : 'seq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..p<$core.List<$core.int>>(
        3, _omitFieldNames ? '' : 'prevEventIds', $pb.PbFieldType.PY)
    ..aInt64(4, _omitFieldNames ? '' : 'tsMs')
    ..a<$core.List<$core.int>>(
        5, _omitFieldNames ? '' : 'actorId', $pb.PbFieldType.OY)
    ..aE<RosterOpType>(6, _omitFieldNames ? '' : 'opType',
        enumValues: RosterOpType.values)
    ..aOM<GroupCreateOp>(10, _omitFieldNames ? '' : 'groupCreate',
        subBuilder: GroupCreateOp.$_createMessage)
    ..aOM<MemberAddOp>(11, _omitFieldNames ? '' : 'memberAdd',
        subBuilder: MemberAddOp.$_createMessage)
    ..aOM<MemberRevokeOp>(12, _omitFieldNames ? '' : 'memberRevoke',
        subBuilder: MemberRevokeOp.$_createMessage)
    ..aOM<MemberUpdateRoutesOp>(13, _omitFieldNames ? '' : 'updateRoutes',
        subBuilder: MemberUpdateRoutesOp.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RosterEventBody clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RosterEventBody copyWith(void Function(RosterEventBody) updates) =>
      super.copyWith((message) => updates(message as RosterEventBody))
          as RosterEventBody;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RosterEventBody() / RosterEventBody.new instead')
  static RosterEventBody create() => RosterEventBody._();
  static $pb.GeneratedMessage $_createMessage() => RosterEventBody._();
  @$core.override
  RosterEventBody createEmptyInstance() => RosterEventBody._();
  @$core.pragma('dart2js:noInline')
  static RosterEventBody getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<RosterEventBody>(
          RosterEventBody.$_createMessage);
  static RosterEventBody? _defaultInstance;

  @$pb.TagNumber(10)
  @$pb.TagNumber(11)
  @$pb.TagNumber(12)
  @$pb.TagNumber(13)
  RosterEventBody_OpPayload whichOpPayload() =>
      _RosterEventBody_OpPayloadByTag[$_whichOneof(0)]!;
  @$pb.TagNumber(10)
  @$pb.TagNumber(11)
  @$pb.TagNumber(12)
  @$pb.TagNumber(13)
  void clearOpPayload() => $_clearField($_whichOneof(0));

  @$pb.TagNumber(1)
  $core.List<$core.int> get groupId => $_getN(0);
  @$pb.TagNumber(1)
  set groupId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasGroupId() => $_has(0);
  @$pb.TagNumber(1)
  void clearGroupId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get seq => $_getI64(1);
  @$pb.TagNumber(2)
  set seq($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasSeq() => $_has(1);
  @$pb.TagNumber(2)
  void clearSeq() => $_clearField(2);

  @$pb.TagNumber(3)
  $pb.PbList<$core.List<$core.int>> get prevEventIds => $_getList(2);

  @$pb.TagNumber(4)
  $fixnum.Int64 get tsMs => $_getI64(3);
  @$pb.TagNumber(4)
  set tsMs($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasTsMs() => $_has(3);
  @$pb.TagNumber(4)
  void clearTsMs() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.List<$core.int> get actorId => $_getN(4);
  @$pb.TagNumber(5)
  set actorId($core.List<$core.int> value) => $_setBytes(4, value);
  @$pb.TagNumber(5)
  $core.bool hasActorId() => $_has(4);
  @$pb.TagNumber(5)
  void clearActorId() => $_clearField(5);

  @$pb.TagNumber(6)
  RosterOpType get opType => $_getN(5);
  @$pb.TagNumber(6)
  set opType(RosterOpType value) => $_setField(6, value);
  @$pb.TagNumber(6)
  $core.bool hasOpType() => $_has(5);
  @$pb.TagNumber(6)
  void clearOpType() => $_clearField(6);

  @$pb.TagNumber(10)
  GroupCreateOp get groupCreate => $_getN(6);
  @$pb.TagNumber(10)
  set groupCreate(GroupCreateOp value) => $_setField(10, value);
  @$pb.TagNumber(10)
  $core.bool hasGroupCreate() => $_has(6);
  @$pb.TagNumber(10)
  void clearGroupCreate() => $_clearField(10);
  @$pb.TagNumber(10)
  GroupCreateOp ensureGroupCreate() => $_ensure(6);

  @$pb.TagNumber(11)
  MemberAddOp get memberAdd => $_getN(7);
  @$pb.TagNumber(11)
  set memberAdd(MemberAddOp value) => $_setField(11, value);
  @$pb.TagNumber(11)
  $core.bool hasMemberAdd() => $_has(7);
  @$pb.TagNumber(11)
  void clearMemberAdd() => $_clearField(11);
  @$pb.TagNumber(11)
  MemberAddOp ensureMemberAdd() => $_ensure(7);

  @$pb.TagNumber(12)
  MemberRevokeOp get memberRevoke => $_getN(8);
  @$pb.TagNumber(12)
  set memberRevoke(MemberRevokeOp value) => $_setField(12, value);
  @$pb.TagNumber(12)
  $core.bool hasMemberRevoke() => $_has(8);
  @$pb.TagNumber(12)
  void clearMemberRevoke() => $_clearField(12);
  @$pb.TagNumber(12)
  MemberRevokeOp ensureMemberRevoke() => $_ensure(8);

  @$pb.TagNumber(13)
  MemberUpdateRoutesOp get updateRoutes => $_getN(9);
  @$pb.TagNumber(13)
  set updateRoutes(MemberUpdateRoutesOp value) => $_setField(13, value);
  @$pb.TagNumber(13)
  $core.bool hasUpdateRoutes() => $_has(9);
  @$pb.TagNumber(13)
  void clearUpdateRoutes() => $_clearField(13);
  @$pb.TagNumber(13)
  MemberUpdateRoutesOp ensureUpdateRoutes() => $_ensure(9);
}

/// RosterEvent is one immutable, Ed25519-signed node in the decentralized
/// causal DAG roster log.
///
/// `event_id` is computed deterministically over the opaque signed bytes:
///   event_id = SHA256("baocode/roster-event/v1" || u32_be(len(body)) || body)
///
/// Merge invariants:
///   - Revoke-Wins tombstone: valid ADMIN MEMBER_REVOKE(X) permanently disconnects
///     X and propagates across all peers.
///   - Concurrent mutual admin revoke triggers CONFLICT_HOLD for local user
///     arbitration instead of silently trusting a potentially compromised peer.
class RosterEvent extends $pb.GeneratedMessage {
  factory RosterEvent({
    $core.List<$core.int>? eventId,
    SignedEnvelope? envelope,
  }) {
    final result = RosterEvent._();
    if (eventId != null) result.eventId = eventId;
    if (envelope != null) result.envelope = envelope;
    return result;
  }

  RosterEvent._();

  factory RosterEvent.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RosterEvent()..mergeFromBuffer(data, registry);
  factory RosterEvent.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RosterEvent()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RosterEvent',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RosterEvent.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'eventId', $pb.PbFieldType.OY)
    ..aOM<SignedEnvelope>(2, _omitFieldNames ? '' : 'envelope',
        subBuilder: SignedEnvelope.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RosterEvent clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RosterEvent copyWith(void Function(RosterEvent) updates) =>
      super.copyWith((message) => updates(message as RosterEvent))
          as RosterEvent;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RosterEvent() / RosterEvent.new instead')
  static RosterEvent create() => RosterEvent._();
  static $pb.GeneratedMessage $_createMessage() => RosterEvent._();
  @$core.override
  RosterEvent createEmptyInstance() => RosterEvent._();
  @$core.pragma('dart2js:noInline')
  static RosterEvent getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<RosterEvent>(
          RosterEvent.$_createMessage);
  static RosterEvent? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get eventId => $_getN(0);
  @$pb.TagNumber(1)
  set eventId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasEventId() => $_has(0);
  @$pb.TagNumber(1)
  void clearEventId() => $_clearField(1);

  @$pb.TagNumber(2)
  SignedEnvelope get envelope => $_getN(1);
  @$pb.TagNumber(2)
  set envelope(SignedEnvelope value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasEnvelope() => $_has(1);
  @$pb.TagNumber(2)
  void clearEnvelope() => $_clearField(2);
  @$pb.TagNumber(2)
  SignedEnvelope ensureEnvelope() => $_ensure(1);
}

class GroupCreateOp extends $pb.GeneratedMessage {
  factory GroupCreateOp({
    $core.String? groupName,
    DeviceRecord? creator,
  }) {
    final result = GroupCreateOp._();
    if (groupName != null) result.groupName = groupName;
    if (creator != null) result.creator = creator;
    return result;
  }

  GroupCreateOp._();

  factory GroupCreateOp.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GroupCreateOp()..mergeFromBuffer(data, registry);
  factory GroupCreateOp.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GroupCreateOp()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'GroupCreateOp',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: GroupCreateOp.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'groupName')
    ..aOM<DeviceRecord>(2, _omitFieldNames ? '' : 'creator',
        subBuilder: DeviceRecord.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupCreateOp clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupCreateOp copyWith(void Function(GroupCreateOp) updates) =>
      super.copyWith((message) => updates(message as GroupCreateOp))
          as GroupCreateOp;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use GroupCreateOp() / GroupCreateOp.new instead')
  static GroupCreateOp create() => GroupCreateOp._();
  static $pb.GeneratedMessage $_createMessage() => GroupCreateOp._();
  @$core.override
  GroupCreateOp createEmptyInstance() => GroupCreateOp._();
  @$core.pragma('dart2js:noInline')
  static GroupCreateOp getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<GroupCreateOp>(
          GroupCreateOp.$_createMessage);
  static GroupCreateOp? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get groupName => $_getSZ(0);
  @$pb.TagNumber(1)
  set groupName($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasGroupName() => $_has(0);
  @$pb.TagNumber(1)
  void clearGroupName() => $_clearField(1);

  @$pb.TagNumber(2)
  DeviceRecord get creator => $_getN(1);
  @$pb.TagNumber(2)
  set creator(DeviceRecord value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasCreator() => $_has(1);
  @$pb.TagNumber(2)
  void clearCreator() => $_clearField(2);
  @$pb.TagNumber(2)
  DeviceRecord ensureCreator() => $_ensure(1);
}

class MemberAddOp extends $pb.GeneratedMessage {
  factory MemberAddOp({
    DeviceRecord? member,
    GovernanceRole? governance,
    ApprovalSignature? approvalProof,
  }) {
    final result = MemberAddOp._();
    if (member != null) result.member = member;
    if (governance != null) result.governance = governance;
    if (approvalProof != null) result.approvalProof = approvalProof;
    return result;
  }

  MemberAddOp._();

  factory MemberAddOp.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      MemberAddOp()..mergeFromBuffer(data, registry);
  factory MemberAddOp.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      MemberAddOp()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'MemberAddOp',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: MemberAddOp.$_createMessage)
    ..aOM<DeviceRecord>(1, _omitFieldNames ? '' : 'member',
        subBuilder: DeviceRecord.$_createMessage)
    ..aE<GovernanceRole>(2, _omitFieldNames ? '' : 'governance',
        enumValues: GovernanceRole.values)
    ..aOM<ApprovalSignature>(3, _omitFieldNames ? '' : 'approvalProof',
        subBuilder: ApprovalSignature.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MemberAddOp clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MemberAddOp copyWith(void Function(MemberAddOp) updates) =>
      super.copyWith((message) => updates(message as MemberAddOp))
          as MemberAddOp;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use MemberAddOp() / MemberAddOp.new instead')
  static MemberAddOp create() => MemberAddOp._();
  static $pb.GeneratedMessage $_createMessage() => MemberAddOp._();
  @$core.override
  MemberAddOp createEmptyInstance() => MemberAddOp._();
  @$core.pragma('dart2js:noInline')
  static MemberAddOp getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<MemberAddOp>(
          MemberAddOp.$_createMessage);
  static MemberAddOp? _defaultInstance;

  @$pb.TagNumber(1)
  DeviceRecord get member => $_getN(0);
  @$pb.TagNumber(1)
  set member(DeviceRecord value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasMember() => $_has(0);
  @$pb.TagNumber(1)
  void clearMember() => $_clearField(1);
  @$pb.TagNumber(1)
  DeviceRecord ensureMember() => $_ensure(0);

  @$pb.TagNumber(2)
  GovernanceRole get governance => $_getN(1);
  @$pb.TagNumber(2)
  set governance(GovernanceRole value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasGovernance() => $_has(1);
  @$pb.TagNumber(2)
  void clearGovernance() => $_clearField(2);

  @$pb.TagNumber(3)
  ApprovalSignature get approvalProof => $_getN(2);
  @$pb.TagNumber(3)
  set approvalProof(ApprovalSignature value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasApprovalProof() => $_has(2);
  @$pb.TagNumber(3)
  void clearApprovalProof() => $_clearField(3);
  @$pb.TagNumber(3)
  ApprovalSignature ensureApprovalProof() => $_ensure(2);
}

class MemberRevokeOp extends $pb.GeneratedMessage {
  factory MemberRevokeOp({
    $core.List<$core.int>? targetDeviceId,
    $core.String? reason,
  }) {
    final result = MemberRevokeOp._();
    if (targetDeviceId != null) result.targetDeviceId = targetDeviceId;
    if (reason != null) result.reason = reason;
    return result;
  }

  MemberRevokeOp._();

  factory MemberRevokeOp.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      MemberRevokeOp()..mergeFromBuffer(data, registry);
  factory MemberRevokeOp.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      MemberRevokeOp()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'MemberRevokeOp',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: MemberRevokeOp.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'targetDeviceId', $pb.PbFieldType.OY)
    ..aOS(2, _omitFieldNames ? '' : 'reason')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MemberRevokeOp clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MemberRevokeOp copyWith(void Function(MemberRevokeOp) updates) =>
      super.copyWith((message) => updates(message as MemberRevokeOp))
          as MemberRevokeOp;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use MemberRevokeOp() / MemberRevokeOp.new instead')
  static MemberRevokeOp create() => MemberRevokeOp._();
  static $pb.GeneratedMessage $_createMessage() => MemberRevokeOp._();
  @$core.override
  MemberRevokeOp createEmptyInstance() => MemberRevokeOp._();
  @$core.pragma('dart2js:noInline')
  static MemberRevokeOp getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<MemberRevokeOp>(
          MemberRevokeOp.$_createMessage);
  static MemberRevokeOp? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get targetDeviceId => $_getN(0);
  @$pb.TagNumber(1)
  set targetDeviceId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasTargetDeviceId() => $_has(0);
  @$pb.TagNumber(1)
  void clearTargetDeviceId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get reason => $_getSZ(1);
  @$pb.TagNumber(2)
  set reason($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasReason() => $_has(1);
  @$pb.TagNumber(2)
  void clearReason() => $_clearField(2);
}

/// Self-signed by the owning device only (signer_id MUST equal device_id).
class MemberUpdateRoutesOp extends $pb.GeneratedMessage {
  factory MemberUpdateRoutesOp({
    $core.List<$core.int>? deviceId,
    $0.RelayHint? routes,
  }) {
    final result = MemberUpdateRoutesOp._();
    if (deviceId != null) result.deviceId = deviceId;
    if (routes != null) result.routes = routes;
    return result;
  }

  MemberUpdateRoutesOp._();

  factory MemberUpdateRoutesOp.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      MemberUpdateRoutesOp()..mergeFromBuffer(data, registry);
  factory MemberUpdateRoutesOp.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      MemberUpdateRoutesOp()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'MemberUpdateRoutesOp',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: MemberUpdateRoutesOp.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'deviceId', $pb.PbFieldType.OY)
    ..aOM<$0.RelayHint>(2, _omitFieldNames ? '' : 'routes',
        subBuilder: $0.RelayHint.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MemberUpdateRoutesOp clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MemberUpdateRoutesOp copyWith(void Function(MemberUpdateRoutesOp) updates) =>
      super.copyWith((message) => updates(message as MemberUpdateRoutesOp))
          as MemberUpdateRoutesOp;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use MemberUpdateRoutesOp() / MemberUpdateRoutesOp.new instead')
  static MemberUpdateRoutesOp create() => MemberUpdateRoutesOp._();
  static $pb.GeneratedMessage $_createMessage() => MemberUpdateRoutesOp._();
  @$core.override
  MemberUpdateRoutesOp createEmptyInstance() => MemberUpdateRoutesOp._();
  @$core.pragma('dart2js:noInline')
  static MemberUpdateRoutesOp getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<MemberUpdateRoutesOp>(
          MemberUpdateRoutesOp.$_createMessage);
  static MemberUpdateRoutesOp? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get deviceId => $_getN(0);
  @$pb.TagNumber(1)
  set deviceId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasDeviceId() => $_has(0);
  @$pb.TagNumber(1)
  void clearDeviceId() => $_clearField(1);

  @$pb.TagNumber(2)
  $0.RelayHint get routes => $_getN(1);
  @$pb.TagNumber(2)
  set routes($0.RelayHint value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasRoutes() => $_has(1);
  @$pb.TagNumber(2)
  void clearRoutes() => $_clearField(2);
  @$pb.TagNumber(2)
  $0.RelayHint ensureRoutes() => $_ensure(1);
}

/// RosterSyncRequest exchanges causal DAG heads on connection setup.
class RosterSyncRequest extends $pb.GeneratedMessage {
  factory RosterSyncRequest({
    $core.List<$core.int>? groupId,
    $core.Iterable<$core.List<$core.int>>? headEventIds,
  }) {
    final result = RosterSyncRequest._();
    if (groupId != null) result.groupId = groupId;
    if (headEventIds != null) result.headEventIds.addAll(headEventIds);
    return result;
  }

  RosterSyncRequest._();

  factory RosterSyncRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RosterSyncRequest()..mergeFromBuffer(data, registry);
  factory RosterSyncRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RosterSyncRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RosterSyncRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RosterSyncRequest.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'groupId', $pb.PbFieldType.OY)
    ..p<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'headEventIds', $pb.PbFieldType.PY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RosterSyncRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RosterSyncRequest copyWith(void Function(RosterSyncRequest) updates) =>
      super.copyWith((message) => updates(message as RosterSyncRequest))
          as RosterSyncRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RosterSyncRequest() / RosterSyncRequest.new instead')
  static RosterSyncRequest create() => RosterSyncRequest._();
  static $pb.GeneratedMessage $_createMessage() => RosterSyncRequest._();
  @$core.override
  RosterSyncRequest createEmptyInstance() => RosterSyncRequest._();
  @$core.pragma('dart2js:noInline')
  static RosterSyncRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<RosterSyncRequest>(
          RosterSyncRequest.$_createMessage);
  static RosterSyncRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get groupId => $_getN(0);
  @$pb.TagNumber(1)
  set groupId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasGroupId() => $_has(0);
  @$pb.TagNumber(1)
  void clearGroupId() => $_clearField(1);

  @$pb.TagNumber(2)
  $pb.PbList<$core.List<$core.int>> get headEventIds => $_getList(1);
}

/// RosterSyncResponse returns missing signed events for full-chain verification.
class RosterSyncResponse extends $pb.GeneratedMessage {
  factory RosterSyncResponse({
    $core.List<$core.int>? groupId,
    $core.Iterable<$core.List<$core.int>>? headEventIds,
    $core.Iterable<RosterEvent>? missingEvents,
    $core.bool? conflictHold,
    $core.String? conflictDetail,
  }) {
    final result = RosterSyncResponse._();
    if (groupId != null) result.groupId = groupId;
    if (headEventIds != null) result.headEventIds.addAll(headEventIds);
    if (missingEvents != null) result.missingEvents.addAll(missingEvents);
    if (conflictHold != null) result.conflictHold = conflictHold;
    if (conflictDetail != null) result.conflictDetail = conflictDetail;
    return result;
  }

  RosterSyncResponse._();

  factory RosterSyncResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RosterSyncResponse()..mergeFromBuffer(data, registry);
  factory RosterSyncResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RosterSyncResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RosterSyncResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RosterSyncResponse.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'groupId', $pb.PbFieldType.OY)
    ..p<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'headEventIds', $pb.PbFieldType.PY)
    ..pPM<RosterEvent>(3, _omitFieldNames ? '' : 'missingEvents',
        subBuilder: RosterEvent.$_createMessage)
    ..aOB(4, _omitFieldNames ? '' : 'conflictHold')
    ..aOS(5, _omitFieldNames ? '' : 'conflictDetail')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RosterSyncResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RosterSyncResponse copyWith(void Function(RosterSyncResponse) updates) =>
      super.copyWith((message) => updates(message as RosterSyncResponse))
          as RosterSyncResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RosterSyncResponse() / RosterSyncResponse.new instead')
  static RosterSyncResponse create() => RosterSyncResponse._();
  static $pb.GeneratedMessage $_createMessage() => RosterSyncResponse._();
  @$core.override
  RosterSyncResponse createEmptyInstance() => RosterSyncResponse._();
  @$core.pragma('dart2js:noInline')
  static RosterSyncResponse getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<RosterSyncResponse>(
          RosterSyncResponse.$_createMessage);
  static RosterSyncResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get groupId => $_getN(0);
  @$pb.TagNumber(1)
  set groupId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasGroupId() => $_has(0);
  @$pb.TagNumber(1)
  void clearGroupId() => $_clearField(1);

  @$pb.TagNumber(2)
  $pb.PbList<$core.List<$core.int>> get headEventIds => $_getList(1);

  @$pb.TagNumber(3)
  $pb.PbList<RosterEvent> get missingEvents => $_getList(2);

  @$pb.TagNumber(4)
  $core.bool get conflictHold => $_getBF(3);
  @$pb.TagNumber(4)
  set conflictHold($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasConflictHold() => $_has(3);
  @$pb.TagNumber(4)
  void clearConflictHold() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get conflictDetail => $_getSZ(4);
  @$pb.TagNumber(5)
  set conflictDetail($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasConflictDetail() => $_has(4);
  @$pb.TagNumber(5)
  void clearConflictDetail() => $_clearField(5);
}

/// SasChallenge represents the symmetric Short Authentication String derivation:
///   pk_low, pk_high = sort_lex(pk_a, pk_b)
///   nonce_low, nonce_high = sort_lex(nonce_a, nonce_b)
///   digest = SHA256("baocode-sas-v3" || pk_low || pk_high || nonce_low || nonce_high)
///   code = format("%03u-%03u", u24(digest[0..3]) % 1000, u24(digest[3..6]) % 1000)
///
/// EVERY pairing path (QR, LAN, 8-char code, invite link) requires explicit
/// confirmation by the receiving host or a paired admin mobile device.
class SasChallenge extends $pb.GeneratedMessage {
  factory SasChallenge({
    $core.List<$core.int>? localNonce,
    $core.List<$core.int>? remoteNonce,
    $core.String? sasCode,
    $fixnum.Int64? expiresAtMs,
  }) {
    final result = SasChallenge._();
    if (localNonce != null) result.localNonce = localNonce;
    if (remoteNonce != null) result.remoteNonce = remoteNonce;
    if (sasCode != null) result.sasCode = sasCode;
    if (expiresAtMs != null) result.expiresAtMs = expiresAtMs;
    return result;
  }

  SasChallenge._();

  factory SasChallenge.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SasChallenge()..mergeFromBuffer(data, registry);
  factory SasChallenge.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SasChallenge()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SasChallenge',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SasChallenge.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'localNonce', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'remoteNonce', $pb.PbFieldType.OY)
    ..aOS(3, _omitFieldNames ? '' : 'sasCode')
    ..aInt64(4, _omitFieldNames ? '' : 'expiresAtMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SasChallenge clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SasChallenge copyWith(void Function(SasChallenge) updates) =>
      super.copyWith((message) => updates(message as SasChallenge))
          as SasChallenge;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SasChallenge() / SasChallenge.new instead')
  static SasChallenge create() => SasChallenge._();
  static $pb.GeneratedMessage $_createMessage() => SasChallenge._();
  @$core.override
  SasChallenge createEmptyInstance() => SasChallenge._();
  @$core.pragma('dart2js:noInline')
  static SasChallenge getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<SasChallenge>(
          SasChallenge.$_createMessage);
  static SasChallenge? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get localNonce => $_getN(0);
  @$pb.TagNumber(1)
  set localNonce($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasLocalNonce() => $_has(0);
  @$pb.TagNumber(1)
  void clearLocalNonce() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.List<$core.int> get remoteNonce => $_getN(1);
  @$pb.TagNumber(2)
  set remoteNonce($core.List<$core.int> value) => $_setBytes(1, value);
  @$pb.TagNumber(2)
  $core.bool hasRemoteNonce() => $_has(1);
  @$pb.TagNumber(2)
  void clearRemoteNonce() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get sasCode => $_getSZ(2);
  @$pb.TagNumber(3)
  set sasCode($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasSasCode() => $_has(2);
  @$pb.TagNumber(3)
  void clearSasCode() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get expiresAtMs => $_getI64(3);
  @$pb.TagNumber(4)
  set expiresAtMs($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasExpiresAtMs() => $_has(3);
  @$pb.TagNumber(4)
  void clearExpiresAtMs() => $_clearField(4);
}

/// RendezvousOffer is the plaintext pairing bootstrap payload encrypted inside
/// the ephemeral RAM-only single-slot `/v1/rendezvous?slot=<32-hex>` mailbox.
///
/// SECURITY NOTICE:
///   An 8-character Crockford Base32 pairing code carries only ~40 bits of
///   entropy. Lookup slots are derived with fixed domain-separated salts via
///   Argon2id to raise offline brute-force cost, but a captured lookup slot
///   still acts as a ~40-bit offline oracle against a malicious relay. The
///   envelope's random per-pairing `salt` prevents precomputation across
///   pairings for the AEAD key. In ALL modes (PAKE or Argon2id), true MITM
///   resistance relies on MANDATORY dual-end 6-digit SAS verification + explicit
///   human approval.
class RendezvousOffer extends $pb.GeneratedMessage {
  factory RendezvousOffer({
    $core.List<$core.int>? pubkey,
    $core.String? deviceName,
    $0.ClientProfile? profile,
    $0.RelayHint? routes,
    $core.List<$core.int>? pairToken,
    $core.List<$core.int>? groupId,
    $core.List<$core.int>? ephemeralNonce,
    $fixnum.Int64? expiresAtMs,
  }) {
    final result = RendezvousOffer._();
    if (pubkey != null) result.pubkey = pubkey;
    if (deviceName != null) result.deviceName = deviceName;
    if (profile != null) result.profile = profile;
    if (routes != null) result.routes = routes;
    if (pairToken != null) result.pairToken = pairToken;
    if (groupId != null) result.groupId = groupId;
    if (ephemeralNonce != null) result.ephemeralNonce = ephemeralNonce;
    if (expiresAtMs != null) result.expiresAtMs = expiresAtMs;
    return result;
  }

  RendezvousOffer._();

  factory RendezvousOffer.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RendezvousOffer()..mergeFromBuffer(data, registry);
  factory RendezvousOffer.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RendezvousOffer()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RendezvousOffer',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RendezvousOffer.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'pubkey', $pb.PbFieldType.OY)
    ..aOS(2, _omitFieldNames ? '' : 'deviceName')
    ..aE<$0.ClientProfile>(3, _omitFieldNames ? '' : 'profile',
        enumValues: $0.ClientProfile.values)
    ..aOM<$0.RelayHint>(4, _omitFieldNames ? '' : 'routes',
        subBuilder: $0.RelayHint.$_createMessage)
    ..a<$core.List<$core.int>>(
        5, _omitFieldNames ? '' : 'pairToken', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        6, _omitFieldNames ? '' : 'groupId', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        7, _omitFieldNames ? '' : 'ephemeralNonce', $pb.PbFieldType.OY)
    ..aInt64(8, _omitFieldNames ? '' : 'expiresAtMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RendezvousOffer clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RendezvousOffer copyWith(void Function(RendezvousOffer) updates) =>
      super.copyWith((message) => updates(message as RendezvousOffer))
          as RendezvousOffer;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RendezvousOffer() / RendezvousOffer.new instead')
  static RendezvousOffer create() => RendezvousOffer._();
  static $pb.GeneratedMessage $_createMessage() => RendezvousOffer._();
  @$core.override
  RendezvousOffer createEmptyInstance() => RendezvousOffer._();
  @$core.pragma('dart2js:noInline')
  static RendezvousOffer getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<RendezvousOffer>(
          RendezvousOffer.$_createMessage);
  static RendezvousOffer? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get pubkey => $_getN(0);
  @$pb.TagNumber(1)
  set pubkey($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasPubkey() => $_has(0);
  @$pb.TagNumber(1)
  void clearPubkey() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get deviceName => $_getSZ(1);
  @$pb.TagNumber(2)
  set deviceName($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasDeviceName() => $_has(1);
  @$pb.TagNumber(2)
  void clearDeviceName() => $_clearField(2);

  @$pb.TagNumber(3)
  $0.ClientProfile get profile => $_getN(2);
  @$pb.TagNumber(3)
  set profile($0.ClientProfile value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasProfile() => $_has(2);
  @$pb.TagNumber(3)
  void clearProfile() => $_clearField(3);

  @$pb.TagNumber(4)
  $0.RelayHint get routes => $_getN(3);
  @$pb.TagNumber(4)
  set routes($0.RelayHint value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasRoutes() => $_has(3);
  @$pb.TagNumber(4)
  void clearRoutes() => $_clearField(4);
  @$pb.TagNumber(4)
  $0.RelayHint ensureRoutes() => $_ensure(3);

  @$pb.TagNumber(5)
  $core.List<$core.int> get pairToken => $_getN(4);
  @$pb.TagNumber(5)
  set pairToken($core.List<$core.int> value) => $_setBytes(4, value);
  @$pb.TagNumber(5)
  $core.bool hasPairToken() => $_has(4);
  @$pb.TagNumber(5)
  void clearPairToken() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.List<$core.int> get groupId => $_getN(5);
  @$pb.TagNumber(6)
  set groupId($core.List<$core.int> value) => $_setBytes(5, value);
  @$pb.TagNumber(6)
  $core.bool hasGroupId() => $_has(5);
  @$pb.TagNumber(6)
  void clearGroupId() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.List<$core.int> get ephemeralNonce => $_getN(6);
  @$pb.TagNumber(7)
  set ephemeralNonce($core.List<$core.int> value) => $_setBytes(6, value);
  @$pb.TagNumber(7)
  $core.bool hasEphemeralNonce() => $_has(6);
  @$pb.TagNumber(7)
  void clearEphemeralNonce() => $_clearField(7);

  @$pb.TagNumber(8)
  $fixnum.Int64 get expiresAtMs => $_getI64(7);
  @$pb.TagNumber(8)
  set expiresAtMs($fixnum.Int64 value) => $_setInt64(7, value);
  @$pb.TagNumber(8)
  $core.bool hasExpiresAtMs() => $_has(7);
  @$pb.TagNumber(8)
  void clearExpiresAtMs() => $_clearField(8);
}

/// RendezvousEnvelope carries the sealed ciphertext and PAKE/Argon2id metadata
/// stored transiently at the single-slot burn-on-read relay endpoint:
///   PUT    /v1/rendezvous?slot=<32-hex>          (max 4096 B, 409 on overwrite)
///   GET    /v1/rendezvous?slot=<32-hex>&wait=30  (single-use burn-on-read)
///   DELETE /v1/rendezvous?slot=<32-hex>          (explicit abort / 3-error burn)
/// Default TTL: 180 seconds, RAM only, never logged, per-IP token bucket.
///
/// Short-code normalization (Crockford Base32) MUST be applied identically on
/// both peers before UTF-8 encoding as the Argon2id password input:
///   1. Strip ASCII hyphens ('-') and ASCII whitespace (' ', '\t', '\r', '\n').
///   2. Uppercase ASCII letters ('a'..'z' -> 'A'..'Z').
///   3. Map lookalike characters: 'I'/'L' -> '1', 'O' -> '0'.
///   4. Validate alphabet [0-9A-HJKMNP-TV-Z] (exact length 8).
///
/// Frozen Argon2id parameters for slot derivation:
///   v=0x13 (19), m=65536 KiB (64 MiB), t=3, p=1, out=16 bytes (128-bit)
///
/// Multi-leg exchanges (including 2- and 3-round PAKE key confirmation or
/// encrypted initiator offer delivery) use three independent, uncorrelated
/// 128-bit burn-on-read slots derived with distinct fixed domain-separation
/// salts:
///   slot_init    = hex128(Argon2id(code, salt="baocode/rendezvous/slot/init/v1",    v=0x13, m=65536, t=3, p=1, out=16))
///   slot_resp    = hex128(Argon2id(code, salt="baocode/rendezvous/slot/resp/v1",    v=0x13, m=65536, t=3, p=1, out=16))
///   slot_confirm = hex128(Argon2id(code, salt="baocode/rendezvous/slot/confirm/v1", v=0x13, m=65536, t=3, p=1, out=16))
class RendezvousEnvelope extends $pb.GeneratedMessage {
  factory RendezvousEnvelope({
    RendezvousKdf? kdf,
    $core.List<$core.int>? salt,
    $core.List<$core.int>? pakeMsg,
    $core.List<$core.int>? nonce,
    $core.List<$core.int>? ciphertext,
    $core.int? ttlSeconds,
    $core.String? slot,
  }) {
    final result = RendezvousEnvelope._();
    if (kdf != null) result.kdf = kdf;
    if (salt != null) result.salt = salt;
    if (pakeMsg != null) result.pakeMsg = pakeMsg;
    if (nonce != null) result.nonce = nonce;
    if (ciphertext != null) result.ciphertext = ciphertext;
    if (ttlSeconds != null) result.ttlSeconds = ttlSeconds;
    if (slot != null) result.slot = slot;
    return result;
  }

  RendezvousEnvelope._();

  factory RendezvousEnvelope.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RendezvousEnvelope()..mergeFromBuffer(data, registry);
  factory RendezvousEnvelope.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RendezvousEnvelope()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RendezvousEnvelope',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RendezvousEnvelope.$_createMessage)
    ..aE<RendezvousKdf>(3, _omitFieldNames ? '' : 'kdf',
        enumValues: RendezvousKdf.values)
    ..a<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'salt', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        5, _omitFieldNames ? '' : 'pakeMsg', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        6, _omitFieldNames ? '' : 'nonce', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        7, _omitFieldNames ? '' : 'ciphertext', $pb.PbFieldType.OY)
    ..aI(8, _omitFieldNames ? '' : 'ttlSeconds', fieldType: $pb.PbFieldType.OU3)
    ..aOS(9, _omitFieldNames ? '' : 'slot')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RendezvousEnvelope clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RendezvousEnvelope copyWith(void Function(RendezvousEnvelope) updates) =>
      super.copyWith((message) => updates(message as RendezvousEnvelope))
          as RendezvousEnvelope;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RendezvousEnvelope() / RendezvousEnvelope.new instead')
  static RendezvousEnvelope create() => RendezvousEnvelope._();
  static $pb.GeneratedMessage $_createMessage() => RendezvousEnvelope._();
  @$core.override
  RendezvousEnvelope createEmptyInstance() => RendezvousEnvelope._();
  @$core.pragma('dart2js:noInline')
  static RendezvousEnvelope getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<RendezvousEnvelope>(
          RendezvousEnvelope.$_createMessage);
  static RendezvousEnvelope? _defaultInstance;

  @$pb.TagNumber(3)
  RendezvousKdf get kdf => $_getN(0);
  @$pb.TagNumber(3)
  set kdf(RendezvousKdf value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasKdf() => $_has(0);
  @$pb.TagNumber(3)
  void clearKdf() => $_clearField(3);

  /// Per-envelope random salt (16 bytes, mandatory for ARGON2ID AEAD key
  /// derivation to prevent precomputation; optional context for PAKE).
  @$pb.TagNumber(4)
  $core.List<$core.int> get salt => $_getN(1);
  @$pb.TagNumber(4)
  set salt($core.List<$core.int> value) => $_setBytes(1, value);
  @$pb.TagNumber(4)
  $core.bool hasSalt() => $_has(1);
  @$pb.TagNumber(4)
  void clearSalt() => $_clearField(4);

  /// Optional PAKE protocol message (CPace/SPAKE2) for multi-leg (2- or 3-round) key exchange.
  @$pb.TagNumber(5)
  $core.List<$core.int> get pakeMsg => $_getN(2);
  @$pb.TagNumber(5)
  set pakeMsg($core.List<$core.int> value) => $_setBytes(2, value);
  @$pb.TagNumber(5)
  $core.bool hasPakeMsg() => $_has(2);
  @$pb.TagNumber(5)
  void clearPakeMsg() => $_clearField(5);

  /// 24-byte random XChaCha20-Poly1305 nonce.
  @$pb.TagNumber(6)
  $core.List<$core.int> get nonce => $_getN(3);
  @$pb.TagNumber(6)
  set nonce($core.List<$core.int> value) => $_setBytes(3, value);
  @$pb.TagNumber(6)
  $core.bool hasNonce() => $_has(3);
  @$pb.TagNumber(6)
  void clearNonce() => $_clearField(6);

  /// AEAD ciphertext + 16-byte tag with AAD:
  ///   "baocode/rendezvous/v1" || slot
  @$pb.TagNumber(7)
  $core.List<$core.int> get ciphertext => $_getN(4);
  @$pb.TagNumber(7)
  set ciphertext($core.List<$core.int> value) => $_setBytes(4, value);
  @$pb.TagNumber(7)
  $core.bool hasCiphertext() => $_has(4);
  @$pb.TagNumber(7)
  void clearCiphertext() => $_clearField(7);

  /// Strict short TTL (default 180 s).
  @$pb.TagNumber(8)
  $core.int get ttlSeconds => $_getIZ(5);
  @$pb.TagNumber(8)
  set ttlSeconds($core.int value) => $_setUnsignedInt32(5, value);
  @$pb.TagNumber(8)
  $core.bool hasTtlSeconds() => $_has(5);
  @$pb.TagNumber(8)
  void clearTtlSeconds() => $_clearField(8);

  /// 32 lowercase hex characters encoding the opaque 128-bit slot identifier
  /// (`slot_init`, `slot_resp`, or `slot_confirm`).
  @$pb.TagNumber(9)
  $core.String get slot => $_getSZ(6);
  @$pb.TagNumber(9)
  set slot($core.String value) => $_setString(6, value);
  @$pb.TagNumber(9)
  $core.bool hasSlot() => $_has(6);
  @$pb.TagNumber(9)
  void clearSlot() => $_clearField(9);
}

/// ApprovalTicket is emitted by host B (directly over iroh or via push wake)
/// so a paired admin mobile device can remotely approve device A joining B.
class ApprovalTicket extends $pb.GeneratedMessage {
  factory ApprovalTicket({
    $core.List<$core.int>? ticketId,
    DeviceRecord? requester,
    $core.List<$core.int>? targetHostId,
    $core.List<$core.int>? groupId,
    $core.String? sasCode,
    $core.Iterable<$core.String>? requestedCapabilities,
    $fixnum.Int64? createdAtMs,
    $fixnum.Int64? expiresAtMs,
  }) {
    final result = ApprovalTicket._();
    if (ticketId != null) result.ticketId = ticketId;
    if (requester != null) result.requester = requester;
    if (targetHostId != null) result.targetHostId = targetHostId;
    if (groupId != null) result.groupId = groupId;
    if (sasCode != null) result.sasCode = sasCode;
    if (requestedCapabilities != null)
      result.requestedCapabilities.addAll(requestedCapabilities);
    if (createdAtMs != null) result.createdAtMs = createdAtMs;
    if (expiresAtMs != null) result.expiresAtMs = expiresAtMs;
    return result;
  }

  ApprovalTicket._();

  factory ApprovalTicket.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ApprovalTicket()..mergeFromBuffer(data, registry);
  factory ApprovalTicket.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ApprovalTicket()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ApprovalTicket',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ApprovalTicket.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'ticketId', $pb.PbFieldType.OY)
    ..aOM<DeviceRecord>(2, _omitFieldNames ? '' : 'requester',
        subBuilder: DeviceRecord.$_createMessage)
    ..a<$core.List<$core.int>>(
        3, _omitFieldNames ? '' : 'targetHostId', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'groupId', $pb.PbFieldType.OY)
    ..aOS(5, _omitFieldNames ? '' : 'sasCode')
    ..pPS(6, _omitFieldNames ? '' : 'requestedCapabilities')
    ..aInt64(7, _omitFieldNames ? '' : 'createdAtMs')
    ..aInt64(8, _omitFieldNames ? '' : 'expiresAtMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ApprovalTicket clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ApprovalTicket copyWith(void Function(ApprovalTicket) updates) =>
      super.copyWith((message) => updates(message as ApprovalTicket))
          as ApprovalTicket;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ApprovalTicket() / ApprovalTicket.new instead')
  static ApprovalTicket create() => ApprovalTicket._();
  static $pb.GeneratedMessage $_createMessage() => ApprovalTicket._();
  @$core.override
  ApprovalTicket createEmptyInstance() => ApprovalTicket._();
  @$core.pragma('dart2js:noInline')
  static ApprovalTicket getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ApprovalTicket>(
          ApprovalTicket.$_createMessage);
  static ApprovalTicket? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get ticketId => $_getN(0);
  @$pb.TagNumber(1)
  set ticketId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasTicketId() => $_has(0);
  @$pb.TagNumber(1)
  void clearTicketId() => $_clearField(1);

  @$pb.TagNumber(2)
  DeviceRecord get requester => $_getN(1);
  @$pb.TagNumber(2)
  set requester(DeviceRecord value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasRequester() => $_has(1);
  @$pb.TagNumber(2)
  void clearRequester() => $_clearField(2);
  @$pb.TagNumber(2)
  DeviceRecord ensureRequester() => $_ensure(1);

  @$pb.TagNumber(3)
  $core.List<$core.int> get targetHostId => $_getN(2);
  @$pb.TagNumber(3)
  set targetHostId($core.List<$core.int> value) => $_setBytes(2, value);
  @$pb.TagNumber(3)
  $core.bool hasTargetHostId() => $_has(2);
  @$pb.TagNumber(3)
  void clearTargetHostId() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.List<$core.int> get groupId => $_getN(3);
  @$pb.TagNumber(4)
  set groupId($core.List<$core.int> value) => $_setBytes(3, value);
  @$pb.TagNumber(4)
  $core.bool hasGroupId() => $_has(3);
  @$pb.TagNumber(4)
  void clearGroupId() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get sasCode => $_getSZ(4);
  @$pb.TagNumber(5)
  set sasCode($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasSasCode() => $_has(4);
  @$pb.TagNumber(5)
  void clearSasCode() => $_clearField(5);

  @$pb.TagNumber(6)
  $pb.PbList<$core.String> get requestedCapabilities => $_getList(5);

  @$pb.TagNumber(7)
  $fixnum.Int64 get createdAtMs => $_getI64(6);
  @$pb.TagNumber(7)
  set createdAtMs($fixnum.Int64 value) => $_setInt64(6, value);
  @$pb.TagNumber(7)
  $core.bool hasCreatedAtMs() => $_has(6);
  @$pb.TagNumber(7)
  void clearCreatedAtMs() => $_clearField(7);

  @$pb.TagNumber(8)
  $fixnum.Int64 get expiresAtMs => $_getI64(7);
  @$pb.TagNumber(8)
  set expiresAtMs($fixnum.Int64 value) => $_setInt64(7, value);
  @$pb.TagNumber(8)
  $core.bool hasExpiresAtMs() => $_has(7);
  @$pb.TagNumber(8)
  void clearExpiresAtMs() => $_clearField(8);
}

/// PresenceBeaconBody is serialized into SignedEnvelope.body under domain
/// "baocode/presence-beacon/v1".
class PresenceBeaconBody extends $pb.GeneratedMessage {
  factory PresenceBeaconBody({
    $core.List<$core.int>? deviceId,
    $core.List<$core.int>? groupId,
    $0.HostRunState? runState,
    $fixnum.Int64? seq,
    $core.int? ttlSeconds,
    $0.RelayHint? routes,
    $fixnum.Int64? tsMs,
  }) {
    final result = PresenceBeaconBody._();
    if (deviceId != null) result.deviceId = deviceId;
    if (groupId != null) result.groupId = groupId;
    if (runState != null) result.runState = runState;
    if (seq != null) result.seq = seq;
    if (ttlSeconds != null) result.ttlSeconds = ttlSeconds;
    if (routes != null) result.routes = routes;
    if (tsMs != null) result.tsMs = tsMs;
    return result;
  }

  PresenceBeaconBody._();

  factory PresenceBeaconBody.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      PresenceBeaconBody()..mergeFromBuffer(data, registry);
  factory PresenceBeaconBody.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      PresenceBeaconBody()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'PresenceBeaconBody',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: PresenceBeaconBody.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'deviceId', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'groupId', $pb.PbFieldType.OY)
    ..aE<$0.HostRunState>(3, _omitFieldNames ? '' : 'runState',
        enumValues: $0.HostRunState.values)
    ..a<$fixnum.Int64>(4, _omitFieldNames ? '' : 'seq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aI(5, _omitFieldNames ? '' : 'ttlSeconds', fieldType: $pb.PbFieldType.OU3)
    ..aOM<$0.RelayHint>(6, _omitFieldNames ? '' : 'routes',
        subBuilder: $0.RelayHint.$_createMessage)
    ..aInt64(7, _omitFieldNames ? '' : 'tsMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  PresenceBeaconBody clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  PresenceBeaconBody copyWith(void Function(PresenceBeaconBody) updates) =>
      super.copyWith((message) => updates(message as PresenceBeaconBody))
          as PresenceBeaconBody;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use PresenceBeaconBody() / PresenceBeaconBody.new instead')
  static PresenceBeaconBody create() => PresenceBeaconBody._();
  static $pb.GeneratedMessage $_createMessage() => PresenceBeaconBody._();
  @$core.override
  PresenceBeaconBody createEmptyInstance() => PresenceBeaconBody._();
  @$core.pragma('dart2js:noInline')
  static PresenceBeaconBody getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<PresenceBeaconBody>(
          PresenceBeaconBody.$_createMessage);
  static PresenceBeaconBody? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get deviceId => $_getN(0);
  @$pb.TagNumber(1)
  set deviceId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasDeviceId() => $_has(0);
  @$pb.TagNumber(1)
  void clearDeviceId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.List<$core.int> get groupId => $_getN(1);
  @$pb.TagNumber(2)
  set groupId($core.List<$core.int> value) => $_setBytes(1, value);
  @$pb.TagNumber(2)
  $core.bool hasGroupId() => $_has(1);
  @$pb.TagNumber(2)
  void clearGroupId() => $_clearField(2);

  @$pb.TagNumber(3)
  $0.HostRunState get runState => $_getN(2);
  @$pb.TagNumber(3)
  set runState($0.HostRunState value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasRunState() => $_has(2);
  @$pb.TagNumber(3)
  void clearRunState() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get seq => $_getI64(3);
  @$pb.TagNumber(4)
  set seq($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasSeq() => $_has(3);
  @$pb.TagNumber(4)
  void clearSeq() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.int get ttlSeconds => $_getIZ(4);
  @$pb.TagNumber(5)
  set ttlSeconds($core.int value) => $_setUnsignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasTtlSeconds() => $_has(4);
  @$pb.TagNumber(5)
  void clearTtlSeconds() => $_clearField(5);

  @$pb.TagNumber(6)
  $0.RelayHint get routes => $_getN(5);
  @$pb.TagNumber(6)
  set routes($0.RelayHint value) => $_setField(6, value);
  @$pb.TagNumber(6)
  $core.bool hasRoutes() => $_has(5);
  @$pb.TagNumber(6)
  void clearRoutes() => $_clearField(6);
  @$pb.TagNumber(6)
  $0.RelayHint ensureRoutes() => $_ensure(5);

  @$pb.TagNumber(7)
  $fixnum.Int64 get tsMs => $_getI64(6);
  @$pb.TagNumber(7)
  set tsMs($fixnum.Int64 value) => $_setInt64(6, value);
  @$pb.TagNumber(7)
  $core.bool hasTsMs() => $_has(6);
  @$pb.TagNumber(7)
  void clearTsMs() => $_clearField(7);
}

/// PresenceBeacon is a lightweight signed status beacon gossiped strictly as
/// metadata among group members (business traffic NEVER chains through peers).
class PresenceBeacon extends $pb.GeneratedMessage {
  factory PresenceBeacon({
    SignedEnvelope? envelope,
  }) {
    final result = PresenceBeacon._();
    if (envelope != null) result.envelope = envelope;
    return result;
  }

  PresenceBeacon._();

  factory PresenceBeacon.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      PresenceBeacon()..mergeFromBuffer(data, registry);
  factory PresenceBeacon.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      PresenceBeacon()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'PresenceBeacon',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: PresenceBeacon.$_createMessage)
    ..aOM<SignedEnvelope>(1, _omitFieldNames ? '' : 'envelope',
        subBuilder: SignedEnvelope.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  PresenceBeacon clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  PresenceBeacon copyWith(void Function(PresenceBeacon) updates) =>
      super.copyWith((message) => updates(message as PresenceBeacon))
          as PresenceBeacon;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use PresenceBeacon() / PresenceBeacon.new instead')
  static PresenceBeacon create() => PresenceBeacon._();
  static $pb.GeneratedMessage $_createMessage() => PresenceBeacon._();
  @$core.override
  PresenceBeacon createEmptyInstance() => PresenceBeacon._();
  @$core.pragma('dart2js:noInline')
  static PresenceBeacon getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<PresenceBeacon>(
          PresenceBeacon.$_createMessage);
  static PresenceBeacon? _defaultInstance;

  @$pb.TagNumber(1)
  SignedEnvelope get envelope => $_getN(0);
  @$pb.TagNumber(1)
  set envelope(SignedEnvelope value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasEnvelope() => $_has(0);
  @$pb.TagNumber(1)
  void clearEnvelope() => $_clearField(1);
  @$pb.TagNumber(1)
  SignedEnvelope ensureEnvelope() => $_ensure(0);
}

/// GoingOfflineBody is serialized into SignedEnvelope.body under domain
/// "baocode/going-offline/v1". Includes `group_id` and random 16-byte `nonce`
/// to prevent cross-group or stale replay attacks.
class GoingOfflineBody extends $pb.GeneratedMessage {
  factory GoingOfflineBody({
    $core.List<$core.int>? deviceId,
    $core.List<$core.int>? groupId,
    $core.List<$core.int>? nonce,
    OfflineReason? reason,
    $fixnum.Int64? atMs,
  }) {
    final result = GoingOfflineBody._();
    if (deviceId != null) result.deviceId = deviceId;
    if (groupId != null) result.groupId = groupId;
    if (nonce != null) result.nonce = nonce;
    if (reason != null) result.reason = reason;
    if (atMs != null) result.atMs = atMs;
    return result;
  }

  GoingOfflineBody._();

  factory GoingOfflineBody.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GoingOfflineBody()..mergeFromBuffer(data, registry);
  factory GoingOfflineBody.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GoingOfflineBody()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'GoingOfflineBody',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: GoingOfflineBody.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'deviceId', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'groupId', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        3, _omitFieldNames ? '' : 'nonce', $pb.PbFieldType.OY)
    ..aE<OfflineReason>(4, _omitFieldNames ? '' : 'reason',
        enumValues: OfflineReason.values)
    ..aInt64(5, _omitFieldNames ? '' : 'atMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GoingOfflineBody clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GoingOfflineBody copyWith(void Function(GoingOfflineBody) updates) =>
      super.copyWith((message) => updates(message as GoingOfflineBody))
          as GoingOfflineBody;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use GoingOfflineBody() / GoingOfflineBody.new instead')
  static GoingOfflineBody create() => GoingOfflineBody._();
  static $pb.GeneratedMessage $_createMessage() => GoingOfflineBody._();
  @$core.override
  GoingOfflineBody createEmptyInstance() => GoingOfflineBody._();
  @$core.pragma('dart2js:noInline')
  static GoingOfflineBody getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<GoingOfflineBody>(
          GoingOfflineBody.$_createMessage);
  static GoingOfflineBody? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get deviceId => $_getN(0);
  @$pb.TagNumber(1)
  set deviceId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasDeviceId() => $_has(0);
  @$pb.TagNumber(1)
  void clearDeviceId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.List<$core.int> get groupId => $_getN(1);
  @$pb.TagNumber(2)
  set groupId($core.List<$core.int> value) => $_setBytes(1, value);
  @$pb.TagNumber(2)
  $core.bool hasGroupId() => $_has(1);
  @$pb.TagNumber(2)
  void clearGroupId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.List<$core.int> get nonce => $_getN(2);
  @$pb.TagNumber(3)
  set nonce($core.List<$core.int> value) => $_setBytes(2, value);
  @$pb.TagNumber(3)
  $core.bool hasNonce() => $_has(2);
  @$pb.TagNumber(3)
  void clearNonce() => $_clearField(3);

  @$pb.TagNumber(4)
  OfflineReason get reason => $_getN(3);
  @$pb.TagNumber(4)
  set reason(OfflineReason value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasReason() => $_has(3);
  @$pb.TagNumber(4)
  void clearReason() => $_clearField(4);

  @$pb.TagNumber(5)
  $fixnum.Int64 get atMs => $_getI64(4);
  @$pb.TagNumber(5)
  set atMs($fixnum.Int64 value) => $_setInt64(4, value);
  @$pb.TagNumber(5)
  $core.bool hasAtMs() => $_has(4);
  @$pb.TagNumber(5)
  void clearAtMs() => $_clearField(5);
}

/// GoingOfflineNotice warns connected peers immediately before OS sleep or
/// graceful shutdown.
class GoingOfflineNotice extends $pb.GeneratedMessage {
  factory GoingOfflineNotice({
    SignedEnvelope? envelope,
  }) {
    final result = GoingOfflineNotice._();
    if (envelope != null) result.envelope = envelope;
    return result;
  }

  GoingOfflineNotice._();

  factory GoingOfflineNotice.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GoingOfflineNotice()..mergeFromBuffer(data, registry);
  factory GoingOfflineNotice.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GoingOfflineNotice()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'GoingOfflineNotice',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: GoingOfflineNotice.$_createMessage)
    ..aOM<SignedEnvelope>(1, _omitFieldNames ? '' : 'envelope',
        subBuilder: SignedEnvelope.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GoingOfflineNotice clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GoingOfflineNotice copyWith(void Function(GoingOfflineNotice) updates) =>
      super.copyWith((message) => updates(message as GoingOfflineNotice))
          as GoingOfflineNotice;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use GoingOfflineNotice() / GoingOfflineNotice.new instead')
  static GoingOfflineNotice create() => GoingOfflineNotice._();
  static $pb.GeneratedMessage $_createMessage() => GoingOfflineNotice._();
  @$core.override
  GoingOfflineNotice createEmptyInstance() => GoingOfflineNotice._();
  @$core.pragma('dart2js:noInline')
  static GoingOfflineNotice getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<GoingOfflineNotice>(
          GoingOfflineNotice.$_createMessage);
  static GoingOfflineNotice? _defaultInstance;

  @$pb.TagNumber(1)
  SignedEnvelope get envelope => $_getN(0);
  @$pb.TagNumber(1)
  set envelope(SignedEnvelope value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasEnvelope() => $_has(0);
  @$pb.TagNumber(1)
  void clearEnvelope() => $_clearField(1);
  @$pb.TagNumber(1)
  SignedEnvelope ensureEnvelope() => $_ensure(0);
}

/// Canonical AuthGuard capability scope strings are defined in docs/protocol-v3.md:
///   - "session.read"         : read session history and catalogs
///   - "session.interact"     : send messages, answer approvals, mutate queue
///   - "files.project"        : read/write strictly inside registered project roots
///   - "files.host"           : arbitrary absolute host path access (high risk, default off)
///   - "remote.host"          : launch matching baocode-server (PTY/FS/Git/LSP)
///   - "remote.host.readonly" : reserved read-only remote host mode
///   - "remote.tunnel.connect": dial outbound TCP targets from host B (default loopback only; non-loopback requires allowlist)
///   - "remote.local_tools"   : allow remote agents to invoke local tools on peer A
///   - "remote.ssh_jump"      : single-hop ProxyJump to non-BaoCode SSH hosts (max_hops = 1)
///   - "agent.cross_invoke"   : cross-machine agent delegation / review (#1658)
///   - "bot.mesh"             : cross-device bot sharing and messaging (#1760/#1773)
///   - "screen.view"          : view remote screen (global toggle AND per-peer grant)
///   - "screen.control"       : inject mouse/keyboard input (global toggle AND per-peer grant)
///   - "secrets.sync"         : cross-device encrypted config/secret sync (high risk)
///   - "group.admin"          : approve/revoke members in Mesh group roster
///
/// CapabilityGrant represents one persisted authorization entry enforced by the
/// host's local AuthGuard (state/mesh_policy.json).
class CapabilityGrant extends $pb.GeneratedMessage {
  factory CapabilityGrant({
    $core.String? scope,
    $core.bool? enabled,
    CapabilityGrantDuration? duration,
    $core.Iterable<$core.String>? allowlist,
    $core.int? maxHops,
    $core.String? maxRole,
    $fixnum.Int64? grantedAtMs,
    $fixnum.Int64? expiresAtMs,
  }) {
    final result = CapabilityGrant._();
    if (scope != null) result.scope = scope;
    if (enabled != null) result.enabled = enabled;
    if (duration != null) result.duration = duration;
    if (allowlist != null) result.allowlist.addAll(allowlist);
    if (maxHops != null) result.maxHops = maxHops;
    if (maxRole != null) result.maxRole = maxRole;
    if (grantedAtMs != null) result.grantedAtMs = grantedAtMs;
    if (expiresAtMs != null) result.expiresAtMs = expiresAtMs;
    return result;
  }

  CapabilityGrant._();

  factory CapabilityGrant.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      CapabilityGrant()..mergeFromBuffer(data, registry);
  factory CapabilityGrant.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      CapabilityGrant()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'CapabilityGrant',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: CapabilityGrant.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'scope')
    ..aOB(2, _omitFieldNames ? '' : 'enabled')
    ..aE<CapabilityGrantDuration>(3, _omitFieldNames ? '' : 'duration',
        enumValues: CapabilityGrantDuration.values)
    ..pPS(4, _omitFieldNames ? '' : 'allowlist')
    ..aI(5, _omitFieldNames ? '' : 'maxHops', fieldType: $pb.PbFieldType.OU3)
    ..aOS(6, _omitFieldNames ? '' : 'maxRole')
    ..aInt64(7, _omitFieldNames ? '' : 'grantedAtMs')
    ..aInt64(8, _omitFieldNames ? '' : 'expiresAtMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CapabilityGrant clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CapabilityGrant copyWith(void Function(CapabilityGrant) updates) =>
      super.copyWith((message) => updates(message as CapabilityGrant))
          as CapabilityGrant;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use CapabilityGrant() / CapabilityGrant.new instead')
  static CapabilityGrant create() => CapabilityGrant._();
  static $pb.GeneratedMessage $_createMessage() => CapabilityGrant._();
  @$core.override
  CapabilityGrant createEmptyInstance() => CapabilityGrant._();
  @$core.pragma('dart2js:noInline')
  static CapabilityGrant getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<CapabilityGrant>(
          CapabilityGrant.$_createMessage);
  static CapabilityGrant? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get scope => $_getSZ(0);
  @$pb.TagNumber(1)
  set scope($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasScope() => $_has(0);
  @$pb.TagNumber(1)
  void clearScope() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.bool get enabled => $_getBF(1);
  @$pb.TagNumber(2)
  set enabled($core.bool value) => $_setBool(1, value);
  @$pb.TagNumber(2)
  $core.bool hasEnabled() => $_has(1);
  @$pb.TagNumber(2)
  void clearEnabled() => $_clearField(2);

  @$pb.TagNumber(3)
  CapabilityGrantDuration get duration => $_getN(2);
  @$pb.TagNumber(3)
  set duration(CapabilityGrantDuration value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasDuration() => $_has(2);
  @$pb.TagNumber(3)
  void clearDuration() => $_clearField(3);

  /// Optional allowlist constraints (e.g. allowed SSH jump host aliases for
  /// "remote.ssh_jump", allowed "host:port" targets for "remote.tunnel.connect",
  /// allowed project IDs for "files.project").
  @$pb.TagNumber(4)
  $pb.PbList<$core.String> get allowlist => $_getList(3);

  /// Transitive hop ceiling:
  ///   - 0: no transitive forwarding permitted (default / non-jump scopes).
  ///   - 1: strict single-hop allowed (for "remote.ssh_jump", enforced structurally).
  ///   - > 1: invalid and rejected by host AuthGuard.
  @$pb.TagNumber(5)
  $core.int get maxHops => $_getIZ(4);
  @$pb.TagNumber(5)
  set maxHops($core.int value) => $_setUnsignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasMaxHops() => $_has(4);
  @$pb.TagNumber(5)
  void clearMaxHops() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get maxRole => $_getSZ(5);
  @$pb.TagNumber(6)
  set maxRole($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasMaxRole() => $_has(5);
  @$pb.TagNumber(6)
  void clearMaxRole() => $_clearField(6);

  @$pb.TagNumber(7)
  $fixnum.Int64 get grantedAtMs => $_getI64(6);
  @$pb.TagNumber(7)
  set grantedAtMs($fixnum.Int64 value) => $_setInt64(6, value);
  @$pb.TagNumber(7)
  $core.bool hasGrantedAtMs() => $_has(6);
  @$pb.TagNumber(7)
  void clearGrantedAtMs() => $_clearField(7);

  @$pb.TagNumber(8)
  $fixnum.Int64 get expiresAtMs => $_getI64(7);
  @$pb.TagNumber(8)
  set expiresAtMs($fixnum.Int64 value) => $_setInt64(7, value);
  @$pb.TagNumber(8)
  $core.bool hasExpiresAtMs() => $_has(7);
  @$pb.TagNumber(8)
  void clearExpiresAtMs() => $_clearField(8);
}

/// CapabilityPolicy summarizes the authoritative per-peer policy on the host.
class CapabilityPolicy extends $pb.GeneratedMessage {
  factory CapabilityPolicy({
    $core.List<$core.int>? peerDeviceId,
    $fixnum.Int64? policyRevision,
    $core.Iterable<CapabilityGrant>? grants,
  }) {
    final result = CapabilityPolicy._();
    if (peerDeviceId != null) result.peerDeviceId = peerDeviceId;
    if (policyRevision != null) result.policyRevision = policyRevision;
    if (grants != null) result.grants.addAll(grants);
    return result;
  }

  CapabilityPolicy._();

  factory CapabilityPolicy.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      CapabilityPolicy()..mergeFromBuffer(data, registry);
  factory CapabilityPolicy.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      CapabilityPolicy()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'CapabilityPolicy',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: CapabilityPolicy.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'peerDeviceId', $pb.PbFieldType.OY)
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'policyRevision', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..pPM<CapabilityGrant>(3, _omitFieldNames ? '' : 'grants',
        subBuilder: CapabilityGrant.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CapabilityPolicy clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CapabilityPolicy copyWith(void Function(CapabilityPolicy) updates) =>
      super.copyWith((message) => updates(message as CapabilityPolicy))
          as CapabilityPolicy;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use CapabilityPolicy() / CapabilityPolicy.new instead')
  static CapabilityPolicy create() => CapabilityPolicy._();
  static $pb.GeneratedMessage $_createMessage() => CapabilityPolicy._();
  @$core.override
  CapabilityPolicy createEmptyInstance() => CapabilityPolicy._();
  @$core.pragma('dart2js:noInline')
  static CapabilityPolicy getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<CapabilityPolicy>(
          CapabilityPolicy.$_createMessage);
  static CapabilityPolicy? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get peerDeviceId => $_getN(0);
  @$pb.TagNumber(1)
  set peerDeviceId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasPeerDeviceId() => $_has(0);
  @$pb.TagNumber(1)
  void clearPeerDeviceId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get policyRevision => $_getI64(1);
  @$pb.TagNumber(2)
  set policyRevision($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasPolicyRevision() => $_has(1);
  @$pb.TagNumber(2)
  void clearPolicyRevision() => $_clearField(2);

  @$pb.TagNumber(3)
  $pb.PbList<CapabilityGrant> get grants => $_getList(2);
}

/// CapabilityRequest asks the host (or paired admin mobile) to grant an
/// additional capability scope after receiving ERROR_CODE_PERMISSION_REQUIRED.
class CapabilityRequest extends $pb.GeneratedMessage {
  factory CapabilityRequest({
    $core.String? scope,
    $core.String? scopeDetail,
    CapabilityGrantDuration? requestedDuration,
    $core.String? reason,
    $core.Iterable<$core.String>? requestedAllowlist,
  }) {
    final result = CapabilityRequest._();
    if (scope != null) result.scope = scope;
    if (scopeDetail != null) result.scopeDetail = scopeDetail;
    if (requestedDuration != null) result.requestedDuration = requestedDuration;
    if (reason != null) result.reason = reason;
    if (requestedAllowlist != null)
      result.requestedAllowlist.addAll(requestedAllowlist);
    return result;
  }

  CapabilityRequest._();

  factory CapabilityRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      CapabilityRequest()..mergeFromBuffer(data, registry);
  factory CapabilityRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      CapabilityRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'CapabilityRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: CapabilityRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'scope')
    ..aOS(2, _omitFieldNames ? '' : 'scopeDetail')
    ..aE<CapabilityGrantDuration>(3, _omitFieldNames ? '' : 'requestedDuration',
        enumValues: CapabilityGrantDuration.values)
    ..aOS(4, _omitFieldNames ? '' : 'reason')
    ..pPS(5, _omitFieldNames ? '' : 'requestedAllowlist')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CapabilityRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CapabilityRequest copyWith(void Function(CapabilityRequest) updates) =>
      super.copyWith((message) => updates(message as CapabilityRequest))
          as CapabilityRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use CapabilityRequest() / CapabilityRequest.new instead')
  static CapabilityRequest create() => CapabilityRequest._();
  static $pb.GeneratedMessage $_createMessage() => CapabilityRequest._();
  @$core.override
  CapabilityRequest createEmptyInstance() => CapabilityRequest._();
  @$core.pragma('dart2js:noInline')
  static CapabilityRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<CapabilityRequest>(
          CapabilityRequest.$_createMessage);
  static CapabilityRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get scope => $_getSZ(0);
  @$pb.TagNumber(1)
  set scope($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasScope() => $_has(0);
  @$pb.TagNumber(1)
  void clearScope() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get scopeDetail => $_getSZ(1);
  @$pb.TagNumber(2)
  set scopeDetail($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasScopeDetail() => $_has(1);
  @$pb.TagNumber(2)
  void clearScopeDetail() => $_clearField(2);

  @$pb.TagNumber(3)
  CapabilityGrantDuration get requestedDuration => $_getN(2);
  @$pb.TagNumber(3)
  set requestedDuration(CapabilityGrantDuration value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasRequestedDuration() => $_has(2);
  @$pb.TagNumber(3)
  void clearRequestedDuration() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get reason => $_getSZ(3);
  @$pb.TagNumber(4)
  set reason($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasReason() => $_has(3);
  @$pb.TagNumber(4)
  void clearReason() => $_clearField(4);

  @$pb.TagNumber(5)
  $pb.PbList<$core.String> get requestedAllowlist => $_getList(4);
}

/// CapabilityDecision responds to a CapabilityRequest.
class CapabilityDecision extends $pb.GeneratedMessage {
  factory CapabilityDecision({
    $core.String? scope,
    $core.bool? approved,
    CapabilityGrant? grant,
    $fixnum.Int64? newPolicyRevision,
    $1.ProtocolError? error,
  }) {
    final result = CapabilityDecision._();
    if (scope != null) result.scope = scope;
    if (approved != null) result.approved = approved;
    if (grant != null) result.grant = grant;
    if (newPolicyRevision != null) result.newPolicyRevision = newPolicyRevision;
    if (error != null) result.error = error;
    return result;
  }

  CapabilityDecision._();

  factory CapabilityDecision.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      CapabilityDecision()..mergeFromBuffer(data, registry);
  factory CapabilityDecision.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      CapabilityDecision()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'CapabilityDecision',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: CapabilityDecision.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'scope')
    ..aOB(2, _omitFieldNames ? '' : 'approved')
    ..aOM<CapabilityGrant>(3, _omitFieldNames ? '' : 'grant',
        subBuilder: CapabilityGrant.$_createMessage)
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'newPolicyRevision', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOM<$1.ProtocolError>(5, _omitFieldNames ? '' : 'error',
        subBuilder: $1.ProtocolError.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CapabilityDecision clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CapabilityDecision copyWith(void Function(CapabilityDecision) updates) =>
      super.copyWith((message) => updates(message as CapabilityDecision))
          as CapabilityDecision;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use CapabilityDecision() / CapabilityDecision.new instead')
  static CapabilityDecision create() => CapabilityDecision._();
  static $pb.GeneratedMessage $_createMessage() => CapabilityDecision._();
  @$core.override
  CapabilityDecision createEmptyInstance() => CapabilityDecision._();
  @$core.pragma('dart2js:noInline')
  static CapabilityDecision getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<CapabilityDecision>(
          CapabilityDecision.$_createMessage);
  static CapabilityDecision? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get scope => $_getSZ(0);
  @$pb.TagNumber(1)
  set scope($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasScope() => $_has(0);
  @$pb.TagNumber(1)
  void clearScope() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.bool get approved => $_getBF(1);
  @$pb.TagNumber(2)
  set approved($core.bool value) => $_setBool(1, value);
  @$pb.TagNumber(2)
  $core.bool hasApproved() => $_has(1);
  @$pb.TagNumber(2)
  void clearApproved() => $_clearField(2);

  @$pb.TagNumber(3)
  CapabilityGrant get grant => $_getN(2);
  @$pb.TagNumber(3)
  set grant(CapabilityGrant value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasGrant() => $_has(2);
  @$pb.TagNumber(3)
  void clearGrant() => $_clearField(3);
  @$pb.TagNumber(3)
  CapabilityGrant ensureGrant() => $_ensure(2);

  @$pb.TagNumber(4)
  $fixnum.Int64 get newPolicyRevision => $_getI64(3);
  @$pb.TagNumber(4)
  set newPolicyRevision($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasNewPolicyRevision() => $_has(3);
  @$pb.TagNumber(4)
  void clearNewPolicyRevision() => $_clearField(4);

  @$pb.TagNumber(5)
  $1.ProtocolError get error => $_getN(4);
  @$pb.TagNumber(5)
  set error($1.ProtocolError value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasError() => $_has(4);
  @$pb.TagNumber(5)
  void clearError() => $_clearField(5);
  @$pb.TagNumber(5)
  $1.ProtocolError ensureError() => $_ensure(4);
}

/// PolicyChangedEvent notifies a peer immediately whenever any capability is
/// updated or revoked. The host concurrently terminates all active streams
/// bound to revoked scopes within milliseconds.
class PolicyChangedEvent extends $pb.GeneratedMessage {
  factory PolicyChangedEvent({
    $fixnum.Int64? policyRevision,
    $core.Iterable<$core.String>? grantedCapabilities,
    $core.Iterable<$core.String>? revokedCapabilities,
    $core.bool? peerRevoked,
    $1.ProtocolError? reason,
  }) {
    final result = PolicyChangedEvent._();
    if (policyRevision != null) result.policyRevision = policyRevision;
    if (grantedCapabilities != null)
      result.grantedCapabilities.addAll(grantedCapabilities);
    if (revokedCapabilities != null)
      result.revokedCapabilities.addAll(revokedCapabilities);
    if (peerRevoked != null) result.peerRevoked = peerRevoked;
    if (reason != null) result.reason = reason;
    return result;
  }

  PolicyChangedEvent._();

  factory PolicyChangedEvent.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      PolicyChangedEvent()..mergeFromBuffer(data, registry);
  factory PolicyChangedEvent.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      PolicyChangedEvent()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'PolicyChangedEvent',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: PolicyChangedEvent.$_createMessage)
    ..a<$fixnum.Int64>(
        1, _omitFieldNames ? '' : 'policyRevision', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..pPS(2, _omitFieldNames ? '' : 'grantedCapabilities')
    ..pPS(3, _omitFieldNames ? '' : 'revokedCapabilities')
    ..aOB(4, _omitFieldNames ? '' : 'peerRevoked')
    ..aOM<$1.ProtocolError>(5, _omitFieldNames ? '' : 'reason',
        subBuilder: $1.ProtocolError.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  PolicyChangedEvent clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  PolicyChangedEvent copyWith(void Function(PolicyChangedEvent) updates) =>
      super.copyWith((message) => updates(message as PolicyChangedEvent))
          as PolicyChangedEvent;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use PolicyChangedEvent() / PolicyChangedEvent.new instead')
  static PolicyChangedEvent create() => PolicyChangedEvent._();
  static $pb.GeneratedMessage $_createMessage() => PolicyChangedEvent._();
  @$core.override
  PolicyChangedEvent createEmptyInstance() => PolicyChangedEvent._();
  @$core.pragma('dart2js:noInline')
  static PolicyChangedEvent getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<PolicyChangedEvent>(
          PolicyChangedEvent.$_createMessage);
  static PolicyChangedEvent? _defaultInstance;

  @$pb.TagNumber(1)
  $fixnum.Int64 get policyRevision => $_getI64(0);
  @$pb.TagNumber(1)
  set policyRevision($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasPolicyRevision() => $_has(0);
  @$pb.TagNumber(1)
  void clearPolicyRevision() => $_clearField(1);

  @$pb.TagNumber(2)
  $pb.PbList<$core.String> get grantedCapabilities => $_getList(1);

  @$pb.TagNumber(3)
  $pb.PbList<$core.String> get revokedCapabilities => $_getList(2);

  @$pb.TagNumber(4)
  $core.bool get peerRevoked => $_getBF(3);
  @$pb.TagNumber(4)
  set peerRevoked($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasPeerRevoked() => $_has(3);
  @$pb.TagNumber(4)
  void clearPeerRevoked() => $_clearField(4);

  @$pb.TagNumber(5)
  $1.ProtocolError get reason => $_getN(4);
  @$pb.TagNumber(5)
  set reason($1.ProtocolError value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasReason() => $_has(4);
  @$pb.TagNumber(5)
  void clearReason() => $_clearField(5);
  @$pb.TagNumber(5)
  $1.ProtocolError ensureReason() => $_ensure(4);
}

const $core.bool _omitFieldNames =
    $core.bool.fromEnvironment('protobuf.omit_field_names');
const $core.bool _omitMessageNames =
    $core.bool.fromEnvironment('protobuf.omit_message_names');
