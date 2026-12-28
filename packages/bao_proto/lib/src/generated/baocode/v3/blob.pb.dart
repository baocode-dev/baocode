// This is a generated file - do not edit.
//
// Generated from baocode/v3/blob.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;

import 'package:fixnum/fixnum.dart' as $fixnum;
import 'package:protobuf/protobuf.dart' as $pb;

import 'blob.pbenum.dart';

export 'package:protobuf/protobuf.dart' show GeneratedMessageGenericExtensions;

export 'blob.pbenum.dart';

/// BlobRef is the ~120-byte content-addressed placeholder that replaces all
/// inline large payloads inside control/push/session messages:
///   - images & attachments
///   - tool/terminal outputs > 4 KiB
///   - diffs > 80 lines
///   - deep nested sub-agent trees
///   - avatars, project icons, group images
///
/// SECURITY: Holding a BlobRef hash does NOT grant access by itself. Hosts MUST
/// verify the requested sha256 is reachable from an AuthGuard scope granted to
/// the requesting peer on every blob.stat and blob.get call.
class BlobRef extends $pb.GeneratedMessage {
  factory BlobRef({
    $core.List<$core.int>? sha256,
    $fixnum.Int64? size,
    $core.String? mime,
    $core.int? width,
    $core.int? height,
    $core.List<$core.int>? thumb,
    $core.String? preview,
    $core.String? filename,
    BlobPool? pool,
    $core.int? lineCount,
    $core.int? posixMode,
    $core.bool? truncated,
  }) {
    final result = BlobRef._();
    if (sha256 != null) result.sha256 = sha256;
    if (size != null) result.size = size;
    if (mime != null) result.mime = mime;
    if (width != null) result.width = width;
    if (height != null) result.height = height;
    if (thumb != null) result.thumb = thumb;
    if (preview != null) result.preview = preview;
    if (filename != null) result.filename = filename;
    if (pool != null) result.pool = pool;
    if (lineCount != null) result.lineCount = lineCount;
    if (posixMode != null) result.posixMode = posixMode;
    if (truncated != null) result.truncated = truncated;
    return result;
  }

  BlobRef._();

