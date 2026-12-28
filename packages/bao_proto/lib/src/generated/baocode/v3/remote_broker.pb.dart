// This is a generated file - do not edit.
//
// Generated from baocode/v3/remote_broker.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;

import 'package:fixnum/fixnum.dart' as $fixnum;
import 'package:protobuf/protobuf.dart' as $pb;

import 'blob.pbenum.dart' as $1;
import 'envelope.pb.dart' as $0;
import 'remote_broker.pbenum.dart';

export 'package:protobuf/protobuf.dart' show GeneratedMessageGenericExtensions;

export 'remote_broker.pbenum.dart';

/// RemoteOpenSessionRequest merges server probe, binary version check, daemon
/// launch, and handshake into a SINGLE 1-RTT broker call (#1130).
///
/// SECURITY:
///   - Host B validates AuthGuard capability "remote.host".
///   - Host B MUST validate `server_version` against
///     `^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$` (rejecting `..`, `/`, `\`) and
///     `platform` against strict allowlisted target identifiers before building
///     any cache path.
///   - Idempotency key is carried exclusively in FrameEnvelope.client_op_id.
///   - `ServerUploadHeader` and `RemoteBlobHeader` live in blob.proto and are
///     wrapped by `BlobStreamOpen` on STREAM_KIND_BLOB.
class RemoteOpenSessionRequest extends $pb.GeneratedMessage {
  factory RemoteOpenSessionRequest({
    $core.String? serverVersion,
    $core.String? platform,
    $core.List<$core.int>? expectedSha256,
    $core.String? sessionId,
    $core.bool? resume,
    $core.bool? preferRawMux,
    $core.bool? offlineMode,
    $core.String? projectRoot,
  }) {
    final result = RemoteOpenSessionRequest._();
    if (serverVersion != null) result.serverVersion = serverVersion;
    if (platform != null) result.platform = platform;
    if (expectedSha256 != null) result.expectedSha256 = expectedSha256;
    if (sessionId != null) result.sessionId = sessionId;
    if (resume != null) result.resume = resume;
    if (preferRawMux != null) result.preferRawMux = preferRawMux;
    if (offlineMode != null) result.offlineMode = offlineMode;
    if (projectRoot != null) result.projectRoot = projectRoot;
    return result;
  }

  RemoteOpenSessionRequest._();

