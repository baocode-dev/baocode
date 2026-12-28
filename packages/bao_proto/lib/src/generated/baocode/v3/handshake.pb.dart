// This is a generated file - do not edit.
//
// Generated from baocode/v3/handshake.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;

import 'package:fixnum/fixnum.dart' as $fixnum;
import 'package:protobuf/protobuf.dart' as $pb;

import 'envelope.pb.dart' as $0;
import 'handshake.pbenum.dart';

export 'package:protobuf/protobuf.dart' show GeneratedMessageGenericExtensions;

export 'handshake.pbenum.dart';

/// RelayHint lists routing metadata returned during handshake so peers persist
/// fresh home relay and direct address hints without separate RPC round trips.
///
/// Control 4 KiB budget: limit relays, addrs, and public_hosts to at most 8
/// entries each inside SyncHello (max 128 B per relay/public_host string,
/// max 64 B per addr string).
class RelayHint extends $pb.GeneratedMessage {
  factory RelayHint({
    $core.Iterable<$core.String>? relays,
    $core.Iterable<$core.String>? addrs,
    $core.bool? directOnly,
    $fixnum.Int64? relayDirVersion,
    $core.Iterable<$core.String>? publicHosts,
  }) {
    final result = RelayHint._();
    if (relays != null) result.relays.addAll(relays);
    if (addrs != null) result.addrs.addAll(addrs);
    if (directOnly != null) result.directOnly = directOnly;
    if (relayDirVersion != null) result.relayDirVersion = relayDirVersion;
    if (publicHosts != null) result.publicHosts.addAll(publicHosts);
    return result;
  }

  RelayHint._();

  factory RelayHint.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RelayHint()..mergeFromBuffer(data, registry);
  factory RelayHint.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RelayHint()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RelayHint',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RelayHint.$_createMessage)
    ..pPS(1, _omitFieldNames ? '' : 'relays')
    ..pPS(2, _omitFieldNames ? '' : 'addrs')
    ..aOB(3, _omitFieldNames ? '' : 'directOnly')
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'relayDirVersion', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..pPS(5, _omitFieldNames ? '' : 'publicHosts')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RelayHint clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RelayHint copyWith(void Function(RelayHint) updates) =>
      super.copyWith((message) => updates(message as RelayHint)) as RelayHint;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RelayHint() / RelayHint.new instead')
  static RelayHint create() => RelayHint._();
  static $pb.GeneratedMessage $_createMessage() => RelayHint._();
  @$core.override
  RelayHint createEmptyInstance() => RelayHint._();
  @$core.pragma('dart2js:noInline')
  static RelayHint getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<RelayHint>(RelayHint.$_createMessage);
  static RelayHint? _defaultInstance;

  @$pb.TagNumber(1)
  $pb.PbList<$core.String> get relays => $_getList(0);

  @$pb.TagNumber(2)
  $pb.PbList<$core.String> get addrs => $_getList(1);

  @$pb.TagNumber(3)
  $core.bool get directOnly => $_getBF(2);
  @$pb.TagNumber(3)
  set directOnly($core.bool value) => $_setBool(2, value);
  @$pb.TagNumber(3)
  $core.bool hasDirectOnly() => $_has(2);
  @$pb.TagNumber(3)
  void clearDirectOnly() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get relayDirVersion => $_getI64(3);
  @$pb.TagNumber(4)
  set relayDirVersion($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasRelayDirVersion() => $_has(3);
  @$pb.TagNumber(4)
  void clearRelayDirVersion() => $_clearField(4);

  @$pb.TagNumber(5)
  $pb.PbList<$core.String> get publicHosts => $_getList(4);
}

/// DeviceSummary carries compact peer identity and runtime metadata exchanged in
/// SyncHello / SyncHelloAck.
///
/// Control 4 KiB budget inside SyncHello: name <= 64 B, os_kind <= 16 B,
/// os_version <= 32 B, app_version <= 32 B.
class DeviceSummary extends $pb.GeneratedMessage {
  factory DeviceSummary({
    $core.List<$core.int>? deviceId,
    $core.String? name,
    $core.String? osKind,
    $core.String? osVersion,
    $core.String? appVersion,
    ClientProfile? profile,
    HostRunState? runState,
    $core.bool? portable,
    RelayHint? routes,
  }) {
    final result = DeviceSummary._();
    if (deviceId != null) result.deviceId = deviceId;
    if (name != null) result.name = name;
    if (osKind != null) result.osKind = osKind;
    if (osVersion != null) result.osVersion = osVersion;
    if (appVersion != null) result.appVersion = appVersion;
    if (profile != null) result.profile = profile;
    if (runState != null) result.runState = runState;
    if (portable != null) result.portable = portable;
    if (routes != null) result.routes = routes;
    return result;
  }

  DeviceSummary._();

