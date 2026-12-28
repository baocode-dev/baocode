// This is a generated file - do not edit.
//
// Generated from baocode/v3/catalog.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;

import 'package:fixnum/fixnum.dart' as $fixnum;
import 'package:protobuf/protobuf.dart' as $pb;

import 'blob.pb.dart' as $0;
import 'catalog.pbenum.dart';
import 'envelope.pbenum.dart' as $1;

export 'package:protobuf/protobuf.dart' show GeneratedMessageGenericExtensions;

export 'catalog.pbenum.dart';

/// ProjectIcon identifies a project's visual icon without inlining large blobs.
class ProjectIcon extends $pb.GeneratedMessage {
  factory ProjectIcon({
    ProjectIcon_Kind? kind,
    $core.String? value,
    $core.String? color,
    $0.BlobRef? blob,
  }) {
    final result = ProjectIcon._();
    if (kind != null) result.kind = kind;
    if (value != null) result.value = value;
    if (color != null) result.color = color;
    if (blob != null) result.blob = blob;
    return result;
  }

  ProjectIcon._();

  factory ProjectIcon.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ProjectIcon()..mergeFromBuffer(data, registry);
  factory ProjectIcon.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ProjectIcon()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ProjectIcon',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ProjectIcon.$_createMessage)
    ..aE<ProjectIcon_Kind>(1, _omitFieldNames ? '' : 'kind',
        enumValues: ProjectIcon_Kind.values)
    ..aOS(2, _omitFieldNames ? '' : 'value')
    ..aOS(3, _omitFieldNames ? '' : 'color')
    ..aOM<$0.BlobRef>(4, _omitFieldNames ? '' : 'blob',
        subBuilder: $0.BlobRef.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ProjectIcon clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ProjectIcon copyWith(void Function(ProjectIcon) updates) =>
      super.copyWith((message) => updates(message as ProjectIcon))
          as ProjectIcon;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ProjectIcon() / ProjectIcon.new instead')
  static ProjectIcon create() => ProjectIcon._();
  static $pb.GeneratedMessage $_createMessage() => ProjectIcon._();
  @$core.override
  ProjectIcon createEmptyInstance() => ProjectIcon._();
  @$core.pragma('dart2js:noInline')
  static ProjectIcon getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ProjectIcon>(
          ProjectIcon.$_createMessage);
  static ProjectIcon? _defaultInstance;

  @$pb.TagNumber(1)
  ProjectIcon_Kind get kind => $_getN(0);
  @$pb.TagNumber(1)
  set kind(ProjectIcon_Kind value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasKind() => $_has(0);
  @$pb.TagNumber(1)
  void clearKind() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get value => $_getSZ(1);
  @$pb.TagNumber(2)
  set value($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasValue() => $_has(1);
  @$pb.TagNumber(2)
  void clearValue() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get color => $_getSZ(2);
  @$pb.TagNumber(3)
  set color($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasColor() => $_has(2);
  @$pb.TagNumber(3)
  void clearColor() => $_clearField(3);

  @$pb.TagNumber(4)
  $0.BlobRef get blob => $_getN(3);
  @$pb.TagNumber(4)
  set blob($0.BlobRef value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasBlob() => $_has(3);
  @$pb.TagNumber(4)
  void clearBlob() => $_clearField(4);
  @$pb.TagNumber(4)
  $0.BlobRef ensureBlob() => $_ensure(3);
}

/// ProjectInfo summarizes an open project workspace on the host.
class ProjectInfo extends $pb.GeneratedMessage {
  factory ProjectInfo({
    $core.String? id,
    $core.String? name,
    $core.String? path,
    $core.String? branch,
    ProjectIcon? icon,
    $core.bool? pinned,
    $core.String? locationUri,
    $fixnum.Int64? rev,
  }) {
    final result = ProjectInfo._();
    if (id != null) result.id = id;
    if (name != null) result.name = name;
    if (path != null) result.path = path;
    if (branch != null) result.branch = branch;
    if (icon != null) result.icon = icon;
    if (pinned != null) result.pinned = pinned;
    if (locationUri != null) result.locationUri = locationUri;
    if (rev != null) result.rev = rev;
    return result;
  }

  ProjectInfo._();

  factory ProjectInfo.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ProjectInfo()..mergeFromBuffer(data, registry);
  factory ProjectInfo.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ProjectInfo()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ProjectInfo',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ProjectInfo.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'id')
    ..aOS(2, _omitFieldNames ? '' : 'name')
    ..aOS(3, _omitFieldNames ? '' : 'path')
    ..aOS(4, _omitFieldNames ? '' : 'branch')
    ..aOM<ProjectIcon>(5, _omitFieldNames ? '' : 'icon',
        subBuilder: ProjectIcon.$_createMessage)
    ..aOB(6, _omitFieldNames ? '' : 'pinned')
    ..aOS(7, _omitFieldNames ? '' : 'locationUri')
    ..a<$fixnum.Int64>(8, _omitFieldNames ? '' : 'rev', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ProjectInfo clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ProjectInfo copyWith(void Function(ProjectInfo) updates) =>
      super.copyWith((message) => updates(message as ProjectInfo))
          as ProjectInfo;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ProjectInfo() / ProjectInfo.new instead')
  static ProjectInfo create() => ProjectInfo._();
  static $pb.GeneratedMessage $_createMessage() => ProjectInfo._();
  @$core.override
  ProjectInfo createEmptyInstance() => ProjectInfo._();
  @$core.pragma('dart2js:noInline')
  static ProjectInfo getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ProjectInfo>(
          ProjectInfo.$_createMessage);
  static ProjectInfo? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get id => $_getSZ(0);
  @$pb.TagNumber(1)
  set id($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasId() => $_has(0);
  @$pb.TagNumber(1)
  void clearId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get name => $_getSZ(1);
  @$pb.TagNumber(2)
  set name($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasName() => $_has(1);
  @$pb.TagNumber(2)
  void clearName() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get path => $_getSZ(2);
  @$pb.TagNumber(3)
  set path($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasPath() => $_has(2);
  @$pb.TagNumber(3)
  void clearPath() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get branch => $_getSZ(3);
  @$pb.TagNumber(4)
  set branch($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasBranch() => $_has(3);
  @$pb.TagNumber(4)
  void clearBranch() => $_clearField(4);

  @$pb.TagNumber(5)
  ProjectIcon get icon => $_getN(4);
  @$pb.TagNumber(5)
  set icon(ProjectIcon value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasIcon() => $_has(4);
  @$pb.TagNumber(5)
  void clearIcon() => $_clearField(5);
  @$pb.TagNumber(5)
  ProjectIcon ensureIcon() => $_ensure(4);

  @$pb.TagNumber(6)
  $core.bool get pinned => $_getBF(5);
  @$pb.TagNumber(6)
  set pinned($core.bool value) => $_setBool(5, value);
  @$pb.TagNumber(6)
  $core.bool hasPinned() => $_has(5);
  @$pb.TagNumber(6)
  void clearPinned() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.String get locationUri => $_getSZ(6);
  @$pb.TagNumber(7)
  set locationUri($core.String value) => $_setString(6, value);
  @$pb.TagNumber(7)
  $core.bool hasLocationUri() => $_has(6);
  @$pb.TagNumber(7)
  void clearLocationUri() => $_clearField(7);

  @$pb.TagNumber(8)
  $fixnum.Int64 get rev => $_getI64(7);
  @$pb.TagNumber(8)
  set rev($fixnum.Int64 value) => $_setInt64(7, value);
  @$pb.TagNumber(8)
  $core.bool hasRev() => $_has(7);
  @$pb.TagNumber(8)
  void clearRev() => $_clearField(8);
}

/// SessionSummary is the compact catalog row for an agent session.
class SessionSummary extends $pb.GeneratedMessage {
  factory SessionSummary({
    $core.String? id,
    $core.String? alias,
    $core.String? projectId,
    $core.String? title,
    $fixnum.Int64? updatedAtMs,
    SessionStatus? status,
    $core.bool? unread,
    $core.bool? pinned,
    $core.String? modelId,
    $core.String? modeId,
    $core.String? permissionMode,
    $fixnum.Int64? readWatermark,
    $fixnum.Int64? headSeq,
    $fixnum.Int64? rev,
    $core.String? lastPreview,
    $core.List<$core.int>? activeWriterDeviceId,
    $core.String? botId,
  }) {
    final result = SessionSummary._();
    if (id != null) result.id = id;
    if (alias != null) result.alias = alias;
    if (projectId != null) result.projectId = projectId;
    if (title != null) result.title = title;
    if (updatedAtMs != null) result.updatedAtMs = updatedAtMs;
    if (status != null) result.status = status;
    if (unread != null) result.unread = unread;
    if (pinned != null) result.pinned = pinned;
    if (modelId != null) result.modelId = modelId;
    if (modeId != null) result.modeId = modeId;
    if (permissionMode != null) result.permissionMode = permissionMode;
    if (readWatermark != null) result.readWatermark = readWatermark;
    if (headSeq != null) result.headSeq = headSeq;
    if (rev != null) result.rev = rev;
    if (lastPreview != null) result.lastPreview = lastPreview;
    if (activeWriterDeviceId != null)
      result.activeWriterDeviceId = activeWriterDeviceId;
    if (botId != null) result.botId = botId;
    return result;
  }

  SessionSummary._();

  factory SessionSummary.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SessionSummary()..mergeFromBuffer(data, registry);
  factory SessionSummary.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SessionSummary()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SessionSummary',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SessionSummary.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'id')
    ..aOS(2, _omitFieldNames ? '' : 'alias')
    ..aOS(3, _omitFieldNames ? '' : 'projectId')
    ..aOS(4, _omitFieldNames ? '' : 'title')
    ..aInt64(5, _omitFieldNames ? '' : 'updatedAtMs')
    ..aE<SessionStatus>(6, _omitFieldNames ? '' : 'status',
        enumValues: SessionStatus.values)
    ..aOB(7, _omitFieldNames ? '' : 'unread')
    ..aOB(8, _omitFieldNames ? '' : 'pinned')
    ..aOS(9, _omitFieldNames ? '' : 'modelId')
    ..aOS(10, _omitFieldNames ? '' : 'modeId')
    ..aOS(11, _omitFieldNames ? '' : 'permissionMode')
    ..a<$fixnum.Int64>(
        12, _omitFieldNames ? '' : 'readWatermark', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        13, _omitFieldNames ? '' : 'headSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(14, _omitFieldNames ? '' : 'rev', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(15, _omitFieldNames ? '' : 'lastPreview')
    ..a<$core.List<$core.int>>(
        16, _omitFieldNames ? '' : 'activeWriterDeviceId', $pb.PbFieldType.OY)
    ..aOS(17, _omitFieldNames ? '' : 'botId')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SessionSummary clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SessionSummary copyWith(void Function(SessionSummary) updates) =>
      super.copyWith((message) => updates(message as SessionSummary))
          as SessionSummary;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SessionSummary() / SessionSummary.new instead')
  static SessionSummary create() => SessionSummary._();
  static $pb.GeneratedMessage $_createMessage() => SessionSummary._();
  @$core.override
  SessionSummary createEmptyInstance() => SessionSummary._();
  @$core.pragma('dart2js:noInline')
  static SessionSummary getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<SessionSummary>(
          SessionSummary.$_createMessage);
  static SessionSummary? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get id => $_getSZ(0);
  @$pb.TagNumber(1)
  set id($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasId() => $_has(0);
  @$pb.TagNumber(1)
  void clearId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get alias => $_getSZ(1);
  @$pb.TagNumber(2)
  set alias($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasAlias() => $_has(1);
  @$pb.TagNumber(2)
  void clearAlias() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get projectId => $_getSZ(2);
  @$pb.TagNumber(3)
  set projectId($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasProjectId() => $_has(2);
  @$pb.TagNumber(3)
  void clearProjectId() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get title => $_getSZ(3);
  @$pb.TagNumber(4)
  set title($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasTitle() => $_has(3);
  @$pb.TagNumber(4)
  void clearTitle() => $_clearField(4);

  @$pb.TagNumber(5)
  $fixnum.Int64 get updatedAtMs => $_getI64(4);
  @$pb.TagNumber(5)
  set updatedAtMs($fixnum.Int64 value) => $_setInt64(4, value);
  @$pb.TagNumber(5)
  $core.bool hasUpdatedAtMs() => $_has(4);
  @$pb.TagNumber(5)
  void clearUpdatedAtMs() => $_clearField(5);

  @$pb.TagNumber(6)
  SessionStatus get status => $_getN(5);
  @$pb.TagNumber(6)
  set status(SessionStatus value) => $_setField(6, value);
  @$pb.TagNumber(6)
  $core.bool hasStatus() => $_has(5);
  @$pb.TagNumber(6)
  void clearStatus() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.bool get unread => $_getBF(6);
  @$pb.TagNumber(7)
  set unread($core.bool value) => $_setBool(6, value);
  @$pb.TagNumber(7)
  $core.bool hasUnread() => $_has(6);
  @$pb.TagNumber(7)
  void clearUnread() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.bool get pinned => $_getBF(7);
  @$pb.TagNumber(8)
  set pinned($core.bool value) => $_setBool(7, value);
  @$pb.TagNumber(8)
  $core.bool hasPinned() => $_has(7);
  @$pb.TagNumber(8)
  void clearPinned() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.String get modelId => $_getSZ(8);
  @$pb.TagNumber(9)
  set modelId($core.String value) => $_setString(8, value);
  @$pb.TagNumber(9)
  $core.bool hasModelId() => $_has(8);
  @$pb.TagNumber(9)
  void clearModelId() => $_clearField(9);

  @$pb.TagNumber(10)
  $core.String get modeId => $_getSZ(9);
  @$pb.TagNumber(10)
  set modeId($core.String value) => $_setString(9, value);
  @$pb.TagNumber(10)
  $core.bool hasModeId() => $_has(9);
  @$pb.TagNumber(10)
  void clearModeId() => $_clearField(10);

  @$pb.TagNumber(11)
  $core.String get permissionMode => $_getSZ(10);
  @$pb.TagNumber(11)
  set permissionMode($core.String value) => $_setString(10, value);
  @$pb.TagNumber(11)
  $core.bool hasPermissionMode() => $_has(10);
  @$pb.TagNumber(11)
  void clearPermissionMode() => $_clearField(11);

  @$pb.TagNumber(12)
  $fixnum.Int64 get readWatermark => $_getI64(11);
  @$pb.TagNumber(12)
  set readWatermark($fixnum.Int64 value) => $_setInt64(11, value);
  @$pb.TagNumber(12)
  $core.bool hasReadWatermark() => $_has(11);
  @$pb.TagNumber(12)
  void clearReadWatermark() => $_clearField(12);

  @$pb.TagNumber(13)
  $fixnum.Int64 get headSeq => $_getI64(12);
  @$pb.TagNumber(13)
  set headSeq($fixnum.Int64 value) => $_setInt64(12, value);
  @$pb.TagNumber(13)
  $core.bool hasHeadSeq() => $_has(12);
  @$pb.TagNumber(13)
  void clearHeadSeq() => $_clearField(13);

  @$pb.TagNumber(14)
  $fixnum.Int64 get rev => $_getI64(13);
  @$pb.TagNumber(14)
  set rev($fixnum.Int64 value) => $_setInt64(13, value);
  @$pb.TagNumber(14)
  $core.bool hasRev() => $_has(13);
  @$pb.TagNumber(14)
  void clearRev() => $_clearField(14);

  @$pb.TagNumber(15)
  $core.String get lastPreview => $_getSZ(14);
  @$pb.TagNumber(15)
  set lastPreview($core.String value) => $_setString(14, value);
  @$pb.TagNumber(15)
  $core.bool hasLastPreview() => $_has(14);
  @$pb.TagNumber(15)
  void clearLastPreview() => $_clearField(15);

  @$pb.TagNumber(16)
  $core.List<$core.int> get activeWriterDeviceId => $_getN(15);
  @$pb.TagNumber(16)
  set activeWriterDeviceId($core.List<$core.int> value) =>
      $_setBytes(15, value);
  @$pb.TagNumber(16)
  $core.bool hasActiveWriterDeviceId() => $_has(15);
  @$pb.TagNumber(16)
  void clearActiveWriterDeviceId() => $_clearField(16);

  @$pb.TagNumber(17)
  $core.String get botId => $_getSZ(16);
  @$pb.TagNumber(17)
  set botId($core.String value) => $_setString(16, value);
  @$pb.TagNumber(17)
  $core.bool hasBotId() => $_has(16);
  @$pb.TagNumber(17)
  void clearBotId() => $_clearField(17);
}

/// BotProactiveConfig defines proactive messaging limits and quiet hours.
class BotProactiveConfig extends $pb.GeneratedMessage {
  factory BotProactiveConfig({
    $core.int? perDay,
    $core.int? quietFromMinute,
    $core.int? quietToMinute,
  }) {
    final result = BotProactiveConfig._();
    if (perDay != null) result.perDay = perDay;
    if (quietFromMinute != null) result.quietFromMinute = quietFromMinute;
    if (quietToMinute != null) result.quietToMinute = quietToMinute;
    return result;
  }

  BotProactiveConfig._();

  factory BotProactiveConfig.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BotProactiveConfig()..mergeFromBuffer(data, registry);
  factory BotProactiveConfig.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BotProactiveConfig()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BotProactiveConfig',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BotProactiveConfig.$_createMessage)
    ..aI(1, _omitFieldNames ? '' : 'perDay', fieldType: $pb.PbFieldType.OU3)
    ..aI(2, _omitFieldNames ? '' : 'quietFromMinute',
        fieldType: $pb.PbFieldType.OU3)
    ..aI(3, _omitFieldNames ? '' : 'quietToMinute',
        fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BotProactiveConfig clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BotProactiveConfig copyWith(void Function(BotProactiveConfig) updates) =>
      super.copyWith((message) => updates(message as BotProactiveConfig))
          as BotProactiveConfig;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BotProactiveConfig() / BotProactiveConfig.new instead')
  static BotProactiveConfig create() => BotProactiveConfig._();
  static $pb.GeneratedMessage $_createMessage() => BotProactiveConfig._();
  @$core.override
  BotProactiveConfig createEmptyInstance() => BotProactiveConfig._();
  @$core.pragma('dart2js:noInline')
  static BotProactiveConfig getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BotProactiveConfig>(
          BotProactiveConfig.$_createMessage);
  static BotProactiveConfig? _defaultInstance;

  @$pb.TagNumber(1)
  $core.int get perDay => $_getIZ(0);
  @$pb.TagNumber(1)
  set perDay($core.int value) => $_setUnsignedInt32(0, value);
  @$pb.TagNumber(1)
  $core.bool hasPerDay() => $_has(0);
  @$pb.TagNumber(1)
  void clearPerDay() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.int get quietFromMinute => $_getIZ(1);
  @$pb.TagNumber(2)
  set quietFromMinute($core.int value) => $_setUnsignedInt32(1, value);
  @$pb.TagNumber(2)
  $core.bool hasQuietFromMinute() => $_has(1);
  @$pb.TagNumber(2)
  void clearQuietFromMinute() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.int get quietToMinute => $_getIZ(2);
  @$pb.TagNumber(3)
  set quietToMinute($core.int value) => $_setUnsignedInt32(2, value);
  @$pb.TagNumber(3)
  $core.bool hasQuietToMinute() => $_has(2);
  @$pb.TagNumber(3)
  void clearQuietToMinute() => $_clearField(3);
}

/// BotNotice is a lightweight event emitted by a bot without waking its turn.
class BotNotice extends $pb.GeneratedMessage {
  factory BotNotice({
    $fixnum.Int64? id,
    $core.String? kind,
    $core.String? sessionId,
    $core.String? title,
    $core.String? projectName,
    $core.String? detail,
    $fixnum.Int64? tsMs,
  }) {
    final result = BotNotice._();
    if (id != null) result.id = id;
    if (kind != null) result.kind = kind;
    if (sessionId != null) result.sessionId = sessionId;
    if (title != null) result.title = title;
    if (projectName != null) result.projectName = projectName;
    if (detail != null) result.detail = detail;
    if (tsMs != null) result.tsMs = tsMs;
    return result;
  }

  BotNotice._();

  factory BotNotice.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BotNotice()..mergeFromBuffer(data, registry);
  factory BotNotice.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BotNotice()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BotNotice',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BotNotice.$_createMessage)
    ..a<$fixnum.Int64>(1, _omitFieldNames ? '' : 'id', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(2, _omitFieldNames ? '' : 'kind')
    ..aOS(3, _omitFieldNames ? '' : 'sessionId')
    ..aOS(4, _omitFieldNames ? '' : 'title')
    ..aOS(5, _omitFieldNames ? '' : 'projectName')
    ..aOS(6, _omitFieldNames ? '' : 'detail')
    ..aInt64(7, _omitFieldNames ? '' : 'tsMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BotNotice clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BotNotice copyWith(void Function(BotNotice) updates) =>
      super.copyWith((message) => updates(message as BotNotice)) as BotNotice;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BotNotice() / BotNotice.new instead')
  static BotNotice create() => BotNotice._();
  static $pb.GeneratedMessage $_createMessage() => BotNotice._();
  @$core.override
  BotNotice createEmptyInstance() => BotNotice._();
  @$core.pragma('dart2js:noInline')
  static BotNotice getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BotNotice>(BotNotice.$_createMessage);
  static BotNotice? _defaultInstance;

  @$pb.TagNumber(1)
  $fixnum.Int64 get id => $_getI64(0);
  @$pb.TagNumber(1)
  set id($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasId() => $_has(0);
  @$pb.TagNumber(1)
  void clearId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get kind => $_getSZ(1);
  @$pb.TagNumber(2)
  set kind($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasKind() => $_has(1);
  @$pb.TagNumber(2)
  void clearKind() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get sessionId => $_getSZ(2);
  @$pb.TagNumber(3)
  set sessionId($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasSessionId() => $_has(2);
  @$pb.TagNumber(3)
  void clearSessionId() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get title => $_getSZ(3);
  @$pb.TagNumber(4)
  set title($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasTitle() => $_has(3);
  @$pb.TagNumber(4)
  void clearTitle() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get projectName => $_getSZ(4);
  @$pb.TagNumber(5)
  set projectName($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasProjectName() => $_has(4);
  @$pb.TagNumber(5)
  void clearProjectName() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get detail => $_getSZ(5);
  @$pb.TagNumber(6)
  set detail($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasDetail() => $_has(5);
  @$pb.TagNumber(6)
  void clearDetail() => $_clearField(6);

  @$pb.TagNumber(7)
  $fixnum.Int64 get tsMs => $_getI64(6);
  @$pb.TagNumber(7)
  set tsMs($fixnum.Int64 value) => $_setInt64(6, value);
  @$pb.TagNumber(7)
  $core.bool hasTsMs() => $_has(6);
  @$pb.TagNumber(7)
  void clearTsMs() => $_clearField(7);
}

/// BotSummary carries the mutable runtime fields pushed in CatalogDelta.
class BotSummary extends $pb.GeneratedMessage {
  factory BotSummary({
    $core.String? id,
    $core.String? name,
    $core.String? avatarEmoji,
    $0.BlobRef? avatarBlob,
    $core.Iterable<BotAbility>? abilities,
    BotProactiveConfig? proactive,
    $core.String? modelId,
    $core.bool? assistant,
    $core.bool? chatOnly,
    $core.bool? writesFirst,
    $core.String? sessionId,
    BotStatus? status,
    $core.int? unread,
    $core.String? lastLine,
    $fixnum.Int64? updatedAtMs,
    $core.Iterable<BotNotice>? notices,
    $core.String? personaEtag,
    $fixnum.Int64? rev,
  }) {
    final result = BotSummary._();
    if (id != null) result.id = id;
    if (name != null) result.name = name;
    if (avatarEmoji != null) result.avatarEmoji = avatarEmoji;
    if (avatarBlob != null) result.avatarBlob = avatarBlob;
    if (abilities != null) result.abilities.addAll(abilities);
    if (proactive != null) result.proactive = proactive;
    if (modelId != null) result.modelId = modelId;
    if (assistant != null) result.assistant = assistant;
    if (chatOnly != null) result.chatOnly = chatOnly;
    if (writesFirst != null) result.writesFirst = writesFirst;
    if (sessionId != null) result.sessionId = sessionId;
    if (status != null) result.status = status;
    if (unread != null) result.unread = unread;
    if (lastLine != null) result.lastLine = lastLine;
    if (updatedAtMs != null) result.updatedAtMs = updatedAtMs;
    if (notices != null) result.notices.addAll(notices);
    if (personaEtag != null) result.personaEtag = personaEtag;
    if (rev != null) result.rev = rev;
    return result;
  }

  BotSummary._();

  factory BotSummary.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BotSummary()..mergeFromBuffer(data, registry);
  factory BotSummary.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BotSummary()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BotSummary',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BotSummary.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'id')
    ..aOS(2, _omitFieldNames ? '' : 'name')
    ..aOS(3, _omitFieldNames ? '' : 'avatarEmoji')
    ..aOM<$0.BlobRef>(4, _omitFieldNames ? '' : 'avatarBlob',
        subBuilder: $0.BlobRef.$_createMessage)
    ..pc<BotAbility>(5, _omitFieldNames ? '' : 'abilities', $pb.PbFieldType.KE,
        valueOf: BotAbility.valueOf,
        enumValues: BotAbility.values,
        defaultEnumValue: BotAbility.BOT_ABILITY_UNSPECIFIED)
    ..aOM<BotProactiveConfig>(6, _omitFieldNames ? '' : 'proactive',
        subBuilder: BotProactiveConfig.$_createMessage)
    ..aOS(7, _omitFieldNames ? '' : 'modelId')
    ..aOB(8, _omitFieldNames ? '' : 'assistant')
    ..aOB(9, _omitFieldNames ? '' : 'chatOnly')
    ..aOB(10, _omitFieldNames ? '' : 'writesFirst')
    ..aOS(11, _omitFieldNames ? '' : 'sessionId')
    ..aE<BotStatus>(12, _omitFieldNames ? '' : 'status',
        enumValues: BotStatus.values)
    ..aI(13, _omitFieldNames ? '' : 'unread', fieldType: $pb.PbFieldType.OU3)
    ..aOS(14, _omitFieldNames ? '' : 'lastLine')
    ..aInt64(15, _omitFieldNames ? '' : 'updatedAtMs')
    ..pPM<BotNotice>(16, _omitFieldNames ? '' : 'notices',
        subBuilder: BotNotice.$_createMessage)
    ..aOS(17, _omitFieldNames ? '' : 'personaEtag')
    ..a<$fixnum.Int64>(18, _omitFieldNames ? '' : 'rev', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BotSummary clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BotSummary copyWith(void Function(BotSummary) updates) =>
      super.copyWith((message) => updates(message as BotSummary)) as BotSummary;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BotSummary() / BotSummary.new instead')
  static BotSummary create() => BotSummary._();
  static $pb.GeneratedMessage $_createMessage() => BotSummary._();
  @$core.override
  BotSummary createEmptyInstance() => BotSummary._();
  @$core.pragma('dart2js:noInline')
  static BotSummary getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BotSummary>(BotSummary.$_createMessage);
  static BotSummary? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get id => $_getSZ(0);
  @$pb.TagNumber(1)
  set id($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasId() => $_has(0);
  @$pb.TagNumber(1)
  void clearId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get name => $_getSZ(1);
  @$pb.TagNumber(2)
  set name($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasName() => $_has(1);
  @$pb.TagNumber(2)
  void clearName() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get avatarEmoji => $_getSZ(2);
  @$pb.TagNumber(3)
  set avatarEmoji($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasAvatarEmoji() => $_has(2);
  @$pb.TagNumber(3)
  void clearAvatarEmoji() => $_clearField(3);

  @$pb.TagNumber(4)
  $0.BlobRef get avatarBlob => $_getN(3);
  @$pb.TagNumber(4)
  set avatarBlob($0.BlobRef value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasAvatarBlob() => $_has(3);
  @$pb.TagNumber(4)
  void clearAvatarBlob() => $_clearField(4);
  @$pb.TagNumber(4)
  $0.BlobRef ensureAvatarBlob() => $_ensure(3);

  @$pb.TagNumber(5)
  $pb.PbList<BotAbility> get abilities => $_getList(4);

  @$pb.TagNumber(6)
  BotProactiveConfig get proactive => $_getN(5);
  @$pb.TagNumber(6)
  set proactive(BotProactiveConfig value) => $_setField(6, value);
  @$pb.TagNumber(6)
  $core.bool hasProactive() => $_has(5);
  @$pb.TagNumber(6)
  void clearProactive() => $_clearField(6);
  @$pb.TagNumber(6)
  BotProactiveConfig ensureProactive() => $_ensure(5);

  @$pb.TagNumber(7)
  $core.String get modelId => $_getSZ(6);
  @$pb.TagNumber(7)
  set modelId($core.String value) => $_setString(6, value);
  @$pb.TagNumber(7)
  $core.bool hasModelId() => $_has(6);
  @$pb.TagNumber(7)
  void clearModelId() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.bool get assistant => $_getBF(7);
  @$pb.TagNumber(8)
  set assistant($core.bool value) => $_setBool(7, value);
  @$pb.TagNumber(8)
  $core.bool hasAssistant() => $_has(7);
  @$pb.TagNumber(8)
  void clearAssistant() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.bool get chatOnly => $_getBF(8);
  @$pb.TagNumber(9)
  set chatOnly($core.bool value) => $_setBool(8, value);
  @$pb.TagNumber(9)
  $core.bool hasChatOnly() => $_has(8);
  @$pb.TagNumber(9)
  void clearChatOnly() => $_clearField(9);

  @$pb.TagNumber(10)
  $core.bool get writesFirst => $_getBF(9);
  @$pb.TagNumber(10)
  set writesFirst($core.bool value) => $_setBool(9, value);
  @$pb.TagNumber(10)
  $core.bool hasWritesFirst() => $_has(9);
  @$pb.TagNumber(10)
  void clearWritesFirst() => $_clearField(10);

  @$pb.TagNumber(11)
  $core.String get sessionId => $_getSZ(10);
  @$pb.TagNumber(11)
  set sessionId($core.String value) => $_setString(10, value);
  @$pb.TagNumber(11)
  $core.bool hasSessionId() => $_has(10);
  @$pb.TagNumber(11)
  void clearSessionId() => $_clearField(11);

  @$pb.TagNumber(12)
  BotStatus get status => $_getN(11);
  @$pb.TagNumber(12)
  set status(BotStatus value) => $_setField(12, value);
  @$pb.TagNumber(12)
  $core.bool hasStatus() => $_has(11);
  @$pb.TagNumber(12)
  void clearStatus() => $_clearField(12);

  @$pb.TagNumber(13)
  $core.int get unread => $_getIZ(12);
  @$pb.TagNumber(13)
  set unread($core.int value) => $_setUnsignedInt32(12, value);
  @$pb.TagNumber(13)
  $core.bool hasUnread() => $_has(12);
  @$pb.TagNumber(13)
  void clearUnread() => $_clearField(13);

  @$pb.TagNumber(14)
  $core.String get lastLine => $_getSZ(13);
  @$pb.TagNumber(14)
  set lastLine($core.String value) => $_setString(13, value);
  @$pb.TagNumber(14)
  $core.bool hasLastLine() => $_has(13);
  @$pb.TagNumber(14)
  void clearLastLine() => $_clearField(14);

  @$pb.TagNumber(15)
  $fixnum.Int64 get updatedAtMs => $_getI64(14);
  @$pb.TagNumber(15)
  set updatedAtMs($fixnum.Int64 value) => $_setInt64(14, value);
  @$pb.TagNumber(15)
  $core.bool hasUpdatedAtMs() => $_has(14);
  @$pb.TagNumber(15)
  void clearUpdatedAtMs() => $_clearField(15);

  @$pb.TagNumber(16)
  $pb.PbList<BotNotice> get notices => $_getList(15);

  @$pb.TagNumber(17)
  $core.String get personaEtag => $_getSZ(16);
  @$pb.TagNumber(17)
  set personaEtag($core.String value) => $_setString(16, value);
  @$pb.TagNumber(17)
  $core.bool hasPersonaEtag() => $_has(16);
  @$pb.TagNumber(17)
  void clearPersonaEtag() => $_clearField(17);

  @$pb.TagNumber(18)
  $fixnum.Int64 get rev => $_getI64(17);
  @$pb.TagNumber(18)
  set rev($fixnum.Int64 value) => $_setInt64(17, value);
  @$pb.TagNumber(18)
  $core.bool hasRev() => $_has(17);
  @$pb.TagNumber(18)
  void clearRev() => $_clearField(18);
}

/// BotPersona holds static/rarely-changed prompt fields separated via ETag.
class BotPersona extends $pb.GeneratedMessage {
  factory BotPersona({
    $core.String? botId,
    $core.String? gender,
    $core.String? signature,
    $core.String? identity,
    $core.String? style,
    $core.String? etag,
  }) {
    final result = BotPersona._();
    if (botId != null) result.botId = botId;
    if (gender != null) result.gender = gender;
    if (signature != null) result.signature = signature;
    if (identity != null) result.identity = identity;
    if (style != null) result.style = style;
    if (etag != null) result.etag = etag;
    return result;
  }

  BotPersona._();

  factory BotPersona.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BotPersona()..mergeFromBuffer(data, registry);
  factory BotPersona.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BotPersona()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BotPersona',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BotPersona.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'botId')
    ..aOS(2, _omitFieldNames ? '' : 'gender')
    ..aOS(3, _omitFieldNames ? '' : 'signature')
    ..aOS(4, _omitFieldNames ? '' : 'identity')
    ..aOS(5, _omitFieldNames ? '' : 'style')
    ..aOS(6, _omitFieldNames ? '' : 'etag')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BotPersona clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BotPersona copyWith(void Function(BotPersona) updates) =>
      super.copyWith((message) => updates(message as BotPersona)) as BotPersona;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BotPersona() / BotPersona.new instead')
  static BotPersona create() => BotPersona._();
  static $pb.GeneratedMessage $_createMessage() => BotPersona._();
  @$core.override
  BotPersona createEmptyInstance() => BotPersona._();
  @$core.pragma('dart2js:noInline')
  static BotPersona getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BotPersona>(BotPersona.$_createMessage);
  static BotPersona? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get botId => $_getSZ(0);
  @$pb.TagNumber(1)
  set botId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasBotId() => $_has(0);
  @$pb.TagNumber(1)
  void clearBotId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get gender => $_getSZ(1);
  @$pb.TagNumber(2)
  set gender($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasGender() => $_has(1);
  @$pb.TagNumber(2)
  void clearGender() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get signature => $_getSZ(2);
  @$pb.TagNumber(3)
  set signature($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasSignature() => $_has(2);
  @$pb.TagNumber(3)
  void clearSignature() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get identity => $_getSZ(3);
  @$pb.TagNumber(4)
  set identity($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasIdentity() => $_has(3);
  @$pb.TagNumber(4)
  void clearIdentity() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get style => $_getSZ(4);
  @$pb.TagNumber(5)
  set style($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasStyle() => $_has(4);
  @$pb.TagNumber(5)
  void clearStyle() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get etag => $_getSZ(5);
  @$pb.TagNumber(6)
  set etag($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasEtag() => $_has(5);
  @$pb.TagNumber(6)
  void clearEtag() => $_clearField(6);
}

/// GroupMessage is one sequence-numbered message in a multi-bot group chat.
class GroupMessage extends $pb.GeneratedMessage {
  factory GroupMessage({
    $fixnum.Int64? seq,
    $fixnum.Int64? atMs,
    $core.String? from,
    $core.String? text,
    $core.Iterable<$0.BlobRef>? images,
    $fixnum.Int64? refSeq,
    $core.List<$core.int>? clientOpId,
  }) {
    final result = GroupMessage._();
    if (seq != null) result.seq = seq;
    if (atMs != null) result.atMs = atMs;
    if (from != null) result.from = from;
    if (text != null) result.text = text;
    if (images != null) result.images.addAll(images);
    if (refSeq != null) result.refSeq = refSeq;
    if (clientOpId != null) result.clientOpId = clientOpId;
    return result;
  }

  GroupMessage._();

  factory GroupMessage.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GroupMessage()..mergeFromBuffer(data, registry);
  factory GroupMessage.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GroupMessage()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'GroupMessage',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: GroupMessage.$_createMessage)
    ..a<$fixnum.Int64>(1, _omitFieldNames ? '' : 'seq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aInt64(2, _omitFieldNames ? '' : 'atMs')
    ..aOS(3, _omitFieldNames ? '' : 'from')
    ..aOS(4, _omitFieldNames ? '' : 'text')
    ..pPM<$0.BlobRef>(5, _omitFieldNames ? '' : 'images',
        subBuilder: $0.BlobRef.$_createMessage)
    ..a<$fixnum.Int64>(6, _omitFieldNames ? '' : 'refSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$core.List<$core.int>>(
        7, _omitFieldNames ? '' : 'clientOpId', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupMessage clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupMessage copyWith(void Function(GroupMessage) updates) =>
      super.copyWith((message) => updates(message as GroupMessage))
          as GroupMessage;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use GroupMessage() / GroupMessage.new instead')
  static GroupMessage create() => GroupMessage._();
  static $pb.GeneratedMessage $_createMessage() => GroupMessage._();
  @$core.override
  GroupMessage createEmptyInstance() => GroupMessage._();
  @$core.pragma('dart2js:noInline')
  static GroupMessage getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<GroupMessage>(
          GroupMessage.$_createMessage);
  static GroupMessage? _defaultInstance;

  @$pb.TagNumber(1)
  $fixnum.Int64 get seq => $_getI64(0);
  @$pb.TagNumber(1)
  set seq($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSeq() => $_has(0);
  @$pb.TagNumber(1)
  void clearSeq() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get atMs => $_getI64(1);
  @$pb.TagNumber(2)
  set atMs($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasAtMs() => $_has(1);
  @$pb.TagNumber(2)
  void clearAtMs() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get from => $_getSZ(2);
  @$pb.TagNumber(3)
  set from($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasFrom() => $_has(2);
  @$pb.TagNumber(3)
  void clearFrom() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get text => $_getSZ(3);
  @$pb.TagNumber(4)
  set text($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasText() => $_has(3);
  @$pb.TagNumber(4)
  void clearText() => $_clearField(4);

  @$pb.TagNumber(5)
  $pb.PbList<$0.BlobRef> get images => $_getList(4);

  @$pb.TagNumber(6)
  $fixnum.Int64 get refSeq => $_getI64(5);
  @$pb.TagNumber(6)
  set refSeq($fixnum.Int64 value) => $_setInt64(5, value);
  @$pb.TagNumber(6)
  $core.bool hasRefSeq() => $_has(5);
  @$pb.TagNumber(6)
  void clearRefSeq() => $_clearField(6);

  /// Echoed from originating FrameEnvelope.client_op_id for outbox reconcile.
  @$pb.TagNumber(7)
  $core.List<$core.int> get clientOpId => $_getN(6);
  @$pb.TagNumber(7)
  set clientOpId($core.List<$core.int> value) => $_setBytes(6, value);
  @$pb.TagNumber(7)
  $core.bool hasClientOpId() => $_has(6);
  @$pb.TagNumber(7)
  void clearClientOpId() => $_clearField(7);
}

/// GroupSummary carries mutable runtime group metadata pushed in CatalogDelta.
class GroupSummary extends $pb.GeneratedMessage {
  factory GroupSummary({
    $core.String? id,
    $core.String? name,
    $core.Iterable<$core.String>? memberBotIds,
    $core.Iterable<$core.String>? typingBotIds,
    $core.int? unread,
    GroupMessage? lastMessage,
    $fixnum.Int64? updatedAtMs,
    $core.String? holderBotId,
    $core.int? passesLeft,
    $core.int? maxPasses,
    $core.int? gapSeconds,
    $fixnum.Int64? readWatermark,
    $fixnum.Int64? headSeq,
    $core.String? rulesEtag,
    $fixnum.Int64? rev,
  }) {
    final result = GroupSummary._();
    if (id != null) result.id = id;
    if (name != null) result.name = name;
    if (memberBotIds != null) result.memberBotIds.addAll(memberBotIds);
    if (typingBotIds != null) result.typingBotIds.addAll(typingBotIds);
    if (unread != null) result.unread = unread;
    if (lastMessage != null) result.lastMessage = lastMessage;
    if (updatedAtMs != null) result.updatedAtMs = updatedAtMs;
    if (holderBotId != null) result.holderBotId = holderBotId;
    if (passesLeft != null) result.passesLeft = passesLeft;
    if (maxPasses != null) result.maxPasses = maxPasses;
    if (gapSeconds != null) result.gapSeconds = gapSeconds;
    if (readWatermark != null) result.readWatermark = readWatermark;
    if (headSeq != null) result.headSeq = headSeq;
    if (rulesEtag != null) result.rulesEtag = rulesEtag;
    if (rev != null) result.rev = rev;
    return result;
  }

  GroupSummary._();

  factory GroupSummary.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GroupSummary()..mergeFromBuffer(data, registry);
  factory GroupSummary.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GroupSummary()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'GroupSummary',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: GroupSummary.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'id')
    ..aOS(2, _omitFieldNames ? '' : 'name')
    ..pPS(3, _omitFieldNames ? '' : 'memberBotIds')
    ..pPS(4, _omitFieldNames ? '' : 'typingBotIds')
    ..aI(5, _omitFieldNames ? '' : 'unread', fieldType: $pb.PbFieldType.OU3)
    ..aOM<GroupMessage>(6, _omitFieldNames ? '' : 'lastMessage',
        subBuilder: GroupMessage.$_createMessage)
    ..aInt64(7, _omitFieldNames ? '' : 'updatedAtMs')
    ..aOS(8, _omitFieldNames ? '' : 'holderBotId')
    ..aI(9, _omitFieldNames ? '' : 'passesLeft', fieldType: $pb.PbFieldType.OU3)
    ..aI(10, _omitFieldNames ? '' : 'maxPasses', fieldType: $pb.PbFieldType.OU3)
    ..aI(11, _omitFieldNames ? '' : 'gapSeconds',
        fieldType: $pb.PbFieldType.OU3)
    ..a<$fixnum.Int64>(
        12, _omitFieldNames ? '' : 'readWatermark', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        13, _omitFieldNames ? '' : 'headSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(14, _omitFieldNames ? '' : 'rulesEtag')
    ..a<$fixnum.Int64>(15, _omitFieldNames ? '' : 'rev', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupSummary clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupSummary copyWith(void Function(GroupSummary) updates) =>
      super.copyWith((message) => updates(message as GroupSummary))
          as GroupSummary;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use GroupSummary() / GroupSummary.new instead')
  static GroupSummary create() => GroupSummary._();
  static $pb.GeneratedMessage $_createMessage() => GroupSummary._();
  @$core.override
  GroupSummary createEmptyInstance() => GroupSummary._();
  @$core.pragma('dart2js:noInline')
  static GroupSummary getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<GroupSummary>(
          GroupSummary.$_createMessage);
  static GroupSummary? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get id => $_getSZ(0);
  @$pb.TagNumber(1)
  set id($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasId() => $_has(0);
  @$pb.TagNumber(1)
  void clearId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get name => $_getSZ(1);
  @$pb.TagNumber(2)
  set name($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasName() => $_has(1);
  @$pb.TagNumber(2)
  void clearName() => $_clearField(2);

  @$pb.TagNumber(3)
  $pb.PbList<$core.String> get memberBotIds => $_getList(2);

  @$pb.TagNumber(4)
  $pb.PbList<$core.String> get typingBotIds => $_getList(3);

  @$pb.TagNumber(5)
  $core.int get unread => $_getIZ(4);
  @$pb.TagNumber(5)
  set unread($core.int value) => $_setUnsignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasUnread() => $_has(4);
  @$pb.TagNumber(5)
  void clearUnread() => $_clearField(5);

  @$pb.TagNumber(6)
  GroupMessage get lastMessage => $_getN(5);
  @$pb.TagNumber(6)
  set lastMessage(GroupMessage value) => $_setField(6, value);
  @$pb.TagNumber(6)
  $core.bool hasLastMessage() => $_has(5);
  @$pb.TagNumber(6)
  void clearLastMessage() => $_clearField(6);
  @$pb.TagNumber(6)
  GroupMessage ensureLastMessage() => $_ensure(5);

  @$pb.TagNumber(7)
  $fixnum.Int64 get updatedAtMs => $_getI64(6);
  @$pb.TagNumber(7)
  set updatedAtMs($fixnum.Int64 value) => $_setInt64(6, value);
  @$pb.TagNumber(7)
  $core.bool hasUpdatedAtMs() => $_has(6);
  @$pb.TagNumber(7)
  void clearUpdatedAtMs() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.String get holderBotId => $_getSZ(7);
  @$pb.TagNumber(8)
  set holderBotId($core.String value) => $_setString(7, value);
  @$pb.TagNumber(8)
  $core.bool hasHolderBotId() => $_has(7);
  @$pb.TagNumber(8)
  void clearHolderBotId() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.int get passesLeft => $_getIZ(8);
  @$pb.TagNumber(9)
  set passesLeft($core.int value) => $_setUnsignedInt32(8, value);
  @$pb.TagNumber(9)
  $core.bool hasPassesLeft() => $_has(8);
  @$pb.TagNumber(9)
  void clearPassesLeft() => $_clearField(9);

  @$pb.TagNumber(10)
  $core.int get maxPasses => $_getIZ(9);
  @$pb.TagNumber(10)
  set maxPasses($core.int value) => $_setUnsignedInt32(9, value);
  @$pb.TagNumber(10)
  $core.bool hasMaxPasses() => $_has(9);
  @$pb.TagNumber(10)
  void clearMaxPasses() => $_clearField(10);

  @$pb.TagNumber(11)
  $core.int get gapSeconds => $_getIZ(10);
  @$pb.TagNumber(11)
  set gapSeconds($core.int value) => $_setUnsignedInt32(10, value);
  @$pb.TagNumber(11)
  $core.bool hasGapSeconds() => $_has(10);
  @$pb.TagNumber(11)
  void clearGapSeconds() => $_clearField(11);

  @$pb.TagNumber(12)
  $fixnum.Int64 get readWatermark => $_getI64(11);
  @$pb.TagNumber(12)
  set readWatermark($fixnum.Int64 value) => $_setInt64(11, value);
  @$pb.TagNumber(12)
  $core.bool hasReadWatermark() => $_has(11);
  @$pb.TagNumber(12)
  void clearReadWatermark() => $_clearField(12);

  @$pb.TagNumber(13)
  $fixnum.Int64 get headSeq => $_getI64(12);
  @$pb.TagNumber(13)
  set headSeq($fixnum.Int64 value) => $_setInt64(12, value);
  @$pb.TagNumber(13)
  $core.bool hasHeadSeq() => $_has(12);
  @$pb.TagNumber(13)
  void clearHeadSeq() => $_clearField(13);

  @$pb.TagNumber(14)
  $core.String get rulesEtag => $_getSZ(13);
  @$pb.TagNumber(14)
  set rulesEtag($core.String value) => $_setString(13, value);
  @$pb.TagNumber(14)
  $core.bool hasRulesEtag() => $_has(13);
  @$pb.TagNumber(14)
  void clearRulesEtag() => $_clearField(14);

  @$pb.TagNumber(15)
  $fixnum.Int64 get rev => $_getI64(14);
  @$pb.TagNumber(15)
  set rev($fixnum.Int64 value) => $_setInt64(14, value);
  @$pb.TagNumber(15)
  $core.bool hasRev() => $_has(14);
  @$pb.TagNumber(15)
  void clearRev() => $_clearField(15);
}

/// GroupRules stores static group rules separated from hot catalog updates.
class GroupRules extends $pb.GeneratedMessage {
  factory GroupRules({
    $core.String? groupId,
    $core.String? rules,
    $core.String? etag,
  }) {
    final result = GroupRules._();
    if (groupId != null) result.groupId = groupId;
    if (rules != null) result.rules = rules;
    if (etag != null) result.etag = etag;
    return result;
  }

  GroupRules._();

  factory GroupRules.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GroupRules()..mergeFromBuffer(data, registry);
  factory GroupRules.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GroupRules()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'GroupRules',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: GroupRules.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'groupId')
    ..aOS(2, _omitFieldNames ? '' : 'rules')
    ..aOS(3, _omitFieldNames ? '' : 'etag')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupRules clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupRules copyWith(void Function(GroupRules) updates) =>
      super.copyWith((message) => updates(message as GroupRules)) as GroupRules;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use GroupRules() / GroupRules.new instead')
  static GroupRules create() => GroupRules._();
  static $pb.GeneratedMessage $_createMessage() => GroupRules._();
  @$core.override
  GroupRules createEmptyInstance() => GroupRules._();
  @$core.pragma('dart2js:noInline')
  static GroupRules getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<GroupRules>(GroupRules.$_createMessage);
  static GroupRules? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get groupId => $_getSZ(0);
  @$pb.TagNumber(1)
  set groupId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasGroupId() => $_has(0);
  @$pb.TagNumber(1)
  void clearGroupId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get rules => $_getSZ(1);
  @$pb.TagNumber(2)
  set rules($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasRules() => $_has(1);
  @$pb.TagNumber(2)
  void clearRules() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get etag => $_getSZ(2);
  @$pb.TagNumber(3)
  set etag($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasEtag() => $_has(2);
  @$pb.TagNumber(3)
  void clearEtag() => $_clearField(3);
}

/// ScreenCapability reports host screen-sharing availability and OS permissions.
class ScreenCapability extends $pb.GeneratedMessage {
  factory ScreenCapability({
    $core.bool? enabled,
    $core.bool? canControl,
    $core.bool? permissionScreen,
    $core.bool? permissionInput,
    $core.bool? viewing,
  }) {
    final result = ScreenCapability._();
    if (enabled != null) result.enabled = enabled;
    if (canControl != null) result.canControl = canControl;
    if (permissionScreen != null) result.permissionScreen = permissionScreen;
    if (permissionInput != null) result.permissionInput = permissionInput;
    if (viewing != null) result.viewing = viewing;
    return result;
  }

  ScreenCapability._();

  factory ScreenCapability.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ScreenCapability()..mergeFromBuffer(data, registry);
  factory ScreenCapability.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ScreenCapability()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ScreenCapability',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ScreenCapability.$_createMessage)
    ..aOB(1, _omitFieldNames ? '' : 'enabled')
    ..aOB(2, _omitFieldNames ? '' : 'canControl')
    ..aOB(3, _omitFieldNames ? '' : 'permissionScreen')
    ..aOB(4, _omitFieldNames ? '' : 'permissionInput')
    ..aOB(5, _omitFieldNames ? '' : 'viewing')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ScreenCapability clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ScreenCapability copyWith(void Function(ScreenCapability) updates) =>
      super.copyWith((message) => updates(message as ScreenCapability))
          as ScreenCapability;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ScreenCapability() / ScreenCapability.new instead')
  static ScreenCapability create() => ScreenCapability._();
  static $pb.GeneratedMessage $_createMessage() => ScreenCapability._();
  @$core.override
  ScreenCapability createEmptyInstance() => ScreenCapability._();
  @$core.pragma('dart2js:noInline')
  static ScreenCapability getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ScreenCapability>(
          ScreenCapability.$_createMessage);
  static ScreenCapability? _defaultInstance;

  @$pb.TagNumber(1)
  $core.bool get enabled => $_getBF(0);
  @$pb.TagNumber(1)
  set enabled($core.bool value) => $_setBool(0, value);
  @$pb.TagNumber(1)
  $core.bool hasEnabled() => $_has(0);
  @$pb.TagNumber(1)
  void clearEnabled() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.bool get canControl => $_getBF(1);
  @$pb.TagNumber(2)
  set canControl($core.bool value) => $_setBool(1, value);
  @$pb.TagNumber(2)
  $core.bool hasCanControl() => $_has(1);
  @$pb.TagNumber(2)
  void clearCanControl() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.bool get permissionScreen => $_getBF(2);
  @$pb.TagNumber(3)
  set permissionScreen($core.bool value) => $_setBool(2, value);
  @$pb.TagNumber(3)
  $core.bool hasPermissionScreen() => $_has(2);
  @$pb.TagNumber(3)
  void clearPermissionScreen() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.bool get permissionInput => $_getBF(3);
  @$pb.TagNumber(4)
  set permissionInput($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasPermissionInput() => $_has(3);
  @$pb.TagNumber(4)
  void clearPermissionInput() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.bool get viewing => $_getBF(4);
  @$pb.TagNumber(5)
  set viewing($core.bool value) => $_setBool(4, value);
  @$pb.TagNumber(5)
  $core.bool hasViewing() => $_has(4);
  @$pb.TagNumber(5)
  void clearViewing() => $_clearField(5);
}

/// ModelChoice describes one selectable model, mode, or effort option.
class ModelChoice extends $pb.GeneratedMessage {
  factory ModelChoice({
    $core.String? id,
    $core.String? label,
    $core.String? description,
    $core.String? group,
    $core.bool? defaultOption,
    $core.Iterable<$core.String>? tags,
  }) {
    final result = ModelChoice._();
    if (id != null) result.id = id;
    if (label != null) result.label = label;
    if (description != null) result.description = description;
    if (group != null) result.group = group;
    if (defaultOption != null) result.defaultOption = defaultOption;
    if (tags != null) result.tags.addAll(tags);
    return result;
  }

  ModelChoice._();

  factory ModelChoice.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ModelChoice()..mergeFromBuffer(data, registry);
  factory ModelChoice.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ModelChoice()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ModelChoice',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ModelChoice.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'id')
    ..aOS(2, _omitFieldNames ? '' : 'label')
    ..aOS(3, _omitFieldNames ? '' : 'description')
    ..aOS(4, _omitFieldNames ? '' : 'group')
    ..aOB(5, _omitFieldNames ? '' : 'defaultOption')
    ..pPS(6, _omitFieldNames ? '' : 'tags')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ModelChoice clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ModelChoice copyWith(void Function(ModelChoice) updates) =>
      super.copyWith((message) => updates(message as ModelChoice))
          as ModelChoice;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ModelChoice() / ModelChoice.new instead')
  static ModelChoice create() => ModelChoice._();
  static $pb.GeneratedMessage $_createMessage() => ModelChoice._();
  @$core.override
  ModelChoice createEmptyInstance() => ModelChoice._();
  @$core.pragma('dart2js:noInline')
  static ModelChoice getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ModelChoice>(
          ModelChoice.$_createMessage);
  static ModelChoice? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get id => $_getSZ(0);
  @$pb.TagNumber(1)
  set id($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasId() => $_has(0);
  @$pb.TagNumber(1)
  void clearId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get label => $_getSZ(1);
  @$pb.TagNumber(2)
  set label($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasLabel() => $_has(1);
  @$pb.TagNumber(2)
  void clearLabel() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get description => $_getSZ(2);
  @$pb.TagNumber(3)
  set description($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasDescription() => $_has(2);
  @$pb.TagNumber(3)
  void clearDescription() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get group => $_getSZ(3);
  @$pb.TagNumber(4)
  set group($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasGroup() => $_has(3);
  @$pb.TagNumber(4)
  void clearGroup() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.bool get defaultOption => $_getBF(4);
  @$pb.TagNumber(5)
  set defaultOption($core.bool value) => $_setBool(4, value);
  @$pb.TagNumber(5)
  $core.bool hasDefaultOption() => $_has(4);
  @$pb.TagNumber(5)
  void clearDefaultOption() => $_clearField(5);

  @$pb.TagNumber(6)
  $pb.PbList<$core.String> get tags => $_getList(5);
}

/// AgentChoices groups selectable options for a single agent backend.
class AgentChoices extends $pb.GeneratedMessage {
  factory AgentChoices({
    $core.String? agentId,
    $core.Iterable<ModelChoice>? models,
    $core.Iterable<ModelChoice>? modes,
    $core.Iterable<ModelChoice>? permissions,
    $core.Iterable<ModelChoice>? efforts,
  }) {
    final result = AgentChoices._();
    if (agentId != null) result.agentId = agentId;
    if (models != null) result.models.addAll(models);
    if (modes != null) result.modes.addAll(modes);
    if (permissions != null) result.permissions.addAll(permissions);
    if (efforts != null) result.efforts.addAll(efforts);
    return result;
  }

  AgentChoices._();

  factory AgentChoices.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AgentChoices()..mergeFromBuffer(data, registry);
  factory AgentChoices.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AgentChoices()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AgentChoices',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: AgentChoices.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'agentId')
    ..pPM<ModelChoice>(2, _omitFieldNames ? '' : 'models',
        subBuilder: ModelChoice.$_createMessage)
    ..pPM<ModelChoice>(3, _omitFieldNames ? '' : 'modes',
        subBuilder: ModelChoice.$_createMessage)
    ..pPM<ModelChoice>(4, _omitFieldNames ? '' : 'permissions',
        subBuilder: ModelChoice.$_createMessage)
    ..pPM<ModelChoice>(5, _omitFieldNames ? '' : 'efforts',
        subBuilder: ModelChoice.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AgentChoices clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AgentChoices copyWith(void Function(AgentChoices) updates) =>
      super.copyWith((message) => updates(message as AgentChoices))
          as AgentChoices;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use AgentChoices() / AgentChoices.new instead')
  static AgentChoices create() => AgentChoices._();
  static $pb.GeneratedMessage $_createMessage() => AgentChoices._();
  @$core.override
  AgentChoices createEmptyInstance() => AgentChoices._();
  @$core.pragma('dart2js:noInline')
  static AgentChoices getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<AgentChoices>(
          AgentChoices.$_createMessage);
  static AgentChoices? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get agentId => $_getSZ(0);
  @$pb.TagNumber(1)
  set agentId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasAgentId() => $_has(0);
  @$pb.TagNumber(1)
  void clearAgentId() => $_clearField(1);

  @$pb.TagNumber(2)
  $pb.PbList<ModelChoice> get models => $_getList(1);

  @$pb.TagNumber(3)
  $pb.PbList<ModelChoice> get modes => $_getList(2);

  @$pb.TagNumber(4)
  $pb.PbList<ModelChoice> get permissions => $_getList(3);

  @$pb.TagNumber(5)
  $pb.PbList<ModelChoice> get efforts => $_getList(4);
}

/// ModelChoiceCatalog is fetched only when EtagCursor.models_etag changes.
class ModelChoiceCatalog extends $pb.GeneratedMessage {
  factory ModelChoiceCatalog({
    $core.String? etag,
    $core.Iterable<AgentChoices>? agents,
    $fixnum.Int64? updatedAtMs,
  }) {
    final result = ModelChoiceCatalog._();
    if (etag != null) result.etag = etag;
    if (agents != null) result.agents.addAll(agents);
    if (updatedAtMs != null) result.updatedAtMs = updatedAtMs;
    return result;
  }

  ModelChoiceCatalog._();

  factory ModelChoiceCatalog.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ModelChoiceCatalog()..mergeFromBuffer(data, registry);
  factory ModelChoiceCatalog.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ModelChoiceCatalog()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ModelChoiceCatalog',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ModelChoiceCatalog.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'etag')
    ..pPM<AgentChoices>(2, _omitFieldNames ? '' : 'agents',
        subBuilder: AgentChoices.$_createMessage)
    ..aInt64(3, _omitFieldNames ? '' : 'updatedAtMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ModelChoiceCatalog clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ModelChoiceCatalog copyWith(void Function(ModelChoiceCatalog) updates) =>
      super.copyWith((message) => updates(message as ModelChoiceCatalog))
          as ModelChoiceCatalog;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ModelChoiceCatalog() / ModelChoiceCatalog.new instead')
  static ModelChoiceCatalog create() => ModelChoiceCatalog._();
  static $pb.GeneratedMessage $_createMessage() => ModelChoiceCatalog._();
  @$core.override
  ModelChoiceCatalog createEmptyInstance() => ModelChoiceCatalog._();
  @$core.pragma('dart2js:noInline')
  static ModelChoiceCatalog getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ModelChoiceCatalog>(
          ModelChoiceCatalog.$_createMessage);
  static ModelChoiceCatalog? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get etag => $_getSZ(0);
  @$pb.TagNumber(1)
  set etag($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasEtag() => $_has(0);
  @$pb.TagNumber(1)
  void clearEtag() => $_clearField(1);

  @$pb.TagNumber(2)
  $pb.PbList<AgentChoices> get agents => $_getList(1);

  @$pb.TagNumber(3)
  $fixnum.Int64 get updatedAtMs => $_getI64(2);
  @$pb.TagNumber(3)
  set updatedAtMs($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasUpdatedAtMs() => $_has(2);
  @$pb.TagNumber(3)
  void clearUpdatedAtMs() => $_clearField(3);
}

/// BotPersonaCatalog is fetched only when EtagCursor.bots_persona_etag changes.
class BotPersonaCatalog extends $pb.GeneratedMessage {
  factory BotPersonaCatalog({
    $core.String? etag,
    $core.Iterable<BotPersona>? personas,
  }) {
    final result = BotPersonaCatalog._();
    if (etag != null) result.etag = etag;
    if (personas != null) result.personas.addAll(personas);
    return result;
  }

  BotPersonaCatalog._();

  factory BotPersonaCatalog.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BotPersonaCatalog()..mergeFromBuffer(data, registry);
  factory BotPersonaCatalog.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BotPersonaCatalog()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BotPersonaCatalog',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BotPersonaCatalog.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'etag')
    ..pPM<BotPersona>(2, _omitFieldNames ? '' : 'personas',
        subBuilder: BotPersona.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BotPersonaCatalog clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BotPersonaCatalog copyWith(void Function(BotPersonaCatalog) updates) =>
      super.copyWith((message) => updates(message as BotPersonaCatalog))
          as BotPersonaCatalog;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BotPersonaCatalog() / BotPersonaCatalog.new instead')
  static BotPersonaCatalog create() => BotPersonaCatalog._();
  static $pb.GeneratedMessage $_createMessage() => BotPersonaCatalog._();
  @$core.override
  BotPersonaCatalog createEmptyInstance() => BotPersonaCatalog._();
  @$core.pragma('dart2js:noInline')
  static BotPersonaCatalog getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BotPersonaCatalog>(
          BotPersonaCatalog.$_createMessage);
  static BotPersonaCatalog? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get etag => $_getSZ(0);
  @$pb.TagNumber(1)
  set etag($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasEtag() => $_has(0);
  @$pb.TagNumber(1)
  void clearEtag() => $_clearField(1);

  @$pb.TagNumber(2)
  $pb.PbList<BotPersona> get personas => $_getList(1);
}

/// GroupRulesCatalog is fetched only when EtagCursor.groups_rules_etag changes.
class GroupRulesCatalog extends $pb.GeneratedMessage {
  factory GroupRulesCatalog({
    $core.String? etag,
    $core.Iterable<GroupRules>? rules,
  }) {
    final result = GroupRulesCatalog._();
    if (etag != null) result.etag = etag;
    if (rules != null) result.rules.addAll(rules);
    return result;
  }

  GroupRulesCatalog._();

  factory GroupRulesCatalog.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GroupRulesCatalog()..mergeFromBuffer(data, registry);
  factory GroupRulesCatalog.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GroupRulesCatalog()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'GroupRulesCatalog',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: GroupRulesCatalog.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'etag')
    ..pPM<GroupRules>(2, _omitFieldNames ? '' : 'rules',
        subBuilder: GroupRules.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupRulesCatalog clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupRulesCatalog copyWith(void Function(GroupRulesCatalog) updates) =>
      super.copyWith((message) => updates(message as GroupRulesCatalog))
          as GroupRulesCatalog;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use GroupRulesCatalog() / GroupRulesCatalog.new instead')
  static GroupRulesCatalog create() => GroupRulesCatalog._();
  static $pb.GeneratedMessage $_createMessage() => GroupRulesCatalog._();
  @$core.override
  GroupRulesCatalog createEmptyInstance() => GroupRulesCatalog._();
  @$core.pragma('dart2js:noInline')
  static GroupRulesCatalog getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<GroupRulesCatalog>(
          GroupRulesCatalog.$_createMessage);
  static GroupRulesCatalog? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get etag => $_getSZ(0);
  @$pb.TagNumber(1)
  set etag($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasEtag() => $_has(0);
  @$pb.TagNumber(1)
  void clearEtag() => $_clearField(1);

  @$pb.TagNumber(2)
  $pb.PbList<GroupRules> get rules => $_getList(1);
}

/// ProjectIconCatalog is fetched only when EtagCursor.project_icons_etag changes.
class ProjectIconCatalog extends $pb.GeneratedMessage {
  factory ProjectIconCatalog({
    $core.String? etag,
    $core.Iterable<$core.MapEntry<$core.String, ProjectIcon>>? icons,
  }) {
    final result = ProjectIconCatalog._();
    if (etag != null) result.etag = etag;
    if (icons != null) result.icons.addEntries(icons);
    return result;
  }

  ProjectIconCatalog._();

  factory ProjectIconCatalog.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ProjectIconCatalog()..mergeFromBuffer(data, registry);
  factory ProjectIconCatalog.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ProjectIconCatalog()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ProjectIconCatalog',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ProjectIconCatalog.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'etag')
    ..m<$core.String, ProjectIcon>(2, _omitFieldNames ? '' : 'icons',
        entryClassName: 'ProjectIconCatalog.IconsEntry',
        keyFieldType: $pb.PbFieldType.OS,
        valueFieldType: $pb.PbFieldType.OM,
        valueCreator: ProjectIcon.$_createMessage,
        valueDefaultOrMaker: ProjectIcon.getDefault,
        packageName: const $pb.PackageName('baocode.v3'))
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ProjectIconCatalog clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ProjectIconCatalog copyWith(void Function(ProjectIconCatalog) updates) =>
      super.copyWith((message) => updates(message as ProjectIconCatalog))
          as ProjectIconCatalog;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ProjectIconCatalog() / ProjectIconCatalog.new instead')
  static ProjectIconCatalog create() => ProjectIconCatalog._();
  static $pb.GeneratedMessage $_createMessage() => ProjectIconCatalog._();
  @$core.override
  ProjectIconCatalog createEmptyInstance() => ProjectIconCatalog._();
  @$core.pragma('dart2js:noInline')
  static ProjectIconCatalog getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ProjectIconCatalog>(
          ProjectIconCatalog.$_createMessage);
  static ProjectIconCatalog? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get etag => $_getSZ(0);
  @$pb.TagNumber(1)
  set etag($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasEtag() => $_has(0);
  @$pb.TagNumber(1)
  void clearEtag() => $_clearField(1);

  @$pb.TagNumber(2)
  $pb.PbMap<$core.String, ProjectIcon> get icons => $_getMap(1);
}

/// ExtensionInfo describes an installed extension/plugin visible to peers.
class ExtensionInfo extends $pb.GeneratedMessage {
  factory ExtensionInfo({
    $core.String? id,
    $core.String? name,
    $core.String? version,
    $core.bool? enabled,
    $core.String? kind,
    $0.BlobRef? iconBlob,
  }) {
    final result = ExtensionInfo._();
    if (id != null) result.id = id;
    if (name != null) result.name = name;
    if (version != null) result.version = version;
    if (enabled != null) result.enabled = enabled;
    if (kind != null) result.kind = kind;
    if (iconBlob != null) result.iconBlob = iconBlob;
    return result;
  }

  ExtensionInfo._();

  factory ExtensionInfo.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ExtensionInfo()..mergeFromBuffer(data, registry);
  factory ExtensionInfo.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ExtensionInfo()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ExtensionInfo',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ExtensionInfo.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'id')
    ..aOS(2, _omitFieldNames ? '' : 'name')
    ..aOS(3, _omitFieldNames ? '' : 'version')
    ..aOB(4, _omitFieldNames ? '' : 'enabled')
    ..aOS(5, _omitFieldNames ? '' : 'kind')
    ..aOM<$0.BlobRef>(6, _omitFieldNames ? '' : 'iconBlob',
        subBuilder: $0.BlobRef.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ExtensionInfo clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ExtensionInfo copyWith(void Function(ExtensionInfo) updates) =>
      super.copyWith((message) => updates(message as ExtensionInfo))
          as ExtensionInfo;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ExtensionInfo() / ExtensionInfo.new instead')
  static ExtensionInfo create() => ExtensionInfo._();
  static $pb.GeneratedMessage $_createMessage() => ExtensionInfo._();
  @$core.override
  ExtensionInfo createEmptyInstance() => ExtensionInfo._();
  @$core.pragma('dart2js:noInline')
  static ExtensionInfo getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ExtensionInfo>(
          ExtensionInfo.$_createMessage);
  static ExtensionInfo? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get id => $_getSZ(0);
  @$pb.TagNumber(1)
  set id($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasId() => $_has(0);
  @$pb.TagNumber(1)
  void clearId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get name => $_getSZ(1);
  @$pb.TagNumber(2)
  set name($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasName() => $_has(1);
  @$pb.TagNumber(2)
  void clearName() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get version => $_getSZ(2);
  @$pb.TagNumber(3)
  set version($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasVersion() => $_has(2);
  @$pb.TagNumber(3)
  void clearVersion() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.bool get enabled => $_getBF(3);
  @$pb.TagNumber(4)
  set enabled($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasEnabled() => $_has(3);
  @$pb.TagNumber(4)
  void clearEnabled() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get kind => $_getSZ(4);
  @$pb.TagNumber(5)
  set kind($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasKind() => $_has(4);
  @$pb.TagNumber(5)
  void clearKind() => $_clearField(5);

  @$pb.TagNumber(6)
  $0.BlobRef get iconBlob => $_getN(5);
  @$pb.TagNumber(6)
  set iconBlob($0.BlobRef value) => $_setField(6, value);
  @$pb.TagNumber(6)
  $core.bool hasIconBlob() => $_has(5);
  @$pb.TagNumber(6)
  void clearIconBlob() => $_clearField(6);
  @$pb.TagNumber(6)
  $0.BlobRef ensureIconBlob() => $_ensure(5);
}

/// ExtensionCatalog is fetched only when EtagCursor.extensions_etag changes.
class ExtensionCatalog extends $pb.GeneratedMessage {
  factory ExtensionCatalog({
    $core.String? etag,
    $core.Iterable<ExtensionInfo>? extensions,
  }) {
    final result = ExtensionCatalog._();
    if (etag != null) result.etag = etag;
    if (extensions != null) result.extensions.addAll(extensions);
    return result;
  }

  ExtensionCatalog._();

  factory ExtensionCatalog.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ExtensionCatalog()..mergeFromBuffer(data, registry);
  factory ExtensionCatalog.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ExtensionCatalog()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ExtensionCatalog',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ExtensionCatalog.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'etag')
    ..pPM<ExtensionInfo>(2, _omitFieldNames ? '' : 'extensions',
        subBuilder: ExtensionInfo.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ExtensionCatalog clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ExtensionCatalog copyWith(void Function(ExtensionCatalog) updates) =>
      super.copyWith((message) => updates(message as ExtensionCatalog))
          as ExtensionCatalog;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ExtensionCatalog() / ExtensionCatalog.new instead')
  static ExtensionCatalog create() => ExtensionCatalog._();
  static $pb.GeneratedMessage $_createMessage() => ExtensionCatalog._();
  @$core.override
  ExtensionCatalog createEmptyInstance() => ExtensionCatalog._();
  @$core.pragma('dart2js:noInline')
  static ExtensionCatalog getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ExtensionCatalog>(
          ExtensionCatalog.$_createMessage);
  static ExtensionCatalog? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get etag => $_getSZ(0);
  @$pb.TagNumber(1)
  set etag($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasEtag() => $_has(0);
  @$pb.TagNumber(1)
  void clearEtag() => $_clearField(1);

  @$pb.TagNumber(2)
  $pb.PbList<ExtensionInfo> get extensions => $_getList(1);
}

/// ReadWatermarkUpdate synchronizes read progress across multiple concurrent
/// clients (#520). Convergence rule: host and clients always take max(seq).
class ReadWatermarkUpdate extends $pb.GeneratedMessage {
  factory ReadWatermarkUpdate({
    $1.SyncStreamScope? scope,
    $core.String? streamId,
    $fixnum.Int64? watermarkSeq,
  }) {
    final result = ReadWatermarkUpdate._();
    if (scope != null) result.scope = scope;
    if (streamId != null) result.streamId = streamId;
    if (watermarkSeq != null) result.watermarkSeq = watermarkSeq;
    return result;
  }

  ReadWatermarkUpdate._();

  factory ReadWatermarkUpdate.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ReadWatermarkUpdate()..mergeFromBuffer(data, registry);
  factory ReadWatermarkUpdate.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ReadWatermarkUpdate()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ReadWatermarkUpdate',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ReadWatermarkUpdate.$_createMessage)
    ..aE<$1.SyncStreamScope>(1, _omitFieldNames ? '' : 'scope',
        enumValues: $1.SyncStreamScope.values)
    ..aOS(2, _omitFieldNames ? '' : 'streamId')
    ..a<$fixnum.Int64>(
        3, _omitFieldNames ? '' : 'watermarkSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ReadWatermarkUpdate clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ReadWatermarkUpdate copyWith(void Function(ReadWatermarkUpdate) updates) =>
      super.copyWith((message) => updates(message as ReadWatermarkUpdate))
          as ReadWatermarkUpdate;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core
      .Deprecated('Use ReadWatermarkUpdate() / ReadWatermarkUpdate.new instead')
  static ReadWatermarkUpdate create() => ReadWatermarkUpdate._();
  static $pb.GeneratedMessage $_createMessage() => ReadWatermarkUpdate._();
  @$core.override
  ReadWatermarkUpdate createEmptyInstance() => ReadWatermarkUpdate._();
  @$core.pragma('dart2js:noInline')
  static ReadWatermarkUpdate getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ReadWatermarkUpdate>(
          ReadWatermarkUpdate.$_createMessage);
  static ReadWatermarkUpdate? _defaultInstance;

  /// Logical entity scope (renamed from stream_kind to avoid collision with
  /// envelope.StreamKind).
  @$pb.TagNumber(1)
  $1.SyncStreamScope get scope => $_getN(0);
  @$pb.TagNumber(1)
  set scope($1.SyncStreamScope value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasScope() => $_has(0);
  @$pb.TagNumber(1)
  void clearScope() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get streamId => $_getSZ(1);
  @$pb.TagNumber(2)
  set streamId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasStreamId() => $_has(1);
  @$pb.TagNumber(2)
  void clearStreamId() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get watermarkSeq => $_getI64(2);
  @$pb.TagNumber(3)
  set watermarkSeq($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasWatermarkSeq() => $_has(2);
  @$pb.TagNumber(3)
  void clearWatermarkSeq() => $_clearField(3);
}

enum CatalogOp_Op {
  projectUpsert,
  projectRemoveId,
  sessionUpsert,
  sessionRemoveId,
  botUpsert,
  botRemoveId,
  groupUpsert,
  groupRemoveId,
  screenCapability,
  readWatermark,
  etagInvalidated,
  boardUpsertKey,
  boardRemoveKey,
  notSet
}

/// CatalogOp encodes a single incremental mutation in the host's (epoch,
/// catalog_seq) change log ring buffer (recommended retention: >= 5,000 ops).
class CatalogOp extends $pb.GeneratedMessage {
  factory CatalogOp({
    $fixnum.Int64? catalogSeq,
    $fixnum.Int64? tsMs,
    ProjectInfo? projectUpsert,
    $core.String? projectRemoveId,
    SessionSummary? sessionUpsert,
    $core.String? sessionRemoveId,
    BotSummary? botUpsert,
    $core.String? botRemoveId,
    GroupSummary? groupUpsert,
    $core.String? groupRemoveId,
    ScreenCapability? screenCapability,
    ReadWatermarkUpdate? readWatermark,
    $core.String? etagInvalidated,
    $core.String? boardUpsertKey,
    $core.String? boardRemoveKey,
  }) {
    final result = CatalogOp._();
    if (catalogSeq != null) result.catalogSeq = catalogSeq;
    if (tsMs != null) result.tsMs = tsMs;
    if (projectUpsert != null) result.projectUpsert = projectUpsert;
    if (projectRemoveId != null) result.projectRemoveId = projectRemoveId;
    if (sessionUpsert != null) result.sessionUpsert = sessionUpsert;
    if (sessionRemoveId != null) result.sessionRemoveId = sessionRemoveId;
    if (botUpsert != null) result.botUpsert = botUpsert;
    if (botRemoveId != null) result.botRemoveId = botRemoveId;
    if (groupUpsert != null) result.groupUpsert = groupUpsert;
    if (groupRemoveId != null) result.groupRemoveId = groupRemoveId;
    if (screenCapability != null) result.screenCapability = screenCapability;
    if (readWatermark != null) result.readWatermark = readWatermark;
    if (etagInvalidated != null) result.etagInvalidated = etagInvalidated;
    if (boardUpsertKey != null) result.boardUpsertKey = boardUpsertKey;
    if (boardRemoveKey != null) result.boardRemoveKey = boardRemoveKey;
    return result;
  }

  CatalogOp._();

  factory CatalogOp.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      CatalogOp()..mergeFromBuffer(data, registry);
  factory CatalogOp.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      CatalogOp()..mergeFromJson(json, registry);

  static const $core.Map<$core.int, CatalogOp_Op> _CatalogOp_OpByTag = {
    10: CatalogOp_Op.projectUpsert,
    11: CatalogOp_Op.projectRemoveId,
    12: CatalogOp_Op.sessionUpsert,
    13: CatalogOp_Op.sessionRemoveId,
    14: CatalogOp_Op.botUpsert,
    15: CatalogOp_Op.botRemoveId,
    16: CatalogOp_Op.groupUpsert,
    17: CatalogOp_Op.groupRemoveId,
    18: CatalogOp_Op.screenCapability,
    19: CatalogOp_Op.readWatermark,
    20: CatalogOp_Op.etagInvalidated,
    21: CatalogOp_Op.boardUpsertKey,
    22: CatalogOp_Op.boardRemoveKey,
    0: CatalogOp_Op.notSet
  };
  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'CatalogOp',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: CatalogOp.$_createMessage)
    ..oo(0, [10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22])
    ..a<$fixnum.Int64>(
        1, _omitFieldNames ? '' : 'catalogSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aInt64(2, _omitFieldNames ? '' : 'tsMs')
    ..aOM<ProjectInfo>(10, _omitFieldNames ? '' : 'projectUpsert',
        subBuilder: ProjectInfo.$_createMessage)
    ..aOS(11, _omitFieldNames ? '' : 'projectRemoveId')
    ..aOM<SessionSummary>(12, _omitFieldNames ? '' : 'sessionUpsert',
        subBuilder: SessionSummary.$_createMessage)
    ..aOS(13, _omitFieldNames ? '' : 'sessionRemoveId')
    ..aOM<BotSummary>(14, _omitFieldNames ? '' : 'botUpsert',
        subBuilder: BotSummary.$_createMessage)
    ..aOS(15, _omitFieldNames ? '' : 'botRemoveId')
    ..aOM<GroupSummary>(16, _omitFieldNames ? '' : 'groupUpsert',
        subBuilder: GroupSummary.$_createMessage)
    ..aOS(17, _omitFieldNames ? '' : 'groupRemoveId')
    ..aOM<ScreenCapability>(18, _omitFieldNames ? '' : 'screenCapability',
        subBuilder: ScreenCapability.$_createMessage)
    ..aOM<ReadWatermarkUpdate>(19, _omitFieldNames ? '' : 'readWatermark',
        subBuilder: ReadWatermarkUpdate.$_createMessage)
    ..aOS(20, _omitFieldNames ? '' : 'etagInvalidated')
    ..aOS(21, _omitFieldNames ? '' : 'boardUpsertKey')
    ..aOS(22, _omitFieldNames ? '' : 'boardRemoveKey')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CatalogOp clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CatalogOp copyWith(void Function(CatalogOp) updates) =>
      super.copyWith((message) => updates(message as CatalogOp)) as CatalogOp;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use CatalogOp() / CatalogOp.new instead')
  static CatalogOp create() => CatalogOp._();
  static $pb.GeneratedMessage $_createMessage() => CatalogOp._();
  @$core.override
  CatalogOp createEmptyInstance() => CatalogOp._();
  @$core.pragma('dart2js:noInline')
  static CatalogOp getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<CatalogOp>(CatalogOp.$_createMessage);
  static CatalogOp? _defaultInstance;

  @$pb.TagNumber(10)
  @$pb.TagNumber(11)
  @$pb.TagNumber(12)
  @$pb.TagNumber(13)
  @$pb.TagNumber(14)
  @$pb.TagNumber(15)
  @$pb.TagNumber(16)
  @$pb.TagNumber(17)
  @$pb.TagNumber(18)
  @$pb.TagNumber(19)
  @$pb.TagNumber(20)
  @$pb.TagNumber(21)
  @$pb.TagNumber(22)
  CatalogOp_Op whichOp() => _CatalogOp_OpByTag[$_whichOneof(0)]!;
  @$pb.TagNumber(10)
  @$pb.TagNumber(11)
  @$pb.TagNumber(12)
  @$pb.TagNumber(13)
  @$pb.TagNumber(14)
  @$pb.TagNumber(15)
  @$pb.TagNumber(16)
  @$pb.TagNumber(17)
  @$pb.TagNumber(18)
  @$pb.TagNumber(19)
  @$pb.TagNumber(20)
  @$pb.TagNumber(21)
  @$pb.TagNumber(22)
  void clearOp() => $_clearField($_whichOneof(0));

  @$pb.TagNumber(1)
  $fixnum.Int64 get catalogSeq => $_getI64(0);
  @$pb.TagNumber(1)
  set catalogSeq($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasCatalogSeq() => $_has(0);
  @$pb.TagNumber(1)
  void clearCatalogSeq() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get tsMs => $_getI64(1);
  @$pb.TagNumber(2)
  set tsMs($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTsMs() => $_has(1);
  @$pb.TagNumber(2)
  void clearTsMs() => $_clearField(2);

  @$pb.TagNumber(10)
  ProjectInfo get projectUpsert => $_getN(2);
  @$pb.TagNumber(10)
  set projectUpsert(ProjectInfo value) => $_setField(10, value);
  @$pb.TagNumber(10)
  $core.bool hasProjectUpsert() => $_has(2);
  @$pb.TagNumber(10)
  void clearProjectUpsert() => $_clearField(10);
  @$pb.TagNumber(10)
  ProjectInfo ensureProjectUpsert() => $_ensure(2);

  @$pb.TagNumber(11)
  $core.String get projectRemoveId => $_getSZ(3);
  @$pb.TagNumber(11)
  set projectRemoveId($core.String value) => $_setString(3, value);
  @$pb.TagNumber(11)
  $core.bool hasProjectRemoveId() => $_has(3);
  @$pb.TagNumber(11)
  void clearProjectRemoveId() => $_clearField(11);

  @$pb.TagNumber(12)
  SessionSummary get sessionUpsert => $_getN(4);
  @$pb.TagNumber(12)
  set sessionUpsert(SessionSummary value) => $_setField(12, value);
  @$pb.TagNumber(12)
  $core.bool hasSessionUpsert() => $_has(4);
  @$pb.TagNumber(12)
  void clearSessionUpsert() => $_clearField(12);
  @$pb.TagNumber(12)
  SessionSummary ensureSessionUpsert() => $_ensure(4);

  @$pb.TagNumber(13)
  $core.String get sessionRemoveId => $_getSZ(5);
  @$pb.TagNumber(13)
  set sessionRemoveId($core.String value) => $_setString(5, value);
  @$pb.TagNumber(13)
  $core.bool hasSessionRemoveId() => $_has(5);
  @$pb.TagNumber(13)
  void clearSessionRemoveId() => $_clearField(13);

  @$pb.TagNumber(14)
  BotSummary get botUpsert => $_getN(6);
  @$pb.TagNumber(14)
  set botUpsert(BotSummary value) => $_setField(14, value);
  @$pb.TagNumber(14)
  $core.bool hasBotUpsert() => $_has(6);
  @$pb.TagNumber(14)
  void clearBotUpsert() => $_clearField(14);
  @$pb.TagNumber(14)
  BotSummary ensureBotUpsert() => $_ensure(6);

  @$pb.TagNumber(15)
  $core.String get botRemoveId => $_getSZ(7);
  @$pb.TagNumber(15)
  set botRemoveId($core.String value) => $_setString(7, value);
  @$pb.TagNumber(15)
  $core.bool hasBotRemoveId() => $_has(7);
  @$pb.TagNumber(15)
  void clearBotRemoveId() => $_clearField(15);

  @$pb.TagNumber(16)
  GroupSummary get groupUpsert => $_getN(8);
  @$pb.TagNumber(16)
  set groupUpsert(GroupSummary value) => $_setField(16, value);
  @$pb.TagNumber(16)
  $core.bool hasGroupUpsert() => $_has(8);
  @$pb.TagNumber(16)
  void clearGroupUpsert() => $_clearField(16);
  @$pb.TagNumber(16)
  GroupSummary ensureGroupUpsert() => $_ensure(8);

  @$pb.TagNumber(17)
  $core.String get groupRemoveId => $_getSZ(9);
  @$pb.TagNumber(17)
  set groupRemoveId($core.String value) => $_setString(9, value);
  @$pb.TagNumber(17)
  $core.bool hasGroupRemoveId() => $_has(9);
  @$pb.TagNumber(17)
  void clearGroupRemoveId() => $_clearField(17);

  @$pb.TagNumber(18)
  ScreenCapability get screenCapability => $_getN(10);
  @$pb.TagNumber(18)
  set screenCapability(ScreenCapability value) => $_setField(18, value);
  @$pb.TagNumber(18)
  $core.bool hasScreenCapability() => $_has(10);
  @$pb.TagNumber(18)
  void clearScreenCapability() => $_clearField(18);
  @$pb.TagNumber(18)
  ScreenCapability ensureScreenCapability() => $_ensure(10);

  @$pb.TagNumber(19)
  ReadWatermarkUpdate get readWatermark => $_getN(11);
  @$pb.TagNumber(19)
  set readWatermark(ReadWatermarkUpdate value) => $_setField(19, value);
  @$pb.TagNumber(19)
  $core.bool hasReadWatermark() => $_has(11);
  @$pb.TagNumber(19)
  void clearReadWatermark() => $_clearField(19);
  @$pb.TagNumber(19)
  ReadWatermarkUpdate ensureReadWatermark() => $_ensure(11);

  @$pb.TagNumber(20)
  $core.String get etagInvalidated => $_getSZ(12);
  @$pb.TagNumber(20)
  set etagInvalidated($core.String value) => $_setString(12, value);
  @$pb.TagNumber(20)
  $core.bool hasEtagInvalidated() => $_has(12);
  @$pb.TagNumber(20)
  void clearEtagInvalidated() => $_clearField(20);

  @$pb.TagNumber(21)
  $core.String get boardUpsertKey => $_getSZ(13);
  @$pb.TagNumber(21)
  set boardUpsertKey($core.String value) => $_setString(13, value);
  @$pb.TagNumber(21)
  $core.bool hasBoardUpsertKey() => $_has(13);
  @$pb.TagNumber(21)
  void clearBoardUpsertKey() => $_clearField(21);

  @$pb.TagNumber(22)
  $core.String get boardRemoveKey => $_getSZ(14);
  @$pb.TagNumber(22)
  set boardRemoveKey($core.String value) => $_setString(14, value);
  @$pb.TagNumber(22)
  $core.bool hasBoardRemoveKey() => $_has(14);
  @$pb.TagNumber(22)
  void clearBoardRemoveKey() => $_clearField(22);
}

/// CatalogDelta delivers contiguous incremental updates after a client's
/// (epoch, catalog_seq) cursor.
class CatalogDelta extends $pb.GeneratedMessage {
  factory CatalogDelta({
    $fixnum.Int64? epoch,
    $fixnum.Int64? fromSeq,
    $fixnum.Int64? toSeq,
    $core.Iterable<CatalogOp>? ops,
    $core.bool? hasMore,
  }) {
    final result = CatalogDelta._();
    if (epoch != null) result.epoch = epoch;
    if (fromSeq != null) result.fromSeq = fromSeq;
    if (toSeq != null) result.toSeq = toSeq;
    if (ops != null) result.ops.addAll(ops);
    if (hasMore != null) result.hasMore = hasMore;
    return result;
  }

  CatalogDelta._();

  factory CatalogDelta.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      CatalogDelta()..mergeFromBuffer(data, registry);
  factory CatalogDelta.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      CatalogDelta()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'CatalogDelta',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: CatalogDelta.$_createMessage)
    ..a<$fixnum.Int64>(1, _omitFieldNames ? '' : 'epoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(2, _omitFieldNames ? '' : 'fromSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(3, _omitFieldNames ? '' : 'toSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..pPM<CatalogOp>(4, _omitFieldNames ? '' : 'ops',
        subBuilder: CatalogOp.$_createMessage)
    ..aOB(5, _omitFieldNames ? '' : 'hasMore')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CatalogDelta clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CatalogDelta copyWith(void Function(CatalogDelta) updates) =>
      super.copyWith((message) => updates(message as CatalogDelta))
          as CatalogDelta;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use CatalogDelta() / CatalogDelta.new instead')
  static CatalogDelta create() => CatalogDelta._();
  static $pb.GeneratedMessage $_createMessage() => CatalogDelta._();
  @$core.override
  CatalogDelta createEmptyInstance() => CatalogDelta._();
  @$core.pragma('dart2js:noInline')
  static CatalogDelta getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<CatalogDelta>(
          CatalogDelta.$_createMessage);
  static CatalogDelta? _defaultInstance;

  @$pb.TagNumber(1)
  $fixnum.Int64 get epoch => $_getI64(0);
  @$pb.TagNumber(1)
  set epoch($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasEpoch() => $_has(0);
  @$pb.TagNumber(1)
  void clearEpoch() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get fromSeq => $_getI64(1);
  @$pb.TagNumber(2)
  set fromSeq($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasFromSeq() => $_has(1);
  @$pb.TagNumber(2)
  void clearFromSeq() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get toSeq => $_getI64(2);
  @$pb.TagNumber(3)
  set toSeq($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasToSeq() => $_has(2);
  @$pb.TagNumber(3)
  void clearToSeq() => $_clearField(3);

  @$pb.TagNumber(4)
  $pb.PbList<CatalogOp> get ops => $_getList(3);

  @$pb.TagNumber(5)
  $core.bool get hasMore => $_getBF(4);
  @$pb.TagNumber(5)
  set hasMore($core.bool value) => $_setBool(4, value);
  @$pb.TagNumber(5)
  $core.bool hasHasMore() => $_has(4);
  @$pb.TagNumber(5)
  void clearHasMore() => $_clearField(5);
}

/// ViewportRange selects a slice of catalog items for Matrix-style Sliding Sync.
class ViewportRange extends $pb.GeneratedMessage {
  factory ViewportRange({
    $core.int? startIndex,
    $core.int? endIndex,
  }) {
    final result = ViewportRange._();
    if (startIndex != null) result.startIndex = startIndex;
    if (endIndex != null) result.endIndex = endIndex;
    return result;
  }

  ViewportRange._();

  factory ViewportRange.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ViewportRange()..mergeFromBuffer(data, registry);
  factory ViewportRange.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ViewportRange()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ViewportRange',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ViewportRange.$_createMessage)
    ..aI(1, _omitFieldNames ? '' : 'startIndex', fieldType: $pb.PbFieldType.OU3)
    ..aI(2, _omitFieldNames ? '' : 'endIndex', fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ViewportRange clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ViewportRange copyWith(void Function(ViewportRange) updates) =>
      super.copyWith((message) => updates(message as ViewportRange))
          as ViewportRange;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ViewportRange() / ViewportRange.new instead')
  static ViewportRange create() => ViewportRange._();
  static $pb.GeneratedMessage $_createMessage() => ViewportRange._();
  @$core.override
  ViewportRange createEmptyInstance() => ViewportRange._();
  @$core.pragma('dart2js:noInline')
  static ViewportRange getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ViewportRange>(
          ViewportRange.$_createMessage);
  static ViewportRange? _defaultInstance;

  @$pb.TagNumber(1)
  $core.int get startIndex => $_getIZ(0);
  @$pb.TagNumber(1)
  set startIndex($core.int value) => $_setUnsignedInt32(0, value);
  @$pb.TagNumber(1)
  $core.bool hasStartIndex() => $_has(0);
  @$pb.TagNumber(1)
  void clearStartIndex() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.int get endIndex => $_getIZ(1);
  @$pb.TagNumber(2)
  set endIndex($core.int value) => $_setUnsignedInt32(1, value);
  @$pb.TagNumber(2)
  $core.bool hasEndIndex() => $_has(1);
  @$pb.TagNumber(2)
  void clearEndIndex() => $_clearField(2);
}

/// SlidingSyncRequest requests a compact first-screen viewport snapshot or
/// paginates deeper into historical sessions when scrolling.
class SlidingSyncRequest extends $pb.GeneratedMessage {
  factory SlidingSyncRequest({
    $fixnum.Int64? knownEpoch,
    $core.Iterable<ViewportRange>? ranges,
    $core.String? projectIdFilter,
    $core.Iterable<SessionStatus>? statusFilter,
    $core.bool? includeProjects,
    $core.bool? includeBots,
    $core.bool? includeGroups,
    $core.bool? includeScreenCapability,
    $core.bool? includeStaticIfStale,
  }) {
    final result = SlidingSyncRequest._();
    if (knownEpoch != null) result.knownEpoch = knownEpoch;
    if (ranges != null) result.ranges.addAll(ranges);
    if (projectIdFilter != null) result.projectIdFilter = projectIdFilter;
    if (statusFilter != null) result.statusFilter.addAll(statusFilter);
    if (includeProjects != null) result.includeProjects = includeProjects;
    if (includeBots != null) result.includeBots = includeBots;
    if (includeGroups != null) result.includeGroups = includeGroups;
    if (includeScreenCapability != null)
      result.includeScreenCapability = includeScreenCapability;
    if (includeStaticIfStale != null)
      result.includeStaticIfStale = includeStaticIfStale;
    return result;
  }

  SlidingSyncRequest._();

  factory SlidingSyncRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SlidingSyncRequest()..mergeFromBuffer(data, registry);
  factory SlidingSyncRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SlidingSyncRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SlidingSyncRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SlidingSyncRequest.$_createMessage)
    ..a<$fixnum.Int64>(
        1, _omitFieldNames ? '' : 'knownEpoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..pPM<ViewportRange>(2, _omitFieldNames ? '' : 'ranges',
        subBuilder: ViewportRange.$_createMessage)
    ..aOS(3, _omitFieldNames ? '' : 'projectIdFilter')
    ..pc<SessionStatus>(
        4, _omitFieldNames ? '' : 'statusFilter', $pb.PbFieldType.KE,
        valueOf: SessionStatus.valueOf,
        enumValues: SessionStatus.values,
        defaultEnumValue: SessionStatus.SESSION_STATUS_UNSPECIFIED)
    ..aOB(5, _omitFieldNames ? '' : 'includeProjects')
    ..aOB(6, _omitFieldNames ? '' : 'includeBots')
    ..aOB(7, _omitFieldNames ? '' : 'includeGroups')
    ..aOB(8, _omitFieldNames ? '' : 'includeScreenCapability')
    ..aOB(9, _omitFieldNames ? '' : 'includeStaticIfStale')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SlidingSyncRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SlidingSyncRequest copyWith(void Function(SlidingSyncRequest) updates) =>
      super.copyWith((message) => updates(message as SlidingSyncRequest))
          as SlidingSyncRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SlidingSyncRequest() / SlidingSyncRequest.new instead')
  static SlidingSyncRequest create() => SlidingSyncRequest._();
  static $pb.GeneratedMessage $_createMessage() => SlidingSyncRequest._();
  @$core.override
  SlidingSyncRequest createEmptyInstance() => SlidingSyncRequest._();
  @$core.pragma('dart2js:noInline')
  static SlidingSyncRequest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<SlidingSyncRequest>(
          SlidingSyncRequest.$_createMessage);
  static SlidingSyncRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $fixnum.Int64 get knownEpoch => $_getI64(0);
  @$pb.TagNumber(1)
  set knownEpoch($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasKnownEpoch() => $_has(0);
  @$pb.TagNumber(1)
  void clearKnownEpoch() => $_clearField(1);

  @$pb.TagNumber(2)
  $pb.PbList<ViewportRange> get ranges => $_getList(1);

  @$pb.TagNumber(3)
  $core.String get projectIdFilter => $_getSZ(2);
  @$pb.TagNumber(3)
  set projectIdFilter($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasProjectIdFilter() => $_has(2);
  @$pb.TagNumber(3)
  void clearProjectIdFilter() => $_clearField(3);

  @$pb.TagNumber(4)
  $pb.PbList<SessionStatus> get statusFilter => $_getList(3);

  @$pb.TagNumber(5)
  $core.bool get includeProjects => $_getBF(4);
  @$pb.TagNumber(5)
  set includeProjects($core.bool value) => $_setBool(4, value);
  @$pb.TagNumber(5)
  $core.bool hasIncludeProjects() => $_has(4);
  @$pb.TagNumber(5)
  void clearIncludeProjects() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.bool get includeBots => $_getBF(5);
  @$pb.TagNumber(6)
  set includeBots($core.bool value) => $_setBool(5, value);
  @$pb.TagNumber(6)
  $core.bool hasIncludeBots() => $_has(5);
  @$pb.TagNumber(6)
  void clearIncludeBots() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.bool get includeGroups => $_getBF(6);
  @$pb.TagNumber(7)
  set includeGroups($core.bool value) => $_setBool(6, value);
  @$pb.TagNumber(7)
  $core.bool hasIncludeGroups() => $_has(6);
  @$pb.TagNumber(7)
  void clearIncludeGroups() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.bool get includeScreenCapability => $_getBF(7);
  @$pb.TagNumber(8)
  set includeScreenCapability($core.bool value) => $_setBool(7, value);
  @$pb.TagNumber(8)
  $core.bool hasIncludeScreenCapability() => $_has(7);
  @$pb.TagNumber(8)
  void clearIncludeScreenCapability() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.bool get includeStaticIfStale => $_getBF(8);
  @$pb.TagNumber(9)
  set includeStaticIfStale($core.bool value) => $_setBool(8, value);
  @$pb.TagNumber(9)
  $core.bool hasIncludeStaticIfStale() => $_has(8);
  @$pb.TagNumber(9)
  void clearIncludeStaticIfStale() => $_clearField(9);
}

/// SlidingSyncWindow returns the requested viewport slice plus total counts.
class SlidingSyncWindow extends $pb.GeneratedMessage {
  factory SlidingSyncWindow({
    $fixnum.Int64? epoch,
    $fixnum.Int64? catalogSeq,
    $core.int? totalSessions,
    $core.int? unreadSessions,
    $core.int? runningSessions,
    $core.Iterable<SessionSummary>? sessions,
    $core.Iterable<ProjectInfo>? projects,
    $core.Iterable<BotSummary>? bots,
    $core.Iterable<GroupSummary>? groups,
    ScreenCapability? screenCapability,
    $core.String? modelsEtag,
    $core.String? botsPersonaEtag,
    $core.String? groupsRulesEtag,
    $core.String? projectIconsEtag,
    $core.String? extensionsEtag,
  }) {
    final result = SlidingSyncWindow._();
    if (epoch != null) result.epoch = epoch;
    if (catalogSeq != null) result.catalogSeq = catalogSeq;
    if (totalSessions != null) result.totalSessions = totalSessions;
    if (unreadSessions != null) result.unreadSessions = unreadSessions;
    if (runningSessions != null) result.runningSessions = runningSessions;
    if (sessions != null) result.sessions.addAll(sessions);
    if (projects != null) result.projects.addAll(projects);
    if (bots != null) result.bots.addAll(bots);
    if (groups != null) result.groups.addAll(groups);
    if (screenCapability != null) result.screenCapability = screenCapability;
    if (modelsEtag != null) result.modelsEtag = modelsEtag;
    if (botsPersonaEtag != null) result.botsPersonaEtag = botsPersonaEtag;
    if (groupsRulesEtag != null) result.groupsRulesEtag = groupsRulesEtag;
    if (projectIconsEtag != null) result.projectIconsEtag = projectIconsEtag;
    if (extensionsEtag != null) result.extensionsEtag = extensionsEtag;
    return result;
  }

  SlidingSyncWindow._();

  factory SlidingSyncWindow.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SlidingSyncWindow()..mergeFromBuffer(data, registry);
  factory SlidingSyncWindow.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SlidingSyncWindow()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SlidingSyncWindow',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SlidingSyncWindow.$_createMessage)
    ..a<$fixnum.Int64>(1, _omitFieldNames ? '' : 'epoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'catalogSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aI(3, _omitFieldNames ? '' : 'totalSessions',
        fieldType: $pb.PbFieldType.OU3)
    ..aI(4, _omitFieldNames ? '' : 'unreadSessions',
        fieldType: $pb.PbFieldType.OU3)
    ..aI(5, _omitFieldNames ? '' : 'runningSessions',
        fieldType: $pb.PbFieldType.OU3)
    ..pPM<SessionSummary>(6, _omitFieldNames ? '' : 'sessions',
        subBuilder: SessionSummary.$_createMessage)
    ..pPM<ProjectInfo>(7, _omitFieldNames ? '' : 'projects',
        subBuilder: ProjectInfo.$_createMessage)
    ..pPM<BotSummary>(8, _omitFieldNames ? '' : 'bots',
        subBuilder: BotSummary.$_createMessage)
    ..pPM<GroupSummary>(9, _omitFieldNames ? '' : 'groups',
        subBuilder: GroupSummary.$_createMessage)
    ..aOM<ScreenCapability>(10, _omitFieldNames ? '' : 'screenCapability',
        subBuilder: ScreenCapability.$_createMessage)
    ..aOS(11, _omitFieldNames ? '' : 'modelsEtag')
    ..aOS(12, _omitFieldNames ? '' : 'botsPersonaEtag')
    ..aOS(13, _omitFieldNames ? '' : 'groupsRulesEtag')
    ..aOS(14, _omitFieldNames ? '' : 'projectIconsEtag')
    ..aOS(15, _omitFieldNames ? '' : 'extensionsEtag')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SlidingSyncWindow clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SlidingSyncWindow copyWith(void Function(SlidingSyncWindow) updates) =>
      super.copyWith((message) => updates(message as SlidingSyncWindow))
          as SlidingSyncWindow;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SlidingSyncWindow() / SlidingSyncWindow.new instead')
  static SlidingSyncWindow create() => SlidingSyncWindow._();
  static $pb.GeneratedMessage $_createMessage() => SlidingSyncWindow._();
  @$core.override
  SlidingSyncWindow createEmptyInstance() => SlidingSyncWindow._();
  @$core.pragma('dart2js:noInline')
  static SlidingSyncWindow getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<SlidingSyncWindow>(
          SlidingSyncWindow.$_createMessage);
  static SlidingSyncWindow? _defaultInstance;

  @$pb.TagNumber(1)
  $fixnum.Int64 get epoch => $_getI64(0);
  @$pb.TagNumber(1)
  set epoch($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasEpoch() => $_has(0);
  @$pb.TagNumber(1)
  void clearEpoch() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get catalogSeq => $_getI64(1);
  @$pb.TagNumber(2)
  set catalogSeq($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasCatalogSeq() => $_has(1);
  @$pb.TagNumber(2)
  void clearCatalogSeq() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.int get totalSessions => $_getIZ(2);
  @$pb.TagNumber(3)
  set totalSessions($core.int value) => $_setUnsignedInt32(2, value);
  @$pb.TagNumber(3)
  $core.bool hasTotalSessions() => $_has(2);
  @$pb.TagNumber(3)
  void clearTotalSessions() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.int get unreadSessions => $_getIZ(3);
  @$pb.TagNumber(4)
  set unreadSessions($core.int value) => $_setUnsignedInt32(3, value);
  @$pb.TagNumber(4)
  $core.bool hasUnreadSessions() => $_has(3);
  @$pb.TagNumber(4)
  void clearUnreadSessions() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.int get runningSessions => $_getIZ(4);
  @$pb.TagNumber(5)
  set runningSessions($core.int value) => $_setUnsignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasRunningSessions() => $_has(4);
  @$pb.TagNumber(5)
  void clearRunningSessions() => $_clearField(5);

  @$pb.TagNumber(6)
  $pb.PbList<SessionSummary> get sessions => $_getList(5);

  @$pb.TagNumber(7)
  $pb.PbList<ProjectInfo> get projects => $_getList(6);

  @$pb.TagNumber(8)
  $pb.PbList<BotSummary> get bots => $_getList(7);

  @$pb.TagNumber(9)
  $pb.PbList<GroupSummary> get groups => $_getList(8);

  @$pb.TagNumber(10)
  ScreenCapability get screenCapability => $_getN(9);
  @$pb.TagNumber(10)
  set screenCapability(ScreenCapability value) => $_setField(10, value);
  @$pb.TagNumber(10)
  $core.bool hasScreenCapability() => $_has(9);
  @$pb.TagNumber(10)
  void clearScreenCapability() => $_clearField(10);
  @$pb.TagNumber(10)
  ScreenCapability ensureScreenCapability() => $_ensure(9);

  @$pb.TagNumber(11)
  $core.String get modelsEtag => $_getSZ(10);
  @$pb.TagNumber(11)
  set modelsEtag($core.String value) => $_setString(10, value);
  @$pb.TagNumber(11)
  $core.bool hasModelsEtag() => $_has(10);
  @$pb.TagNumber(11)
  void clearModelsEtag() => $_clearField(11);

  @$pb.TagNumber(12)
  $core.String get botsPersonaEtag => $_getSZ(11);
  @$pb.TagNumber(12)
  set botsPersonaEtag($core.String value) => $_setString(11, value);
  @$pb.TagNumber(12)
  $core.bool hasBotsPersonaEtag() => $_has(11);
  @$pb.TagNumber(12)
  void clearBotsPersonaEtag() => $_clearField(12);

  @$pb.TagNumber(13)
  $core.String get groupsRulesEtag => $_getSZ(12);
  @$pb.TagNumber(13)
  set groupsRulesEtag($core.String value) => $_setString(12, value);
  @$pb.TagNumber(13)
  $core.bool hasGroupsRulesEtag() => $_has(12);
  @$pb.TagNumber(13)
  void clearGroupsRulesEtag() => $_clearField(13);

  @$pb.TagNumber(14)
  $core.String get projectIconsEtag => $_getSZ(13);
  @$pb.TagNumber(14)
  set projectIconsEtag($core.String value) => $_setString(13, value);
  @$pb.TagNumber(14)
  $core.bool hasProjectIconsEtag() => $_has(13);
  @$pb.TagNumber(14)
  void clearProjectIconsEtag() => $_clearField(14);

  @$pb.TagNumber(15)
  $core.String get extensionsEtag => $_getSZ(14);
  @$pb.TagNumber(15)
  set extensionsEtag($core.String value) => $_setString(14, value);
  @$pb.TagNumber(15)
  $core.bool hasExtensionsEtag() => $_has(14);
  @$pb.TagNumber(15)
  void clearExtensionsEtag() => $_clearField(15);
}

/// GroupOpenRequest fetches incremental group chat messages since a local seq.
class GroupOpenRequest extends $pb.GeneratedMessage {
  factory GroupOpenRequest({
    $core.String? groupId,
    $fixnum.Int64? sinceSeq,
    $core.int? limit,
    $fixnum.Int64? beforeSeq,
  }) {
    final result = GroupOpenRequest._();
    if (groupId != null) result.groupId = groupId;
    if (sinceSeq != null) result.sinceSeq = sinceSeq;
    if (limit != null) result.limit = limit;
    if (beforeSeq != null) result.beforeSeq = beforeSeq;
    return result;
  }

  GroupOpenRequest._();

  factory GroupOpenRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GroupOpenRequest()..mergeFromBuffer(data, registry);
  factory GroupOpenRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GroupOpenRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'GroupOpenRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: GroupOpenRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'groupId')
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'sinceSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aI(3, _omitFieldNames ? '' : 'limit', fieldType: $pb.PbFieldType.OU3)
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'beforeSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupOpenRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupOpenRequest copyWith(void Function(GroupOpenRequest) updates) =>
      super.copyWith((message) => updates(message as GroupOpenRequest))
          as GroupOpenRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use GroupOpenRequest() / GroupOpenRequest.new instead')
  static GroupOpenRequest create() => GroupOpenRequest._();
  static $pb.GeneratedMessage $_createMessage() => GroupOpenRequest._();
  @$core.override
  GroupOpenRequest createEmptyInstance() => GroupOpenRequest._();
  @$core.pragma('dart2js:noInline')
  static GroupOpenRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<GroupOpenRequest>(
          GroupOpenRequest.$_createMessage);
  static GroupOpenRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get groupId => $_getSZ(0);
  @$pb.TagNumber(1)
  set groupId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasGroupId() => $_has(0);
  @$pb.TagNumber(1)
  void clearGroupId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get sinceSeq => $_getI64(1);
  @$pb.TagNumber(2)
  set sinceSeq($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasSinceSeq() => $_has(1);
  @$pb.TagNumber(2)
  void clearSinceSeq() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.int get limit => $_getIZ(2);
  @$pb.TagNumber(3)
  set limit($core.int value) => $_setUnsignedInt32(2, value);
  @$pb.TagNumber(3)
  $core.bool hasLimit() => $_has(2);
  @$pb.TagNumber(3)
  void clearLimit() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get beforeSeq => $_getI64(3);
  @$pb.TagNumber(4)
  set beforeSeq($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasBeforeSeq() => $_has(3);
  @$pb.TagNumber(4)
  void clearBeforeSeq() => $_clearField(4);
}

/// GroupOpenResponse returns the requested group chat window.
class GroupOpenResponse extends $pb.GeneratedMessage {
  factory GroupOpenResponse({
    $core.String? groupId,
    $fixnum.Int64? headSeq,
    $core.Iterable<GroupMessage>? messages,
    $core.bool? hasMoreBefore,
    GroupSummary? summary,
  }) {
    final result = GroupOpenResponse._();
    if (groupId != null) result.groupId = groupId;
    if (headSeq != null) result.headSeq = headSeq;
    if (messages != null) result.messages.addAll(messages);
    if (hasMoreBefore != null) result.hasMoreBefore = hasMoreBefore;
    if (summary != null) result.summary = summary;
    return result;
  }

  GroupOpenResponse._();

  factory GroupOpenResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GroupOpenResponse()..mergeFromBuffer(data, registry);
  factory GroupOpenResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GroupOpenResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'GroupOpenResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: GroupOpenResponse.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'groupId')
    ..a<$fixnum.Int64>(2, _omitFieldNames ? '' : 'headSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..pPM<GroupMessage>(3, _omitFieldNames ? '' : 'messages',
        subBuilder: GroupMessage.$_createMessage)
    ..aOB(4, _omitFieldNames ? '' : 'hasMoreBefore')
    ..aOM<GroupSummary>(5, _omitFieldNames ? '' : 'summary',
        subBuilder: GroupSummary.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupOpenResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GroupOpenResponse copyWith(void Function(GroupOpenResponse) updates) =>
      super.copyWith((message) => updates(message as GroupOpenResponse))
          as GroupOpenResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use GroupOpenResponse() / GroupOpenResponse.new instead')
  static GroupOpenResponse create() => GroupOpenResponse._();
  static $pb.GeneratedMessage $_createMessage() => GroupOpenResponse._();
  @$core.override
  GroupOpenResponse createEmptyInstance() => GroupOpenResponse._();
  @$core.pragma('dart2js:noInline')
  static GroupOpenResponse getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<GroupOpenResponse>(
          GroupOpenResponse.$_createMessage);
  static GroupOpenResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get groupId => $_getSZ(0);
  @$pb.TagNumber(1)
  set groupId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasGroupId() => $_has(0);
  @$pb.TagNumber(1)
  void clearGroupId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get headSeq => $_getI64(1);
  @$pb.TagNumber(2)
  set headSeq($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasHeadSeq() => $_has(1);
  @$pb.TagNumber(2)
  void clearHeadSeq() => $_clearField(2);

  @$pb.TagNumber(3)
  $pb.PbList<GroupMessage> get messages => $_getList(2);

  @$pb.TagNumber(4)
  $core.bool get hasMoreBefore => $_getBF(3);
  @$pb.TagNumber(4)
  set hasMoreBefore($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasHasMoreBefore() => $_has(3);
  @$pb.TagNumber(4)
  void clearHasMoreBefore() => $_clearField(4);

  @$pb.TagNumber(5)
  GroupSummary get summary => $_getN(4);
  @$pb.TagNumber(5)
  set summary(GroupSummary value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasSummary() => $_has(4);
  @$pb.TagNumber(5)
  void clearSummary() => $_clearField(5);
  @$pb.TagNumber(5)
  GroupSummary ensureSummary() => $_ensure(4);
}

const $core.bool _omitFieldNames =
    $core.bool.fromEnvironment('protobuf.omit_field_names');
const $core.bool _omitMessageNames =
    $core.bool.fromEnvironment('protobuf.omit_message_names');