  factory RemoteOpenSessionRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RemoteOpenSessionRequest()..mergeFromBuffer(data, registry);
  factory RemoteOpenSessionRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RemoteOpenSessionRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RemoteOpenSessionRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RemoteOpenSessionRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'serverVersion')
    ..aOS(2, _omitFieldNames ? '' : 'platform')
    ..a<$core.List<$core.int>>(
        3, _omitFieldNames ? '' : 'expectedSha256', $pb.PbFieldType.OY)
    ..aOS(4, _omitFieldNames ? '' : 'sessionId')
    ..aOB(5, _omitFieldNames ? '' : 'resume')
    ..aOB(6, _omitFieldNames ? '' : 'preferRawMux')
    ..aOB(7, _omitFieldNames ? '' : 'offlineMode')
    ..aOS(8, _omitFieldNames ? '' : 'projectRoot')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RemoteOpenSessionRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RemoteOpenSessionRequest copyWith(
          void Function(RemoteOpenSessionRequest) updates) =>
      super.copyWith((message) => updates(message as RemoteOpenSessionRequest))
          as RemoteOpenSessionRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use RemoteOpenSessionRequest() / RemoteOpenSessionRequest.new instead')
  static RemoteOpenSessionRequest create() => RemoteOpenSessionRequest._();
  static $pb.GeneratedMessage $_createMessage() => RemoteOpenSessionRequest._();
  @$core.override
  RemoteOpenSessionRequest createEmptyInstance() =>
      RemoteOpenSessionRequest._();
  @$core.pragma('dart2js:noInline')
  static RemoteOpenSessionRequest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<RemoteOpenSessionRequest>(
          RemoteOpenSessionRequest.$_createMessage);
  static RemoteOpenSessionRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get serverVersion => $_getSZ(0);
  @$pb.TagNumber(1)
  set serverVersion($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasServerVersion() => $_has(0);
  @$pb.TagNumber(1)
  void clearServerVersion() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get platform => $_getSZ(1);
  @$pb.TagNumber(2)
  set platform($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasPlatform() => $_has(1);
  @$pb.TagNumber(2)
  void clearPlatform() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.List<$core.int> get expectedSha256 => $_getN(2);
  @$pb.TagNumber(3)
  set expectedSha256($core.List<$core.int> value) => $_setBytes(2, value);
  @$pb.TagNumber(3)
  $core.bool hasExpectedSha256() => $_has(2);
  @$pb.TagNumber(3)
  void clearExpectedSha256() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get sessionId => $_getSZ(3);
  @$pb.TagNumber(4)
  set sessionId($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasSessionId() => $_has(3);
  @$pb.TagNumber(4)
  void clearSessionId() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.bool get resume => $_getBF(4);
  @$pb.TagNumber(5)
  set resume($core.bool value) => $_setBool(4, value);
  @$pb.TagNumber(5)
  $core.bool hasResume() => $_has(4);
  @$pb.TagNumber(5)
  void clearResume() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.bool get preferRawMux => $_getBF(5);
  @$pb.TagNumber(6)
  set preferRawMux($core.bool value) => $_setBool(5, value);
  @$pb.TagNumber(6)
  $core.bool hasPreferRawMux() => $_has(5);
  @$pb.TagNumber(6)
  void clearPreferRawMux() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.bool get offlineMode => $_getBF(6);
  @$pb.TagNumber(7)
  set offlineMode($core.bool value) => $_setBool(6, value);
  @$pb.TagNumber(7)
  $core.bool hasOfflineMode() => $_has(6);
  @$pb.TagNumber(7)
  void clearOfflineMode() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.String get projectRoot => $_getSZ(7);
  @$pb.TagNumber(8)
  set projectRoot($core.String value) => $_setString(7, value);
  @$pb.TagNumber(8)
  $core.bool hasProjectRoot() => $_has(7);
  @$pb.TagNumber(8)
  void clearProjectRoot() => $_clearField(8);
}

/// RemoteHello summarizes the live remote server daemon capabilities returned
/// immediately once ready.
class RemoteHello extends $pb.GeneratedMessage {
  factory RemoteHello({
    $core.String? serverVersion,
    $core.int? rpcProtocolVersion,
    $core.String? platform,
    $core.String? homeDir,
    $core.String? osVersion,
    $core.String? sessionId,
    $core.bool? resumed,
    $core.Iterable<$core.String>? caps,
    $core.bool? rawMuxActive,
  }) {
    final result = RemoteHello._();
    if (serverVersion != null) result.serverVersion = serverVersion;
    if (rpcProtocolVersion != null)
      result.rpcProtocolVersion = rpcProtocolVersion;
    if (platform != null) result.platform = platform;
    if (homeDir != null) result.homeDir = homeDir;
    if (osVersion != null) result.osVersion = osVersion;
    if (sessionId != null) result.sessionId = sessionId;
    if (resumed != null) result.resumed = resumed;
    if (caps != null) result.caps.addAll(caps);
    if (rawMuxActive != null) result.rawMuxActive = rawMuxActive;
    return result;
  }

  RemoteHello._();

  factory RemoteHello.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RemoteHello()..mergeFromBuffer(data, registry);
  factory RemoteHello.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RemoteHello()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RemoteHello',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RemoteHello.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'serverVersion')
    ..aI(2, _omitFieldNames ? '' : 'rpcProtocolVersion',
        fieldType: $pb.PbFieldType.OU3)
    ..aOS(3, _omitFieldNames ? '' : 'platform')
    ..aOS(4, _omitFieldNames ? '' : 'homeDir')
    ..aOS(5, _omitFieldNames ? '' : 'osVersion')
    ..aOS(6, _omitFieldNames ? '' : 'sessionId')
    ..aOB(7, _omitFieldNames ? '' : 'resumed')
    ..pPS(8, _omitFieldNames ? '' : 'caps')
    ..aOB(9, _omitFieldNames ? '' : 'rawMuxActive')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RemoteHello clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RemoteHello copyWith(void Function(RemoteHello) updates) =>
      super.copyWith((message) => updates(message as RemoteHello))
          as RemoteHello;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RemoteHello() / RemoteHello.new instead')
  static RemoteHello create() => RemoteHello._();
  static $pb.GeneratedMessage $_createMessage() => RemoteHello._();
  @$core.override
  RemoteHello createEmptyInstance() => RemoteHello._();
  @$core.pragma('dart2js:noInline')
  static RemoteHello getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<RemoteHello>(
          RemoteHello.$_createMessage);
  static RemoteHello? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get serverVersion => $_getSZ(0);
  @$pb.TagNumber(1)
  set serverVersion($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasServerVersion() => $_has(0);
  @$pb.TagNumber(1)
  void clearServerVersion() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.int get rpcProtocolVersion => $_getIZ(1);
  @$pb.TagNumber(2)
  set rpcProtocolVersion($core.int value) => $_setUnsignedInt32(1, value);
  @$pb.TagNumber(2)
  $core.bool hasRpcProtocolVersion() => $_has(1);
  @$pb.TagNumber(2)
  void clearRpcProtocolVersion() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get platform => $_getSZ(2);
  @$pb.TagNumber(3)
  set platform($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasPlatform() => $_has(2);
  @$pb.TagNumber(3)
  void clearPlatform() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get homeDir => $_getSZ(3);
  @$pb.TagNumber(4)
  set homeDir($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasHomeDir() => $_has(3);
  @$pb.TagNumber(4)
  void clearHomeDir() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get osVersion => $_getSZ(4);
  @$pb.TagNumber(5)
  set osVersion($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasOsVersion() => $_has(4);
  @$pb.TagNumber(5)
  void clearOsVersion() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get sessionId => $_getSZ(5);
  @$pb.TagNumber(6)
  set sessionId($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasSessionId() => $_has(5);
  @$pb.TagNumber(6)
  void clearSessionId() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.bool get resumed => $_getBF(6);
  @$pb.TagNumber(7)
  set resumed($core.bool value) => $_setBool(6, value);
  @$pb.TagNumber(7)
  $core.bool hasResumed() => $_has(6);
  @$pb.TagNumber(7)
  void clearResumed() => $_clearField(7);

  @$pb.TagNumber(8)
  $pb.PbList<$core.String> get caps => $_getList(7);

  @$pb.TagNumber(9)
  $core.bool get rawMuxActive => $_getBF(8);
  @$pb.TagNumber(9)
  set rawMuxActive($core.bool value) => $_setBool(8, value);
  @$pb.TagNumber(9)
  $core.bool hasRawMuxActive() => $_has(8);
  @$pb.TagNumber(9)
  void clearRawMuxActive() => $_clearField(9);
}

/// RemoteOpenSessionResponse reports either instant readiness or upload details.
class RemoteOpenSessionResponse extends $pb.GeneratedMessage {
  factory RemoteOpenSessionResponse({
    $core.bool? ready,
    ServerCacheTier? cacheTier,
    RemoteHello? hello,
    $core.String? hostPlatform,
    $fixnum.Int64? partialOffset,
    $core.Iterable<$core.String>? existingVersions,
    $core.Iterable<$core.MapEntry<$core.String, $core.List<$core.int>>>?
        existingVersionSha256,
    $0.ProtocolError? error,
    $core.int? brokerOpenUs,
  }) {
    final result = RemoteOpenSessionResponse._();
    if (ready != null) result.ready = ready;
    if (cacheTier != null) result.cacheTier = cacheTier;
    if (hello != null) result.hello = hello;
    if (hostPlatform != null) result.hostPlatform = hostPlatform;
    if (partialOffset != null) result.partialOffset = partialOffset;
    if (existingVersions != null)
      result.existingVersions.addAll(existingVersions);
    if (existingVersionSha256 != null)
      result.existingVersionSha256.addEntries(existingVersionSha256);
    if (error != null) result.error = error;
    if (brokerOpenUs != null) result.brokerOpenUs = brokerOpenUs;
    return result;
  }

  RemoteOpenSessionResponse._();

  factory RemoteOpenSessionResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RemoteOpenSessionResponse()..mergeFromBuffer(data, registry);
  factory RemoteOpenSessionResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RemoteOpenSessionResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RemoteOpenSessionResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RemoteOpenSessionResponse.$_createMessage)
    ..aOB(1, _omitFieldNames ? '' : 'ready')
    ..aE<ServerCacheTier>(2, _omitFieldNames ? '' : 'cacheTier',
        enumValues: ServerCacheTier.values)
    ..aOM<RemoteHello>(3, _omitFieldNames ? '' : 'hello',
        subBuilder: RemoteHello.$_createMessage)
    ..aOS(4, _omitFieldNames ? '' : 'hostPlatform')
    ..a<$fixnum.Int64>(
        5, _omitFieldNames ? '' : 'partialOffset', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..pPS(6, _omitFieldNames ? '' : 'existingVersions')
    ..m<$core.String, $core.List<$core.int>>(
        7, _omitFieldNames ? '' : 'existingVersionSha256',
        entryClassName: 'RemoteOpenSessionResponse.ExistingVersionSha256Entry',
        keyFieldType: $pb.PbFieldType.OS,
        valueFieldType: $pb.PbFieldType.OY,
        packageName: const $pb.PackageName('baocode.v3'))
    ..aOM<$0.ProtocolError>(8, _omitFieldNames ? '' : 'error',
        subBuilder: $0.ProtocolError.$_createMessage)
    ..aI(9, _omitFieldNames ? '' : 'brokerOpenUs',
        fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RemoteOpenSessionResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RemoteOpenSessionResponse copyWith(
          void Function(RemoteOpenSessionResponse) updates) =>
      super.copyWith((message) => updates(message as RemoteOpenSessionResponse))
          as RemoteOpenSessionResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use RemoteOpenSessionResponse() / RemoteOpenSessionResponse.new instead')
  static RemoteOpenSessionResponse create() => RemoteOpenSessionResponse._();
  static $pb.GeneratedMessage $_createMessage() =>
      RemoteOpenSessionResponse._();
  @$core.override
  RemoteOpenSessionResponse createEmptyInstance() =>
      RemoteOpenSessionResponse._();
  @$core.pragma('dart2js:noInline')
  static RemoteOpenSessionResponse getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<RemoteOpenSessionResponse>(
          RemoteOpenSessionResponse.$_createMessage);
  static RemoteOpenSessionResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $core.bool get ready => $_getBF(0);
  @$pb.TagNumber(1)
  set ready($core.bool value) => $_setBool(0, value);
  @$pb.TagNumber(1)
  $core.bool hasReady() => $_has(0);
  @$pb.TagNumber(1)
  void clearReady() => $_clearField(1);

  @$pb.TagNumber(2)
  ServerCacheTier get cacheTier => $_getN(1);
  @$pb.TagNumber(2)
  set cacheTier(ServerCacheTier value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasCacheTier() => $_has(1);
  @$pb.TagNumber(2)
  void clearCacheTier() => $_clearField(2);

  @$pb.TagNumber(3)
  RemoteHello get hello => $_getN(2);
  @$pb.TagNumber(3)
  set hello(RemoteHello value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasHello() => $_has(2);
  @$pb.TagNumber(3)
  void clearHello() => $_clearField(3);
  @$pb.TagNumber(3)
  RemoteHello ensureHello() => $_ensure(2);

  @$pb.TagNumber(4)
  $core.String get hostPlatform => $_getSZ(3);
  @$pb.TagNumber(4)
  set hostPlatform($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasHostPlatform() => $_has(3);
  @$pb.TagNumber(4)
  void clearHostPlatform() => $_clearField(4);

  @$pb.TagNumber(5)
  $fixnum.Int64 get partialOffset => $_getI64(4);
  @$pb.TagNumber(5)
  set partialOffset($fixnum.Int64 value) => $_setInt64(4, value);
  @$pb.TagNumber(5)
  $core.bool hasPartialOffset() => $_has(4);
  @$pb.TagNumber(5)
  void clearPartialOffset() => $_clearField(5);

  @$pb.TagNumber(6)
  $pb.PbList<$core.String> get existingVersions => $_getList(5);

  @$pb.TagNumber(7)
  $pb.PbMap<$core.String, $core.List<$core.int>> get existingVersionSha256 =>
      $_getMap(6);

  @$pb.TagNumber(8)
  $0.ProtocolError get error => $_getN(7);
  @$pb.TagNumber(8)
  set error($0.ProtocolError value) => $_setField(8, value);
  @$pb.TagNumber(8)
  $core.bool hasError() => $_has(7);
  @$pb.TagNumber(8)
  void clearError() => $_clearField(8);
  @$pb.TagNumber(8)
  $0.ProtocolError ensureError() => $_ensure(7);

  @$pb.TagNumber(9)
  $core.int get brokerOpenUs => $_getIZ(8);
  @$pb.TagNumber(9)
  set brokerOpenUs($core.int value) => $_setUnsignedInt32(8, value);
  @$pb.TagNumber(9)
  $core.bool hasBrokerOpenUs() => $_has(8);
  @$pb.TagNumber(9)
  void clearBrokerOpenUs() => $_clearField(9);
}

/// OfflineBundleEntry describes one platform build inside a #1732 offline
/// distribution bundle (`baocode-remote-bundle-<VERSION>.tar`).
class OfflineBundleEntry extends $pb.GeneratedMessage {
  factory OfflineBundleEntry({
    $core.String? platform,
    $core.String? filename,
    $core.List<$core.int>? sha256,
    $fixnum.Int64? uncompressedSize,
    $fixnum.Int64? archiveSize,
    $1.RemoteServerCodec? codec,
  }) {
    final result = OfflineBundleEntry._();
    if (platform != null) result.platform = platform;
    if (filename != null) result.filename = filename;
    if (sha256 != null) result.sha256 = sha256;
    if (uncompressedSize != null) result.uncompressedSize = uncompressedSize;
    if (archiveSize != null) result.archiveSize = archiveSize;
    if (codec != null) result.codec = codec;
    return result;
  }

  OfflineBundleEntry._();

  factory OfflineBundleEntry.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OfflineBundleEntry()..mergeFromBuffer(data, registry);
  factory OfflineBundleEntry.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OfflineBundleEntry()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'OfflineBundleEntry',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: OfflineBundleEntry.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'platform')
    ..aOS(2, _omitFieldNames ? '' : 'filename')
    ..a<$core.List<$core.int>>(
        3, _omitFieldNames ? '' : 'sha256', $pb.PbFieldType.OY)
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'uncompressedSize', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        5, _omitFieldNames ? '' : 'archiveSize', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aE<$1.RemoteServerCodec>(6, _omitFieldNames ? '' : 'codec',
        enumValues: $1.RemoteServerCodec.values)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OfflineBundleEntry clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OfflineBundleEntry copyWith(void Function(OfflineBundleEntry) updates) =>
      super.copyWith((message) => updates(message as OfflineBundleEntry))
          as OfflineBundleEntry;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use OfflineBundleEntry() / OfflineBundleEntry.new instead')
  static OfflineBundleEntry create() => OfflineBundleEntry._();
  static $pb.GeneratedMessage $_createMessage() => OfflineBundleEntry._();
  @$core.override
  OfflineBundleEntry createEmptyInstance() => OfflineBundleEntry._();
  @$core.pragma('dart2js:noInline')
  static OfflineBundleEntry getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<OfflineBundleEntry>(
          OfflineBundleEntry.$_createMessage);
  static OfflineBundleEntry? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get platform => $_getSZ(0);
  @$pb.TagNumber(1)
  set platform($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasPlatform() => $_has(0);
  @$pb.TagNumber(1)
  void clearPlatform() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get filename => $_getSZ(1);
  @$pb.TagNumber(2)
  set filename($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasFilename() => $_has(1);
  @$pb.TagNumber(2)
  void clearFilename() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.List<$core.int> get sha256 => $_getN(2);
  @$pb.TagNumber(3)
  set sha256($core.List<$core.int> value) => $_setBytes(2, value);
  @$pb.TagNumber(3)
  $core.bool hasSha256() => $_has(2);
  @$pb.TagNumber(3)
  void clearSha256() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get uncompressedSize => $_getI64(3);
  @$pb.TagNumber(4)
  set uncompressedSize($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasUncompressedSize() => $_has(3);
  @$pb.TagNumber(4)
  void clearUncompressedSize() => $_clearField(4);

  @$pb.TagNumber(5)
  $fixnum.Int64 get archiveSize => $_getI64(4);
  @$pb.TagNumber(5)
  set archiveSize($fixnum.Int64 value) => $_setInt64(4, value);
  @$pb.TagNumber(5)
  $core.bool hasArchiveSize() => $_has(4);
  @$pb.TagNumber(5)
  void clearArchiveSize() => $_clearField(5);

  @$pb.TagNumber(6)
  $1.RemoteServerCodec get codec => $_getN(5);
  @$pb.TagNumber(6)
  set codec($1.RemoteServerCodec value) => $_setField(6, value);
  @$pb.TagNumber(6)
  $core.bool hasCodec() => $_has(5);
  @$pb.TagNumber(6)
  void clearCodec() => $_clearField(6);
}

/// OfflineBundleManifest indexes all platform server binaries shipped in an
/// offline bundle (#1732).
class OfflineBundleManifest extends $pb.GeneratedMessage {
  factory OfflineBundleManifest({
    $core.String? version,
    $fixnum.Int64? builtAtMs,
    $core.Iterable<OfflineBundleEntry>? entries,
  }) {
    final result = OfflineBundleManifest._();
    if (version != null) result.version = version;
    if (builtAtMs != null) result.builtAtMs = builtAtMs;
    if (entries != null) result.entries.addAll(entries);
    return result;
  }

  OfflineBundleManifest._();

  factory OfflineBundleManifest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OfflineBundleManifest()..mergeFromBuffer(data, registry);
  factory OfflineBundleManifest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OfflineBundleManifest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'OfflineBundleManifest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: OfflineBundleManifest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'version')
    ..aInt64(2, _omitFieldNames ? '' : 'builtAtMs')
    ..pPM<OfflineBundleEntry>(3, _omitFieldNames ? '' : 'entries',
        subBuilder: OfflineBundleEntry.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OfflineBundleManifest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OfflineBundleManifest copyWith(
          void Function(OfflineBundleManifest) updates) =>
      super.copyWith((message) => updates(message as OfflineBundleManifest))
          as OfflineBundleManifest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use OfflineBundleManifest() / OfflineBundleManifest.new instead')
  static OfflineBundleManifest create() => OfflineBundleManifest._();
  static $pb.GeneratedMessage $_createMessage() => OfflineBundleManifest._();
  @$core.override
  OfflineBundleManifest createEmptyInstance() => OfflineBundleManifest._();
  @$core.pragma('dart2js:noInline')
  static OfflineBundleManifest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<OfflineBundleManifest>(
          OfflineBundleManifest.$_createMessage);
  static OfflineBundleManifest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get version => $_getSZ(0);
  @$pb.TagNumber(1)
  set version($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasVersion() => $_has(0);
  @$pb.TagNumber(1)
  void clearVersion() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get builtAtMs => $_getI64(1);
  @$pb.TagNumber(2)
  set builtAtMs($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasBuiltAtMs() => $_has(1);
  @$pb.TagNumber(2)
  void clearBuiltAtMs() => $_clearField(2);

  @$pb.TagNumber(3)
  $pb.PbList<OfflineBundleEntry> get entries => $_getList(2);
}

/// RawPtyHeader opens a dedicated PTY stream inside RawTunnelOpen (HIGH -> +50).
/// Subsequent bytes carry [1B PtyFrameTag][u32_be len][raw bytes or PtyControlFrame].
class RawPtyHeader extends $pb.GeneratedMessage {
  factory RawPtyHeader({
    $core.String? sessionId,
    $core.String? ptyId,
    $core.String? command,
    $core.Iterable<$core.String>? args,
    $core.String? cwd,
    $core.Iterable<$core.MapEntry<$core.String, $core.String>>? env,
    $core.int? cols,
    $core.int? rows,
    $core.bool? attachExisting,
  }) {
    final result = RawPtyHeader._();
    if (sessionId != null) result.sessionId = sessionId;
    if (ptyId != null) result.ptyId = ptyId;
    if (command != null) result.command = command;
    if (args != null) result.args.addAll(args);
    if (cwd != null) result.cwd = cwd;
    if (env != null) result.env.addEntries(env);
    if (cols != null) result.cols = cols;
    if (rows != null) result.rows = rows;
    if (attachExisting != null) result.attachExisting = attachExisting;
    return result;
  }

  RawPtyHeader._();

  factory RawPtyHeader.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RawPtyHeader()..mergeFromBuffer(data, registry);
  factory RawPtyHeader.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RawPtyHeader()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RawPtyHeader',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RawPtyHeader.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'sessionId')
    ..aOS(2, _omitFieldNames ? '' : 'ptyId')
    ..aOS(3, _omitFieldNames ? '' : 'command')
    ..pPS(4, _omitFieldNames ? '' : 'args')
    ..aOS(5, _omitFieldNames ? '' : 'cwd')
    ..m<$core.String, $core.String>(6, _omitFieldNames ? '' : 'env',
        entryClassName: 'RawPtyHeader.EnvEntry',
        keyFieldType: $pb.PbFieldType.OS,
        valueFieldType: $pb.PbFieldType.OS,
        packageName: const $pb.PackageName('baocode.v3'))
    ..aI(7, _omitFieldNames ? '' : 'cols', fieldType: $pb.PbFieldType.OU3)
    ..aI(8, _omitFieldNames ? '' : 'rows', fieldType: $pb.PbFieldType.OU3)
    ..aOB(9, _omitFieldNames ? '' : 'attachExisting')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RawPtyHeader clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RawPtyHeader copyWith(void Function(RawPtyHeader) updates) =>
      super.copyWith((message) => updates(message as RawPtyHeader))
          as RawPtyHeader;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RawPtyHeader() / RawPtyHeader.new instead')
  static RawPtyHeader create() => RawPtyHeader._();
  static $pb.GeneratedMessage $_createMessage() => RawPtyHeader._();
  @$core.override
  RawPtyHeader createEmptyInstance() => RawPtyHeader._();
  @$core.pragma('dart2js:noInline')
  static RawPtyHeader getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<RawPtyHeader>(
          RawPtyHeader.$_createMessage);
  static RawPtyHeader? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(1)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(1)
  void clearSessionId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get ptyId => $_getSZ(1);
  @$pb.TagNumber(2)
  set ptyId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasPtyId() => $_has(1);
  @$pb.TagNumber(2)
  void clearPtyId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get command => $_getSZ(2);
  @$pb.TagNumber(3)
  set command($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasCommand() => $_has(2);
  @$pb.TagNumber(3)
  void clearCommand() => $_clearField(3);

  @$pb.TagNumber(4)
  $pb.PbList<$core.String> get args => $_getList(3);

  @$pb.TagNumber(5)
  $core.String get cwd => $_getSZ(4);
  @$pb.TagNumber(5)
  set cwd($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasCwd() => $_has(4);
  @$pb.TagNumber(5)
  void clearCwd() => $_clearField(5);

  @$pb.TagNumber(6)
  $pb.PbMap<$core.String, $core.String> get env => $_getMap(5);

  @$pb.TagNumber(7)
  $core.int get cols => $_getIZ(6);
  @$pb.TagNumber(7)
  set cols($core.int value) => $_setUnsignedInt32(6, value);
  @$pb.TagNumber(7)
  $core.bool hasCols() => $_has(6);
  @$pb.TagNumber(7)
  void clearCols() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.int get rows => $_getIZ(7);
  @$pb.TagNumber(8)
  set rows($core.int value) => $_setUnsignedInt32(7, value);
  @$pb.TagNumber(8)
  $core.bool hasRows() => $_has(7);
  @$pb.TagNumber(8)
  void clearRows() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.bool get attachExisting => $_getBF(8);
  @$pb.TagNumber(9)
  set attachExisting($core.bool value) => $_setBool(8, value);
  @$pb.TagNumber(9)
  $core.bool hasAttachExisting() => $_has(8);
  @$pb.TagNumber(9)
  void clearAttachExisting() => $_clearField(9);
}

/// PtyControlFrame carries out-of-data terminal resize, signal, or exit events.
class PtyControlFrame extends $pb.GeneratedMessage {
  factory PtyControlFrame({
    PtyFrameTag? tag,
    $core.int? cols,
    $core.int? rows,
    $core.int? signal,
    $core.int? exitCode,
  }) {
    final result = PtyControlFrame._();
    if (tag != null) result.tag = tag;
    if (cols != null) result.cols = cols;
    if (rows != null) result.rows = rows;
    if (signal != null) result.signal = signal;
    if (exitCode != null) result.exitCode = exitCode;
    return result;
  }

  PtyControlFrame._();

  factory PtyControlFrame.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      PtyControlFrame()..mergeFromBuffer(data, registry);
  factory PtyControlFrame.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      PtyControlFrame()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'PtyControlFrame',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: PtyControlFrame.$_createMessage)
    ..aE<PtyFrameTag>(1, _omitFieldNames ? '' : 'tag',
        enumValues: PtyFrameTag.values)
    ..aI(2, _omitFieldNames ? '' : 'cols', fieldType: $pb.PbFieldType.OU3)
    ..aI(3, _omitFieldNames ? '' : 'rows', fieldType: $pb.PbFieldType.OU3)
    ..aI(4, _omitFieldNames ? '' : 'signal')
    ..aI(5, _omitFieldNames ? '' : 'exitCode')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  PtyControlFrame clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  PtyControlFrame copyWith(void Function(PtyControlFrame) updates) =>
      super.copyWith((message) => updates(message as PtyControlFrame))
          as PtyControlFrame;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use PtyControlFrame() / PtyControlFrame.new instead')
  static PtyControlFrame create() => PtyControlFrame._();
  static $pb.GeneratedMessage $_createMessage() => PtyControlFrame._();
  @$core.override
  PtyControlFrame createEmptyInstance() => PtyControlFrame._();
  @$core.pragma('dart2js:noInline')
  static PtyControlFrame getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<PtyControlFrame>(
          PtyControlFrame.$_createMessage);
  static PtyControlFrame? _defaultInstance;

  @$pb.TagNumber(1)
  PtyFrameTag get tag => $_getN(0);
  @$pb.TagNumber(1)
  set tag(PtyFrameTag value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasTag() => $_has(0);
  @$pb.TagNumber(1)
  void clearTag() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.int get cols => $_getIZ(1);
  @$pb.TagNumber(2)
  set cols($core.int value) => $_setUnsignedInt32(1, value);
  @$pb.TagNumber(2)
  $core.bool hasCols() => $_has(1);
  @$pb.TagNumber(2)
  void clearCols() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.int get rows => $_getIZ(2);
  @$pb.TagNumber(3)
  set rows($core.int value) => $_setUnsignedInt32(2, value);
  @$pb.TagNumber(3)
  $core.bool hasRows() => $_has(2);
  @$pb.TagNumber(3)
  void clearRows() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.int get signal => $_getIZ(3);
  @$pb.TagNumber(4)
  set signal($core.int value) => $_setSignedInt32(3, value);
  @$pb.TagNumber(4)
  $core.bool hasSignal() => $_has(3);
  @$pb.TagNumber(4)
  void clearSignal() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.int get exitCode => $_getIZ(4);
  @$pb.TagNumber(5)
  set exitCode($core.int value) => $_setSignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasExitCode() => $_has(4);
  @$pb.TagNumber(5)
  void clearExitCode() => $_clearField(5);
}

/// RawProcHeader opens a dedicated LSP, remote agent, or plugin process stream
/// inside RawTunnelOpen (NORMAL -> 0).
/// Subsequent bytes carry [1B ProcFdTag][u32_be len][raw bytes].
class RawProcHeader extends $pb.GeneratedMessage {
  factory RawProcHeader({
    $core.String? sessionId,
    $core.String? procId,
    $core.String? kind,
    $core.String? command,
    $core.Iterable<$core.String>? args,
    $core.String? cwd,
    $core.Iterable<$core.MapEntry<$core.String, $core.String>>? env,
    $core.bool? attachExisting,
  }) {
    final result = RawProcHeader._();
    if (sessionId != null) result.sessionId = sessionId;
    if (procId != null) result.procId = procId;
    if (kind != null) result.kind = kind;
    if (command != null) result.command = command;
    if (args != null) result.args.addAll(args);
    if (cwd != null) result.cwd = cwd;
    if (env != null) result.env.addEntries(env);
    if (attachExisting != null) result.attachExisting = attachExisting;
    return result;
  }

  RawProcHeader._();

  factory RawProcHeader.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RawProcHeader()..mergeFromBuffer(data, registry);
  factory RawProcHeader.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RawProcHeader()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RawProcHeader',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RawProcHeader.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'sessionId')
    ..aOS(2, _omitFieldNames ? '' : 'procId')
    ..aOS(3, _omitFieldNames ? '' : 'kind')
    ..aOS(4, _omitFieldNames ? '' : 'command')
    ..pPS(5, _omitFieldNames ? '' : 'args')
    ..aOS(6, _omitFieldNames ? '' : 'cwd')
    ..m<$core.String, $core.String>(7, _omitFieldNames ? '' : 'env',
        entryClassName: 'RawProcHeader.EnvEntry',
        keyFieldType: $pb.PbFieldType.OS,
        valueFieldType: $pb.PbFieldType.OS,
        packageName: const $pb.PackageName('baocode.v3'))
    ..aOB(8, _omitFieldNames ? '' : 'attachExisting')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RawProcHeader clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RawProcHeader copyWith(void Function(RawProcHeader) updates) =>
      super.copyWith((message) => updates(message as RawProcHeader))
          as RawProcHeader;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RawProcHeader() / RawProcHeader.new instead')
  static RawProcHeader create() => RawProcHeader._();
  static $pb.GeneratedMessage $_createMessage() => RawProcHeader._();
  @$core.override
  RawProcHeader createEmptyInstance() => RawProcHeader._();
  @$core.pragma('dart2js:noInline')
  static RawProcHeader getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<RawProcHeader>(
          RawProcHeader.$_createMessage);
  static RawProcHeader? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(1)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(1)
  void clearSessionId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get procId => $_getSZ(1);
  @$pb.TagNumber(2)
  set procId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasProcId() => $_has(1);
  @$pb.TagNumber(2)
  void clearProcId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get kind => $_getSZ(2);
  @$pb.TagNumber(3)
  set kind($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasKind() => $_has(2);
  @$pb.TagNumber(3)
  void clearKind() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get command => $_getSZ(3);
  @$pb.TagNumber(4)
  set command($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasCommand() => $_has(3);
  @$pb.TagNumber(4)
  void clearCommand() => $_clearField(4);

  @$pb.TagNumber(5)
  $pb.PbList<$core.String> get args => $_getList(4);

  @$pb.TagNumber(6)
  $core.String get cwd => $_getSZ(5);
  @$pb.TagNumber(6)
  set cwd($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasCwd() => $_has(5);
  @$pb.TagNumber(6)
  void clearCwd() => $_clearField(6);

  @$pb.TagNumber(7)
  $pb.PbMap<$core.String, $core.String> get env => $_getMap(6);

  @$pb.TagNumber(8)
  $core.bool get attachExisting => $_getBF(7);
  @$pb.TagNumber(8)
  set attachExisting($core.bool value) => $_setBool(7, value);
  @$pb.TagNumber(8)
  $core.bool hasAttachExisting() => $_has(7);
  @$pb.TagNumber(8)
  void clearAttachExisting() => $_clearField(8);
}

/// RawTunnelHeader opens a 1:1 bidirectional TCP port forwarding stream inside
/// RawTunnelOpen (NORMAL -> 0).
///
/// SECURITY (SSRF & DNS REBINDING DEFENSE):
///   MODE_CONNECT MUST be gated by AuthGuard scope "remote.tunnel.connect" (not
///   broad "remote.host"). Default policy allows loopback targets (127.0.0.1 /
///   ::1) only; non-loopback targets require explicit host:port allowlisting by
///   the host user. Before dialing, the host MUST resolve any hostname ONCE and
///   validate the concrete resolved IP address(es) against policy, then dial
///   that validated IP directly (preventing DNS rebinding). Block link-local
///   metadata endpoints (e.g. 169.254.169.254) unless explicitly overridden,
///   and warn/scope sensitive local loopback ports (admin/debug/daemon IPC).
class RawTunnelHeader extends $pb.GeneratedMessage {
  factory RawTunnelHeader({
    $core.String? sessionId,
    RawTunnelHeader_Mode? mode,
    $core.String? listenerId,
    $core.String? targetHost,
    $core.int? targetPort,
    $core.String? label,
  }) {
    final result = RawTunnelHeader._();
    if (sessionId != null) result.sessionId = sessionId;
    if (mode != null) result.mode = mode;
    if (listenerId != null) result.listenerId = listenerId;
    if (targetHost != null) result.targetHost = targetHost;
    if (targetPort != null) result.targetPort = targetPort;
    if (label != null) result.label = label;
    return result;
  }

  RawTunnelHeader._();

  factory RawTunnelHeader.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RawTunnelHeader()..mergeFromBuffer(data, registry);
  factory RawTunnelHeader.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RawTunnelHeader()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RawTunnelHeader',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RawTunnelHeader.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'sessionId')
    ..aE<RawTunnelHeader_Mode>(2, _omitFieldNames ? '' : 'mode',
        enumValues: RawTunnelHeader_Mode.values)
    ..aOS(3, _omitFieldNames ? '' : 'listenerId')
    ..aOS(4, _omitFieldNames ? '' : 'targetHost')
    ..aI(5, _omitFieldNames ? '' : 'targetPort', fieldType: $pb.PbFieldType.OU3)
    ..aOS(6, _omitFieldNames ? '' : 'label')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RawTunnelHeader clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RawTunnelHeader copyWith(void Function(RawTunnelHeader) updates) =>
      super.copyWith((message) => updates(message as RawTunnelHeader))
          as RawTunnelHeader;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RawTunnelHeader() / RawTunnelHeader.new instead')
  static RawTunnelHeader create() => RawTunnelHeader._();
  static $pb.GeneratedMessage $_createMessage() => RawTunnelHeader._();
  @$core.override
  RawTunnelHeader createEmptyInstance() => RawTunnelHeader._();
  @$core.pragma('dart2js:noInline')
  static RawTunnelHeader getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<RawTunnelHeader>(
          RawTunnelHeader.$_createMessage);
  static RawTunnelHeader? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(1)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(1)
  void clearSessionId() => $_clearField(1);

  @$pb.TagNumber(2)
  RawTunnelHeader_Mode get mode => $_getN(1);
  @$pb.TagNumber(2)
  set mode(RawTunnelHeader_Mode value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasMode() => $_has(1);
  @$pb.TagNumber(2)
  void clearMode() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get listenerId => $_getSZ(2);
  @$pb.TagNumber(3)
  set listenerId($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasListenerId() => $_has(2);
  @$pb.TagNumber(3)
  void clearListenerId() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get targetHost => $_getSZ(3);
  @$pb.TagNumber(4)
  set targetHost($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasTargetHost() => $_has(3);
  @$pb.TagNumber(4)
  void clearTargetHost() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.int get targetPort => $_getIZ(4);
  @$pb.TagNumber(5)
  set targetPort($core.int value) => $_setUnsignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasTargetPort() => $_has(4);
  @$pb.TagNumber(5)
  void clearTargetPort() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get label => $_getSZ(5);
  @$pb.TagNumber(6)
  set label($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasLabel() => $_has(5);
  @$pb.TagNumber(6)
  void clearLabel() => $_clearField(6);
}

enum RawTunnelOpen_Open { pty, proc, tunnel, notSet }

/// RawTunnelOpen is the canonical, self-describing opening header frame
/// written immediately after the 0x05 StreamKind prefix on STREAM_KIND_RAW_TUNNEL.
class RawTunnelOpen extends $pb.GeneratedMessage {
  factory RawTunnelOpen({
    RawPtyHeader? pty,
    RawProcHeader? proc,
    RawTunnelHeader? tunnel,
  }) {
    final result = RawTunnelOpen._();
    if (pty != null) result.pty = pty;
    if (proc != null) result.proc = proc;
    if (tunnel != null) result.tunnel = tunnel;
    return result;
  }

  RawTunnelOpen._();

  factory RawTunnelOpen.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RawTunnelOpen()..mergeFromBuffer(data, registry);
  factory RawTunnelOpen.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RawTunnelOpen()..mergeFromJson(json, registry);

  static const $core.Map<$core.int, RawTunnelOpen_Open>
      _RawTunnelOpen_OpenByTag = {
    1: RawTunnelOpen_Open.pty,
    2: RawTunnelOpen_Open.proc,
    3: RawTunnelOpen_Open.tunnel,
    0: RawTunnelOpen_Open.notSet
  };
  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RawTunnelOpen',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RawTunnelOpen.$_createMessage)
    ..oo(0, [1, 2, 3])
    ..aOM<RawPtyHeader>(1, _omitFieldNames ? '' : 'pty',
        subBuilder: RawPtyHeader.$_createMessage)
    ..aOM<RawProcHeader>(2, _omitFieldNames ? '' : 'proc',
        subBuilder: RawProcHeader.$_createMessage)
    ..aOM<RawTunnelHeader>(3, _omitFieldNames ? '' : 'tunnel',
        subBuilder: RawTunnelHeader.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RawTunnelOpen clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RawTunnelOpen copyWith(void Function(RawTunnelOpen) updates) =>
      super.copyWith((message) => updates(message as RawTunnelOpen))
          as RawTunnelOpen;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RawTunnelOpen() / RawTunnelOpen.new instead')
  static RawTunnelOpen create() => RawTunnelOpen._();
  static $pb.GeneratedMessage $_createMessage() => RawTunnelOpen._();
  @$core.override
  RawTunnelOpen createEmptyInstance() => RawTunnelOpen._();
  @$core.pragma('dart2js:noInline')
  static RawTunnelOpen getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<RawTunnelOpen>(
          RawTunnelOpen.$_createMessage);
  static RawTunnelOpen? _defaultInstance;

  @$pb.TagNumber(1)
  @$pb.TagNumber(2)
  @$pb.TagNumber(3)
  RawTunnelOpen_Open whichOpen() => _RawTunnelOpen_OpenByTag[$_whichOneof(0)]!;
  @$pb.TagNumber(1)
  @$pb.TagNumber(2)
  @$pb.TagNumber(3)
  void clearOpen() => $_clearField($_whichOneof(0));

  @$pb.TagNumber(1)
  RawPtyHeader get pty => $_getN(0);
  @$pb.TagNumber(1)
  set pty(RawPtyHeader value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasPty() => $_has(0);
  @$pb.TagNumber(1)
  void clearPty() => $_clearField(1);
  @$pb.TagNumber(1)
  RawPtyHeader ensurePty() => $_ensure(0);

  @$pb.TagNumber(2)
  RawProcHeader get proc => $_getN(1);
  @$pb.TagNumber(2)
  set proc(RawProcHeader value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasProc() => $_has(1);
  @$pb.TagNumber(2)
  void clearProc() => $_clearField(2);
  @$pb.TagNumber(2)
  RawProcHeader ensureProc() => $_ensure(1);

  @$pb.TagNumber(3)
  RawTunnelHeader get tunnel => $_getN(2);
  @$pb.TagNumber(3)
  set tunnel(RawTunnelHeader value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasTunnel() => $_has(2);
  @$pb.TagNumber(3)
  void clearTunnel() => $_clearField(3);
  @$pb.TagNumber(3)
  RawTunnelHeader ensureTunnel() => $_ensure(2);
}

/// RawTunnelAck confirms whether the raw tunnel opening succeeded before raw
/// streaming begins.
class RawTunnelAck extends $pb.GeneratedMessage {
  factory RawTunnelAck({
    $core.bool? ok,
    $core.String? boundAddr,
    $0.ProtocolError? error,
  }) {
    final result = RawTunnelAck._();
    if (ok != null) result.ok = ok;
    if (boundAddr != null) result.boundAddr = boundAddr;
    if (error != null) result.error = error;
    return result;
  }

  RawTunnelAck._();

  factory RawTunnelAck.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RawTunnelAck()..mergeFromBuffer(data, registry);
  factory RawTunnelAck.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RawTunnelAck()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RawTunnelAck',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RawTunnelAck.$_createMessage)
    ..aOB(1, _omitFieldNames ? '' : 'ok')
    ..aOS(2, _omitFieldNames ? '' : 'boundAddr')
    ..aOM<$0.ProtocolError>(3, _omitFieldNames ? '' : 'error',
        subBuilder: $0.ProtocolError.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RawTunnelAck clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RawTunnelAck copyWith(void Function(RawTunnelAck) updates) =>
      super.copyWith((message) => updates(message as RawTunnelAck))
          as RawTunnelAck;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RawTunnelAck() / RawTunnelAck.new instead')
  static RawTunnelAck create() => RawTunnelAck._();
  static $pb.GeneratedMessage $_createMessage() => RawTunnelAck._();
  @$core.override
  RawTunnelAck createEmptyInstance() => RawTunnelAck._();
  @$core.pragma('dart2js:noInline')
  static RawTunnelAck getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<RawTunnelAck>(
          RawTunnelAck.$_createMessage);
  static RawTunnelAck? _defaultInstance;

  @$pb.TagNumber(1)
  $core.bool get ok => $_getBF(0);
  @$pb.TagNumber(1)
  set ok($core.bool value) => $_setBool(0, value);
  @$pb.TagNumber(1)
  $core.bool hasOk() => $_has(0);
  @$pb.TagNumber(1)
  void clearOk() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get boundAddr => $_getSZ(1);
  @$pb.TagNumber(2)
  set boundAddr($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasBoundAddr() => $_has(1);
  @$pb.TagNumber(2)
  void clearBoundAddr() => $_clearField(2);

  @$pb.TagNumber(3)
  $0.ProtocolError get error => $_getN(2);
  @$pb.TagNumber(3)
  set error($0.ProtocolError value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasError() => $_has(2);
  @$pb.TagNumber(3)
  void clearError() => $_clearField(3);
  @$pb.TagNumber(3)
  $0.ProtocolError ensureError() => $_ensure(2);
}

/// RemoteSessionLock coordinates concurrent local & remote writers targeting
/// the same conversation log on host B (#520).
class RemoteSessionLock extends $pb.GeneratedMessage {
  factory RemoteSessionLock({
    $core.String? sessionId,
    $core.List<$core.int>? writerDeviceId,
    $core.String? writerName,
    $core.bool? readOnlySpectator,
    $fixnum.Int64? acquiredAtMs,
  }) {
    final result = RemoteSessionLock._();
    if (sessionId != null) result.sessionId = sessionId;
    if (writerDeviceId != null) result.writerDeviceId = writerDeviceId;
    if (writerName != null) result.writerName = writerName;
    if (readOnlySpectator != null) result.readOnlySpectator = readOnlySpectator;
    if (acquiredAtMs != null) result.acquiredAtMs = acquiredAtMs;
    return result;
  }

  RemoteSessionLock._();

  factory RemoteSessionLock.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RemoteSessionLock()..mergeFromBuffer(data, registry);
  factory RemoteSessionLock.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RemoteSessionLock()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RemoteSessionLock',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RemoteSessionLock.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'sessionId')
    ..a<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'writerDeviceId', $pb.PbFieldType.OY)
    ..aOS(3, _omitFieldNames ? '' : 'writerName')
    ..aOB(4, _omitFieldNames ? '' : 'readOnlySpectator')
    ..aInt64(5, _omitFieldNames ? '' : 'acquiredAtMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RemoteSessionLock clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RemoteSessionLock copyWith(void Function(RemoteSessionLock) updates) =>
      super.copyWith((message) => updates(message as RemoteSessionLock))
          as RemoteSessionLock;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RemoteSessionLock() / RemoteSessionLock.new instead')
  static RemoteSessionLock create() => RemoteSessionLock._();
  static $pb.GeneratedMessage $_createMessage() => RemoteSessionLock._();
  @$core.override
  RemoteSessionLock createEmptyInstance() => RemoteSessionLock._();
  @$core.pragma('dart2js:noInline')
  static RemoteSessionLock getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<RemoteSessionLock>(
          RemoteSessionLock.$_createMessage);
  static RemoteSessionLock? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(1)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(1)
  void clearSessionId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.List<$core.int> get writerDeviceId => $_getN(1);
  @$pb.TagNumber(2)
  set writerDeviceId($core.List<$core.int> value) => $_setBytes(1, value);
  @$pb.TagNumber(2)
  $core.bool hasWriterDeviceId() => $_has(1);
  @$pb.TagNumber(2)
  void clearWriterDeviceId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get writerName => $_getSZ(2);
  @$pb.TagNumber(3)
  set writerName($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasWriterName() => $_has(2);
  @$pb.TagNumber(3)
  void clearWriterName() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.bool get readOnlySpectator => $_getBF(3);
  @$pb.TagNumber(4)
  set readOnlySpectator($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasReadOnlySpectator() => $_has(3);
  @$pb.TagNumber(4)
  void clearReadOnlySpectator() => $_clearField(4);

  @$pb.TagNumber(5)
  $fixnum.Int64 get acquiredAtMs => $_getI64(4);
  @$pb.TagNumber(5)
  set acquiredAtMs($fixnum.Int64 value) => $_setInt64(4, value);
  @$pb.TagNumber(5)
  $core.bool hasAcquiredAtMs() => $_has(4);
  @$pb.TagNumber(5)
  void clearAcquiredAtMs() => $_clearField(5);
}

/// SshJumpRequest asks host B to perform a SINGLE-HOP raw TCP SSH relay to an
/// allowlisted legacy non-BaoCode SSH target reachable only from host B (#1130).
///
/// STRUCTURAL SINGLE-HOP INVARIANT:
///   Single-hop enforcement does NOT rely on any client-supplied hop counter.
///   Host B enforces this structurally: it verifies scope "remote.ssh_jump" with
///   CapabilityGrant.max_hops == 1, checks the target against the local host
///   allowlist, dials raw TCP directly to the legacy SSH endpoint, and MUST NOT
///   initiate outbound BaoCode peer connections or forward another SshJumpRequest.
class SshJumpRequest extends $pb.GeneratedMessage {
  factory SshJumpRequest({
    $core.String? targetAlias,
    $core.String? targetHost,
    $core.int? targetPort,
  }) {
    final result = SshJumpRequest._();
    if (targetAlias != null) result.targetAlias = targetAlias;
    if (targetHost != null) result.targetHost = targetHost;
    if (targetPort != null) result.targetPort = targetPort;
    return result;
  }

  SshJumpRequest._();

  factory SshJumpRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SshJumpRequest()..mergeFromBuffer(data, registry);
  factory SshJumpRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SshJumpRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SshJumpRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SshJumpRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'targetAlias')
    ..aOS(2, _omitFieldNames ? '' : 'targetHost')
    ..aI(3, _omitFieldNames ? '' : 'targetPort', fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SshJumpRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SshJumpRequest copyWith(void Function(SshJumpRequest) updates) =>
      super.copyWith((message) => updates(message as SshJumpRequest))
          as SshJumpRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SshJumpRequest() / SshJumpRequest.new instead')
  static SshJumpRequest create() => SshJumpRequest._();
  static $pb.GeneratedMessage $_createMessage() => SshJumpRequest._();
  @$core.override
  SshJumpRequest createEmptyInstance() => SshJumpRequest._();
  @$core.pragma('dart2js:noInline')
  static SshJumpRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<SshJumpRequest>(
          SshJumpRequest.$_createMessage);
  static SshJumpRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get targetAlias => $_getSZ(0);
  @$pb.TagNumber(1)
  set targetAlias($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasTargetAlias() => $_has(0);
  @$pb.TagNumber(1)
  void clearTargetAlias() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get targetHost => $_getSZ(1);
  @$pb.TagNumber(2)
  set targetHost($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTargetHost() => $_has(1);
  @$pb.TagNumber(2)
  void clearTargetHost() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.int get targetPort => $_getIZ(2);
  @$pb.TagNumber(3)
  set targetPort($core.int value) => $_setUnsignedInt32(2, value);
  @$pb.TagNumber(3)
  $core.bool hasTargetPort() => $_has(2);
  @$pb.TagNumber(3)
  void clearTargetPort() => $_clearField(3);
}

/// SshJumpResponse confirms whether the single-hop SSH jump tunnel is allowed
/// and ready (gated by AuthGuard scope "remote.ssh_jump").
class SshJumpResponse extends $pb.GeneratedMessage {
  factory SshJumpResponse({
    $core.bool? ok,
    $core.String? tunnelId,
    $0.ProtocolError? error,
  }) {
    final result = SshJumpResponse._();
    if (ok != null) result.ok = ok;
    if (tunnelId != null) result.tunnelId = tunnelId;
    if (error != null) result.error = error;
    return result;
  }

  SshJumpResponse._();

  factory SshJumpResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SshJumpResponse()..mergeFromBuffer(data, registry);
  factory SshJumpResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SshJumpResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SshJumpResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SshJumpResponse.$_createMessage)
    ..aOB(1, _omitFieldNames ? '' : 'ok')
    ..aOS(2, _omitFieldNames ? '' : 'tunnelId')
    ..aOM<$0.ProtocolError>(3, _omitFieldNames ? '' : 'error',
        subBuilder: $0.ProtocolError.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SshJumpResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SshJumpResponse copyWith(void Function(SshJumpResponse) updates) =>
      super.copyWith((message) => updates(message as SshJumpResponse))
          as SshJumpResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SshJumpResponse() / SshJumpResponse.new instead')
  static SshJumpResponse create() => SshJumpResponse._();
  static $pb.GeneratedMessage $_createMessage() => SshJumpResponse._();
  @$core.override
  SshJumpResponse createEmptyInstance() => SshJumpResponse._();
  @$core.pragma('dart2js:noInline')
  static SshJumpResponse getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<SshJumpResponse>(
          SshJumpResponse.$_createMessage);
  static SshJumpResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $core.bool get ok => $_getBF(0);
  @$pb.TagNumber(1)
  set ok($core.bool value) => $_setBool(0, value);
  @$pb.TagNumber(1)
  $core.bool hasOk() => $_has(0);
  @$pb.TagNumber(1)
  void clearOk() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get tunnelId => $_getSZ(1);
  @$pb.TagNumber(2)
  set tunnelId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTunnelId() => $_has(1);
  @$pb.TagNumber(2)
  void clearTunnelId() => $_clearField(2);

  @$pb.TagNumber(3)
  $0.ProtocolError get error => $_getN(2);
  @$pb.TagNumber(3)
  set error($0.ProtocolError value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasError() => $_has(2);
  @$pb.TagNumber(3)
  void clearError() => $_clearField(3);
  @$pb.TagNumber(3)
  $0.ProtocolError ensureError() => $_ensure(2);
}

const $core.bool _omitFieldNames =
    $core.bool.fromEnvironment('protobuf.omit_field_names');
const $core.bool _omitMessageNames =
    $core.bool.fromEnvironment('protobuf.omit_message_names');