  factory BlobRef.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobRef()..mergeFromBuffer(data, registry);
  factory BlobRef.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobRef()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BlobRef',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BlobRef.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'sha256', $pb.PbFieldType.OY)
    ..a<$fixnum.Int64>(2, _omitFieldNames ? '' : 'size', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(3, _omitFieldNames ? '' : 'mime')
    ..aI(4, _omitFieldNames ? '' : 'width', fieldType: $pb.PbFieldType.OU3)
    ..aI(5, _omitFieldNames ? '' : 'height', fieldType: $pb.PbFieldType.OU3)
    ..a<$core.List<$core.int>>(
        6, _omitFieldNames ? '' : 'thumb', $pb.PbFieldType.OY)
    ..aOS(7, _omitFieldNames ? '' : 'preview')
    ..aOS(8, _omitFieldNames ? '' : 'filename')
    ..aE<BlobPool>(9, _omitFieldNames ? '' : 'pool',
        enumValues: BlobPool.values)
    ..aI(10, _omitFieldNames ? '' : 'lineCount', fieldType: $pb.PbFieldType.OU3)
    ..aI(11, _omitFieldNames ? '' : 'posixMode', fieldType: $pb.PbFieldType.OU3)
    ..aOB(12, _omitFieldNames ? '' : 'truncated')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobRef clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobRef copyWith(void Function(BlobRef) updates) =>
      super.copyWith((message) => updates(message as BlobRef)) as BlobRef;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BlobRef() / BlobRef.new instead')
  static BlobRef create() => BlobRef._();
  static $pb.GeneratedMessage $_createMessage() => BlobRef._();
  @$core.override
  BlobRef createEmptyInstance() => BlobRef._();
  @$core.pragma('dart2js:noInline')
  static BlobRef getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BlobRef>(BlobRef.$_createMessage);
  static BlobRef? _defaultInstance;

  /// Raw 32-byte SHA-256 digest of the canonical original content.
  @$pb.TagNumber(1)
  $core.List<$core.int> get sha256 => $_getN(0);
  @$pb.TagNumber(1)
  set sha256($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSha256() => $_has(0);
  @$pb.TagNumber(1)
  void clearSha256() => $_clearField(1);

  /// Exact uncompressed byte length of the original content.
  @$pb.TagNumber(2)
  $fixnum.Int64 get size => $_getI64(1);
  @$pb.TagNumber(2)
  set size($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasSize() => $_has(1);
  @$pb.TagNumber(2)
  void clearSize() => $_clearField(2);

  /// MIME content type (e.g. "image/webp", "image/jpeg", "text/plain",
  /// "text/x-diff", "application/octet-stream").
  @$pb.TagNumber(3)
  $core.String get mime => $_getSZ(2);
  @$pb.TagNumber(3)
  set mime($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasMime() => $_has(2);
  @$pb.TagNumber(3)
  void clearMime() => $_clearField(3);

  /// Image/video pixel dimensions (0 when non-visual).
  @$pb.TagNumber(4)
  $core.int get width => $_getIZ(3);
  @$pb.TagNumber(4)
  set width($core.int value) => $_setUnsignedInt32(3, value);
  @$pb.TagNumber(4)
  $core.bool hasWidth() => $_has(3);
  @$pb.TagNumber(4)
  void clearWidth() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.int get height => $_getIZ(4);
  @$pb.TagNumber(5)
  set height($core.int value) => $_setUnsignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasHeight() => $_has(4);
  @$pb.TagNumber(5)
  void clearHeight() => $_clearField(5);

  /// Optional tiny inline placeholder (e.g. ~25-byte ThumbHash or <= 2 KiB
  /// blurred preview) rendered immediately with zero extra network RTT.
  @$pb.TagNumber(6)
  $core.List<$core.int> get thumb => $_getN(5);
  @$pb.TagNumber(6)
  set thumb($core.List<$core.int> value) => $_setBytes(5, value);
  @$pb.TagNumber(6)
  $core.bool hasThumb() => $_has(5);
  @$pb.TagNumber(6)
  void clearThumb() => $_clearField(6);

  /// Optional short inline preview text (e.g. head/tail snippet or first lines
  /// of a diff) for skeleton display before full blob fetch.
  @$pb.TagNumber(7)
  $core.String get preview => $_getSZ(6);
  @$pb.TagNumber(7)
  set preview($core.String value) => $_setString(6, value);
  @$pb.TagNumber(7)
  $core.bool hasPreview() => $_has(6);
  @$pb.TagNumber(7)
  void clearPreview() => $_clearField(7);

  /// Display-only filename hint. Hosts MUST NEVER use this as a filesystem path.
  @$pb.TagNumber(8)
  $core.String get filename => $_getSZ(7);
  @$pb.TagNumber(8)
  set filename($core.String value) => $_setString(7, value);
  @$pb.TagNumber(8)
  $core.bool hasFilename() => $_has(7);
  @$pb.TagNumber(8)
  void clearFilename() => $_clearField(8);

  /// Optional suggested cache pool for client storage accounting.
  @$pb.TagNumber(9)
  BlobPool get pool => $_getN(8);
  @$pb.TagNumber(9)
  set pool(BlobPool value) => $_setField(9, value);
  @$pb.TagNumber(9)
  $core.bool hasPool() => $_has(8);
  @$pb.TagNumber(9)
  void clearPool() => $_clearField(9);

  /// Optional line count for text/diff blobs.
  @$pb.TagNumber(10)
  $core.int get lineCount => $_getIZ(9);
  @$pb.TagNumber(10)
  set lineCount($core.int value) => $_setUnsignedInt32(9, value);
  @$pb.TagNumber(10)
  $core.bool hasLineCount() => $_has(9);
  @$pb.TagNumber(10)
  void clearLineCount() => $_clearField(10);

  /// Advisory executable intent only. Hosts MUST clamp mode bits strictly
  /// (e.g. 0644 data / 0755 verified executable binary), stripping setuid,
  /// setgid, sticky, and world-writable bits.
  @$pb.TagNumber(11)
  $core.int get posixMode => $_getIZ(10);
  @$pb.TagNumber(11)
  set posixMode($core.int value) => $_setUnsignedInt32(10, value);
  @$pb.TagNumber(11)
  $core.bool hasPosixMode() => $_has(10);
  @$pb.TagNumber(11)
  void clearPosixMode() => $_clearField(11);

  /// Optional flag indicating preview text was truncated from the full blob.
  @$pb.TagNumber(12)
  $core.bool get truncated => $_getBF(11);
  @$pb.TagNumber(12)
  set truncated($core.bool value) => $_setBool(11, value);
  @$pb.TagNumber(12)
  $core.bool hasTruncated() => $_has(11);
  @$pb.TagNumber(12)
  void clearTruncated() => $_clearField(12);
}

/// BlobStatRequest checks which blobs the peer already holds completely or
/// partially (batch instant-dedup & resumable upload negotiation).
///
/// SECURITY / ISOLATION:
///   - `have` MUST only include hashes reachable from scopes currently granted
///     to the requesting peer (unreachable hashes MUST be reported as `missing`
///     to prevent cross-peer/cross-project existence probing).
///   - `partial` MUST be strictly scoped to the requesting peer's own
///     `(peer_device_id, sha256)` `.part` staging files.
class BlobStatRequest extends $pb.GeneratedMessage {
  factory BlobStatRequest({
    $core.Iterable<$core.List<$core.int>>? sha256List,
  }) {
    final result = BlobStatRequest._();
    if (sha256List != null) result.sha256List.addAll(sha256List);
    return result;
  }

  BlobStatRequest._();

  factory BlobStatRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobStatRequest()..mergeFromBuffer(data, registry);
  factory BlobStatRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobStatRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BlobStatRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BlobStatRequest.$_createMessage)
    ..p<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'sha256List', $pb.PbFieldType.PY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobStatRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobStatRequest copyWith(void Function(BlobStatRequest) updates) =>
      super.copyWith((message) => updates(message as BlobStatRequest))
          as BlobStatRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BlobStatRequest() / BlobStatRequest.new instead')
  static BlobStatRequest create() => BlobStatRequest._();
  static $pb.GeneratedMessage $_createMessage() => BlobStatRequest._();
  @$core.override
  BlobStatRequest createEmptyInstance() => BlobStatRequest._();
  @$core.pragma('dart2js:noInline')
  static BlobStatRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BlobStatRequest>(
          BlobStatRequest.$_createMessage);
  static BlobStatRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $pb.PbList<$core.List<$core.int>> get sha256List => $_getList(0);
}

/// BlobPartialInfo reports bytes durably persisted for an incomplete upload
/// owned strictly by the requesting peer.
class BlobPartialInfo extends $pb.GeneratedMessage {
  factory BlobPartialInfo({
    $core.List<$core.int>? sha256,
    $fixnum.Int64? receivedOffset,
    $fixnum.Int64? expectedSize,
  }) {
    final result = BlobPartialInfo._();
    if (sha256 != null) result.sha256 = sha256;
    if (receivedOffset != null) result.receivedOffset = receivedOffset;
    if (expectedSize != null) result.expectedSize = expectedSize;
    return result;
  }

  BlobPartialInfo._();

  factory BlobPartialInfo.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobPartialInfo()..mergeFromBuffer(data, registry);
  factory BlobPartialInfo.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobPartialInfo()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BlobPartialInfo',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BlobPartialInfo.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'sha256', $pb.PbFieldType.OY)
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'receivedOffset', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        3, _omitFieldNames ? '' : 'expectedSize', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobPartialInfo clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobPartialInfo copyWith(void Function(BlobPartialInfo) updates) =>
      super.copyWith((message) => updates(message as BlobPartialInfo))
          as BlobPartialInfo;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BlobPartialInfo() / BlobPartialInfo.new instead')
  static BlobPartialInfo create() => BlobPartialInfo._();
  static $pb.GeneratedMessage $_createMessage() => BlobPartialInfo._();
  @$core.override
  BlobPartialInfo createEmptyInstance() => BlobPartialInfo._();
  @$core.pragma('dart2js:noInline')
  static BlobPartialInfo getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BlobPartialInfo>(
          BlobPartialInfo.$_createMessage);
  static BlobPartialInfo? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get sha256 => $_getN(0);
  @$pb.TagNumber(1)
  set sha256($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSha256() => $_has(0);
  @$pb.TagNumber(1)
  void clearSha256() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get receivedOffset => $_getI64(1);
  @$pb.TagNumber(2)
  set receivedOffset($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasReceivedOffset() => $_has(1);
  @$pb.TagNumber(2)
  void clearReceivedOffset() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get expectedSize => $_getI64(2);
  @$pb.TagNumber(3)
  set expectedSize($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasExpectedSize() => $_has(2);
  @$pb.TagNumber(3)
  void clearExpectedSize() => $_clearField(3);
}

/// BlobStatResponse classifies requested hashes into present, partial, or
/// missing relative to the requesting peer's authorized scope and staging area.
class BlobStatResponse extends $pb.GeneratedMessage {
  factory BlobStatResponse({
    $core.Iterable<$core.List<$core.int>>? have,
    $core.Iterable<BlobPartialInfo>? partial,
    $core.Iterable<$core.List<$core.int>>? missing,
  }) {
    final result = BlobStatResponse._();
    if (have != null) result.have.addAll(have);
    if (partial != null) result.partial.addAll(partial);
    if (missing != null) result.missing.addAll(missing);
    return result;
  }

  BlobStatResponse._();

  factory BlobStatResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobStatResponse()..mergeFromBuffer(data, registry);
  factory BlobStatResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobStatResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BlobStatResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BlobStatResponse.$_createMessage)
    ..p<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'have', $pb.PbFieldType.PY)
    ..pPM<BlobPartialInfo>(2, _omitFieldNames ? '' : 'partial',
        subBuilder: BlobPartialInfo.$_createMessage)
    ..p<$core.List<$core.int>>(
        3, _omitFieldNames ? '' : 'missing', $pb.PbFieldType.PY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobStatResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobStatResponse copyWith(void Function(BlobStatResponse) updates) =>
      super.copyWith((message) => updates(message as BlobStatResponse))
          as BlobStatResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BlobStatResponse() / BlobStatResponse.new instead')
  static BlobStatResponse create() => BlobStatResponse._();
  static $pb.GeneratedMessage $_createMessage() => BlobStatResponse._();
  @$core.override
  BlobStatResponse createEmptyInstance() => BlobStatResponse._();
  @$core.pragma('dart2js:noInline')
  static BlobStatResponse getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BlobStatResponse>(
          BlobStatResponse.$_createMessage);
  static BlobStatResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $pb.PbList<$core.List<$core.int>> get have => $_getList(0);

  @$pb.TagNumber(2)
  $pb.PbList<BlobPartialInfo> get partial => $_getList(1);

  @$pb.TagNumber(3)
  $pb.PbList<$core.List<$core.int>> get missing => $_getList(2);
}

/// BlobGetRequest initiates a streaming download over STREAM_KIND_BLOB (LOW -> -50).
///
/// SECURITY: Host MUST verify the requested sha256 is reachable from a scope
/// granted to the caller; otherwise return ERROR_CODE_BLOB_NOT_FOUND (do not
/// leak existence).
class BlobGetRequest extends $pb.GeneratedMessage {
  factory BlobGetRequest({
    $core.List<$core.int>? sha256,
    BlobVariant? variant,
    $fixnum.Int64? offset,
    $fixnum.Int64? length,
    BlobCompression? preferredCompression,
    $core.List<$core.int>? baseSha256,
  }) {
    final result = BlobGetRequest._();
    if (sha256 != null) result.sha256 = sha256;
    if (variant != null) result.variant = variant;
    if (offset != null) result.offset = offset;
    if (length != null) result.length = length;
    if (preferredCompression != null)
      result.preferredCompression = preferredCompression;
    if (baseSha256 != null) result.baseSha256 = baseSha256;
    return result;
  }

  BlobGetRequest._();

  factory BlobGetRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobGetRequest()..mergeFromBuffer(data, registry);
  factory BlobGetRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobGetRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BlobGetRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BlobGetRequest.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'sha256', $pb.PbFieldType.OY)
    ..aE<BlobVariant>(2, _omitFieldNames ? '' : 'variant',
        enumValues: BlobVariant.values)
    ..a<$fixnum.Int64>(3, _omitFieldNames ? '' : 'offset', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(4, _omitFieldNames ? '' : 'length', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aE<BlobCompression>(5, _omitFieldNames ? '' : 'preferredCompression',
        enumValues: BlobCompression.values)
    ..a<$core.List<$core.int>>(
        6, _omitFieldNames ? '' : 'baseSha256', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobGetRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobGetRequest copyWith(void Function(BlobGetRequest) updates) =>
      super.copyWith((message) => updates(message as BlobGetRequest))
          as BlobGetRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BlobGetRequest() / BlobGetRequest.new instead')
  static BlobGetRequest create() => BlobGetRequest._();
  static $pb.GeneratedMessage $_createMessage() => BlobGetRequest._();
  @$core.override
  BlobGetRequest createEmptyInstance() => BlobGetRequest._();
  @$core.pragma('dart2js:noInline')
  static BlobGetRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BlobGetRequest>(
          BlobGetRequest.$_createMessage);
  static BlobGetRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get sha256 => $_getN(0);
  @$pb.TagNumber(1)
  set sha256($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSha256() => $_has(0);
  @$pb.TagNumber(1)
  void clearSha256() => $_clearField(1);

  @$pb.TagNumber(2)
  BlobVariant get variant => $_getN(1);
  @$pb.TagNumber(2)
  set variant(BlobVariant value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasVariant() => $_has(1);
  @$pb.TagNumber(2)
  void clearVariant() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get offset => $_getI64(2);
  @$pb.TagNumber(3)
  set offset($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasOffset() => $_has(2);
  @$pb.TagNumber(3)
  void clearOffset() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get length => $_getI64(3);
  @$pb.TagNumber(4)
  set length($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasLength() => $_has(3);
  @$pb.TagNumber(4)
  void clearLength() => $_clearField(4);

  @$pb.TagNumber(5)
  BlobCompression get preferredCompression => $_getN(4);
  @$pb.TagNumber(5)
  set preferredCompression(BlobCompression value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasPreferredCompression() => $_has(4);
  @$pb.TagNumber(5)
  void clearPreferredCompression() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.List<$core.int> get baseSha256 => $_getN(5);
  @$pb.TagNumber(6)
  set baseSha256($core.List<$core.int> value) => $_setBytes(5, value);
  @$pb.TagNumber(6)
  $core.bool hasBaseSha256() => $_has(5);
  @$pb.TagNumber(6)
  void clearBaseSha256() => $_clearField(6);
}

/// BlobGetHeader is the first response frame on STREAM_KIND_BLOB, followed by
/// raw chunk frames (flags.codec = RAW, FRAME_FLAG_RAW_PAYLOAD = 1, dict_id = 0).
class BlobGetHeader extends $pb.GeneratedMessage {
  factory BlobGetHeader({
    $core.List<$core.int>? sha256,
    BlobVariant? variant,
    $fixnum.Int64? totalSize,
    $fixnum.Int64? offset,
    $core.String? mime,
    BlobCompression? compression,
    $core.List<$core.int>? baseSha256,
    $core.int? chunkSize,
    $core.List<$core.int>? expectedSha256,
  }) {
    final result = BlobGetHeader._();
    if (sha256 != null) result.sha256 = sha256;
    if (variant != null) result.variant = variant;
    if (totalSize != null) result.totalSize = totalSize;
    if (offset != null) result.offset = offset;
    if (mime != null) result.mime = mime;
    if (compression != null) result.compression = compression;
    if (baseSha256 != null) result.baseSha256 = baseSha256;
    if (chunkSize != null) result.chunkSize = chunkSize;
    if (expectedSha256 != null) result.expectedSha256 = expectedSha256;
    return result;
  }

  BlobGetHeader._();

  factory BlobGetHeader.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobGetHeader()..mergeFromBuffer(data, registry);
  factory BlobGetHeader.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobGetHeader()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BlobGetHeader',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BlobGetHeader.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'sha256', $pb.PbFieldType.OY)
    ..aE<BlobVariant>(2, _omitFieldNames ? '' : 'variant',
        enumValues: BlobVariant.values)
    ..a<$fixnum.Int64>(
        3, _omitFieldNames ? '' : 'totalSize', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(4, _omitFieldNames ? '' : 'offset', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(5, _omitFieldNames ? '' : 'mime')
    ..aE<BlobCompression>(6, _omitFieldNames ? '' : 'compression',
        enumValues: BlobCompression.values)
    ..a<$core.List<$core.int>>(
        7, _omitFieldNames ? '' : 'baseSha256', $pb.PbFieldType.OY)
    ..aI(8, _omitFieldNames ? '' : 'chunkSize', fieldType: $pb.PbFieldType.OU3)
    ..a<$core.List<$core.int>>(
        9, _omitFieldNames ? '' : 'expectedSha256', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobGetHeader clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobGetHeader copyWith(void Function(BlobGetHeader) updates) =>
      super.copyWith((message) => updates(message as BlobGetHeader))
          as BlobGetHeader;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BlobGetHeader() / BlobGetHeader.new instead')
  static BlobGetHeader create() => BlobGetHeader._();
  static $pb.GeneratedMessage $_createMessage() => BlobGetHeader._();
  @$core.override
  BlobGetHeader createEmptyInstance() => BlobGetHeader._();
  @$core.pragma('dart2js:noInline')
  static BlobGetHeader getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BlobGetHeader>(
          BlobGetHeader.$_createMessage);
  static BlobGetHeader? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get sha256 => $_getN(0);
  @$pb.TagNumber(1)
  set sha256($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSha256() => $_has(0);
  @$pb.TagNumber(1)
  void clearSha256() => $_clearField(1);

  @$pb.TagNumber(2)
  BlobVariant get variant => $_getN(1);
  @$pb.TagNumber(2)
  set variant(BlobVariant value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasVariant() => $_has(1);
  @$pb.TagNumber(2)
  void clearVariant() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get totalSize => $_getI64(2);
  @$pb.TagNumber(3)
  set totalSize($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasTotalSize() => $_has(2);
  @$pb.TagNumber(3)
  void clearTotalSize() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get offset => $_getI64(3);
  @$pb.TagNumber(4)
  set offset($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasOffset() => $_has(3);
  @$pb.TagNumber(4)
  void clearOffset() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get mime => $_getSZ(4);
  @$pb.TagNumber(5)
  set mime($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasMime() => $_has(4);
  @$pb.TagNumber(5)
  void clearMime() => $_clearField(5);

  /// Encoding applied to the chunk byte stream as a whole.
  @$pb.TagNumber(6)
  BlobCompression get compression => $_getN(5);
  @$pb.TagNumber(6)
  set compression(BlobCompression value) => $_setField(6, value);
  @$pb.TagNumber(6)
  $core.bool hasCompression() => $_has(5);
  @$pb.TagNumber(6)
  void clearCompression() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.List<$core.int> get baseSha256 => $_getN(6);
  @$pb.TagNumber(7)
  set baseSha256($core.List<$core.int> value) => $_setBytes(6, value);
  @$pb.TagNumber(7)
  $core.bool hasBaseSha256() => $_has(6);
  @$pb.TagNumber(7)
  void clearBaseSha256() => $_clearField(7);

  /// Recommended chunk size (64-128 KiB weak links, 512 KiB-1 MiB LAN).
  @$pb.TagNumber(8)
  $core.int get chunkSize => $_getIZ(7);
  @$pb.TagNumber(8)
  set chunkSize($core.int value) => $_setUnsignedInt32(7, value);
  @$pb.TagNumber(8)
  $core.bool hasChunkSize() => $_has(7);
  @$pb.TagNumber(8)
  void clearChunkSize() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.List<$core.int> get expectedSha256 => $_getN(8);
  @$pb.TagNumber(9)
  set expectedSha256($core.List<$core.int> value) => $_setBytes(8, value);
  @$pb.TagNumber(9)
  $core.bool hasExpectedSha256() => $_has(8);
  @$pb.TagNumber(9)
  void clearExpectedSha256() => $_clearField(9);
}

/// BlobPutHeader initiates a resumable upload over STREAM_KIND_BLOB (LOW -> -50).
/// Raw chunk frames follow (flags.codec = RAW, FRAME_FLAG_RAW_PAYLOAD = 1,
/// dict_id = 0), terminated by FIN.
///
/// ISOLATION: Staging files MUST be isolated per `(peer_device_id, sha256)`
/// until final SHA-256 verification succeeds and the blob is atomically
/// committed. Correlation with a queued mutation uses FrameEnvelope.client_op_id
/// or an explicit follow-up RPC after commit.
class BlobPutHeader extends $pb.GeneratedMessage {
  factory BlobPutHeader({
    $core.List<$core.int>? sha256,
    $fixnum.Int64? totalSize,
    $fixnum.Int64? offset,
    $core.String? mime,
    BlobCompression? compression,
    $core.List<$core.int>? baseSha256,
    BlobPool? pool,
    $core.int? posixMode,
    $core.String? filename,
    $core.int? chunkSize,
  }) {
    final result = BlobPutHeader._();
    if (sha256 != null) result.sha256 = sha256;
    if (totalSize != null) result.totalSize = totalSize;
    if (offset != null) result.offset = offset;
    if (mime != null) result.mime = mime;
    if (compression != null) result.compression = compression;
    if (baseSha256 != null) result.baseSha256 = baseSha256;
    if (pool != null) result.pool = pool;
    if (posixMode != null) result.posixMode = posixMode;
    if (filename != null) result.filename = filename;
    if (chunkSize != null) result.chunkSize = chunkSize;
    return result;
  }

  BlobPutHeader._();

  factory BlobPutHeader.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobPutHeader()..mergeFromBuffer(data, registry);
  factory BlobPutHeader.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobPutHeader()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BlobPutHeader',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BlobPutHeader.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'sha256', $pb.PbFieldType.OY)
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'totalSize', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(3, _omitFieldNames ? '' : 'offset', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(4, _omitFieldNames ? '' : 'mime')
    ..aE<BlobCompression>(5, _omitFieldNames ? '' : 'compression',
        enumValues: BlobCompression.values)
    ..a<$core.List<$core.int>>(
        6, _omitFieldNames ? '' : 'baseSha256', $pb.PbFieldType.OY)
    ..aE<BlobPool>(7, _omitFieldNames ? '' : 'pool',
        enumValues: BlobPool.values)
    ..aI(8, _omitFieldNames ? '' : 'posixMode', fieldType: $pb.PbFieldType.OU3)
    ..aOS(9, _omitFieldNames ? '' : 'filename')
    ..aI(11, _omitFieldNames ? '' : 'chunkSize', fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobPutHeader clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobPutHeader copyWith(void Function(BlobPutHeader) updates) =>
      super.copyWith((message) => updates(message as BlobPutHeader))
          as BlobPutHeader;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BlobPutHeader() / BlobPutHeader.new instead')
  static BlobPutHeader create() => BlobPutHeader._();
  static $pb.GeneratedMessage $_createMessage() => BlobPutHeader._();
  @$core.override
  BlobPutHeader createEmptyInstance() => BlobPutHeader._();
  @$core.pragma('dart2js:noInline')
  static BlobPutHeader getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BlobPutHeader>(
          BlobPutHeader.$_createMessage);
  static BlobPutHeader? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get sha256 => $_getN(0);
  @$pb.TagNumber(1)
  set sha256($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSha256() => $_has(0);
  @$pb.TagNumber(1)
  void clearSha256() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get totalSize => $_getI64(1);
  @$pb.TagNumber(2)
  set totalSize($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTotalSize() => $_has(1);
  @$pb.TagNumber(2)
  void clearTotalSize() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get offset => $_getI64(2);
  @$pb.TagNumber(3)
  set offset($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasOffset() => $_has(2);
  @$pb.TagNumber(3)
  void clearOffset() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get mime => $_getSZ(3);
  @$pb.TagNumber(4)
  set mime($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasMime() => $_has(3);
  @$pb.TagNumber(4)
  void clearMime() => $_clearField(4);

  @$pb.TagNumber(5)
  BlobCompression get compression => $_getN(4);
  @$pb.TagNumber(5)
  set compression(BlobCompression value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasCompression() => $_has(4);
  @$pb.TagNumber(5)
  void clearCompression() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.List<$core.int> get baseSha256 => $_getN(5);
  @$pb.TagNumber(6)
  set baseSha256($core.List<$core.int> value) => $_setBytes(5, value);
  @$pb.TagNumber(6)
  $core.bool hasBaseSha256() => $_has(5);
  @$pb.TagNumber(6)
  void clearBaseSha256() => $_clearField(6);

  @$pb.TagNumber(7)
  BlobPool get pool => $_getN(6);
  @$pb.TagNumber(7)
  set pool(BlobPool value) => $_setField(7, value);
  @$pb.TagNumber(7)
  $core.bool hasPool() => $_has(6);
  @$pb.TagNumber(7)
  void clearPool() => $_clearField(7);

  /// Clamped by host to 0644/0755; setuid/setgid/sticky/world-writable rejected.
  @$pb.TagNumber(8)
  $core.int get posixMode => $_getIZ(7);
  @$pb.TagNumber(8)
  set posixMode($core.int value) => $_setUnsignedInt32(7, value);
  @$pb.TagNumber(8)
  $core.bool hasPosixMode() => $_has(7);
  @$pb.TagNumber(8)
  void clearPosixMode() => $_clearField(8);

  /// Display-only hint; never interpolated into a filesystem path.
  @$pb.TagNumber(9)
  $core.String get filename => $_getSZ(8);
  @$pb.TagNumber(9)
  set filename($core.String value) => $_setString(8, value);
  @$pb.TagNumber(9)
  $core.bool hasFilename() => $_has(8);
  @$pb.TagNumber(9)
  void clearFilename() => $_clearField(9);

  @$pb.TagNumber(11)
  $core.int get chunkSize => $_getIZ(9);
  @$pb.TagNumber(11)
  set chunkSize($core.int value) => $_setUnsignedInt32(9, value);
  @$pb.TagNumber(11)
  $core.bool hasChunkSize() => $_has(9);
  @$pb.TagNumber(11)
  void clearChunkSize() => $_clearField(11);
}

/// ServerUploadHeader initiates a resumable or delta-patched remote server
/// binary push over STREAM_KIND_BLOB (LOW -> -50).
///
/// SECURITY: Host MUST validate `server_version` against
/// `^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$` (rejecting `..`, `/`, `\`) and
/// `platform` against strict allowlisted targets before constructing any cache
/// path. Host clamps `posix_mode` to 0755 on Unix.
class ServerUploadHeader extends $pb.GeneratedMessage {
  factory ServerUploadHeader({
    $core.String? serverVersion,
    $core.String? platform,
    $core.List<$core.int>? targetSha256,
    $fixnum.Int64? totalSize,
    $fixnum.Int64? offset,
    RemoteServerCodec? codec,
    $core.String? baseVersion,
    $core.List<$core.int>? baseSha256,
    $core.int? posixMode,
  }) {
    final result = ServerUploadHeader._();
    if (serverVersion != null) result.serverVersion = serverVersion;
    if (platform != null) result.platform = platform;
    if (targetSha256 != null) result.targetSha256 = targetSha256;
    if (totalSize != null) result.totalSize = totalSize;
    if (offset != null) result.offset = offset;
    if (codec != null) result.codec = codec;
    if (baseVersion != null) result.baseVersion = baseVersion;
    if (baseSha256 != null) result.baseSha256 = baseSha256;
    if (posixMode != null) result.posixMode = posixMode;
    return result;
  }

  ServerUploadHeader._();

  factory ServerUploadHeader.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ServerUploadHeader()..mergeFromBuffer(data, registry);
  factory ServerUploadHeader.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ServerUploadHeader()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ServerUploadHeader',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ServerUploadHeader.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'serverVersion')
    ..aOS(2, _omitFieldNames ? '' : 'platform')
    ..a<$core.List<$core.int>>(
        3, _omitFieldNames ? '' : 'targetSha256', $pb.PbFieldType.OY)
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'totalSize', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(5, _omitFieldNames ? '' : 'offset', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aE<RemoteServerCodec>(6, _omitFieldNames ? '' : 'codec',
        enumValues: RemoteServerCodec.values)
    ..aOS(7, _omitFieldNames ? '' : 'baseVersion')
    ..a<$core.List<$core.int>>(
        8, _omitFieldNames ? '' : 'baseSha256', $pb.PbFieldType.OY)
    ..aI(9, _omitFieldNames ? '' : 'posixMode', fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ServerUploadHeader clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ServerUploadHeader copyWith(void Function(ServerUploadHeader) updates) =>
      super.copyWith((message) => updates(message as ServerUploadHeader))
          as ServerUploadHeader;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ServerUploadHeader() / ServerUploadHeader.new instead')
  static ServerUploadHeader create() => ServerUploadHeader._();
  static $pb.GeneratedMessage $_createMessage() => ServerUploadHeader._();
  @$core.override
  ServerUploadHeader createEmptyInstance() => ServerUploadHeader._();
  @$core.pragma('dart2js:noInline')
  static ServerUploadHeader getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ServerUploadHeader>(
          ServerUploadHeader.$_createMessage);
  static ServerUploadHeader? _defaultInstance;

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
  $core.List<$core.int> get targetSha256 => $_getN(2);
  @$pb.TagNumber(3)
  set targetSha256($core.List<$core.int> value) => $_setBytes(2, value);
  @$pb.TagNumber(3)
  $core.bool hasTargetSha256() => $_has(2);
  @$pb.TagNumber(3)
  void clearTargetSha256() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get totalSize => $_getI64(3);
  @$pb.TagNumber(4)
  set totalSize($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasTotalSize() => $_has(3);
  @$pb.TagNumber(4)
  void clearTotalSize() => $_clearField(4);

  @$pb.TagNumber(5)
  $fixnum.Int64 get offset => $_getI64(4);
  @$pb.TagNumber(5)
  set offset($fixnum.Int64 value) => $_setInt64(4, value);
  @$pb.TagNumber(5)
  $core.bool hasOffset() => $_has(4);
  @$pb.TagNumber(5)
  void clearOffset() => $_clearField(5);

  @$pb.TagNumber(6)
  RemoteServerCodec get codec => $_getN(5);
  @$pb.TagNumber(6)
  set codec(RemoteServerCodec value) => $_setField(6, value);
  @$pb.TagNumber(6)
  $core.bool hasCodec() => $_has(5);
  @$pb.TagNumber(6)
  void clearCodec() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.String get baseVersion => $_getSZ(6);
  @$pb.TagNumber(7)
  set baseVersion($core.String value) => $_setString(6, value);
  @$pb.TagNumber(7)
  $core.bool hasBaseVersion() => $_has(6);
  @$pb.TagNumber(7)
  void clearBaseVersion() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.List<$core.int> get baseSha256 => $_getN(7);
  @$pb.TagNumber(8)
  set baseSha256($core.List<$core.int> value) => $_setBytes(7, value);
  @$pb.TagNumber(8)
  $core.bool hasBaseSha256() => $_has(7);
  @$pb.TagNumber(8)
  void clearBaseSha256() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.int get posixMode => $_getIZ(8);
  @$pb.TagNumber(9)
  set posixMode($core.int value) => $_setUnsignedInt32(8, value);
  @$pb.TagNumber(9)
  $core.bool hasPosixMode() => $_has(8);
  @$pb.TagNumber(9)
  void clearPosixMode() => $_clearField(9);
}

/// RemoteBlobHeader opens a file/artifact transfer scoped to a remote host
/// session over STREAM_KIND_BLOB (subject to files.project / files.host
/// AuthGuard validation on `remote_path`).
class RemoteBlobHeader extends $pb.GeneratedMessage {
  factory RemoteBlobHeader({
    $core.String? sessionId,
    $core.String? remotePath,
    $core.bool? isUpload,
    BlobRef? blob,
    $fixnum.Int64? offset,
  }) {
    final result = RemoteBlobHeader._();
    if (sessionId != null) result.sessionId = sessionId;
    if (remotePath != null) result.remotePath = remotePath;
    if (isUpload != null) result.isUpload = isUpload;
    if (blob != null) result.blob = blob;
    if (offset != null) result.offset = offset;
    return result;
  }

  RemoteBlobHeader._();

  factory RemoteBlobHeader.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RemoteBlobHeader()..mergeFromBuffer(data, registry);
  factory RemoteBlobHeader.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RemoteBlobHeader()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RemoteBlobHeader',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: RemoteBlobHeader.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'sessionId')
    ..aOS(2, _omitFieldNames ? '' : 'remotePath')
    ..aOB(3, _omitFieldNames ? '' : 'isUpload')
    ..aOM<BlobRef>(4, _omitFieldNames ? '' : 'blob',
        subBuilder: BlobRef.$_createMessage)
    ..a<$fixnum.Int64>(5, _omitFieldNames ? '' : 'offset', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RemoteBlobHeader clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RemoteBlobHeader copyWith(void Function(RemoteBlobHeader) updates) =>
      super.copyWith((message) => updates(message as RemoteBlobHeader))
          as RemoteBlobHeader;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RemoteBlobHeader() / RemoteBlobHeader.new instead')
  static RemoteBlobHeader create() => RemoteBlobHeader._();
  static $pb.GeneratedMessage $_createMessage() => RemoteBlobHeader._();
  @$core.override
  RemoteBlobHeader createEmptyInstance() => RemoteBlobHeader._();
  @$core.pragma('dart2js:noInline')
  static RemoteBlobHeader getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<RemoteBlobHeader>(
          RemoteBlobHeader.$_createMessage);
  static RemoteBlobHeader? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(1)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(1)
  void clearSessionId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get remotePath => $_getSZ(1);
  @$pb.TagNumber(2)
  set remotePath($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasRemotePath() => $_has(1);
  @$pb.TagNumber(2)
  void clearRemotePath() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.bool get isUpload => $_getBF(2);
  @$pb.TagNumber(3)
  set isUpload($core.bool value) => $_setBool(2, value);
  @$pb.TagNumber(3)
  $core.bool hasIsUpload() => $_has(2);
  @$pb.TagNumber(3)
  void clearIsUpload() => $_clearField(3);

  @$pb.TagNumber(4)
  BlobRef get blob => $_getN(3);
  @$pb.TagNumber(4)
  set blob(BlobRef value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasBlob() => $_has(3);
  @$pb.TagNumber(4)
  void clearBlob() => $_clearField(4);
  @$pb.TagNumber(4)
  BlobRef ensureBlob() => $_ensure(3);

  @$pb.TagNumber(5)
  $fixnum.Int64 get offset => $_getI64(4);
  @$pb.TagNumber(5)
  set offset($fixnum.Int64 value) => $_setInt64(4, value);
  @$pb.TagNumber(5)
  $core.bool hasOffset() => $_has(4);
  @$pb.TagNumber(5)
  void clearOffset() => $_clearField(5);
}

enum BlobStreamOpen_Open { get, put, serverUpload, remoteBlob, notSet }

/// BlobStreamOpen is the canonical, self-describing opening header frame
/// written immediately after the 0x04 StreamKind prefix on STREAM_KIND_BLOB.
class BlobStreamOpen extends $pb.GeneratedMessage {
  factory BlobStreamOpen({
    BlobGetRequest? get,
    BlobPutHeader? put,
    ServerUploadHeader? serverUpload,
    RemoteBlobHeader? remoteBlob,
  }) {
    final result = BlobStreamOpen._();
    if (get != null) result.get = get;
    if (put != null) result.put = put;
    if (serverUpload != null) result.serverUpload = serverUpload;
    if (remoteBlob != null) result.remoteBlob = remoteBlob;
    return result;
  }

  BlobStreamOpen._();

  factory BlobStreamOpen.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobStreamOpen()..mergeFromBuffer(data, registry);
  factory BlobStreamOpen.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobStreamOpen()..mergeFromJson(json, registry);

  static const $core.Map<$core.int, BlobStreamOpen_Open>
      _BlobStreamOpen_OpenByTag = {
    1: BlobStreamOpen_Open.get,
    2: BlobStreamOpen_Open.put,
    3: BlobStreamOpen_Open.serverUpload,
    4: BlobStreamOpen_Open.remoteBlob,
    0: BlobStreamOpen_Open.notSet
  };
  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BlobStreamOpen',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BlobStreamOpen.$_createMessage)
    ..oo(0, [1, 2, 3, 4])
    ..aOM<BlobGetRequest>(1, _omitFieldNames ? '' : 'get',
        subBuilder: BlobGetRequest.$_createMessage)
    ..aOM<BlobPutHeader>(2, _omitFieldNames ? '' : 'put',
        subBuilder: BlobPutHeader.$_createMessage)
    ..aOM<ServerUploadHeader>(3, _omitFieldNames ? '' : 'serverUpload',
        subBuilder: ServerUploadHeader.$_createMessage)
    ..aOM<RemoteBlobHeader>(4, _omitFieldNames ? '' : 'remoteBlob',
        subBuilder: RemoteBlobHeader.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobStreamOpen clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobStreamOpen copyWith(void Function(BlobStreamOpen) updates) =>
      super.copyWith((message) => updates(message as BlobStreamOpen))
          as BlobStreamOpen;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BlobStreamOpen() / BlobStreamOpen.new instead')
  static BlobStreamOpen create() => BlobStreamOpen._();
  static $pb.GeneratedMessage $_createMessage() => BlobStreamOpen._();
  @$core.override
  BlobStreamOpen createEmptyInstance() => BlobStreamOpen._();
  @$core.pragma('dart2js:noInline')
  static BlobStreamOpen getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BlobStreamOpen>(
          BlobStreamOpen.$_createMessage);
  static BlobStreamOpen? _defaultInstance;

  @$pb.TagNumber(1)
  @$pb.TagNumber(2)
  @$pb.TagNumber(3)
  @$pb.TagNumber(4)
  BlobStreamOpen_Open whichOpen() =>
      _BlobStreamOpen_OpenByTag[$_whichOneof(0)]!;
  @$pb.TagNumber(1)
  @$pb.TagNumber(2)
  @$pb.TagNumber(3)
  @$pb.TagNumber(4)
  void clearOpen() => $_clearField($_whichOneof(0));

  @$pb.TagNumber(1)
  BlobGetRequest get get => $_getN(0);
  @$pb.TagNumber(1)
  set get(BlobGetRequest value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasGet() => $_has(0);
  @$pb.TagNumber(1)
  void clearGet() => $_clearField(1);
  @$pb.TagNumber(1)
  BlobGetRequest ensureGet() => $_ensure(0);

  @$pb.TagNumber(2)
  BlobPutHeader get put => $_getN(1);
  @$pb.TagNumber(2)
  set put(BlobPutHeader value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasPut() => $_has(1);
  @$pb.TagNumber(2)
  void clearPut() => $_clearField(2);
  @$pb.TagNumber(2)
  BlobPutHeader ensurePut() => $_ensure(1);

  @$pb.TagNumber(3)
  ServerUploadHeader get serverUpload => $_getN(2);
  @$pb.TagNumber(3)
  set serverUpload(ServerUploadHeader value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasServerUpload() => $_has(2);
  @$pb.TagNumber(3)
  void clearServerUpload() => $_clearField(3);
  @$pb.TagNumber(3)
  ServerUploadHeader ensureServerUpload() => $_ensure(2);

  @$pb.TagNumber(4)
  RemoteBlobHeader get remoteBlob => $_getN(3);
  @$pb.TagNumber(4)
  set remoteBlob(RemoteBlobHeader value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasRemoteBlob() => $_has(3);
  @$pb.TagNumber(4)
  void clearRemoteBlob() => $_clearField(4);
  @$pb.TagNumber(4)
  RemoteBlobHeader ensureRemoteBlob() => $_ensure(3);
}

/// BlobPutAck confirms receipt and verification after a BlobPut,
/// ServerUploadHeader, or RemoteBlobHeader upload finishes.
class BlobPutAck extends $pb.GeneratedMessage {
  factory BlobPutAck({
    $core.bool? ok,
    $core.List<$core.int>? sha256,
    $fixnum.Int64? persistedBytes,
    $core.bool? alreadyHad,
    $core.String? errorMessage,
    $core.bool? fallbackFullUpload,
  }) {
    final result = BlobPutAck._();
    if (ok != null) result.ok = ok;
    if (sha256 != null) result.sha256 = sha256;
    if (persistedBytes != null) result.persistedBytes = persistedBytes;
    if (alreadyHad != null) result.alreadyHad = alreadyHad;
    if (errorMessage != null) result.errorMessage = errorMessage;
    if (fallbackFullUpload != null)
      result.fallbackFullUpload = fallbackFullUpload;
    return result;
  }

  BlobPutAck._();

  factory BlobPutAck.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobPutAck()..mergeFromBuffer(data, registry);
  factory BlobPutAck.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BlobPutAck()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BlobPutAck',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BlobPutAck.$_createMessage)
    ..aOB(1, _omitFieldNames ? '' : 'ok')
    ..a<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'sha256', $pb.PbFieldType.OY)
    ..a<$fixnum.Int64>(
        3, _omitFieldNames ? '' : 'persistedBytes', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOB(4, _omitFieldNames ? '' : 'alreadyHad')
    ..aOS(5, _omitFieldNames ? '' : 'errorMessage')
    ..aOB(6, _omitFieldNames ? '' : 'fallbackFullUpload')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobPutAck clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BlobPutAck copyWith(void Function(BlobPutAck) updates) =>
      super.copyWith((message) => updates(message as BlobPutAck)) as BlobPutAck;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BlobPutAck() / BlobPutAck.new instead')
  static BlobPutAck create() => BlobPutAck._();
  static $pb.GeneratedMessage $_createMessage() => BlobPutAck._();
  @$core.override
  BlobPutAck createEmptyInstance() => BlobPutAck._();
  @$core.pragma('dart2js:noInline')
  static BlobPutAck getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BlobPutAck>(BlobPutAck.$_createMessage);
  static BlobPutAck? _defaultInstance;

  @$pb.TagNumber(1)
  $core.bool get ok => $_getBF(0);
  @$pb.TagNumber(1)
  set ok($core.bool value) => $_setBool(0, value);
  @$pb.TagNumber(1)
  $core.bool hasOk() => $_has(0);
  @$pb.TagNumber(1)
  void clearOk() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.List<$core.int> get sha256 => $_getN(1);
  @$pb.TagNumber(2)
  set sha256($core.List<$core.int> value) => $_setBytes(1, value);
  @$pb.TagNumber(2)
  $core.bool hasSha256() => $_has(1);
  @$pb.TagNumber(2)
  void clearSha256() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get persistedBytes => $_getI64(2);
  @$pb.TagNumber(3)
  set persistedBytes($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasPersistedBytes() => $_has(2);
  @$pb.TagNumber(3)
  void clearPersistedBytes() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.bool get alreadyHad => $_getBF(3);
  @$pb.TagNumber(4)
  set alreadyHad($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasAlreadyHad() => $_has(3);
  @$pb.TagNumber(4)
  void clearAlreadyHad() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get errorMessage => $_getSZ(4);
  @$pb.TagNumber(5)
  set errorMessage($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasErrorMessage() => $_has(4);
  @$pb.TagNumber(5)
  void clearErrorMessage() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.bool get fallbackFullUpload => $_getBF(5);
  @$pb.TagNumber(6)
  set fallbackFullUpload($core.bool value) => $_setBool(5, value);
  @$pb.TagNumber(6)
  $core.bool hasFallbackFullUpload() => $_has(5);
  @$pb.TagNumber(6)
  void clearFallbackFullUpload() => $_clearField(6);
}

const $core.bool _omitFieldNames =
    $core.bool.fromEnvironment('protobuf.omit_field_names');
const $core.bool _omitMessageNames =
    $core.bool.fromEnvironment('protobuf.omit_message_names');