  factory DeviceSummary.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      DeviceSummary()..mergeFromBuffer(data, registry);
  factory DeviceSummary.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      DeviceSummary()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'DeviceSummary',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: DeviceSummary.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'deviceId', $pb.PbFieldType.OY)
    ..aOS(2, _omitFieldNames ? '' : 'name')
    ..aOS(3, _omitFieldNames ? '' : 'osKind')
    ..aOS(4, _omitFieldNames ? '' : 'osVersion')
    ..aOS(5, _omitFieldNames ? '' : 'appVersion')
    ..aE<ClientProfile>(6, _omitFieldNames ? '' : 'profile',
        enumValues: ClientProfile.values)
    ..aE<HostRunState>(7, _omitFieldNames ? '' : 'runState',
        enumValues: HostRunState.values)
    ..aOB(8, _omitFieldNames ? '' : 'portable')
    ..aOM<RelayHint>(9, _omitFieldNames ? '' : 'routes',
        subBuilder: RelayHint.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  DeviceSummary clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  DeviceSummary copyWith(void Function(DeviceSummary) updates) =>
      super.copyWith((message) => updates(message as DeviceSummary))
          as DeviceSummary;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use DeviceSummary() / DeviceSummary.new instead')
  static DeviceSummary create() => DeviceSummary._();
  static $pb.GeneratedMessage $_createMessage() => DeviceSummary._();
  @$core.override
  DeviceSummary createEmptyInstance() => DeviceSummary._();
  @$core.pragma('dart2js:noInline')
  static DeviceSummary getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<DeviceSummary>(
          DeviceSummary.$_createMessage);
  static DeviceSummary? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get deviceId => $_getN(0);
  @$pb.TagNumber(1)
  set deviceId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasDeviceId() => $_has(0);
  @$pb.TagNumber(1)
  void clearDeviceId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get name => $_getSZ(1);
  @$pb.TagNumber(2)
  set name($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasName() => $_has(1);
  @$pb.TagNumber(2)
  void clearName() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get osKind => $_getSZ(2);
  @$pb.TagNumber(3)
  set osKind($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasOsKind() => $_has(2);
  @$pb.TagNumber(3)
  void clearOsKind() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get osVersion => $_getSZ(3);
  @$pb.TagNumber(4)
  set osVersion($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasOsVersion() => $_has(3);
  @$pb.TagNumber(4)
  void clearOsVersion() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get appVersion => $_getSZ(4);
  @$pb.TagNumber(5)
  set appVersion($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasAppVersion() => $_has(4);
  @$pb.TagNumber(5)
  void clearAppVersion() => $_clearField(5);

  @$pb.TagNumber(6)
  ClientProfile get profile => $_getN(5);
  @$pb.TagNumber(6)
  set profile(ClientProfile value) => $_setField(6, value);
  @$pb.TagNumber(6)
  $core.bool hasProfile() => $_has(5);
  @$pb.TagNumber(6)
  void clearProfile() => $_clearField(6);

  @$pb.TagNumber(7)
  HostRunState get runState => $_getN(6);
  @$pb.TagNumber(7)
  set runState(HostRunState value) => $_setField(7, value);
  @$pb.TagNumber(7)
  $core.bool hasRunState() => $_has(6);
  @$pb.TagNumber(7)
  void clearRunState() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.bool get portable => $_getBF(7);
  @$pb.TagNumber(8)
  set portable($core.bool value) => $_setBool(7, value);
  @$pb.TagNumber(8)
  $core.bool hasPortable() => $_has(7);
  @$pb.TagNumber(8)
  void clearPortable() => $_clearField(8);

  @$pb.TagNumber(9)
  RelayHint get routes => $_getN(8);
  @$pb.TagNumber(9)
  set routes(RelayHint value) => $_setField(9, value);
  @$pb.TagNumber(9)
  $core.bool hasRoutes() => $_has(8);
  @$pb.TagNumber(9)
  void clearRoutes() => $_clearField(9);
  @$pb.TagNumber(9)
  RelayHint ensureRoutes() => $_ensure(8);
}

/// EtagCursor carries client-cached ETags for low-churn static resources so
/// unchanged dictionaries consume zero bytes on reconnect.
///
/// Control 4 KiB budget inside SyncHello: each ETag string <= 64 B.
class EtagCursor extends $pb.GeneratedMessage {
  factory EtagCursor({
    $core.String? modelsEtag,
    $core.String? botsPersonaEtag,
    $core.String? groupsRulesEtag,
    $core.String? projectIconsEtag,
    $core.String? extensionsEtag,
    $core.String? relayDirEtag,
  }) {
    final result = EtagCursor._();
    if (modelsEtag != null) result.modelsEtag = modelsEtag;
    if (botsPersonaEtag != null) result.botsPersonaEtag = botsPersonaEtag;
    if (groupsRulesEtag != null) result.groupsRulesEtag = groupsRulesEtag;
    if (projectIconsEtag != null) result.projectIconsEtag = projectIconsEtag;
    if (extensionsEtag != null) result.extensionsEtag = extensionsEtag;
    if (relayDirEtag != null) result.relayDirEtag = relayDirEtag;
    return result;
  }

  EtagCursor._();

  factory EtagCursor.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      EtagCursor()..mergeFromBuffer(data, registry);
  factory EtagCursor.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      EtagCursor()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'EtagCursor',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: EtagCursor.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'modelsEtag')
    ..aOS(2, _omitFieldNames ? '' : 'botsPersonaEtag')
    ..aOS(3, _omitFieldNames ? '' : 'groupsRulesEtag')
    ..aOS(4, _omitFieldNames ? '' : 'projectIconsEtag')
    ..aOS(5, _omitFieldNames ? '' : 'extensionsEtag')
    ..aOS(6, _omitFieldNames ? '' : 'relayDirEtag')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  EtagCursor clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  EtagCursor copyWith(void Function(EtagCursor) updates) =>
      super.copyWith((message) => updates(message as EtagCursor)) as EtagCursor;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use EtagCursor() / EtagCursor.new instead')
  static EtagCursor create() => EtagCursor._();
  static $pb.GeneratedMessage $_createMessage() => EtagCursor._();
  @$core.override
  EtagCursor createEmptyInstance() => EtagCursor._();
  @$core.pragma('dart2js:noInline')
  static EtagCursor getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<EtagCursor>(EtagCursor.$_createMessage);
  static EtagCursor? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get modelsEtag => $_getSZ(0);
  @$pb.TagNumber(1)
  set modelsEtag($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasModelsEtag() => $_has(0);
  @$pb.TagNumber(1)
  void clearModelsEtag() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get botsPersonaEtag => $_getSZ(1);
  @$pb.TagNumber(2)
  set botsPersonaEtag($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasBotsPersonaEtag() => $_has(1);
  @$pb.TagNumber(2)
  void clearBotsPersonaEtag() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get groupsRulesEtag => $_getSZ(2);
  @$pb.TagNumber(3)
  set groupsRulesEtag($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasGroupsRulesEtag() => $_has(2);
  @$pb.TagNumber(3)
  void clearGroupsRulesEtag() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get projectIconsEtag => $_getSZ(3);
  @$pb.TagNumber(4)
  set projectIconsEtag($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasProjectIconsEtag() => $_has(3);
  @$pb.TagNumber(4)
  void clearProjectIconsEtag() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get extensionsEtag => $_getSZ(4);
  @$pb.TagNumber(5)
  set extensionsEtag($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasExtensionsEtag() => $_has(4);
  @$pb.TagNumber(5)
  void clearExtensionsEtag() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get relayDirEtag => $_getSZ(5);
  @$pb.TagNumber(6)
  set relayDirEtag($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasRelayDirEtag() => $_has(5);
  @$pb.TagNumber(6)
  void clearRelayDirEtag() => $_clearField(6);
}

/// ActiveChunkCursor tells the host which immutable history chunk IDs and tail
/// sequence the client already holds for an active session, group, or board
/// reopened inside the merged 1-RTT SyncHello frame.
///
/// Control 4 KiB budget: at most 16 entries in known_chunk_hashes (512 bytes)
/// and stream_id <= 128 B per cursor inside SyncHello. Deeper history cursors
/// MUST be sent via SessionSyncRequest on STREAM_KIND_RPC.
class ActiveChunkCursor extends $pb.GeneratedMessage {
  factory ActiveChunkCursor({
    $0.SyncStreamScope? scope,
    $core.String? streamId,
    $fixnum.Int64? epoch,
    $fixnum.Int64? tailSeq,
    $core.Iterable<$core.List<$core.int>>? knownChunkHashes,
    $core.int? viewportItems,
    $core.bool? readOnly,
  }) {
    final result = ActiveChunkCursor._();
    if (scope != null) result.scope = scope;
    if (streamId != null) result.streamId = streamId;
    if (epoch != null) result.epoch = epoch;
    if (tailSeq != null) result.tailSeq = tailSeq;
    if (knownChunkHashes != null)
      result.knownChunkHashes.addAll(knownChunkHashes);
    if (viewportItems != null) result.viewportItems = viewportItems;
    if (readOnly != null) result.readOnly = readOnly;
    return result;
  }

  ActiveChunkCursor._();

  factory ActiveChunkCursor.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ActiveChunkCursor()..mergeFromBuffer(data, registry);
  factory ActiveChunkCursor.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ActiveChunkCursor()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ActiveChunkCursor',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ActiveChunkCursor.$_createMessage)
    ..aE<$0.SyncStreamScope>(1, _omitFieldNames ? '' : 'scope',
        enumValues: $0.SyncStreamScope.values)
    ..aOS(2, _omitFieldNames ? '' : 'streamId')
    ..a<$fixnum.Int64>(3, _omitFieldNames ? '' : 'epoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(4, _omitFieldNames ? '' : 'tailSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..p<$core.List<$core.int>>(
        5, _omitFieldNames ? '' : 'knownChunkHashes', $pb.PbFieldType.PY)
    ..aI(6, _omitFieldNames ? '' : 'viewportItems',
        fieldType: $pb.PbFieldType.OU3)
    ..aOB(7, _omitFieldNames ? '' : 'readOnly')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ActiveChunkCursor clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ActiveChunkCursor copyWith(void Function(ActiveChunkCursor) updates) =>
      super.copyWith((message) => updates(message as ActiveChunkCursor))
          as ActiveChunkCursor;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ActiveChunkCursor() / ActiveChunkCursor.new instead')
  static ActiveChunkCursor create() => ActiveChunkCursor._();
  static $pb.GeneratedMessage $_createMessage() => ActiveChunkCursor._();
  @$core.override
  ActiveChunkCursor createEmptyInstance() => ActiveChunkCursor._();
  @$core.pragma('dart2js:noInline')
  static ActiveChunkCursor getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ActiveChunkCursor>(
          ActiveChunkCursor.$_createMessage);
  static ActiveChunkCursor? _defaultInstance;

  /// Logical entity scope (renamed from stream_kind to avoid collision with
  /// envelope.StreamKind).
  @$pb.TagNumber(1)
  $0.SyncStreamScope get scope => $_getN(0);
  @$pb.TagNumber(1)
  set scope($0.SyncStreamScope value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasScope() => $_has(0);
  @$pb.TagNumber(1)
  void clearScope() => $_clearField(1);

  /// Entity identifier (session_id, group_id, or board_key).
  @$pb.TagNumber(2)
  $core.String get streamId => $_getSZ(1);
  @$pb.TagNumber(2)
  set streamId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasStreamId() => $_has(1);
  @$pb.TagNumber(2)
  void clearStreamId() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get epoch => $_getI64(2);
  @$pb.TagNumber(3)
  set epoch($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasEpoch() => $_has(2);
  @$pb.TagNumber(3)
  void clearEpoch() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get tailSeq => $_getI64(3);
  @$pb.TagNumber(4)
  set tailSeq($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasTailSeq() => $_has(3);
  @$pb.TagNumber(4)
  void clearTailSeq() => $_clearField(4);

  /// Opaque 32-byte chunk IDs generated by the host (newest-first, max 16 inside
  /// SyncHello). Clients MUST NOT recompute these hashes from decoded items.
  @$pb.TagNumber(5)
  $pb.PbList<$core.List<$core.int>> get knownChunkHashes => $_getList(4);

  @$pb.TagNumber(6)
  $core.int get viewportItems => $_getIZ(5);
  @$pb.TagNumber(6)
  set viewportItems($core.int value) => $_setUnsignedInt32(5, value);
  @$pb.TagNumber(6)
  $core.bool hasViewportItems() => $_has(5);
  @$pb.TagNumber(6)
  void clearViewportItems() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.bool get readOnly => $_getBF(6);
  @$pb.TagNumber(7)
  set readOnly($core.bool value) => $_setBool(6, value);
  @$pb.TagNumber(7)
  $core.bool hasReadOnly() => $_has(6);
  @$pb.TagNumber(7)
  void clearReadOnly() => $_clearField(7);
}

/// SyncHello is the client's first framed message on STREAM_KIND_CONTROL.
///
/// CONTROL 4 KiB HARD BUDGET:
///   - Encoded wire frame payload MUST NOT exceed 4,096 bytes.
///   - Max `subscriptions`: 3 cursors.
///   - Max `known_chunk_hashes` per cursor: 16 entries (512 B).
///   - Max `roster_head_ids`: 8 entries (256 B).
///   - Max `routes.{relays,addrs,public_hosts}`: 8 entries each
///     (<= 128 B per relay/public_host, <= 64 B per addr).
///   - String caps: DeviceSummary name <= 64 B, os_kind <= 16 B,
///     os_version <= 32 B, app_version <= 32 B; ETag <= 64 B each;
///     ActiveChunkCursor.stream_id <= 128 B; attempt_id <= 64 B.
///   - Client-side priority trimming (worst-case sum of caps is ~5.5 KiB > 4 KiB;
///     clients MUST trim before sending until the encoded FrameEnvelope fits
///     within 4,096 bytes):
///       1. Trim `device.routes` (`public_hosts`, then `addrs`, then extra
///          `relays` beyond the primary home relay).
///       2. Spill excess `subscriptions` cursors (and trim `known_chunk_hashes`
///          oldest-first) to follow-up `SessionSyncRequest` calls on
///          STREAM_KIND_RPC.
///       3. Trim `roster_head_ids` (spill to `RosterSyncRequest` on
///          STREAM_KIND_RPC).
///       4. Drop lowest-priority/unchanged `etags` (re-fetch via RPC); never
///          drop `proto_version`, `capabilities`, `device.device_id`,
///          `catalog_epoch`, or `catalog_seq`.
///   - Additional subscriptions or larger hash lists MUST use STREAM_KIND_RPC.
///
/// 0-RTT SECURITY INVARIANT:
///   - Hosts MUST determine early-data status strictly from the TLS/QUIC stack,
///     NEVER from any client-supplied field or flag.
///   - Hosts MUST immediately reject (SYNC_HELLO_STATUS_RETRY_1RTT) any 0-RTT
///     SyncHello containing `pairing_nonce`, `pairing_token`, or
///     `pairing_request = true`, or requesting any mutating action.
class SyncHello extends $pb.GeneratedMessage {
  factory SyncHello({
    $core.int? protoVersion,
    $fixnum.Int64? capabilities,
    $core.Iterable<$0.DictionaryId>? supportedDicts,
    $core.List<$core.int>? activeDictSha256,
    DeviceSummary? device,
    $fixnum.Int64? catalogEpoch,
    $fixnum.Int64? catalogSeq,
    EtagCursor? etags,
    $core.Iterable<ActiveChunkCursor>? subscriptions,
    $core.List<$core.int>? pushHash,
    $core.List<$core.int>? meHash,
    $core.List<$core.int>? pairingNonce,
    $core.List<$core.int>? pairingToken,
    $core.bool? pairingRequest,
    $core.Iterable<$core.List<$core.int>>? rosterHeadIds,
    $fixnum.Int64? knownPolicyRevision,
    $core.bool? away,
    $core.String? attemptId,
    $core.int? initialCatalogLimit,
    $core.List<$core.int>? lastAckedOpId,
  }) {
    final result = SyncHello._();
    if (protoVersion != null) result.protoVersion = protoVersion;
    if (capabilities != null) result.capabilities = capabilities;
    if (supportedDicts != null) result.supportedDicts.addAll(supportedDicts);
    if (activeDictSha256 != null) result.activeDictSha256 = activeDictSha256;
    if (device != null) result.device = device;
    if (catalogEpoch != null) result.catalogEpoch = catalogEpoch;
    if (catalogSeq != null) result.catalogSeq = catalogSeq;
    if (etags != null) result.etags = etags;
    if (subscriptions != null) result.subscriptions.addAll(subscriptions);
    if (pushHash != null) result.pushHash = pushHash;
    if (meHash != null) result.meHash = meHash;
    if (pairingNonce != null) result.pairingNonce = pairingNonce;
    if (pairingToken != null) result.pairingToken = pairingToken;
    if (pairingRequest != null) result.pairingRequest = pairingRequest;
    if (rosterHeadIds != null) result.rosterHeadIds.addAll(rosterHeadIds);
    if (knownPolicyRevision != null)
      result.knownPolicyRevision = knownPolicyRevision;
    if (away != null) result.away = away;
    if (attemptId != null) result.attemptId = attemptId;
    if (initialCatalogLimit != null)
      result.initialCatalogLimit = initialCatalogLimit;
    if (lastAckedOpId != null) result.lastAckedOpId = lastAckedOpId;
    return result;
  }

  SyncHello._();

  factory SyncHello.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SyncHello()..mergeFromBuffer(data, registry);
  factory SyncHello.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SyncHello()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SyncHello',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SyncHello.$_createMessage)
    ..aI(1, _omitFieldNames ? '' : 'protoVersion',
        fieldType: $pb.PbFieldType.OU3)
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'capabilities', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..pc<$0.DictionaryId>(
        3, _omitFieldNames ? '' : 'supportedDicts', $pb.PbFieldType.KE,
        valueOf: $0.DictionaryId.valueOf,
        enumValues: $0.DictionaryId.values,
        defaultEnumValue: $0.DictionaryId.DICTIONARY_ID_NONE)
    ..a<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'activeDictSha256', $pb.PbFieldType.OY)
    ..aOM<DeviceSummary>(5, _omitFieldNames ? '' : 'device',
        subBuilder: DeviceSummary.$_createMessage)
    ..a<$fixnum.Int64>(
        6, _omitFieldNames ? '' : 'catalogEpoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        7, _omitFieldNames ? '' : 'catalogSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOM<EtagCursor>(8, _omitFieldNames ? '' : 'etags',
        subBuilder: EtagCursor.$_createMessage)
    ..pPM<ActiveChunkCursor>(9, _omitFieldNames ? '' : 'subscriptions',
        subBuilder: ActiveChunkCursor.$_createMessage)
    ..a<$core.List<$core.int>>(
        10, _omitFieldNames ? '' : 'pushHash', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        11, _omitFieldNames ? '' : 'meHash', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        12, _omitFieldNames ? '' : 'pairingNonce', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        13, _omitFieldNames ? '' : 'pairingToken', $pb.PbFieldType.OY)
    ..aOB(14, _omitFieldNames ? '' : 'pairingRequest')
    ..p<$core.List<$core.int>>(
        15, _omitFieldNames ? '' : 'rosterHeadIds', $pb.PbFieldType.PY)
    ..a<$fixnum.Int64>(
        16, _omitFieldNames ? '' : 'knownPolicyRevision', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOB(17, _omitFieldNames ? '' : 'away')
    ..aOS(19, _omitFieldNames ? '' : 'attemptId')
    ..aI(20, _omitFieldNames ? '' : 'initialCatalogLimit',
        fieldType: $pb.PbFieldType.OU3)
    ..a<$core.List<$core.int>>(
        21, _omitFieldNames ? '' : 'lastAckedOpId', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SyncHello clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SyncHello copyWith(void Function(SyncHello) updates) =>
      super.copyWith((message) => updates(message as SyncHello)) as SyncHello;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SyncHello() / SyncHello.new instead')
  static SyncHello create() => SyncHello._();
  static $pb.GeneratedMessage $_createMessage() => SyncHello._();
  @$core.override
  SyncHello createEmptyInstance() => SyncHello._();
  @$core.pragma('dart2js:noInline')
  static SyncHello getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<SyncHello>(SyncHello.$_createMessage);
  static SyncHello? _defaultInstance;

  @$pb.TagNumber(1)
  $core.int get protoVersion => $_getIZ(0);
  @$pb.TagNumber(1)
  set protoVersion($core.int value) => $_setUnsignedInt32(0, value);
  @$pb.TagNumber(1)
  $core.bool hasProtoVersion() => $_has(0);
  @$pb.TagNumber(1)
  void clearProtoVersion() => $_clearField(1);

  /// Bitmask constructed from CapabilityBit indices: mask |= (1ULL << bit).
  @$pb.TagNumber(2)
  $fixnum.Int64 get capabilities => $_getI64(1);
  @$pb.TagNumber(2)
  set capabilities($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasCapabilities() => $_has(1);
  @$pb.TagNumber(2)
  void clearCapabilities() => $_clearField(2);

  @$pb.TagNumber(3)
  $pb.PbList<$0.DictionaryId> get supportedDicts => $_getList(2);

  @$pb.TagNumber(4)
  $core.List<$core.int> get activeDictSha256 => $_getN(3);
  @$pb.TagNumber(4)
  set activeDictSha256($core.List<$core.int> value) => $_setBytes(3, value);
  @$pb.TagNumber(4)
  $core.bool hasActiveDictSha256() => $_has(3);
  @$pb.TagNumber(4)
  void clearActiveDictSha256() => $_clearField(4);

  @$pb.TagNumber(5)
  DeviceSummary get device => $_getN(4);
  @$pb.TagNumber(5)
  set device(DeviceSummary value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasDevice() => $_has(4);
  @$pb.TagNumber(5)
  void clearDevice() => $_clearField(5);
  @$pb.TagNumber(5)
  DeviceSummary ensureDevice() => $_ensure(4);

  @$pb.TagNumber(6)
  $fixnum.Int64 get catalogEpoch => $_getI64(5);
  @$pb.TagNumber(6)
  set catalogEpoch($fixnum.Int64 value) => $_setInt64(5, value);
  @$pb.TagNumber(6)
  $core.bool hasCatalogEpoch() => $_has(5);
  @$pb.TagNumber(6)
  void clearCatalogEpoch() => $_clearField(6);

  @$pb.TagNumber(7)
  $fixnum.Int64 get catalogSeq => $_getI64(6);
  @$pb.TagNumber(7)
  set catalogSeq($fixnum.Int64 value) => $_setInt64(6, value);
  @$pb.TagNumber(7)
  $core.bool hasCatalogSeq() => $_has(6);
  @$pb.TagNumber(7)
  void clearCatalogSeq() => $_clearField(7);

  @$pb.TagNumber(8)
  EtagCursor get etags => $_getN(7);
  @$pb.TagNumber(8)
  set etags(EtagCursor value) => $_setField(8, value);
  @$pb.TagNumber(8)
  $core.bool hasEtags() => $_has(7);
  @$pb.TagNumber(8)
  void clearEtags() => $_clearField(8);
  @$pb.TagNumber(8)
  EtagCursor ensureEtags() => $_ensure(7);

  /// Max 3 entries inside SyncHello; overflow goes over STREAM_KIND_RPC.
  @$pb.TagNumber(9)
  $pb.PbList<ActiveChunkCursor> get subscriptions => $_getList(8);

  @$pb.TagNumber(10)
  $core.List<$core.int> get pushHash => $_getN(9);
  @$pb.TagNumber(10)
  set pushHash($core.List<$core.int> value) => $_setBytes(9, value);
  @$pb.TagNumber(10)
  $core.bool hasPushHash() => $_has(9);
  @$pb.TagNumber(10)
  void clearPushHash() => $_clearField(10);

  @$pb.TagNumber(11)
  $core.List<$core.int> get meHash => $_getN(10);
  @$pb.TagNumber(11)
  set meHash($core.List<$core.int> value) => $_setBytes(10, value);
  @$pb.TagNumber(11)
  $core.bool hasMeHash() => $_has(10);
  @$pb.TagNumber(11)
  void clearMeHash() => $_clearField(11);

  /// Pairing fields: strictly forbidden in QUIC 0-RTT early data. Hosts MUST
  /// reject with SYNC_HELLO_STATUS_RETRY_1RTT if present during TLS early data.
  @$pb.TagNumber(12)
  $core.List<$core.int> get pairingNonce => $_getN(11);
  @$pb.TagNumber(12)
  set pairingNonce($core.List<$core.int> value) => $_setBytes(11, value);
  @$pb.TagNumber(12)
  $core.bool hasPairingNonce() => $_has(11);
  @$pb.TagNumber(12)
  void clearPairingNonce() => $_clearField(12);

  @$pb.TagNumber(13)
  $core.List<$core.int> get pairingToken => $_getN(12);
  @$pb.TagNumber(13)
  set pairingToken($core.List<$core.int> value) => $_setBytes(12, value);
  @$pb.TagNumber(13)
  $core.bool hasPairingToken() => $_has(12);
  @$pb.TagNumber(13)
  void clearPairingToken() => $_clearField(13);

  @$pb.TagNumber(14)
  $core.bool get pairingRequest => $_getBF(13);
  @$pb.TagNumber(14)
  set pairingRequest($core.bool value) => $_setBool(13, value);
  @$pb.TagNumber(14)
  $core.bool hasPairingRequest() => $_has(13);
  @$pb.TagNumber(14)
  void clearPairingRequest() => $_clearField(14);

  /// Max 8 entries inside SyncHello; overflow goes over RosterSyncRequest RPC.
  @$pb.TagNumber(15)
  $pb.PbList<$core.List<$core.int>> get rosterHeadIds => $_getList(14);

  @$pb.TagNumber(16)
  $fixnum.Int64 get knownPolicyRevision => $_getI64(15);
  @$pb.TagNumber(16)
  set knownPolicyRevision($fixnum.Int64 value) => $_setInt64(15, value);
  @$pb.TagNumber(16)
  $core.bool hasKnownPolicyRevision() => $_has(15);
  @$pb.TagNumber(16)
  void clearKnownPolicyRevision() => $_clearField(16);

  @$pb.TagNumber(17)
  $core.bool get away => $_getBF(16);
  @$pb.TagNumber(17)
  set away($core.bool value) => $_setBool(16, value);
  @$pb.TagNumber(17)
  $core.bool hasAway() => $_has(16);
  @$pb.TagNumber(17)
  void clearAway() => $_clearField(17);

  @$pb.TagNumber(19)
  $core.String get attemptId => $_getSZ(17);
  @$pb.TagNumber(19)
  set attemptId($core.String value) => $_setString(17, value);
  @$pb.TagNumber(19)
  $core.bool hasAttemptId() => $_has(17);
  @$pb.TagNumber(19)
  void clearAttemptId() => $_clearField(19);

  @$pb.TagNumber(20)
  $core.int get initialCatalogLimit => $_getIZ(18);
  @$pb.TagNumber(20)
  set initialCatalogLimit($core.int value) => $_setUnsignedInt32(18, value);
  @$pb.TagNumber(20)
  $core.bool hasInitialCatalogLimit() => $_has(18);
  @$pb.TagNumber(20)
  void clearInitialCatalogLimit() => $_clearField(20);

  @$pb.TagNumber(21)
  $core.List<$core.int> get lastAckedOpId => $_getN(19);
  @$pb.TagNumber(21)
  set lastAckedOpId($core.List<$core.int> value) => $_setBytes(19, value);
  @$pb.TagNumber(21)
  $core.bool hasLastAckedOpId() => $_has(19);
  @$pb.TagNumber(21)
  void clearLastAckedOpId() => $_clearField(21);
}

/// SyncHelloAck is the server's Frame 1 response to SyncHello (< 3 KiB target).
class SyncHelloAck extends $pb.GeneratedMessage {
  factory SyncHelloAck({
    SyncHelloStatus? status,
    $core.int? protoVersion,
    $fixnum.Int64? negotiatedCapabilities,
    $0.DictionaryId? activeDictId,
    $core.List<$core.int>? activeDictSha256,
    DeviceSummary? host,
    $fixnum.Int64? catalogEpoch,
    $fixnum.Int64? catalogSeq,
    $core.bool? catalogDeltaAvailable,
    EtagCursor? currentEtags,
    $core.bool? needPushUpdate,
    $core.bool? needMeUpdate,
    $core.Iterable<$core.String>? grantedCapabilities,
    $core.Iterable<$core.String>? requestableCapabilities,
    $fixnum.Int64? policyRevision,
    $core.Iterable<$core.List<$core.int>>? rosterHeadIds,
    $core.List<$core.int>? pairingNonce,
    $core.int? suggestedBatchMs,
    $0.ProtocolError? error,
    $core.bool? earlyDataAccepted,
    $core.int? serverHelloUs,
    $core.int? controlMaxFrameBytes,
    $core.int? maxConcurrentBidiStreams,
  }) {
    final result = SyncHelloAck._();
    if (status != null) result.status = status;
    if (protoVersion != null) result.protoVersion = protoVersion;
    if (negotiatedCapabilities != null)
      result.negotiatedCapabilities = negotiatedCapabilities;
    if (activeDictId != null) result.activeDictId = activeDictId;
    if (activeDictSha256 != null) result.activeDictSha256 = activeDictSha256;
    if (host != null) result.host = host;
    if (catalogEpoch != null) result.catalogEpoch = catalogEpoch;
    if (catalogSeq != null) result.catalogSeq = catalogSeq;
    if (catalogDeltaAvailable != null)
      result.catalogDeltaAvailable = catalogDeltaAvailable;
    if (currentEtags != null) result.currentEtags = currentEtags;
    if (needPushUpdate != null) result.needPushUpdate = needPushUpdate;
    if (needMeUpdate != null) result.needMeUpdate = needMeUpdate;
    if (grantedCapabilities != null)
      result.grantedCapabilities.addAll(grantedCapabilities);
    if (requestableCapabilities != null)
      result.requestableCapabilities.addAll(requestableCapabilities);
    if (policyRevision != null) result.policyRevision = policyRevision;
    if (rosterHeadIds != null) result.rosterHeadIds.addAll(rosterHeadIds);
    if (pairingNonce != null) result.pairingNonce = pairingNonce;
    if (suggestedBatchMs != null) result.suggestedBatchMs = suggestedBatchMs;
    if (error != null) result.error = error;
    if (earlyDataAccepted != null) result.earlyDataAccepted = earlyDataAccepted;
    if (serverHelloUs != null) result.serverHelloUs = serverHelloUs;
    if (controlMaxFrameBytes != null)
      result.controlMaxFrameBytes = controlMaxFrameBytes;
    if (maxConcurrentBidiStreams != null)
      result.maxConcurrentBidiStreams = maxConcurrentBidiStreams;
    return result;
  }

  SyncHelloAck._();

  factory SyncHelloAck.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SyncHelloAck()..mergeFromBuffer(data, registry);
  factory SyncHelloAck.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SyncHelloAck()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SyncHelloAck',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SyncHelloAck.$_createMessage)
    ..aE<SyncHelloStatus>(1, _omitFieldNames ? '' : 'status',
        enumValues: SyncHelloStatus.values)
    ..aI(2, _omitFieldNames ? '' : 'protoVersion',
        fieldType: $pb.PbFieldType.OU3)
    ..a<$fixnum.Int64>(
        3, _omitFieldNames ? '' : 'negotiatedCapabilities', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aE<$0.DictionaryId>(4, _omitFieldNames ? '' : 'activeDictId',
        enumValues: $0.DictionaryId.values)
    ..a<$core.List<$core.int>>(
        5, _omitFieldNames ? '' : 'activeDictSha256', $pb.PbFieldType.OY)
    ..aOM<DeviceSummary>(6, _omitFieldNames ? '' : 'host',
        subBuilder: DeviceSummary.$_createMessage)
    ..a<$fixnum.Int64>(
        7, _omitFieldNames ? '' : 'catalogEpoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        8, _omitFieldNames ? '' : 'catalogSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOB(9, _omitFieldNames ? '' : 'catalogDeltaAvailable')
    ..aOM<EtagCursor>(10, _omitFieldNames ? '' : 'currentEtags',
        subBuilder: EtagCursor.$_createMessage)
    ..aOB(11, _omitFieldNames ? '' : 'needPushUpdate')
    ..aOB(12, _omitFieldNames ? '' : 'needMeUpdate')
    ..pPS(13, _omitFieldNames ? '' : 'grantedCapabilities')
    ..pPS(14, _omitFieldNames ? '' : 'requestableCapabilities')
    ..a<$fixnum.Int64>(
        15, _omitFieldNames ? '' : 'policyRevision', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..p<$core.List<$core.int>>(
        16, _omitFieldNames ? '' : 'rosterHeadIds', $pb.PbFieldType.PY)
    ..a<$core.List<$core.int>>(
        17, _omitFieldNames ? '' : 'pairingNonce', $pb.PbFieldType.OY)
    ..aI(18, _omitFieldNames ? '' : 'suggestedBatchMs',
        fieldType: $pb.PbFieldType.OU3)
    ..aOM<$0.ProtocolError>(19, _omitFieldNames ? '' : 'error',
        subBuilder: $0.ProtocolError.$_createMessage)
    ..aOB(20, _omitFieldNames ? '' : 'earlyDataAccepted')
    ..aI(21, _omitFieldNames ? '' : 'serverHelloUs',
        fieldType: $pb.PbFieldType.OU3)
    ..aI(22, _omitFieldNames ? '' : 'controlMaxFrameBytes',
        fieldType: $pb.PbFieldType.OU3)
    ..aI(23, _omitFieldNames ? '' : 'maxConcurrentBidiStreams',
        fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SyncHelloAck clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SyncHelloAck copyWith(void Function(SyncHelloAck) updates) =>
      super.copyWith((message) => updates(message as SyncHelloAck))
          as SyncHelloAck;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SyncHelloAck() / SyncHelloAck.new instead')
  static SyncHelloAck create() => SyncHelloAck._();
  static $pb.GeneratedMessage $_createMessage() => SyncHelloAck._();
  @$core.override
  SyncHelloAck createEmptyInstance() => SyncHelloAck._();
  @$core.pragma('dart2js:noInline')
  static SyncHelloAck getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<SyncHelloAck>(
          SyncHelloAck.$_createMessage);
  static SyncHelloAck? _defaultInstance;

  @$pb.TagNumber(1)
  SyncHelloStatus get status => $_getN(0);
  @$pb.TagNumber(1)
  set status(SyncHelloStatus value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasStatus() => $_has(0);
  @$pb.TagNumber(1)
  void clearStatus() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.int get protoVersion => $_getIZ(1);
  @$pb.TagNumber(2)
  set protoVersion($core.int value) => $_setUnsignedInt32(1, value);
  @$pb.TagNumber(2)
  $core.bool hasProtoVersion() => $_has(1);
  @$pb.TagNumber(2)
  void clearProtoVersion() => $_clearField(2);

  /// Intersection of client and server CapabilityBit masks.
  @$pb.TagNumber(3)
  $fixnum.Int64 get negotiatedCapabilities => $_getI64(2);
  @$pb.TagNumber(3)
  set negotiatedCapabilities($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasNegotiatedCapabilities() => $_has(2);
  @$pb.TagNumber(3)
  void clearNegotiatedCapabilities() => $_clearField(3);

  @$pb.TagNumber(4)
  $0.DictionaryId get activeDictId => $_getN(3);
  @$pb.TagNumber(4)
  set activeDictId($0.DictionaryId value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasActiveDictId() => $_has(3);
  @$pb.TagNumber(4)
  void clearActiveDictId() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.List<$core.int> get activeDictSha256 => $_getN(4);
  @$pb.TagNumber(5)
  set activeDictSha256($core.List<$core.int> value) => $_setBytes(4, value);
  @$pb.TagNumber(5)
  $core.bool hasActiveDictSha256() => $_has(4);
  @$pb.TagNumber(5)
  void clearActiveDictSha256() => $_clearField(5);

  @$pb.TagNumber(6)
  DeviceSummary get host => $_getN(5);
  @$pb.TagNumber(6)
  set host(DeviceSummary value) => $_setField(6, value);
  @$pb.TagNumber(6)
  $core.bool hasHost() => $_has(5);
  @$pb.TagNumber(6)
  void clearHost() => $_clearField(6);
  @$pb.TagNumber(6)
  DeviceSummary ensureHost() => $_ensure(5);

  @$pb.TagNumber(7)
  $fixnum.Int64 get catalogEpoch => $_getI64(6);
  @$pb.TagNumber(7)
  set catalogEpoch($fixnum.Int64 value) => $_setInt64(6, value);
  @$pb.TagNumber(7)
  $core.bool hasCatalogEpoch() => $_has(6);
  @$pb.TagNumber(7)
  void clearCatalogEpoch() => $_clearField(7);

  @$pb.TagNumber(8)
  $fixnum.Int64 get catalogSeq => $_getI64(7);
  @$pb.TagNumber(8)
  set catalogSeq($fixnum.Int64 value) => $_setInt64(7, value);
  @$pb.TagNumber(8)
  $core.bool hasCatalogSeq() => $_has(7);
  @$pb.TagNumber(8)
  void clearCatalogSeq() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.bool get catalogDeltaAvailable => $_getBF(8);
  @$pb.TagNumber(9)
  set catalogDeltaAvailable($core.bool value) => $_setBool(8, value);
  @$pb.TagNumber(9)
  $core.bool hasCatalogDeltaAvailable() => $_has(8);
  @$pb.TagNumber(9)
  void clearCatalogDeltaAvailable() => $_clearField(9);

  @$pb.TagNumber(10)
  EtagCursor get currentEtags => $_getN(9);
  @$pb.TagNumber(10)
  set currentEtags(EtagCursor value) => $_setField(10, value);
  @$pb.TagNumber(10)
  $core.bool hasCurrentEtags() => $_has(9);
  @$pb.TagNumber(10)
  void clearCurrentEtags() => $_clearField(10);
  @$pb.TagNumber(10)
  EtagCursor ensureCurrentEtags() => $_ensure(9);

  @$pb.TagNumber(11)
  $core.bool get needPushUpdate => $_getBF(10);
  @$pb.TagNumber(11)
  set needPushUpdate($core.bool value) => $_setBool(10, value);
  @$pb.TagNumber(11)
  $core.bool hasNeedPushUpdate() => $_has(10);
  @$pb.TagNumber(11)
  void clearNeedPushUpdate() => $_clearField(11);

  @$pb.TagNumber(12)
  $core.bool get needMeUpdate => $_getBF(11);
  @$pb.TagNumber(12)
  set needMeUpdate($core.bool value) => $_setBool(11, value);
  @$pb.TagNumber(12)
  $core.bool hasNeedMeUpdate() => $_has(11);
  @$pb.TagNumber(12)
  void clearNeedMeUpdate() => $_clearField(12);

  @$pb.TagNumber(13)
  $pb.PbList<$core.String> get grantedCapabilities => $_getList(12);

  @$pb.TagNumber(14)
  $pb.PbList<$core.String> get requestableCapabilities => $_getList(13);

  @$pb.TagNumber(15)
  $fixnum.Int64 get policyRevision => $_getI64(14);
  @$pb.TagNumber(15)
  set policyRevision($fixnum.Int64 value) => $_setInt64(14, value);
  @$pb.TagNumber(15)
  $core.bool hasPolicyRevision() => $_has(14);
  @$pb.TagNumber(15)
  void clearPolicyRevision() => $_clearField(15);

  @$pb.TagNumber(16)
  $pb.PbList<$core.List<$core.int>> get rosterHeadIds => $_getList(15);

  @$pb.TagNumber(17)
  $core.List<$core.int> get pairingNonce => $_getN(16);
  @$pb.TagNumber(17)
  set pairingNonce($core.List<$core.int> value) => $_setBytes(16, value);
  @$pb.TagNumber(17)
  $core.bool hasPairingNonce() => $_has(16);
  @$pb.TagNumber(17)
  void clearPairingNonce() => $_clearField(17);

  @$pb.TagNumber(18)
  $core.int get suggestedBatchMs => $_getIZ(17);
  @$pb.TagNumber(18)
  set suggestedBatchMs($core.int value) => $_setUnsignedInt32(17, value);
  @$pb.TagNumber(18)
  $core.bool hasSuggestedBatchMs() => $_has(17);
  @$pb.TagNumber(18)
  void clearSuggestedBatchMs() => $_clearField(18);

  @$pb.TagNumber(19)
  $0.ProtocolError get error => $_getN(18);
  @$pb.TagNumber(19)
  set error($0.ProtocolError value) => $_setField(19, value);
  @$pb.TagNumber(19)
  $core.bool hasError() => $_has(18);
  @$pb.TagNumber(19)
  void clearError() => $_clearField(19);
  @$pb.TagNumber(19)
  $0.ProtocolError ensureError() => $_ensure(18);

  /// Authoritative server-side flag indicating TLS stack accepted 0-RTT.
  @$pb.TagNumber(20)
  $core.bool get earlyDataAccepted => $_getBF(19);
  @$pb.TagNumber(20)
  set earlyDataAccepted($core.bool value) => $_setBool(19, value);
  @$pb.TagNumber(20)
  $core.bool hasEarlyDataAccepted() => $_has(19);
  @$pb.TagNumber(20)
  void clearEarlyDataAccepted() => $_clearField(20);

  @$pb.TagNumber(21)
  $core.int get serverHelloUs => $_getIZ(20);
  @$pb.TagNumber(21)
  set serverHelloUs($core.int value) => $_setUnsignedInt32(20, value);
  @$pb.TagNumber(21)
  $core.bool hasServerHelloUs() => $_has(20);
  @$pb.TagNumber(21)
  void clearServerHelloUs() => $_clearField(21);

  @$pb.TagNumber(22)
  $core.int get controlMaxFrameBytes => $_getIZ(21);
  @$pb.TagNumber(22)
  set controlMaxFrameBytes($core.int value) => $_setUnsignedInt32(21, value);
  @$pb.TagNumber(22)
  $core.bool hasControlMaxFrameBytes() => $_has(21);
  @$pb.TagNumber(22)
  void clearControlMaxFrameBytes() => $_clearField(22);

  @$pb.TagNumber(23)
  $core.int get maxConcurrentBidiStreams => $_getIZ(22);
  @$pb.TagNumber(23)
  set maxConcurrentBidiStreams($core.int value) =>
      $_setUnsignedInt32(22, value);
  @$pb.TagNumber(23)
  $core.bool hasMaxConcurrentBidiStreams() => $_has(22);
  @$pb.TagNumber(23)
  void clearMaxConcurrentBidiStreams() => $_clearField(23);
}

/// AwayStateUpdate notifies the host when a client enters or leaves background
/// mode.
class AwayStateUpdate extends $pb.GeneratedMessage {
  factory AwayStateUpdate({
    $core.bool? away,
    $fixnum.Int64? clientCatalogSeq,
  }) {
    final result = AwayStateUpdate._();
    if (away != null) result.away = away;
    if (clientCatalogSeq != null) result.clientCatalogSeq = clientCatalogSeq;
    return result;
  }

  AwayStateUpdate._();

  factory AwayStateUpdate.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AwayStateUpdate()..mergeFromBuffer(data, registry);
  factory AwayStateUpdate.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AwayStateUpdate()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AwayStateUpdate',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: AwayStateUpdate.$_createMessage)
    ..aOB(1, _omitFieldNames ? '' : 'away')
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'clientCatalogSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AwayStateUpdate clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AwayStateUpdate copyWith(void Function(AwayStateUpdate) updates) =>
      super.copyWith((message) => updates(message as AwayStateUpdate))
          as AwayStateUpdate;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use AwayStateUpdate() / AwayStateUpdate.new instead')
  static AwayStateUpdate create() => AwayStateUpdate._();
  static $pb.GeneratedMessage $_createMessage() => AwayStateUpdate._();
  @$core.override
  AwayStateUpdate createEmptyInstance() => AwayStateUpdate._();
  @$core.pragma('dart2js:noInline')
  static AwayStateUpdate getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<AwayStateUpdate>(
          AwayStateUpdate.$_createMessage);
  static AwayStateUpdate? _defaultInstance;

  @$pb.TagNumber(1)
  $core.bool get away => $_getBF(0);
  @$pb.TagNumber(1)
  set away($core.bool value) => $_setBool(0, value);
  @$pb.TagNumber(1)
  $core.bool hasAway() => $_has(0);
  @$pb.TagNumber(1)
  void clearAway() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get clientCatalogSeq => $_getI64(1);
  @$pb.TagNumber(2)
  set clientCatalogSeq($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasClientCatalogSeq() => $_has(1);
  @$pb.TagNumber(2)
  void clearClientCatalogSeq() => $_clearField(2);
}

const $core.bool _omitFieldNames =
    $core.bool.fromEnvironment('protobuf.omit_field_names');
const $core.bool _omitMessageNames =
    $core.bool.fromEnvironment('protobuf.omit_message_names');
