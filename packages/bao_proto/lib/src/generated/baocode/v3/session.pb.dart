// This is a generated file - do not edit.
//
// Generated from baocode/v3/session.proto.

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
import 'catalog.pb.dart' as $1;
import 'envelope.pb.dart' as $2;
import 'session.pbenum.dart';

export 'package:protobuf/protobuf.dart' show GeneratedMessageGenericExtensions;

export 'session.pbenum.dart';

/// DiffLine is one bounded line of a skeleton diff preview (<= 80 lines inline;
/// larger diffs spill to BlobRef).
class DiffLine extends $pb.GeneratedMessage {
  factory DiffLine({
    DiffLineKind? kind,
    $core.int? oldLine,
    $core.int? newLine,
    $core.String? text,
  }) {
    final result = DiffLine._();
    if (kind != null) result.kind = kind;
    if (oldLine != null) result.oldLine = oldLine;
    if (newLine != null) result.newLine = newLine;
    if (text != null) result.text = text;
    return result;
  }

  DiffLine._();

  factory DiffLine.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      DiffLine()..mergeFromBuffer(data, registry);
  factory DiffLine.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      DiffLine()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'DiffLine',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: DiffLine.$_createMessage)
    ..aE<DiffLineKind>(1, _omitFieldNames ? '' : 'kind',
        enumValues: DiffLineKind.values)
    ..aI(2, _omitFieldNames ? '' : 'oldLine', fieldType: $pb.PbFieldType.OU3)
    ..aI(3, _omitFieldNames ? '' : 'newLine', fieldType: $pb.PbFieldType.OU3)
    ..aOS(4, _omitFieldNames ? '' : 'text')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  DiffLine clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  DiffLine copyWith(void Function(DiffLine) updates) =>
      super.copyWith((message) => updates(message as DiffLine)) as DiffLine;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use DiffLine() / DiffLine.new instead')
  static DiffLine create() => DiffLine._();
  static $pb.GeneratedMessage $_createMessage() => DiffLine._();
  @$core.override
  DiffLine createEmptyInstance() => DiffLine._();
  @$core.pragma('dart2js:noInline')
  static DiffLine getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<DiffLine>(DiffLine.$_createMessage);
  static DiffLine? _defaultInstance;

  @$pb.TagNumber(1)
  DiffLineKind get kind => $_getN(0);
  @$pb.TagNumber(1)
  set kind(DiffLineKind value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasKind() => $_has(0);
  @$pb.TagNumber(1)
  void clearKind() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.int get oldLine => $_getIZ(1);
  @$pb.TagNumber(2)
  set oldLine($core.int value) => $_setUnsignedInt32(1, value);
  @$pb.TagNumber(2)
  $core.bool hasOldLine() => $_has(1);
  @$pb.TagNumber(2)
  void clearOldLine() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.int get newLine => $_getIZ(2);
  @$pb.TagNumber(3)
  set newLine($core.int value) => $_setUnsignedInt32(2, value);
  @$pb.TagNumber(3)
  $core.bool hasNewLine() => $_has(2);
  @$pb.TagNumber(3)
  void clearNewLine() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get text => $_getSZ(3);
  @$pb.TagNumber(4)
  set text($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasText() => $_has(3);
  @$pb.TagNumber(4)
  void clearText() => $_clearField(4);
}

/// TokenUsage tracks compact usage metrics on a turn/item.
class TokenUsage extends $pb.GeneratedMessage {
  factory TokenUsage({
    $fixnum.Int64? inputTokens,
    $fixnum.Int64? outputTokens,
    $fixnum.Int64? cacheReadTokens,
    $fixnum.Int64? cacheWriteTokens,
    $core.double? costUsd,
  }) {
    final result = TokenUsage._();
    if (inputTokens != null) result.inputTokens = inputTokens;
    if (outputTokens != null) result.outputTokens = outputTokens;
    if (cacheReadTokens != null) result.cacheReadTokens = cacheReadTokens;
    if (cacheWriteTokens != null) result.cacheWriteTokens = cacheWriteTokens;
    if (costUsd != null) result.costUsd = costUsd;
    return result;
  }

  TokenUsage._();

  factory TokenUsage.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      TokenUsage()..mergeFromBuffer(data, registry);
  factory TokenUsage.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      TokenUsage()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'TokenUsage',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: TokenUsage.$_createMessage)
    ..a<$fixnum.Int64>(
        1, _omitFieldNames ? '' : 'inputTokens', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'outputTokens', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        3, _omitFieldNames ? '' : 'cacheReadTokens', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'cacheWriteTokens', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aD(5, _omitFieldNames ? '' : 'costUsd')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  TokenUsage clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  TokenUsage copyWith(void Function(TokenUsage) updates) =>
      super.copyWith((message) => updates(message as TokenUsage)) as TokenUsage;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use TokenUsage() / TokenUsage.new instead')
  static TokenUsage create() => TokenUsage._();
  static $pb.GeneratedMessage $_createMessage() => TokenUsage._();
  @$core.override
  TokenUsage createEmptyInstance() => TokenUsage._();
  @$core.pragma('dart2js:noInline')
  static TokenUsage getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<TokenUsage>(TokenUsage.$_createMessage);
  static TokenUsage? _defaultInstance;

  @$pb.TagNumber(1)
  $fixnum.Int64 get inputTokens => $_getI64(0);
  @$pb.TagNumber(1)
  set inputTokens($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasInputTokens() => $_has(0);
  @$pb.TagNumber(1)
  void clearInputTokens() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get outputTokens => $_getI64(1);
  @$pb.TagNumber(2)
  set outputTokens($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasOutputTokens() => $_has(1);
  @$pb.TagNumber(2)
  void clearOutputTokens() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get cacheReadTokens => $_getI64(2);
  @$pb.TagNumber(3)
  set cacheReadTokens($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasCacheReadTokens() => $_has(2);
  @$pb.TagNumber(3)
  void clearCacheReadTokens() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get cacheWriteTokens => $_getI64(3);
  @$pb.TagNumber(4)
  set cacheWriteTokens($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasCacheWriteTokens() => $_has(3);
  @$pb.TagNumber(4)
  void clearCacheWriteTokens() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.double get costUsd => $_getN(4);
  @$pb.TagNumber(5)
  set costUsd($core.double value) => $_setDouble(4, value);
  @$pb.TagNumber(5)
  $core.bool hasCostUsd() => $_has(4);
  @$pb.TagNumber(5)
  void clearCostUsd() => $_clearField(5);
}

/// UserMessageBody carries user-authored message content with BlobRef
/// attachments (zero inline base64).
class UserMessageBody extends $pb.GeneratedMessage {
  factory UserMessageBody({
    $core.String? text,
    $core.Iterable<$0.BlobRef>? images,
    $core.Iterable<$0.BlobRef>? attachments,
    $core.List<$core.int>? clientOpId,
  }) {
    final result = UserMessageBody._();
    if (text != null) result.text = text;
    if (images != null) result.images.addAll(images);
    if (attachments != null) result.attachments.addAll(attachments);
    if (clientOpId != null) result.clientOpId = clientOpId;
    return result;
  }

  UserMessageBody._();

  factory UserMessageBody.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      UserMessageBody()..mergeFromBuffer(data, registry);
  factory UserMessageBody.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      UserMessageBody()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'UserMessageBody',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: UserMessageBody.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'text')
    ..pPM<$0.BlobRef>(2, _omitFieldNames ? '' : 'images',
        subBuilder: $0.BlobRef.$_createMessage)
    ..pPM<$0.BlobRef>(3, _omitFieldNames ? '' : 'attachments',
        subBuilder: $0.BlobRef.$_createMessage)
    ..a<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'clientOpId', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  UserMessageBody clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  UserMessageBody copyWith(void Function(UserMessageBody) updates) =>
      super.copyWith((message) => updates(message as UserMessageBody))
          as UserMessageBody;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use UserMessageBody() / UserMessageBody.new instead')
  static UserMessageBody create() => UserMessageBody._();
  static $pb.GeneratedMessage $_createMessage() => UserMessageBody._();
  @$core.override
  UserMessageBody createEmptyInstance() => UserMessageBody._();
  @$core.pragma('dart2js:noInline')
  static UserMessageBody getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<UserMessageBody>(
          UserMessageBody.$_createMessage);
  static UserMessageBody? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get text => $_getSZ(0);
  @$pb.TagNumber(1)
  set text($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasText() => $_has(0);
  @$pb.TagNumber(1)
  void clearText() => $_clearField(1);

  @$pb.TagNumber(2)
  $pb.PbList<$0.BlobRef> get images => $_getList(1);

  @$pb.TagNumber(3)
  $pb.PbList<$0.BlobRef> get attachments => $_getList(2);

  /// Echoed verbatim from the originating FrameEnvelope.client_op_id for
  /// deterministic persistent outbox reconciliation.
  @$pb.TagNumber(4)
  $core.List<$core.int> get clientOpId => $_getN(3);
  @$pb.TagNumber(4)
  set clientOpId($core.List<$core.int> value) => $_setBytes(3, value);
  @$pb.TagNumber(4)
  $core.bool hasClientOpId() => $_has(3);
  @$pb.TagNumber(4)
  void clearClientOpId() => $_clearField(4);
}

/// AssistantTextBody carries streamed assistant markdown or plain text.
class AssistantTextBody extends $pb.GeneratedMessage {
  factory AssistantTextBody({
    $core.String? text,
    $core.bool? streaming,
    $0.BlobRef? overflowBlob,
  }) {
    final result = AssistantTextBody._();
    if (text != null) result.text = text;
    if (streaming != null) result.streaming = streaming;
    if (overflowBlob != null) result.overflowBlob = overflowBlob;
    return result;
  }

  AssistantTextBody._();

  factory AssistantTextBody.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AssistantTextBody()..mergeFromBuffer(data, registry);
  factory AssistantTextBody.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AssistantTextBody()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AssistantTextBody',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: AssistantTextBody.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'text')
    ..aOB(2, _omitFieldNames ? '' : 'streaming')
    ..aOM<$0.BlobRef>(3, _omitFieldNames ? '' : 'overflowBlob',
        subBuilder: $0.BlobRef.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AssistantTextBody clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AssistantTextBody copyWith(void Function(AssistantTextBody) updates) =>
      super.copyWith((message) => updates(message as AssistantTextBody))
          as AssistantTextBody;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use AssistantTextBody() / AssistantTextBody.new instead')
  static AssistantTextBody create() => AssistantTextBody._();
  static $pb.GeneratedMessage $_createMessage() => AssistantTextBody._();
  @$core.override
  AssistantTextBody createEmptyInstance() => AssistantTextBody._();
  @$core.pragma('dart2js:noInline')
  static AssistantTextBody getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<AssistantTextBody>(
          AssistantTextBody.$_createMessage);
  static AssistantTextBody? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get text => $_getSZ(0);
  @$pb.TagNumber(1)
  set text($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasText() => $_has(0);
  @$pb.TagNumber(1)
  void clearText() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.bool get streaming => $_getBF(1);
  @$pb.TagNumber(2)
  set streaming($core.bool value) => $_setBool(1, value);
  @$pb.TagNumber(2)
  $core.bool hasStreaming() => $_has(1);
  @$pb.TagNumber(2)
  void clearStreaming() => $_clearField(2);

  @$pb.TagNumber(3)
  $0.BlobRef get overflowBlob => $_getN(2);
  @$pb.TagNumber(3)
  set overflowBlob($0.BlobRef value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasOverflowBlob() => $_has(2);
  @$pb.TagNumber(3)
  void clearOverflowBlob() => $_clearField(3);
  @$pb.TagNumber(3)
  $0.BlobRef ensureOverflowBlob() => $_ensure(2);
}

/// ThinkingBody carries collapsible reasoning output (spills to BlobRef > 4 KiB).
class ThinkingBody extends $pb.GeneratedMessage {
  factory ThinkingBody({
    $core.String? text,
    $core.bool? streaming,
    $core.int? durationMs,
    $0.BlobRef? overflowBlob,
  }) {
    final result = ThinkingBody._();
    if (text != null) result.text = text;
    if (streaming != null) result.streaming = streaming;
    if (durationMs != null) result.durationMs = durationMs;
    if (overflowBlob != null) result.overflowBlob = overflowBlob;
    return result;
  }

  ThinkingBody._();

  factory ThinkingBody.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ThinkingBody()..mergeFromBuffer(data, registry);
  factory ThinkingBody.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ThinkingBody()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ThinkingBody',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ThinkingBody.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'text')
    ..aOB(2, _omitFieldNames ? '' : 'streaming')
    ..aI(3, _omitFieldNames ? '' : 'durationMs', fieldType: $pb.PbFieldType.OU3)
    ..aOM<$0.BlobRef>(4, _omitFieldNames ? '' : 'overflowBlob',
        subBuilder: $0.BlobRef.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ThinkingBody clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ThinkingBody copyWith(void Function(ThinkingBody) updates) =>
      super.copyWith((message) => updates(message as ThinkingBody))
          as ThinkingBody;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ThinkingBody() / ThinkingBody.new instead')
  static ThinkingBody create() => ThinkingBody._();
  static $pb.GeneratedMessage $_createMessage() => ThinkingBody._();
  @$core.override
  ThinkingBody createEmptyInstance() => ThinkingBody._();
  @$core.pragma('dart2js:noInline')
  static ThinkingBody getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ThinkingBody>(
          ThinkingBody.$_createMessage);
  static ThinkingBody? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get text => $_getSZ(0);
  @$pb.TagNumber(1)
  set text($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasText() => $_has(0);
  @$pb.TagNumber(1)
  void clearText() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.bool get streaming => $_getBF(1);
  @$pb.TagNumber(2)
  set streaming($core.bool value) => $_setBool(1, value);
  @$pb.TagNumber(2)
  $core.bool hasStreaming() => $_has(1);
  @$pb.TagNumber(2)
  void clearStreaming() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.int get durationMs => $_getIZ(2);
  @$pb.TagNumber(3)
  set durationMs($core.int value) => $_setUnsignedInt32(2, value);
  @$pb.TagNumber(3)
  $core.bool hasDurationMs() => $_has(2);
  @$pb.TagNumber(3)
  void clearDurationMs() => $_clearField(3);

  @$pb.TagNumber(4)
  $0.BlobRef get overflowBlob => $_getN(3);
  @$pb.TagNumber(4)
  set overflowBlob($0.BlobRef value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasOverflowBlob() => $_has(3);
  @$pb.TagNumber(4)
  void clearOverflowBlob() => $_clearField(4);
  @$pb.TagNumber(4)
  $0.BlobRef ensureOverflowBlob() => $_ensure(3);
}

/// ToolCallBody represents a tool invocation and its bounded preview or BlobRef.
class ToolCallBody extends $pb.GeneratedMessage {
  factory ToolCallBody({
    $core.String? callId,
    $core.String? toolName,
    $core.String? summary,
    $core.String? inputPreview,
    $0.BlobRef? inputBlob,
    $core.String? outputPreview,
    $0.BlobRef? outputBlob,
    $core.bool? failed,
    $core.bool? finished,
    $core.int? durationMs,
    $core.Iterable<$0.BlobRef>? images,
  }) {
    final result = ToolCallBody._();
    if (callId != null) result.callId = callId;
    if (toolName != null) result.toolName = toolName;
    if (summary != null) result.summary = summary;
    if (inputPreview != null) result.inputPreview = inputPreview;
    if (inputBlob != null) result.inputBlob = inputBlob;
    if (outputPreview != null) result.outputPreview = outputPreview;
    if (outputBlob != null) result.outputBlob = outputBlob;
    if (failed != null) result.failed = failed;
    if (finished != null) result.finished = finished;
    if (durationMs != null) result.durationMs = durationMs;
    if (images != null) result.images.addAll(images);
    return result;
  }

  ToolCallBody._();

  factory ToolCallBody.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ToolCallBody()..mergeFromBuffer(data, registry);
  factory ToolCallBody.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ToolCallBody()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ToolCallBody',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ToolCallBody.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'callId')
    ..aOS(2, _omitFieldNames ? '' : 'toolName')
    ..aOS(3, _omitFieldNames ? '' : 'summary')
    ..aOS(4, _omitFieldNames ? '' : 'inputPreview')
    ..aOM<$0.BlobRef>(5, _omitFieldNames ? '' : 'inputBlob',
        subBuilder: $0.BlobRef.$_createMessage)
    ..aOS(6, _omitFieldNames ? '' : 'outputPreview')
    ..aOM<$0.BlobRef>(7, _omitFieldNames ? '' : 'outputBlob',
        subBuilder: $0.BlobRef.$_createMessage)
    ..aOB(8, _omitFieldNames ? '' : 'failed')
    ..aOB(9, _omitFieldNames ? '' : 'finished')
    ..aI(10, _omitFieldNames ? '' : 'durationMs',
        fieldType: $pb.PbFieldType.OU3)
    ..pPM<$0.BlobRef>(11, _omitFieldNames ? '' : 'images',
        subBuilder: $0.BlobRef.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ToolCallBody clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ToolCallBody copyWith(void Function(ToolCallBody) updates) =>
      super.copyWith((message) => updates(message as ToolCallBody))
          as ToolCallBody;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ToolCallBody() / ToolCallBody.new instead')
  static ToolCallBody create() => ToolCallBody._();
  static $pb.GeneratedMessage $_createMessage() => ToolCallBody._();
  @$core.override
  ToolCallBody createEmptyInstance() => ToolCallBody._();
  @$core.pragma('dart2js:noInline')
  static ToolCallBody getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ToolCallBody>(
          ToolCallBody.$_createMessage);
  static ToolCallBody? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get callId => $_getSZ(0);
  @$pb.TagNumber(1)
  set callId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasCallId() => $_has(0);
  @$pb.TagNumber(1)
  void clearCallId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get toolName => $_getSZ(1);
  @$pb.TagNumber(2)
  set toolName($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasToolName() => $_has(1);
  @$pb.TagNumber(2)
  void clearToolName() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get summary => $_getSZ(2);
  @$pb.TagNumber(3)
  set summary($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasSummary() => $_has(2);
  @$pb.TagNumber(3)
  void clearSummary() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get inputPreview => $_getSZ(3);
  @$pb.TagNumber(4)
  set inputPreview($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasInputPreview() => $_has(3);
  @$pb.TagNumber(4)
  void clearInputPreview() => $_clearField(4);

  @$pb.TagNumber(5)
  $0.BlobRef get inputBlob => $_getN(4);
  @$pb.TagNumber(5)
  set inputBlob($0.BlobRef value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasInputBlob() => $_has(4);
  @$pb.TagNumber(5)
  void clearInputBlob() => $_clearField(5);
  @$pb.TagNumber(5)
  $0.BlobRef ensureInputBlob() => $_ensure(4);

  @$pb.TagNumber(6)
  $core.String get outputPreview => $_getSZ(5);
  @$pb.TagNumber(6)
  set outputPreview($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasOutputPreview() => $_has(5);
  @$pb.TagNumber(6)
  void clearOutputPreview() => $_clearField(6);

  @$pb.TagNumber(7)
  $0.BlobRef get outputBlob => $_getN(6);
  @$pb.TagNumber(7)
  set outputBlob($0.BlobRef value) => $_setField(7, value);
  @$pb.TagNumber(7)
  $core.bool hasOutputBlob() => $_has(6);
  @$pb.TagNumber(7)
  void clearOutputBlob() => $_clearField(7);
  @$pb.TagNumber(7)
  $0.BlobRef ensureOutputBlob() => $_ensure(6);

  @$pb.TagNumber(8)
  $core.bool get failed => $_getBF(7);
  @$pb.TagNumber(8)
  set failed($core.bool value) => $_setBool(7, value);
  @$pb.TagNumber(8)
  $core.bool hasFailed() => $_has(7);
  @$pb.TagNumber(8)
  void clearFailed() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.bool get finished => $_getBF(8);
  @$pb.TagNumber(9)
  set finished($core.bool value) => $_setBool(8, value);
  @$pb.TagNumber(9)
  $core.bool hasFinished() => $_has(8);
  @$pb.TagNumber(9)
  void clearFinished() => $_clearField(9);

  @$pb.TagNumber(10)
  $core.int get durationMs => $_getIZ(9);
  @$pb.TagNumber(10)
  set durationMs($core.int value) => $_setUnsignedInt32(9, value);
  @$pb.TagNumber(10)
  $core.bool hasDurationMs() => $_has(9);
  @$pb.TagNumber(10)
  void clearDurationMs() => $_clearField(10);

  @$pb.TagNumber(11)
  $pb.PbList<$0.BlobRef> get images => $_getList(10);
}

/// CodeDiffBody represents a file diff capped at 80 inline preview lines; full
/// diffs live in diff_blob.
class CodeDiffBody extends $pb.GeneratedMessage {
  factory CodeDiffBody({
    $core.String? filePath,
    $core.int? additions,
    $core.int? deletions,
    $core.Iterable<DiffLine>? previewLines,
    $0.BlobRef? diffBlob,
    $core.bool? truncated,
  }) {
    final result = CodeDiffBody._();
    if (filePath != null) result.filePath = filePath;
    if (additions != null) result.additions = additions;
    if (deletions != null) result.deletions = deletions;
    if (previewLines != null) result.previewLines.addAll(previewLines);
    if (diffBlob != null) result.diffBlob = diffBlob;
    if (truncated != null) result.truncated = truncated;
    return result;
  }

  CodeDiffBody._();

  factory CodeDiffBody.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      CodeDiffBody()..mergeFromBuffer(data, registry);
  factory CodeDiffBody.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      CodeDiffBody()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'CodeDiffBody',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: CodeDiffBody.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'filePath')
    ..aI(2, _omitFieldNames ? '' : 'additions', fieldType: $pb.PbFieldType.OU3)
    ..aI(3, _omitFieldNames ? '' : 'deletions', fieldType: $pb.PbFieldType.OU3)
    ..pPM<DiffLine>(4, _omitFieldNames ? '' : 'previewLines',
        subBuilder: DiffLine.$_createMessage)
    ..aOM<$0.BlobRef>(5, _omitFieldNames ? '' : 'diffBlob',
        subBuilder: $0.BlobRef.$_createMessage)
    ..aOB(6, _omitFieldNames ? '' : 'truncated')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CodeDiffBody clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  CodeDiffBody copyWith(void Function(CodeDiffBody) updates) =>
      super.copyWith((message) => updates(message as CodeDiffBody))
          as CodeDiffBody;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use CodeDiffBody() / CodeDiffBody.new instead')
  static CodeDiffBody create() => CodeDiffBody._();
  static $pb.GeneratedMessage $_createMessage() => CodeDiffBody._();
  @$core.override
  CodeDiffBody createEmptyInstance() => CodeDiffBody._();
  @$core.pragma('dart2js:noInline')
  static CodeDiffBody getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<CodeDiffBody>(
          CodeDiffBody.$_createMessage);
  static CodeDiffBody? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get filePath => $_getSZ(0);
  @$pb.TagNumber(1)
  set filePath($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasFilePath() => $_has(0);
  @$pb.TagNumber(1)
  void clearFilePath() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.int get additions => $_getIZ(1);
  @$pb.TagNumber(2)
  set additions($core.int value) => $_setUnsignedInt32(1, value);
  @$pb.TagNumber(2)
  $core.bool hasAdditions() => $_has(1);
  @$pb.TagNumber(2)
  void clearAdditions() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.int get deletions => $_getIZ(2);
  @$pb.TagNumber(3)
  set deletions($core.int value) => $_setUnsignedInt32(2, value);
  @$pb.TagNumber(3)
  $core.bool hasDeletions() => $_has(2);
  @$pb.TagNumber(3)
  void clearDeletions() => $_clearField(3);

  @$pb.TagNumber(4)
  $pb.PbList<DiffLine> get previewLines => $_getList(3);

  @$pb.TagNumber(5)
  $0.BlobRef get diffBlob => $_getN(4);
  @$pb.TagNumber(5)
  set diffBlob($0.BlobRef value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasDiffBlob() => $_has(4);
  @$pb.TagNumber(5)
  void clearDiffBlob() => $_clearField(5);
  @$pb.TagNumber(5)
  $0.BlobRef ensureDiffBlob() => $_ensure(4);

  @$pb.TagNumber(6)
  $core.bool get truncated => $_getBF(5);
  @$pb.TagNumber(6)
  set truncated($core.bool value) => $_setBool(5, value);
  @$pb.TagNumber(6)
  $core.bool hasTruncated() => $_has(5);
  @$pb.TagNumber(6)
  void clearTruncated() => $_clearField(6);
}

/// SubAgentBody represents a nested sub-agent call with bounded inline preview
/// and BlobRef offload for deep trees.
class SubAgentBody extends $pb.GeneratedMessage {
  factory SubAgentBody({
    $core.String? subAgentId,
    $core.String? role,
    $core.String? promptPreview,
    $0.BlobRef? promptBlob,
    $core.String? resultPreview,
    $0.BlobRef? resultBlob,
    $1.SessionStatus? status,
    $core.Iterable<ChatItem>? previewChildren,
    $0.BlobRef? childrenBlob,
    TokenUsage? usage,
  }) {
    final result = SubAgentBody._();
    if (subAgentId != null) result.subAgentId = subAgentId;
    if (role != null) result.role = role;
    if (promptPreview != null) result.promptPreview = promptPreview;
    if (promptBlob != null) result.promptBlob = promptBlob;
    if (resultPreview != null) result.resultPreview = resultPreview;
    if (resultBlob != null) result.resultBlob = resultBlob;
    if (status != null) result.status = status;
    if (previewChildren != null) result.previewChildren.addAll(previewChildren);
    if (childrenBlob != null) result.childrenBlob = childrenBlob;
    if (usage != null) result.usage = usage;
    return result;
  }

  SubAgentBody._();

  factory SubAgentBody.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SubAgentBody()..mergeFromBuffer(data, registry);
  factory SubAgentBody.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SubAgentBody()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SubAgentBody',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SubAgentBody.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'subAgentId')
    ..aOS(2, _omitFieldNames ? '' : 'role')
    ..aOS(3, _omitFieldNames ? '' : 'promptPreview')
    ..aOM<$0.BlobRef>(4, _omitFieldNames ? '' : 'promptBlob',
        subBuilder: $0.BlobRef.$_createMessage)
    ..aOS(5, _omitFieldNames ? '' : 'resultPreview')
    ..aOM<$0.BlobRef>(6, _omitFieldNames ? '' : 'resultBlob',
        subBuilder: $0.BlobRef.$_createMessage)
    ..aE<$1.SessionStatus>(7, _omitFieldNames ? '' : 'status',
        enumValues: $1.SessionStatus.values)
    ..pPM<ChatItem>(8, _omitFieldNames ? '' : 'previewChildren',
        subBuilder: ChatItem.$_createMessage)
    ..aOM<$0.BlobRef>(9, _omitFieldNames ? '' : 'childrenBlob',
        subBuilder: $0.BlobRef.$_createMessage)
    ..aOM<TokenUsage>(10, _omitFieldNames ? '' : 'usage',
        subBuilder: TokenUsage.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SubAgentBody clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SubAgentBody copyWith(void Function(SubAgentBody) updates) =>
      super.copyWith((message) => updates(message as SubAgentBody))
          as SubAgentBody;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SubAgentBody() / SubAgentBody.new instead')
  static SubAgentBody create() => SubAgentBody._();
  static $pb.GeneratedMessage $_createMessage() => SubAgentBody._();
  @$core.override
  SubAgentBody createEmptyInstance() => SubAgentBody._();
  @$core.pragma('dart2js:noInline')
  static SubAgentBody getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<SubAgentBody>(
          SubAgentBody.$_createMessage);
  static SubAgentBody? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get subAgentId => $_getSZ(0);
  @$pb.TagNumber(1)
  set subAgentId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSubAgentId() => $_has(0);
  @$pb.TagNumber(1)
  void clearSubAgentId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get role => $_getSZ(1);
  @$pb.TagNumber(2)
  set role($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasRole() => $_has(1);
  @$pb.TagNumber(2)
  void clearRole() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get promptPreview => $_getSZ(2);
  @$pb.TagNumber(3)
  set promptPreview($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasPromptPreview() => $_has(2);
  @$pb.TagNumber(3)
  void clearPromptPreview() => $_clearField(3);

  @$pb.TagNumber(4)
  $0.BlobRef get promptBlob => $_getN(3);
  @$pb.TagNumber(4)
  set promptBlob($0.BlobRef value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasPromptBlob() => $_has(3);
  @$pb.TagNumber(4)
  void clearPromptBlob() => $_clearField(4);
  @$pb.TagNumber(4)
  $0.BlobRef ensurePromptBlob() => $_ensure(3);

  @$pb.TagNumber(5)
  $core.String get resultPreview => $_getSZ(4);
  @$pb.TagNumber(5)
  set resultPreview($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasResultPreview() => $_has(4);
  @$pb.TagNumber(5)
  void clearResultPreview() => $_clearField(5);

  @$pb.TagNumber(6)
  $0.BlobRef get resultBlob => $_getN(5);
  @$pb.TagNumber(6)
  set resultBlob($0.BlobRef value) => $_setField(6, value);
  @$pb.TagNumber(6)
  $core.bool hasResultBlob() => $_has(5);
  @$pb.TagNumber(6)
  void clearResultBlob() => $_clearField(6);
  @$pb.TagNumber(6)
  $0.BlobRef ensureResultBlob() => $_ensure(5);

  @$pb.TagNumber(7)
  $1.SessionStatus get status => $_getN(6);
  @$pb.TagNumber(7)
  set status($1.SessionStatus value) => $_setField(7, value);
  @$pb.TagNumber(7)
  $core.bool hasStatus() => $_has(6);
  @$pb.TagNumber(7)
  void clearStatus() => $_clearField(7);

  @$pb.TagNumber(8)
  $pb.PbList<ChatItem> get previewChildren => $_getList(7);

  @$pb.TagNumber(9)
  $0.BlobRef get childrenBlob => $_getN(8);
  @$pb.TagNumber(9)
  set childrenBlob($0.BlobRef value) => $_setField(9, value);
  @$pb.TagNumber(9)
  $core.bool hasChildrenBlob() => $_has(8);
  @$pb.TagNumber(9)
  void clearChildrenBlob() => $_clearField(9);
  @$pb.TagNumber(9)
  $0.BlobRef ensureChildrenBlob() => $_ensure(8);

  @$pb.TagNumber(10)
  TokenUsage get usage => $_getN(9);
  @$pb.TagNumber(10)
  set usage(TokenUsage value) => $_setField(10, value);
  @$pb.TagNumber(10)
  $core.bool hasUsage() => $_has(9);
  @$pb.TagNumber(10)
  void clearUsage() => $_clearField(10);
  @$pb.TagNumber(10)
  TokenUsage ensureUsage() => $_ensure(9);
}

/// InteractionOption represents a selectable answer inside a blocking prompt.
class InteractionOption extends $pb.GeneratedMessage {
  factory InteractionOption({
    $core.String? id,
    $core.String? label,
    $core.String? description,
    $core.bool? recommended,
  }) {
    final result = InteractionOption._();
    if (id != null) result.id = id;
    if (label != null) result.label = label;
    if (description != null) result.description = description;
    if (recommended != null) result.recommended = recommended;
    return result;
  }

  InteractionOption._();

  factory InteractionOption.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      InteractionOption()..mergeFromBuffer(data, registry);
  factory InteractionOption.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      InteractionOption()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'InteractionOption',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: InteractionOption.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'id')
    ..aOS(2, _omitFieldNames ? '' : 'label')
    ..aOS(3, _omitFieldNames ? '' : 'description')
    ..aOB(4, _omitFieldNames ? '' : 'recommended')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  InteractionOption clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  InteractionOption copyWith(void Function(InteractionOption) updates) =>
      super.copyWith((message) => updates(message as InteractionOption))
          as InteractionOption;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use InteractionOption() / InteractionOption.new instead')
  static InteractionOption create() => InteractionOption._();
  static $pb.GeneratedMessage $_createMessage() => InteractionOption._();
  @$core.override
  InteractionOption createEmptyInstance() => InteractionOption._();
  @$core.pragma('dart2js:noInline')
  static InteractionOption getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<InteractionOption>(
          InteractionOption.$_createMessage);
  static InteractionOption? _defaultInstance;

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
  $core.bool get recommended => $_getBF(3);
  @$pb.TagNumber(4)
  set recommended($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasRecommended() => $_has(3);
  @$pb.TagNumber(4)
  void clearRecommended() => $_clearField(4);
}

/// InteractionBody carries an approval, plan confirmation, or question card.
class InteractionBody extends $pb.GeneratedMessage {
  factory InteractionBody({
    $core.String? interactionId,
    InteractionKind? kind,
    $core.String? title,
    $core.String? description,
    $core.String? previewText,
    $0.BlobRef? previewBlob,
    $core.Iterable<InteractionOption>? options,
    InteractionStatus? status,
    $core.List<$core.int>? resolvedByDeviceId,
    $core.String? chosenOptionId,
    $fixnum.Int64? resolvedAtMs,
  }) {
    final result = InteractionBody._();
    if (interactionId != null) result.interactionId = interactionId;
    if (kind != null) result.kind = kind;
    if (title != null) result.title = title;
    if (description != null) result.description = description;
    if (previewText != null) result.previewText = previewText;
    if (previewBlob != null) result.previewBlob = previewBlob;
    if (options != null) result.options.addAll(options);
    if (status != null) result.status = status;
    if (resolvedByDeviceId != null)
      result.resolvedByDeviceId = resolvedByDeviceId;
    if (chosenOptionId != null) result.chosenOptionId = chosenOptionId;
    if (resolvedAtMs != null) result.resolvedAtMs = resolvedAtMs;
    return result;
  }

  InteractionBody._();

  factory InteractionBody.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      InteractionBody()..mergeFromBuffer(data, registry);
  factory InteractionBody.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      InteractionBody()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'InteractionBody',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: InteractionBody.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'interactionId')
    ..aE<InteractionKind>(2, _omitFieldNames ? '' : 'kind',
        enumValues: InteractionKind.values)
    ..aOS(3, _omitFieldNames ? '' : 'title')
    ..aOS(4, _omitFieldNames ? '' : 'description')
    ..aOS(5, _omitFieldNames ? '' : 'previewText')
    ..aOM<$0.BlobRef>(6, _omitFieldNames ? '' : 'previewBlob',
        subBuilder: $0.BlobRef.$_createMessage)
    ..pPM<InteractionOption>(7, _omitFieldNames ? '' : 'options',
        subBuilder: InteractionOption.$_createMessage)
    ..aE<InteractionStatus>(8, _omitFieldNames ? '' : 'status',
        enumValues: InteractionStatus.values)
    ..a<$core.List<$core.int>>(
        9, _omitFieldNames ? '' : 'resolvedByDeviceId', $pb.PbFieldType.OY)
    ..aOS(10, _omitFieldNames ? '' : 'chosenOptionId')
    ..aInt64(11, _omitFieldNames ? '' : 'resolvedAtMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  InteractionBody clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  InteractionBody copyWith(void Function(InteractionBody) updates) =>
      super.copyWith((message) => updates(message as InteractionBody))
          as InteractionBody;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use InteractionBody() / InteractionBody.new instead')
  static InteractionBody create() => InteractionBody._();
  static $pb.GeneratedMessage $_createMessage() => InteractionBody._();
  @$core.override
  InteractionBody createEmptyInstance() => InteractionBody._();
  @$core.pragma('dart2js:noInline')
  static InteractionBody getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<InteractionBody>(
          InteractionBody.$_createMessage);
  static InteractionBody? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get interactionId => $_getSZ(0);
  @$pb.TagNumber(1)
  set interactionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasInteractionId() => $_has(0);
  @$pb.TagNumber(1)
  void clearInteractionId() => $_clearField(1);

  @$pb.TagNumber(2)
  InteractionKind get kind => $_getN(1);
  @$pb.TagNumber(2)
  set kind(InteractionKind value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasKind() => $_has(1);
  @$pb.TagNumber(2)
  void clearKind() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get title => $_getSZ(2);
  @$pb.TagNumber(3)
  set title($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasTitle() => $_has(2);
  @$pb.TagNumber(3)
  void clearTitle() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get description => $_getSZ(3);
  @$pb.TagNumber(4)
  set description($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasDescription() => $_has(3);
  @$pb.TagNumber(4)
  void clearDescription() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get previewText => $_getSZ(4);
  @$pb.TagNumber(5)
  set previewText($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasPreviewText() => $_has(4);
  @$pb.TagNumber(5)
  void clearPreviewText() => $_clearField(5);

  @$pb.TagNumber(6)
  $0.BlobRef get previewBlob => $_getN(5);
  @$pb.TagNumber(6)
  set previewBlob($0.BlobRef value) => $_setField(6, value);
  @$pb.TagNumber(6)
  $core.bool hasPreviewBlob() => $_has(5);
  @$pb.TagNumber(6)
  void clearPreviewBlob() => $_clearField(6);
  @$pb.TagNumber(6)
  $0.BlobRef ensurePreviewBlob() => $_ensure(5);

  @$pb.TagNumber(7)
  $pb.PbList<InteractionOption> get options => $_getList(6);

  @$pb.TagNumber(8)
  InteractionStatus get status => $_getN(7);
  @$pb.TagNumber(8)
  set status(InteractionStatus value) => $_setField(8, value);
  @$pb.TagNumber(8)
  $core.bool hasStatus() => $_has(7);
  @$pb.TagNumber(8)
  void clearStatus() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.List<$core.int> get resolvedByDeviceId => $_getN(8);
  @$pb.TagNumber(9)
  set resolvedByDeviceId($core.List<$core.int> value) => $_setBytes(8, value);
  @$pb.TagNumber(9)
  $core.bool hasResolvedByDeviceId() => $_has(8);
  @$pb.TagNumber(9)
  void clearResolvedByDeviceId() => $_clearField(9);

  @$pb.TagNumber(10)
  $core.String get chosenOptionId => $_getSZ(9);
  @$pb.TagNumber(10)
  set chosenOptionId($core.String value) => $_setString(9, value);
  @$pb.TagNumber(10)
  $core.bool hasChosenOptionId() => $_has(9);
  @$pb.TagNumber(10)
  void clearChosenOptionId() => $_clearField(10);

  @$pb.TagNumber(11)
  $fixnum.Int64 get resolvedAtMs => $_getI64(10);
  @$pb.TagNumber(11)
  set resolvedAtMs($fixnum.Int64 value) => $_setInt64(10, value);
  @$pb.TagNumber(11)
  $core.bool hasResolvedAtMs() => $_has(10);
  @$pb.TagNumber(11)
  void clearResolvedAtMs() => $_clearField(11);
}

enum ChatItem_Body {
  userMessage,
  assistantText,
  thinking,
  toolCall,
  codeDiff,
  subAgent,
  interaction,
  systemNotice,
  notSet
}

/// ChatItem is the canonical, stable-ID conversation record stored inside
/// immutable chunks and streamed in the active tail.
class ChatItem extends $pb.GeneratedMessage {
  factory ChatItem({
    $core.String? itemId,
    $fixnum.Int64? seq,
    $core.String? turnId,
    ChatRole? role,
    $fixnum.Int64? createdAtMs,
    $fixnum.Int64? finishedAtMs,
    $fixnum.Int64? deltaSeq,
    $core.bool? mutableTail,
    UserMessageBody? userMessage,
    AssistantTextBody? assistantText,
    ThinkingBody? thinking,
    ToolCallBody? toolCall,
    CodeDiffBody? codeDiff,
    SubAgentBody? subAgent,
    InteractionBody? interaction,
    $core.String? systemNotice,
    TokenUsage? usage,
  }) {
    final result = ChatItem._();
    if (itemId != null) result.itemId = itemId;
    if (seq != null) result.seq = seq;
    if (turnId != null) result.turnId = turnId;
    if (role != null) result.role = role;
    if (createdAtMs != null) result.createdAtMs = createdAtMs;
    if (finishedAtMs != null) result.finishedAtMs = finishedAtMs;
    if (deltaSeq != null) result.deltaSeq = deltaSeq;
    if (mutableTail != null) result.mutableTail = mutableTail;
    if (userMessage != null) result.userMessage = userMessage;
    if (assistantText != null) result.assistantText = assistantText;
    if (thinking != null) result.thinking = thinking;
    if (toolCall != null) result.toolCall = toolCall;
    if (codeDiff != null) result.codeDiff = codeDiff;
    if (subAgent != null) result.subAgent = subAgent;
    if (interaction != null) result.interaction = interaction;
    if (systemNotice != null) result.systemNotice = systemNotice;
    if (usage != null) result.usage = usage;
    return result;
  }

  ChatItem._();

  factory ChatItem.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ChatItem()..mergeFromBuffer(data, registry);
  factory ChatItem.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ChatItem()..mergeFromJson(json, registry);

  static const $core.Map<$core.int, ChatItem_Body> _ChatItem_BodyByTag = {
    16: ChatItem_Body.userMessage,
    17: ChatItem_Body.assistantText,
    18: ChatItem_Body.thinking,
    19: ChatItem_Body.toolCall,
    20: ChatItem_Body.codeDiff,
    21: ChatItem_Body.subAgent,
    22: ChatItem_Body.interaction,
    23: ChatItem_Body.systemNotice,
    0: ChatItem_Body.notSet
  };
  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ChatItem',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ChatItem.$_createMessage)
    ..oo(0, [16, 17, 18, 19, 20, 21, 22, 23])
    ..aOS(1, _omitFieldNames ? '' : 'itemId')
    ..a<$fixnum.Int64>(2, _omitFieldNames ? '' : 'seq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(3, _omitFieldNames ? '' : 'turnId')
    ..aE<ChatRole>(4, _omitFieldNames ? '' : 'role',
        enumValues: ChatRole.values)
    ..aInt64(5, _omitFieldNames ? '' : 'createdAtMs')
    ..aInt64(6, _omitFieldNames ? '' : 'finishedAtMs')
    ..a<$fixnum.Int64>(
        7, _omitFieldNames ? '' : 'deltaSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOB(8, _omitFieldNames ? '' : 'mutableTail')
    ..aOM<UserMessageBody>(16, _omitFieldNames ? '' : 'userMessage',
        subBuilder: UserMessageBody.$_createMessage)
    ..aOM<AssistantTextBody>(17, _omitFieldNames ? '' : 'assistantText',
        subBuilder: AssistantTextBody.$_createMessage)
    ..aOM<ThinkingBody>(18, _omitFieldNames ? '' : 'thinking',
        subBuilder: ThinkingBody.$_createMessage)
    ..aOM<ToolCallBody>(19, _omitFieldNames ? '' : 'toolCall',
        subBuilder: ToolCallBody.$_createMessage)
    ..aOM<CodeDiffBody>(20, _omitFieldNames ? '' : 'codeDiff',
        subBuilder: CodeDiffBody.$_createMessage)
    ..aOM<SubAgentBody>(21, _omitFieldNames ? '' : 'subAgent',
        subBuilder: SubAgentBody.$_createMessage)
    ..aOM<InteractionBody>(22, _omitFieldNames ? '' : 'interaction',
        subBuilder: InteractionBody.$_createMessage)
    ..aOS(23, _omitFieldNames ? '' : 'systemNotice')
    ..aOM<TokenUsage>(30, _omitFieldNames ? '' : 'usage',
        subBuilder: TokenUsage.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ChatItem clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ChatItem copyWith(void Function(ChatItem) updates) =>
      super.copyWith((message) => updates(message as ChatItem)) as ChatItem;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ChatItem() / ChatItem.new instead')
  static ChatItem create() => ChatItem._();
  static $pb.GeneratedMessage $_createMessage() => ChatItem._();
  @$core.override
  ChatItem createEmptyInstance() => ChatItem._();
  @$core.pragma('dart2js:noInline')
  static ChatItem getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ChatItem>(ChatItem.$_createMessage);
  static ChatItem? _defaultInstance;

  @$pb.TagNumber(16)
  @$pb.TagNumber(17)
  @$pb.TagNumber(18)
  @$pb.TagNumber(19)
  @$pb.TagNumber(20)
  @$pb.TagNumber(21)
  @$pb.TagNumber(22)
  @$pb.TagNumber(23)
  ChatItem_Body whichBody() => _ChatItem_BodyByTag[$_whichOneof(0)]!;
  @$pb.TagNumber(16)
  @$pb.TagNumber(17)
  @$pb.TagNumber(18)
  @$pb.TagNumber(19)
  @$pb.TagNumber(20)
  @$pb.TagNumber(21)
  @$pb.TagNumber(22)
  @$pb.TagNumber(23)
  void clearBody() => $_clearField($_whichOneof(0));

  @$pb.TagNumber(1)
  $core.String get itemId => $_getSZ(0);
  @$pb.TagNumber(1)
  set itemId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasItemId() => $_has(0);
  @$pb.TagNumber(1)
  void clearItemId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get seq => $_getI64(1);
  @$pb.TagNumber(2)
  set seq($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasSeq() => $_has(1);
  @$pb.TagNumber(2)
  void clearSeq() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get turnId => $_getSZ(2);
  @$pb.TagNumber(3)
  set turnId($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasTurnId() => $_has(2);
  @$pb.TagNumber(3)
  void clearTurnId() => $_clearField(3);

  @$pb.TagNumber(4)
  ChatRole get role => $_getN(3);
  @$pb.TagNumber(4)
  set role(ChatRole value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasRole() => $_has(3);
  @$pb.TagNumber(4)
  void clearRole() => $_clearField(4);

  @$pb.TagNumber(5)
  $fixnum.Int64 get createdAtMs => $_getI64(4);
  @$pb.TagNumber(5)
  set createdAtMs($fixnum.Int64 value) => $_setInt64(4, value);
  @$pb.TagNumber(5)
  $core.bool hasCreatedAtMs() => $_has(4);
  @$pb.TagNumber(5)
  void clearCreatedAtMs() => $_clearField(5);

  @$pb.TagNumber(6)
  $fixnum.Int64 get finishedAtMs => $_getI64(5);
  @$pb.TagNumber(6)
  set finishedAtMs($fixnum.Int64 value) => $_setInt64(5, value);
  @$pb.TagNumber(6)
  $core.bool hasFinishedAtMs() => $_has(5);
  @$pb.TagNumber(6)
  void clearFinishedAtMs() => $_clearField(6);

  @$pb.TagNumber(7)
  $fixnum.Int64 get deltaSeq => $_getI64(6);
  @$pb.TagNumber(7)
  set deltaSeq($fixnum.Int64 value) => $_setInt64(6, value);
  @$pb.TagNumber(7)
  $core.bool hasDeltaSeq() => $_has(6);
  @$pb.TagNumber(7)
  void clearDeltaSeq() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.bool get mutableTail => $_getBF(7);
  @$pb.TagNumber(8)
  set mutableTail($core.bool value) => $_setBool(7, value);
  @$pb.TagNumber(8)
  $core.bool hasMutableTail() => $_has(7);
  @$pb.TagNumber(8)
  void clearMutableTail() => $_clearField(8);

  @$pb.TagNumber(16)
  UserMessageBody get userMessage => $_getN(8);
  @$pb.TagNumber(16)
  set userMessage(UserMessageBody value) => $_setField(16, value);
  @$pb.TagNumber(16)
  $core.bool hasUserMessage() => $_has(8);
  @$pb.TagNumber(16)
  void clearUserMessage() => $_clearField(16);
  @$pb.TagNumber(16)
  UserMessageBody ensureUserMessage() => $_ensure(8);

  @$pb.TagNumber(17)
  AssistantTextBody get assistantText => $_getN(9);
  @$pb.TagNumber(17)
  set assistantText(AssistantTextBody value) => $_setField(17, value);
  @$pb.TagNumber(17)
  $core.bool hasAssistantText() => $_has(9);
  @$pb.TagNumber(17)
  void clearAssistantText() => $_clearField(17);
  @$pb.TagNumber(17)
  AssistantTextBody ensureAssistantText() => $_ensure(9);

  @$pb.TagNumber(18)
  ThinkingBody get thinking => $_getN(10);
  @$pb.TagNumber(18)
  set thinking(ThinkingBody value) => $_setField(18, value);
  @$pb.TagNumber(18)
  $core.bool hasThinking() => $_has(10);
  @$pb.TagNumber(18)
  void clearThinking() => $_clearField(18);
  @$pb.TagNumber(18)
  ThinkingBody ensureThinking() => $_ensure(10);

  @$pb.TagNumber(19)
  ToolCallBody get toolCall => $_getN(11);
  @$pb.TagNumber(19)
  set toolCall(ToolCallBody value) => $_setField(19, value);
  @$pb.TagNumber(19)
  $core.bool hasToolCall() => $_has(11);
  @$pb.TagNumber(19)
  void clearToolCall() => $_clearField(19);
  @$pb.TagNumber(19)
  ToolCallBody ensureToolCall() => $_ensure(11);

  @$pb.TagNumber(20)
  CodeDiffBody get codeDiff => $_getN(12);
  @$pb.TagNumber(20)
  set codeDiff(CodeDiffBody value) => $_setField(20, value);
  @$pb.TagNumber(20)
  $core.bool hasCodeDiff() => $_has(12);
  @$pb.TagNumber(20)
  void clearCodeDiff() => $_clearField(20);
  @$pb.TagNumber(20)
  CodeDiffBody ensureCodeDiff() => $_ensure(12);

  @$pb.TagNumber(21)
  SubAgentBody get subAgent => $_getN(13);
  @$pb.TagNumber(21)
  set subAgent(SubAgentBody value) => $_setField(21, value);
  @$pb.TagNumber(21)
  $core.bool hasSubAgent() => $_has(13);
  @$pb.TagNumber(21)
  void clearSubAgent() => $_clearField(21);
  @$pb.TagNumber(21)
  SubAgentBody ensureSubAgent() => $_ensure(13);

  @$pb.TagNumber(22)
  InteractionBody get interaction => $_getN(14);
  @$pb.TagNumber(22)
  set interaction(InteractionBody value) => $_setField(22, value);
  @$pb.TagNumber(22)
  $core.bool hasInteraction() => $_has(14);
  @$pb.TagNumber(22)
  void clearInteraction() => $_clearField(22);
  @$pb.TagNumber(22)
  InteractionBody ensureInteraction() => $_ensure(14);

  @$pb.TagNumber(23)
  $core.String get systemNotice => $_getSZ(15);
  @$pb.TagNumber(23)
  set systemNotice($core.String value) => $_setString(15, value);
  @$pb.TagNumber(23)
  $core.bool hasSystemNotice() => $_has(15);
  @$pb.TagNumber(23)
  void clearSystemNotice() => $_clearField(23);

  @$pb.TagNumber(30)
  TokenUsage get usage => $_getN(16);
  @$pb.TagNumber(30)
  set usage(TokenUsage value) => $_setField(30, value);
  @$pb.TagNumber(30)
  $core.bool hasUsage() => $_has(16);
  @$pb.TagNumber(30)
  void clearUsage() => $_clearField(30);
  @$pb.TagNumber(30)
  TokenUsage ensureUsage() => $_ensure(16);
}

/// ChunkMeta describes an immutable sealed history chunk without its items.
///
/// `chunk_hash` is a HOST-GENERATED OPAQUE 32-byte immutable version/content
/// identifier (because Protobuf serialization is not guaranteed deterministic
/// across languages). Clients cache it verbatim in SQLite, send it back in
/// known_chunk_hashes, and MUST NOT recompute it from decoded ChatItem bytes.
class ChunkMeta extends $pb.GeneratedMessage {
  factory ChunkMeta({
    $core.String? chunkId,
    $fixnum.Int64? startSeq,
    $fixnum.Int64? endSeq,
    $core.List<$core.int>? chunkHash,
    $core.int? itemCount,
  }) {
    final result = ChunkMeta._();
    if (chunkId != null) result.chunkId = chunkId;
    if (startSeq != null) result.startSeq = startSeq;
    if (endSeq != null) result.endSeq = endSeq;
    if (chunkHash != null) result.chunkHash = chunkHash;
    if (itemCount != null) result.itemCount = itemCount;
    return result;
  }

  ChunkMeta._();

  factory ChunkMeta.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ChunkMeta()..mergeFromBuffer(data, registry);
  factory ChunkMeta.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ChunkMeta()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ChunkMeta',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ChunkMeta.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'chunkId')
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'startSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(3, _omitFieldNames ? '' : 'endSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'chunkHash', $pb.PbFieldType.OY)
    ..aI(5, _omitFieldNames ? '' : 'itemCount', fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ChunkMeta clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ChunkMeta copyWith(void Function(ChunkMeta) updates) =>
      super.copyWith((message) => updates(message as ChunkMeta)) as ChunkMeta;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ChunkMeta() / ChunkMeta.new instead')
  static ChunkMeta create() => ChunkMeta._();
  static $pb.GeneratedMessage $_createMessage() => ChunkMeta._();
  @$core.override
  ChunkMeta createEmptyInstance() => ChunkMeta._();
  @$core.pragma('dart2js:noInline')
  static ChunkMeta getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ChunkMeta>(ChunkMeta.$_createMessage);
  static ChunkMeta? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get chunkId => $_getSZ(0);
  @$pb.TagNumber(1)
  set chunkId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasChunkId() => $_has(0);
  @$pb.TagNumber(1)
  void clearChunkId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get startSeq => $_getI64(1);
  @$pb.TagNumber(2)
  set startSeq($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasStartSeq() => $_has(1);
  @$pb.TagNumber(2)
  void clearStartSeq() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get endSeq => $_getI64(2);
  @$pb.TagNumber(3)
  set endSeq($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasEndSeq() => $_has(2);
  @$pb.TagNumber(3)
  void clearEndSeq() => $_clearField(3);

  /// Host-generated opaque 32-byte immutable chunk identifier.
  @$pb.TagNumber(4)
  $core.List<$core.int> get chunkHash => $_getN(3);
  @$pb.TagNumber(4)
  set chunkHash($core.List<$core.int> value) => $_setBytes(3, value);
  @$pb.TagNumber(4)
  $core.bool hasChunkHash() => $_has(3);
  @$pb.TagNumber(4)
  void clearChunkHash() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.int get itemCount => $_getIZ(4);
  @$pb.TagNumber(5)
  set itemCount($core.int value) => $_setUnsignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasItemCount() => $_has(4);
  @$pb.TagNumber(5)
  void clearItemCount() => $_clearField(5);
}

/// SessionChunk is an immutable sealed block of finalized conversation items
/// (typically bounded by turn boundaries or ~20 items per chunk).
class SessionChunk extends $pb.GeneratedMessage {
  factory SessionChunk({
    ChunkMeta? meta,
    $core.Iterable<ChatItem>? items,
  }) {
    final result = SessionChunk._();
    if (meta != null) result.meta = meta;
    if (items != null) result.items.addAll(items);
    return result;
  }

  SessionChunk._();

  factory SessionChunk.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SessionChunk()..mergeFromBuffer(data, registry);
  factory SessionChunk.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SessionChunk()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SessionChunk',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SessionChunk.$_createMessage)
    ..aOM<ChunkMeta>(1, _omitFieldNames ? '' : 'meta',
        subBuilder: ChunkMeta.$_createMessage)
    ..pPM<ChatItem>(2, _omitFieldNames ? '' : 'items',
        subBuilder: ChatItem.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SessionChunk clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SessionChunk copyWith(void Function(SessionChunk) updates) =>
      super.copyWith((message) => updates(message as SessionChunk))
          as SessionChunk;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SessionChunk() / SessionChunk.new instead')
  static SessionChunk create() => SessionChunk._();
  static $pb.GeneratedMessage $_createMessage() => SessionChunk._();
  @$core.override
  SessionChunk createEmptyInstance() => SessionChunk._();
  @$core.pragma('dart2js:noInline')
  static SessionChunk getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<SessionChunk>(
          SessionChunk.$_createMessage);
  static SessionChunk? _defaultInstance;

  @$pb.TagNumber(1)
  ChunkMeta get meta => $_getN(0);
  @$pb.TagNumber(1)
  set meta(ChunkMeta value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasMeta() => $_has(0);
  @$pb.TagNumber(1)
  void clearMeta() => $_clearField(1);
  @$pb.TagNumber(1)
  ChunkMeta ensureMeta() => $_ensure(0);

  @$pb.TagNumber(2)
  $pb.PbList<ChatItem> get items => $_getList(1);
}

/// QueuedMessage represents an outgoing message waiting in the host queue.
class QueuedMessage extends $pb.GeneratedMessage {
  factory QueuedMessage({
    $core.String? queueId,
    $core.List<$core.int>? clientOpId,
    $core.String? text,
    $core.Iterable<$0.BlobRef>? images,
    $core.bool? held,
    $fixnum.Int64? enqueuedAtMs,
  }) {
    final result = QueuedMessage._();
    if (queueId != null) result.queueId = queueId;
    if (clientOpId != null) result.clientOpId = clientOpId;
    if (text != null) result.text = text;
    if (images != null) result.images.addAll(images);
    if (held != null) result.held = held;
    if (enqueuedAtMs != null) result.enqueuedAtMs = enqueuedAtMs;
    return result;
  }

  QueuedMessage._();

  factory QueuedMessage.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      QueuedMessage()..mergeFromBuffer(data, registry);
  factory QueuedMessage.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      QueuedMessage()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'QueuedMessage',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: QueuedMessage.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'queueId')
    ..a<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'clientOpId', $pb.PbFieldType.OY)
    ..aOS(3, _omitFieldNames ? '' : 'text')
    ..pPM<$0.BlobRef>(4, _omitFieldNames ? '' : 'images',
        subBuilder: $0.BlobRef.$_createMessage)
    ..aOB(5, _omitFieldNames ? '' : 'held')
    ..aInt64(6, _omitFieldNames ? '' : 'enqueuedAtMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  QueuedMessage clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  QueuedMessage copyWith(void Function(QueuedMessage) updates) =>
      super.copyWith((message) => updates(message as QueuedMessage))
          as QueuedMessage;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use QueuedMessage() / QueuedMessage.new instead')
  static QueuedMessage create() => QueuedMessage._();
  static $pb.GeneratedMessage $_createMessage() => QueuedMessage._();
  @$core.override
  QueuedMessage createEmptyInstance() => QueuedMessage._();
  @$core.pragma('dart2js:noInline')
  static QueuedMessage getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<QueuedMessage>(
          QueuedMessage.$_createMessage);
  static QueuedMessage? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get queueId => $_getSZ(0);
  @$pb.TagNumber(1)
  set queueId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasQueueId() => $_has(0);
  @$pb.TagNumber(1)
  void clearQueueId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.List<$core.int> get clientOpId => $_getN(1);
  @$pb.TagNumber(2)
  set clientOpId($core.List<$core.int> value) => $_setBytes(1, value);
  @$pb.TagNumber(2)
  $core.bool hasClientOpId() => $_has(1);
  @$pb.TagNumber(2)
  void clearClientOpId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get text => $_getSZ(2);
  @$pb.TagNumber(3)
  set text($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasText() => $_has(2);
  @$pb.TagNumber(3)
  void clearText() => $_clearField(3);

  @$pb.TagNumber(4)
  $pb.PbList<$0.BlobRef> get images => $_getList(3);

  @$pb.TagNumber(5)
  $core.bool get held => $_getBF(4);
  @$pb.TagNumber(5)
  set held($core.bool value) => $_setBool(4, value);
  @$pb.TagNumber(5)
  $core.bool hasHeld() => $_has(4);
  @$pb.TagNumber(5)
  void clearHeld() => $_clearField(5);

  @$pb.TagNumber(6)
  $fixnum.Int64 get enqueuedAtMs => $_getI64(5);
  @$pb.TagNumber(6)
  set enqueuedAtMs($fixnum.Int64 value) => $_setInt64(5, value);
  @$pb.TagNumber(6)
  $core.bool hasEnqueuedAtMs() => $_has(5);
  @$pb.TagNumber(6)
  void clearEnqueuedAtMs() => $_clearField(6);
}

/// SessionMetaSnapshot carries lightweight session metadata returned with open
/// responses (model choices lists live in ModelChoiceCatalog via ETag).
class SessionMetaSnapshot extends $pb.GeneratedMessage {
  factory SessionMetaSnapshot({
    $1.SessionSummary? summary,
    $core.String? modelsEtag,
    $core.Iterable<QueuedMessage>? queued,
    $fixnum.Int64? rev,
  }) {
    final result = SessionMetaSnapshot._();
    if (summary != null) result.summary = summary;
    if (modelsEtag != null) result.modelsEtag = modelsEtag;
    if (queued != null) result.queued.addAll(queued);
    if (rev != null) result.rev = rev;
    return result;
  }

  SessionMetaSnapshot._();

  factory SessionMetaSnapshot.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SessionMetaSnapshot()..mergeFromBuffer(data, registry);
  factory SessionMetaSnapshot.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SessionMetaSnapshot()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SessionMetaSnapshot',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SessionMetaSnapshot.$_createMessage)
    ..aOM<$1.SessionSummary>(1, _omitFieldNames ? '' : 'summary',
        subBuilder: $1.SessionSummary.$_createMessage)
    ..aOS(2, _omitFieldNames ? '' : 'modelsEtag')
    ..pPM<QueuedMessage>(3, _omitFieldNames ? '' : 'queued',
        subBuilder: QueuedMessage.$_createMessage)
    ..a<$fixnum.Int64>(4, _omitFieldNames ? '' : 'rev', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SessionMetaSnapshot clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SessionMetaSnapshot copyWith(void Function(SessionMetaSnapshot) updates) =>
      super.copyWith((message) => updates(message as SessionMetaSnapshot))
          as SessionMetaSnapshot;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core
      .Deprecated('Use SessionMetaSnapshot() / SessionMetaSnapshot.new instead')
  static SessionMetaSnapshot create() => SessionMetaSnapshot._();
  static $pb.GeneratedMessage $_createMessage() => SessionMetaSnapshot._();
  @$core.override
  SessionMetaSnapshot createEmptyInstance() => SessionMetaSnapshot._();
  @$core.pragma('dart2js:noInline')
  static SessionMetaSnapshot getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<SessionMetaSnapshot>(
          SessionMetaSnapshot.$_createMessage);
  static SessionMetaSnapshot? _defaultInstance;

  @$pb.TagNumber(1)
  $1.SessionSummary get summary => $_getN(0);
  @$pb.TagNumber(1)
  set summary($1.SessionSummary value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasSummary() => $_has(0);
  @$pb.TagNumber(1)
  void clearSummary() => $_clearField(1);
  @$pb.TagNumber(1)
  $1.SessionSummary ensureSummary() => $_ensure(0);

  @$pb.TagNumber(2)
  $core.String get modelsEtag => $_getSZ(1);
  @$pb.TagNumber(2)
  set modelsEtag($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasModelsEtag() => $_has(1);
  @$pb.TagNumber(2)
  void clearModelsEtag() => $_clearField(2);

  @$pb.TagNumber(3)
  $pb.PbList<QueuedMessage> get queued => $_getList(2);

  @$pb.TagNumber(4)
  $fixnum.Int64 get rev => $_getI64(3);
  @$pb.TagNumber(4)
  set rev($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasRev() => $_has(3);
  @$pb.TagNumber(4)
  void clearRev() => $_clearField(4);
}

/// SessionSyncRequest opens or resynchronizes a session using immutable chunk
/// IDs and a tail sequence cursor (carried over STREAM_KIND_RPC when exceeding
/// SyncHello's 4 KiB Control budget).
class SessionSyncRequest extends $pb.GeneratedMessage {
  factory SessionSyncRequest({
    $core.String? sessionId,
    $fixnum.Int64? knownEpoch,
    $fixnum.Int64? tailSeq,
    $core.Iterable<$core.List<$core.int>>? knownChunkHashes,
    $core.int? viewportItems,
    $core.bool? readOnly,
  }) {
    final result = SessionSyncRequest._();
    if (sessionId != null) result.sessionId = sessionId;
    if (knownEpoch != null) result.knownEpoch = knownEpoch;
    if (tailSeq != null) result.tailSeq = tailSeq;
    if (knownChunkHashes != null)
      result.knownChunkHashes.addAll(knownChunkHashes);
    if (viewportItems != null) result.viewportItems = viewportItems;
    if (readOnly != null) result.readOnly = readOnly;
    return result;
  }

  SessionSyncRequest._();

  factory SessionSyncRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SessionSyncRequest()..mergeFromBuffer(data, registry);
  factory SessionSyncRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SessionSyncRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SessionSyncRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SessionSyncRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'sessionId')
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'knownEpoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(3, _omitFieldNames ? '' : 'tailSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..p<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'knownChunkHashes', $pb.PbFieldType.PY)
    ..aI(5, _omitFieldNames ? '' : 'viewportItems',
        fieldType: $pb.PbFieldType.OU3)
    ..aOB(6, _omitFieldNames ? '' : 'readOnly')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SessionSyncRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SessionSyncRequest copyWith(void Function(SessionSyncRequest) updates) =>
      super.copyWith((message) => updates(message as SessionSyncRequest))
          as SessionSyncRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SessionSyncRequest() / SessionSyncRequest.new instead')
  static SessionSyncRequest create() => SessionSyncRequest._();
  static $pb.GeneratedMessage $_createMessage() => SessionSyncRequest._();
  @$core.override
  SessionSyncRequest createEmptyInstance() => SessionSyncRequest._();
  @$core.pragma('dart2js:noInline')
  static SessionSyncRequest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<SessionSyncRequest>(
          SessionSyncRequest.$_createMessage);
  static SessionSyncRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(1)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(1)
  void clearSessionId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get knownEpoch => $_getI64(1);
  @$pb.TagNumber(2)
  set knownEpoch($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasKnownEpoch() => $_has(1);
  @$pb.TagNumber(2)
  void clearKnownEpoch() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get tailSeq => $_getI64(2);
  @$pb.TagNumber(3)
  set tailSeq($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasTailSeq() => $_has(2);
  @$pb.TagNumber(3)
  void clearTailSeq() => $_clearField(3);

  /// Opaque 32-byte ChunkMeta.chunk_hash tokens cached locally (newest-first).
  @$pb.TagNumber(4)
  $pb.PbList<$core.List<$core.int>> get knownChunkHashes => $_getList(3);

  @$pb.TagNumber(5)
  $core.int get viewportItems => $_getIZ(4);
  @$pb.TagNumber(5)
  set viewportItems($core.int value) => $_setUnsignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasViewportItems() => $_has(4);
  @$pb.TagNumber(5)
  void clearViewportItems() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.bool get readOnly => $_getBF(5);
  @$pb.TagNumber(6)
  set readOnly($core.bool value) => $_setBool(5, value);
  @$pb.TagNumber(6)
  $core.bool hasReadOnly() => $_has(5);
  @$pb.TagNumber(6)
  void clearReadOnly() => $_clearField(6);
}

/// SessionSyncResponse delivers only missing chunks, tail items, and compact
/// metadata after validating the client's cached chunk IDs.
class SessionSyncResponse extends $pb.GeneratedMessage {
  factory SessionSyncResponse({
    $core.String? sessionId,
    $fixnum.Int64? epoch,
    $fixnum.Int64? headSeq,
    $core.Iterable<$core.List<$core.int>>? keptChunkHashes,
    $core.Iterable<SessionChunk>? missingChunks,
    $core.Iterable<ChatItem>? tailItems,
    $core.Iterable<ChunkMeta>? olderChunks,
    $core.bool? hasMoreBefore,
    SessionMetaSnapshot? meta,
    $core.int? serverSyncUs,
  }) {
    final result = SessionSyncResponse._();
    if (sessionId != null) result.sessionId = sessionId;
    if (epoch != null) result.epoch = epoch;
    if (headSeq != null) result.headSeq = headSeq;
    if (keptChunkHashes != null) result.keptChunkHashes.addAll(keptChunkHashes);
    if (missingChunks != null) result.missingChunks.addAll(missingChunks);
    if (tailItems != null) result.tailItems.addAll(tailItems);
    if (olderChunks != null) result.olderChunks.addAll(olderChunks);
    if (hasMoreBefore != null) result.hasMoreBefore = hasMoreBefore;
    if (meta != null) result.meta = meta;
    if (serverSyncUs != null) result.serverSyncUs = serverSyncUs;
    return result;
  }

  SessionSyncResponse._();

  factory SessionSyncResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SessionSyncResponse()..mergeFromBuffer(data, registry);
  factory SessionSyncResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SessionSyncResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SessionSyncResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SessionSyncResponse.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'sessionId')
    ..a<$fixnum.Int64>(2, _omitFieldNames ? '' : 'epoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(3, _omitFieldNames ? '' : 'headSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..p<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'keptChunkHashes', $pb.PbFieldType.PY)
    ..pPM<SessionChunk>(5, _omitFieldNames ? '' : 'missingChunks',
        subBuilder: SessionChunk.$_createMessage)
    ..pPM<ChatItem>(6, _omitFieldNames ? '' : 'tailItems',
        subBuilder: ChatItem.$_createMessage)
    ..pPM<ChunkMeta>(7, _omitFieldNames ? '' : 'olderChunks',
        subBuilder: ChunkMeta.$_createMessage)
    ..aOB(8, _omitFieldNames ? '' : 'hasMoreBefore')
    ..aOM<SessionMetaSnapshot>(9, _omitFieldNames ? '' : 'meta',
        subBuilder: SessionMetaSnapshot.$_createMessage)
    ..aI(10, _omitFieldNames ? '' : 'serverSyncUs',
        fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SessionSyncResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SessionSyncResponse copyWith(void Function(SessionSyncResponse) updates) =>
      super.copyWith((message) => updates(message as SessionSyncResponse))
          as SessionSyncResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core
      .Deprecated('Use SessionSyncResponse() / SessionSyncResponse.new instead')
  static SessionSyncResponse create() => SessionSyncResponse._();
  static $pb.GeneratedMessage $_createMessage() => SessionSyncResponse._();
  @$core.override
  SessionSyncResponse createEmptyInstance() => SessionSyncResponse._();
  @$core.pragma('dart2js:noInline')
  static SessionSyncResponse getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<SessionSyncResponse>(
          SessionSyncResponse.$_createMessage);
  static SessionSyncResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(1)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(1)
  void clearSessionId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get epoch => $_getI64(1);
  @$pb.TagNumber(2)
  set epoch($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasEpoch() => $_has(1);
  @$pb.TagNumber(2)
  void clearEpoch() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get headSeq => $_getI64(2);
  @$pb.TagNumber(3)
  set headSeq($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasHeadSeq() => $_has(2);
  @$pb.TagNumber(3)
  void clearHeadSeq() => $_clearField(3);

  @$pb.TagNumber(4)
  $pb.PbList<$core.List<$core.int>> get keptChunkHashes => $_getList(3);

  @$pb.TagNumber(5)
  $pb.PbList<SessionChunk> get missingChunks => $_getList(4);

  @$pb.TagNumber(6)
  $pb.PbList<ChatItem> get tailItems => $_getList(5);

  @$pb.TagNumber(7)
  $pb.PbList<ChunkMeta> get olderChunks => $_getList(6);

  @$pb.TagNumber(8)
  $core.bool get hasMoreBefore => $_getBF(7);
  @$pb.TagNumber(8)
  set hasMoreBefore($core.bool value) => $_setBool(7, value);
  @$pb.TagNumber(8)
  $core.bool hasHasMoreBefore() => $_has(7);
  @$pb.TagNumber(8)
  void clearHasMoreBefore() => $_clearField(8);

  @$pb.TagNumber(9)
  SessionMetaSnapshot get meta => $_getN(8);
  @$pb.TagNumber(9)
  set meta(SessionMetaSnapshot value) => $_setField(9, value);
  @$pb.TagNumber(9)
  $core.bool hasMeta() => $_has(8);
  @$pb.TagNumber(9)
  void clearMeta() => $_clearField(9);
  @$pb.TagNumber(9)
  SessionMetaSnapshot ensureMeta() => $_ensure(8);

  @$pb.TagNumber(10)
  $core.int get serverSyncUs => $_getIZ(9);
  @$pb.TagNumber(10)
  set serverSyncUs($core.int value) => $_setUnsignedInt32(9, value);
  @$pb.TagNumber(10)
  $core.bool hasServerSyncUs() => $_has(9);
  @$pb.TagNumber(10)
  void clearServerSyncUs() => $_clearField(10);
}

/// ChunkRangeRequest fetches missing immutable history chunks.
class ChunkRangeRequest extends $pb.GeneratedMessage {
  factory ChunkRangeRequest({
    $core.String? sessionId,
    $fixnum.Int64? epoch,
    $core.Iterable<$core.String>? chunkIds,
    $fixnum.Int64? beforeSeq,
    $core.int? maxChunks,
  }) {
    final result = ChunkRangeRequest._();
    if (sessionId != null) result.sessionId = sessionId;
    if (epoch != null) result.epoch = epoch;
    if (chunkIds != null) result.chunkIds.addAll(chunkIds);
    if (beforeSeq != null) result.beforeSeq = beforeSeq;
    if (maxChunks != null) result.maxChunks = maxChunks;
    return result;
  }

  ChunkRangeRequest._();

  factory ChunkRangeRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ChunkRangeRequest()..mergeFromBuffer(data, registry);
  factory ChunkRangeRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ChunkRangeRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ChunkRangeRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ChunkRangeRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'sessionId')
    ..a<$fixnum.Int64>(2, _omitFieldNames ? '' : 'epoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..pPS(3, _omitFieldNames ? '' : 'chunkIds')
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'beforeSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aI(5, _omitFieldNames ? '' : 'maxChunks', fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ChunkRangeRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ChunkRangeRequest copyWith(void Function(ChunkRangeRequest) updates) =>
      super.copyWith((message) => updates(message as ChunkRangeRequest))
          as ChunkRangeRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ChunkRangeRequest() / ChunkRangeRequest.new instead')
  static ChunkRangeRequest create() => ChunkRangeRequest._();
  static $pb.GeneratedMessage $_createMessage() => ChunkRangeRequest._();
  @$core.override
  ChunkRangeRequest createEmptyInstance() => ChunkRangeRequest._();
  @$core.pragma('dart2js:noInline')
  static ChunkRangeRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ChunkRangeRequest>(
          ChunkRangeRequest.$_createMessage);
  static ChunkRangeRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(1)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(1)
  void clearSessionId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get epoch => $_getI64(1);
  @$pb.TagNumber(2)
  set epoch($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasEpoch() => $_has(1);
  @$pb.TagNumber(2)
  void clearEpoch() => $_clearField(2);

  @$pb.TagNumber(3)
  $pb.PbList<$core.String> get chunkIds => $_getList(2);

  @$pb.TagNumber(4)
  $fixnum.Int64 get beforeSeq => $_getI64(3);
  @$pb.TagNumber(4)
  set beforeSeq($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasBeforeSeq() => $_has(3);
  @$pb.TagNumber(4)
  void clearBeforeSeq() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.int get maxChunks => $_getIZ(4);
  @$pb.TagNumber(5)
  set maxChunks($core.int value) => $_setUnsignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasMaxChunks() => $_has(4);
  @$pb.TagNumber(5)
  void clearMaxChunks() => $_clearField(5);
}

/// ChunkRangeResponse returns the requested immutable history chunks.
class ChunkRangeResponse extends $pb.GeneratedMessage {
  factory ChunkRangeResponse({
    $core.String? sessionId,
    $fixnum.Int64? epoch,
    $core.Iterable<SessionChunk>? chunks,
    $core.bool? hasMoreBefore,
  }) {
    final result = ChunkRangeResponse._();
    if (sessionId != null) result.sessionId = sessionId;
    if (epoch != null) result.epoch = epoch;
    if (chunks != null) result.chunks.addAll(chunks);
    if (hasMoreBefore != null) result.hasMoreBefore = hasMoreBefore;
    return result;
  }

  ChunkRangeResponse._();

  factory ChunkRangeResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ChunkRangeResponse()..mergeFromBuffer(data, registry);
  factory ChunkRangeResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ChunkRangeResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ChunkRangeResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ChunkRangeResponse.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'sessionId')
    ..a<$fixnum.Int64>(2, _omitFieldNames ? '' : 'epoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..pPM<SessionChunk>(3, _omitFieldNames ? '' : 'chunks',
        subBuilder: SessionChunk.$_createMessage)
    ..aOB(4, _omitFieldNames ? '' : 'hasMoreBefore')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ChunkRangeResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ChunkRangeResponse copyWith(void Function(ChunkRangeResponse) updates) =>
      super.copyWith((message) => updates(message as ChunkRangeResponse))
          as ChunkRangeResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ChunkRangeResponse() / ChunkRangeResponse.new instead')
  static ChunkRangeResponse create() => ChunkRangeResponse._();
  static $pb.GeneratedMessage $_createMessage() => ChunkRangeResponse._();
  @$core.override
  ChunkRangeResponse createEmptyInstance() => ChunkRangeResponse._();
  @$core.pragma('dart2js:noInline')
  static ChunkRangeResponse getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ChunkRangeResponse>(
          ChunkRangeResponse.$_createMessage);
  static ChunkRangeResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(1)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(1)
  void clearSessionId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get epoch => $_getI64(1);
  @$pb.TagNumber(2)
  set epoch($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasEpoch() => $_has(1);
  @$pb.TagNumber(2)
  void clearEpoch() => $_clearField(2);

  @$pb.TagNumber(3)
  $pb.PbList<SessionChunk> get chunks => $_getList(2);

  @$pb.TagNumber(4)
  $core.bool get hasMoreBefore => $_getBF(3);
  @$pb.TagNumber(4)
  set hasMoreBefore($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasHasMoreBefore() => $_has(3);
  @$pb.TagNumber(4)
  void clearHasMoreBefore() => $_clearField(4);
}

/// ItemTextDelta appends UTF-8 bytes to a specific field of a stable item_id
/// without retransmitting the entire ChatItem.
class ItemTextDelta extends $pb.GeneratedMessage {
  factory ItemTextDelta({
    $core.String? itemId,
    $fixnum.Int64? seq,
    $fixnum.Int64? prevDeltaSeq,
    $fixnum.Int64? newDeltaSeq,
    ItemPatchField? field_5,
    $core.List<$core.int>? appendUtf8,
  }) {
    final result = ItemTextDelta._();
    if (itemId != null) result.itemId = itemId;
    if (seq != null) result.seq = seq;
    if (prevDeltaSeq != null) result.prevDeltaSeq = prevDeltaSeq;
    if (newDeltaSeq != null) result.newDeltaSeq = newDeltaSeq;
    if (field_5 != null) result.field_5 = field_5;
    if (appendUtf8 != null) result.appendUtf8 = appendUtf8;
    return result;
  }

  ItemTextDelta._();

  factory ItemTextDelta.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ItemTextDelta()..mergeFromBuffer(data, registry);
  factory ItemTextDelta.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ItemTextDelta()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ItemTextDelta',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ItemTextDelta.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'itemId')
    ..a<$fixnum.Int64>(2, _omitFieldNames ? '' : 'seq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        3, _omitFieldNames ? '' : 'prevDeltaSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'newDeltaSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aE<ItemPatchField>(5, _omitFieldNames ? '' : 'field',
        enumValues: ItemPatchField.values)
    ..a<$core.List<$core.int>>(
        6, _omitFieldNames ? '' : 'appendUtf8', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ItemTextDelta clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ItemTextDelta copyWith(void Function(ItemTextDelta) updates) =>
      super.copyWith((message) => updates(message as ItemTextDelta))
          as ItemTextDelta;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ItemTextDelta() / ItemTextDelta.new instead')
  static ItemTextDelta create() => ItemTextDelta._();
  static $pb.GeneratedMessage $_createMessage() => ItemTextDelta._();
  @$core.override
  ItemTextDelta createEmptyInstance() => ItemTextDelta._();
  @$core.pragma('dart2js:noInline')
  static ItemTextDelta getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ItemTextDelta>(
          ItemTextDelta.$_createMessage);
  static ItemTextDelta? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get itemId => $_getSZ(0);
  @$pb.TagNumber(1)
  set itemId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasItemId() => $_has(0);
  @$pb.TagNumber(1)
  void clearItemId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get seq => $_getI64(1);
  @$pb.TagNumber(2)
  set seq($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasSeq() => $_has(1);
  @$pb.TagNumber(2)
  void clearSeq() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get prevDeltaSeq => $_getI64(2);
  @$pb.TagNumber(3)
  set prevDeltaSeq($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasPrevDeltaSeq() => $_has(2);
  @$pb.TagNumber(3)
  void clearPrevDeltaSeq() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get newDeltaSeq => $_getI64(3);
  @$pb.TagNumber(4)
  set newDeltaSeq($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasNewDeltaSeq() => $_has(3);
  @$pb.TagNumber(4)
  void clearNewDeltaSeq() => $_clearField(4);

  @$pb.TagNumber(5)
  ItemPatchField get field_5 => $_getN(4);
  @$pb.TagNumber(5)
  set field_5(ItemPatchField value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasField_5() => $_has(4);
  @$pb.TagNumber(5)
  void clearField_5() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.List<$core.int> get appendUtf8 => $_getN(5);
  @$pb.TagNumber(6)
  set appendUtf8($core.List<$core.int> value) => $_setBytes(5, value);
  @$pb.TagNumber(6)
  $core.bool hasAppendUtf8() => $_has(5);
  @$pb.TagNumber(6)
  void clearAppendUtf8() => $_clearField(6);
}

/// ItemPatch updates or replaces a finalized/mutated item using stable item_id.
class ItemPatch extends $pb.GeneratedMessage {
  factory ItemPatch({
    ChatItem? item,
    $fixnum.Int64? prevDeltaSeq,
  }) {
    final result = ItemPatch._();
    if (item != null) result.item = item;
    if (prevDeltaSeq != null) result.prevDeltaSeq = prevDeltaSeq;
    return result;
  }

  ItemPatch._();

  factory ItemPatch.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ItemPatch()..mergeFromBuffer(data, registry);
  factory ItemPatch.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ItemPatch()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ItemPatch',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: ItemPatch.$_createMessage)
    ..aOM<ChatItem>(1, _omitFieldNames ? '' : 'item',
        subBuilder: ChatItem.$_createMessage)
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'prevDeltaSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ItemPatch clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ItemPatch copyWith(void Function(ItemPatch) updates) =>
      super.copyWith((message) => updates(message as ItemPatch)) as ItemPatch;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ItemPatch() / ItemPatch.new instead')
  static ItemPatch create() => ItemPatch._();
  static $pb.GeneratedMessage $_createMessage() => ItemPatch._();
  @$core.override
  ItemPatch createEmptyInstance() => ItemPatch._();
  @$core.pragma('dart2js:noInline')
  static ItemPatch getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ItemPatch>(ItemPatch.$_createMessage);
  static ItemPatch? _defaultInstance;

  @$pb.TagNumber(1)
  ChatItem get item => $_getN(0);
  @$pb.TagNumber(1)
  set item(ChatItem value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasItem() => $_has(0);
  @$pb.TagNumber(1)
  void clearItem() => $_clearField(1);
  @$pb.TagNumber(1)
  ChatItem ensureItem() => $_ensure(0);

  @$pb.TagNumber(2)
  $fixnum.Int64 get prevDeltaSeq => $_getI64(1);
  @$pb.TagNumber(2)
  set prevDeltaSeq($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasPrevDeltaSeq() => $_has(1);
  @$pb.TagNumber(2)
  void clearPrevDeltaSeq() => $_clearField(2);
}

/// TruncateEvent removes tail items after a rewind/edit while keeping all
/// preceding immutable chunks intact.
class TruncateEvent extends $pb.GeneratedMessage {
  factory TruncateEvent({
    $core.String? afterTurnId,
    $fixnum.Int64? newHeadSeq,
    $core.Iterable<$core.String>? removedItemIds,
  }) {
    final result = TruncateEvent._();
    if (afterTurnId != null) result.afterTurnId = afterTurnId;
    if (newHeadSeq != null) result.newHeadSeq = newHeadSeq;
    if (removedItemIds != null) result.removedItemIds.addAll(removedItemIds);
    return result;
  }

  TruncateEvent._();

  factory TruncateEvent.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      TruncateEvent()..mergeFromBuffer(data, registry);
  factory TruncateEvent.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      TruncateEvent()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'TruncateEvent',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: TruncateEvent.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'afterTurnId')
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'newHeadSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..pPS(3, _omitFieldNames ? '' : 'removedItemIds')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  TruncateEvent clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  TruncateEvent copyWith(void Function(TruncateEvent) updates) =>
      super.copyWith((message) => updates(message as TruncateEvent))
          as TruncateEvent;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use TruncateEvent() / TruncateEvent.new instead')
  static TruncateEvent create() => TruncateEvent._();
  static $pb.GeneratedMessage $_createMessage() => TruncateEvent._();
  @$core.override
  TruncateEvent createEmptyInstance() => TruncateEvent._();
  @$core.pragma('dart2js:noInline')
  static TruncateEvent getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<TruncateEvent>(
          TruncateEvent.$_createMessage);
  static TruncateEvent? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get afterTurnId => $_getSZ(0);
  @$pb.TagNumber(1)
  set afterTurnId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasAfterTurnId() => $_has(0);
  @$pb.TagNumber(1)
  void clearAfterTurnId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get newHeadSeq => $_getI64(1);
  @$pb.TagNumber(2)
  set newHeadSeq($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasNewHeadSeq() => $_has(1);
  @$pb.TagNumber(2)
  void clearNewHeadSeq() => $_clearField(2);

  @$pb.TagNumber(3)
  $pb.PbList<$core.String> get removedItemIds => $_getList(2);
}

enum SessionEvent_Event {
  itemAppend,
  itemTextDelta,
  itemPatch,
  chunkSealed,
  truncate,
  metaUpdate,
  readWatermark,
  interactionUpdated,
  notSet
}

/// SessionEvent is delivered on STREAM_KIND_PUSH (HIGH -> +50) for subscribed
/// sessions.
class SessionEvent extends $pb.GeneratedMessage {
  factory SessionEvent({
    $core.String? sessionId,
    $fixnum.Int64? epoch,
    $fixnum.Int64? eventSeq,
    $fixnum.Int64? tsMs,
    ChatItem? itemAppend,
    ItemTextDelta? itemTextDelta,
    ItemPatch? itemPatch,
    ChunkMeta? chunkSealed,
    TruncateEvent? truncate,
    SessionMetaSnapshot? metaUpdate,
    $1.ReadWatermarkUpdate? readWatermark,
    InteractionBody? interactionUpdated,
  }) {
    final result = SessionEvent._();
    if (sessionId != null) result.sessionId = sessionId;
    if (epoch != null) result.epoch = epoch;
    if (eventSeq != null) result.eventSeq = eventSeq;
    if (tsMs != null) result.tsMs = tsMs;
    if (itemAppend != null) result.itemAppend = itemAppend;
    if (itemTextDelta != null) result.itemTextDelta = itemTextDelta;
    if (itemPatch != null) result.itemPatch = itemPatch;
    if (chunkSealed != null) result.chunkSealed = chunkSealed;
    if (truncate != null) result.truncate = truncate;
    if (metaUpdate != null) result.metaUpdate = metaUpdate;
    if (readWatermark != null) result.readWatermark = readWatermark;
    if (interactionUpdated != null)
      result.interactionUpdated = interactionUpdated;
    return result;
  }

  SessionEvent._();

  factory SessionEvent.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SessionEvent()..mergeFromBuffer(data, registry);
  factory SessionEvent.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SessionEvent()..mergeFromJson(json, registry);

  static const $core.Map<$core.int, SessionEvent_Event>
      _SessionEvent_EventByTag = {
    10: SessionEvent_Event.itemAppend,
    11: SessionEvent_Event.itemTextDelta,
    12: SessionEvent_Event.itemPatch,
    13: SessionEvent_Event.chunkSealed,
    14: SessionEvent_Event.truncate,
    15: SessionEvent_Event.metaUpdate,
    16: SessionEvent_Event.readWatermark,
    17: SessionEvent_Event.interactionUpdated,
    0: SessionEvent_Event.notSet
  };
  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SessionEvent',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SessionEvent.$_createMessage)
    ..oo(0, [10, 11, 12, 13, 14, 15, 16, 17])
    ..aOS(1, _omitFieldNames ? '' : 'sessionId')
    ..a<$fixnum.Int64>(2, _omitFieldNames ? '' : 'epoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        3, _omitFieldNames ? '' : 'eventSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aInt64(4, _omitFieldNames ? '' : 'tsMs')
    ..aOM<ChatItem>(10, _omitFieldNames ? '' : 'itemAppend',
        subBuilder: ChatItem.$_createMessage)
    ..aOM<ItemTextDelta>(11, _omitFieldNames ? '' : 'itemTextDelta',
        subBuilder: ItemTextDelta.$_createMessage)
    ..aOM<ItemPatch>(12, _omitFieldNames ? '' : 'itemPatch',
        subBuilder: ItemPatch.$_createMessage)
    ..aOM<ChunkMeta>(13, _omitFieldNames ? '' : 'chunkSealed',
        subBuilder: ChunkMeta.$_createMessage)
    ..aOM<TruncateEvent>(14, _omitFieldNames ? '' : 'truncate',
        subBuilder: TruncateEvent.$_createMessage)
    ..aOM<SessionMetaSnapshot>(15, _omitFieldNames ? '' : 'metaUpdate',
        subBuilder: SessionMetaSnapshot.$_createMessage)
    ..aOM<$1.ReadWatermarkUpdate>(16, _omitFieldNames ? '' : 'readWatermark',
        subBuilder: $1.ReadWatermarkUpdate.$_createMessage)
    ..aOM<InteractionBody>(17, _omitFieldNames ? '' : 'interactionUpdated',
        subBuilder: InteractionBody.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SessionEvent clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SessionEvent copyWith(void Function(SessionEvent) updates) =>
      super.copyWith((message) => updates(message as SessionEvent))
          as SessionEvent;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SessionEvent() / SessionEvent.new instead')
  static SessionEvent create() => SessionEvent._();
  static $pb.GeneratedMessage $_createMessage() => SessionEvent._();
  @$core.override
  SessionEvent createEmptyInstance() => SessionEvent._();
  @$core.pragma('dart2js:noInline')
  static SessionEvent getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<SessionEvent>(
          SessionEvent.$_createMessage);
  static SessionEvent? _defaultInstance;

  @$pb.TagNumber(10)
  @$pb.TagNumber(11)
  @$pb.TagNumber(12)
  @$pb.TagNumber(13)
  @$pb.TagNumber(14)
  @$pb.TagNumber(15)
  @$pb.TagNumber(16)
  @$pb.TagNumber(17)
  SessionEvent_Event whichEvent() => _SessionEvent_EventByTag[$_whichOneof(0)]!;
  @$pb.TagNumber(10)
  @$pb.TagNumber(11)
  @$pb.TagNumber(12)
  @$pb.TagNumber(13)
  @$pb.TagNumber(14)
  @$pb.TagNumber(15)
  @$pb.TagNumber(16)
  @$pb.TagNumber(17)
  void clearEvent() => $_clearField($_whichOneof(0));

  @$pb.TagNumber(1)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(1)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(1)
  void clearSessionId() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get epoch => $_getI64(1);
  @$pb.TagNumber(2)
  set epoch($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasEpoch() => $_has(1);
  @$pb.TagNumber(2)
  void clearEpoch() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get eventSeq => $_getI64(2);
  @$pb.TagNumber(3)
  set eventSeq($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasEventSeq() => $_has(2);
  @$pb.TagNumber(3)
  void clearEventSeq() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get tsMs => $_getI64(3);
  @$pb.TagNumber(4)
  set tsMs($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasTsMs() => $_has(3);
  @$pb.TagNumber(4)
  void clearTsMs() => $_clearField(4);

  @$pb.TagNumber(10)
  ChatItem get itemAppend => $_getN(4);
  @$pb.TagNumber(10)
  set itemAppend(ChatItem value) => $_setField(10, value);
  @$pb.TagNumber(10)
  $core.bool hasItemAppend() => $_has(4);
  @$pb.TagNumber(10)
  void clearItemAppend() => $_clearField(10);
  @$pb.TagNumber(10)
  ChatItem ensureItemAppend() => $_ensure(4);

  @$pb.TagNumber(11)
  ItemTextDelta get itemTextDelta => $_getN(5);
  @$pb.TagNumber(11)
  set itemTextDelta(ItemTextDelta value) => $_setField(11, value);
  @$pb.TagNumber(11)
  $core.bool hasItemTextDelta() => $_has(5);
  @$pb.TagNumber(11)
  void clearItemTextDelta() => $_clearField(11);
  @$pb.TagNumber(11)
  ItemTextDelta ensureItemTextDelta() => $_ensure(5);

  @$pb.TagNumber(12)
  ItemPatch get itemPatch => $_getN(6);
  @$pb.TagNumber(12)
  set itemPatch(ItemPatch value) => $_setField(12, value);
  @$pb.TagNumber(12)
  $core.bool hasItemPatch() => $_has(6);
  @$pb.TagNumber(12)
  void clearItemPatch() => $_clearField(12);
  @$pb.TagNumber(12)
  ItemPatch ensureItemPatch() => $_ensure(6);

  @$pb.TagNumber(13)
  ChunkMeta get chunkSealed => $_getN(7);
  @$pb.TagNumber(13)
  set chunkSealed(ChunkMeta value) => $_setField(13, value);
  @$pb.TagNumber(13)
  $core.bool hasChunkSealed() => $_has(7);
  @$pb.TagNumber(13)
  void clearChunkSealed() => $_clearField(13);
  @$pb.TagNumber(13)
  ChunkMeta ensureChunkSealed() => $_ensure(7);

  @$pb.TagNumber(14)
  TruncateEvent get truncate => $_getN(8);
  @$pb.TagNumber(14)
  set truncate(TruncateEvent value) => $_setField(14, value);
  @$pb.TagNumber(14)
  $core.bool hasTruncate() => $_has(8);
  @$pb.TagNumber(14)
  void clearTruncate() => $_clearField(14);
  @$pb.TagNumber(14)
  TruncateEvent ensureTruncate() => $_ensure(8);

  @$pb.TagNumber(15)
  SessionMetaSnapshot get metaUpdate => $_getN(9);
  @$pb.TagNumber(15)
  set metaUpdate(SessionMetaSnapshot value) => $_setField(15, value);
  @$pb.TagNumber(15)
  $core.bool hasMetaUpdate() => $_has(9);
  @$pb.TagNumber(15)
  void clearMetaUpdate() => $_clearField(15);
  @$pb.TagNumber(15)
  SessionMetaSnapshot ensureMetaUpdate() => $_ensure(9);

  @$pb.TagNumber(16)
  $1.ReadWatermarkUpdate get readWatermark => $_getN(10);
  @$pb.TagNumber(16)
  set readWatermark($1.ReadWatermarkUpdate value) => $_setField(16, value);
  @$pb.TagNumber(16)
  $core.bool hasReadWatermark() => $_has(10);
  @$pb.TagNumber(16)
  void clearReadWatermark() => $_clearField(16);
  @$pb.TagNumber(16)
  $1.ReadWatermarkUpdate ensureReadWatermark() => $_ensure(10);

  @$pb.TagNumber(17)
  InteractionBody get interactionUpdated => $_getN(11);
  @$pb.TagNumber(17)
  set interactionUpdated(InteractionBody value) => $_setField(17, value);
  @$pb.TagNumber(17)
  $core.bool hasInteractionUpdated() => $_has(11);
  @$pb.TagNumber(17)
  void clearInteractionUpdated() => $_clearField(17);
  @$pb.TagNumber(17)
  InteractionBody ensureInteractionUpdated() => $_ensure(11);
}

/// SendMessageRequest submits a prompt to a session.
/// Idempotency key is carried exclusively in FrameEnvelope.client_op_id.
class SendMessageRequest extends $pb.GeneratedMessage {
  factory SendMessageRequest({
    $core.String? sessionId,
    $core.String? projectId,
    $core.String? text,
    $core.Iterable<$0.BlobRef>? images,
    $core.Iterable<$0.BlobRef>? attachments,
    $core.String? modelId,
    $core.String? modeId,
    $core.String? permissionMode,
    $core.String? botId,
  }) {
    final result = SendMessageRequest._();
    if (sessionId != null) result.sessionId = sessionId;
    if (projectId != null) result.projectId = projectId;
    if (text != null) result.text = text;
    if (images != null) result.images.addAll(images);
    if (attachments != null) result.attachments.addAll(attachments);
    if (modelId != null) result.modelId = modelId;
    if (modeId != null) result.modeId = modeId;
    if (permissionMode != null) result.permissionMode = permissionMode;
    if (botId != null) result.botId = botId;
    return result;
  }

  SendMessageRequest._();

  factory SendMessageRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SendMessageRequest()..mergeFromBuffer(data, registry);
  factory SendMessageRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SendMessageRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SendMessageRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SendMessageRequest.$_createMessage)
    ..aOS(2, _omitFieldNames ? '' : 'sessionId')
    ..aOS(3, _omitFieldNames ? '' : 'projectId')
    ..aOS(4, _omitFieldNames ? '' : 'text')
    ..pPM<$0.BlobRef>(5, _omitFieldNames ? '' : 'images',
        subBuilder: $0.BlobRef.$_createMessage)
    ..pPM<$0.BlobRef>(6, _omitFieldNames ? '' : 'attachments',
        subBuilder: $0.BlobRef.$_createMessage)
    ..aOS(7, _omitFieldNames ? '' : 'modelId')
    ..aOS(8, _omitFieldNames ? '' : 'modeId')
    ..aOS(9, _omitFieldNames ? '' : 'permissionMode')
    ..aOS(10, _omitFieldNames ? '' : 'botId')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SendMessageRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SendMessageRequest copyWith(void Function(SendMessageRequest) updates) =>
      super.copyWith((message) => updates(message as SendMessageRequest))
          as SendMessageRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SendMessageRequest() / SendMessageRequest.new instead')
  static SendMessageRequest create() => SendMessageRequest._();
  static $pb.GeneratedMessage $_createMessage() => SendMessageRequest._();
  @$core.override
  SendMessageRequest createEmptyInstance() => SendMessageRequest._();
  @$core.pragma('dart2js:noInline')
  static SendMessageRequest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<SendMessageRequest>(
          SendMessageRequest.$_createMessage);
  static SendMessageRequest? _defaultInstance;

  @$pb.TagNumber(2)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(2)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(2)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(2)
  void clearSessionId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get projectId => $_getSZ(1);
  @$pb.TagNumber(3)
  set projectId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(3)
  $core.bool hasProjectId() => $_has(1);
  @$pb.TagNumber(3)
  void clearProjectId() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get text => $_getSZ(2);
  @$pb.TagNumber(4)
  set text($core.String value) => $_setString(2, value);
  @$pb.TagNumber(4)
  $core.bool hasText() => $_has(2);
  @$pb.TagNumber(4)
  void clearText() => $_clearField(4);

  @$pb.TagNumber(5)
  $pb.PbList<$0.BlobRef> get images => $_getList(3);

  @$pb.TagNumber(6)
  $pb.PbList<$0.BlobRef> get attachments => $_getList(4);

  @$pb.TagNumber(7)
  $core.String get modelId => $_getSZ(5);
  @$pb.TagNumber(7)
  set modelId($core.String value) => $_setString(5, value);
  @$pb.TagNumber(7)
  $core.bool hasModelId() => $_has(5);
  @$pb.TagNumber(7)
  void clearModelId() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.String get modeId => $_getSZ(6);
  @$pb.TagNumber(8)
  set modeId($core.String value) => $_setString(6, value);
  @$pb.TagNumber(8)
  $core.bool hasModeId() => $_has(6);
  @$pb.TagNumber(8)
  void clearModeId() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.String get permissionMode => $_getSZ(7);
  @$pb.TagNumber(9)
  set permissionMode($core.String value) => $_setString(7, value);
  @$pb.TagNumber(9)
  $core.bool hasPermissionMode() => $_has(7);
  @$pb.TagNumber(9)
  void clearPermissionMode() => $_clearField(9);

  @$pb.TagNumber(10)
  $core.String get botId => $_getSZ(8);
  @$pb.TagNumber(10)
  set botId($core.String value) => $_setString(8, value);
  @$pb.TagNumber(10)
  $core.bool hasBotId() => $_has(8);
  @$pb.TagNumber(10)
  void clearBotId() => $_clearField(10);
}

/// EnqueueMessageRequest atomically enqueues a message (optionally held).
/// Idempotency key is carried exclusively in FrameEnvelope.client_op_id.
class EnqueueMessageRequest extends $pb.GeneratedMessage {
  factory EnqueueMessageRequest({
    $core.String? sessionId,
    $core.String? text,
    $core.Iterable<$0.BlobRef>? images,
    $core.bool? held,
    $core.int? targetIndex,
  }) {
    final result = EnqueueMessageRequest._();
    if (sessionId != null) result.sessionId = sessionId;
    if (text != null) result.text = text;
    if (images != null) result.images.addAll(images);
    if (held != null) result.held = held;
    if (targetIndex != null) result.targetIndex = targetIndex;
    return result;
  }

  EnqueueMessageRequest._();

  factory EnqueueMessageRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      EnqueueMessageRequest()..mergeFromBuffer(data, registry);
  factory EnqueueMessageRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      EnqueueMessageRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'EnqueueMessageRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: EnqueueMessageRequest.$_createMessage)
    ..aOS(2, _omitFieldNames ? '' : 'sessionId')
    ..aOS(3, _omitFieldNames ? '' : 'text')
    ..pPM<$0.BlobRef>(4, _omitFieldNames ? '' : 'images',
        subBuilder: $0.BlobRef.$_createMessage)
    ..aOB(5, _omitFieldNames ? '' : 'held')
    ..aI(6, _omitFieldNames ? '' : 'targetIndex',
        fieldType: $pb.PbFieldType.OU3)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  EnqueueMessageRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  EnqueueMessageRequest copyWith(
          void Function(EnqueueMessageRequest) updates) =>
      super.copyWith((message) => updates(message as EnqueueMessageRequest))
          as EnqueueMessageRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use EnqueueMessageRequest() / EnqueueMessageRequest.new instead')
  static EnqueueMessageRequest create() => EnqueueMessageRequest._();
  static $pb.GeneratedMessage $_createMessage() => EnqueueMessageRequest._();
  @$core.override
  EnqueueMessageRequest createEmptyInstance() => EnqueueMessageRequest._();
  @$core.pragma('dart2js:noInline')
  static EnqueueMessageRequest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<EnqueueMessageRequest>(
          EnqueueMessageRequest.$_createMessage);
  static EnqueueMessageRequest? _defaultInstance;

  @$pb.TagNumber(2)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(2)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(2)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(2)
  void clearSessionId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get text => $_getSZ(1);
  @$pb.TagNumber(3)
  set text($core.String value) => $_setString(1, value);
  @$pb.TagNumber(3)
  $core.bool hasText() => $_has(1);
  @$pb.TagNumber(3)
  void clearText() => $_clearField(3);

  @$pb.TagNumber(4)
  $pb.PbList<$0.BlobRef> get images => $_getList(2);

  @$pb.TagNumber(5)
  $core.bool get held => $_getBF(3);
  @$pb.TagNumber(5)
  set held($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(5)
  $core.bool hasHeld() => $_has(3);
  @$pb.TagNumber(5)
  void clearHeld() => $_clearField(5);

  /// Unset = append at end of queue; 0 = insert at head; k = insert at index k.
  @$pb.TagNumber(6)
  $core.int get targetIndex => $_getIZ(4);
  @$pb.TagNumber(6)
  set targetIndex($core.int value) => $_setUnsignedInt32(4, value);
  @$pb.TagNumber(6)
  $core.bool hasTargetIndex() => $_has(4);
  @$pb.TagNumber(6)
  void clearTargetIndex() => $_clearField(6);
}

/// QueueMutation atomically reorders, updates hold state, or removes a queued
/// item using optimistic expected_rev CAS (#520).
/// Idempotency key is carried exclusively in FrameEnvelope.client_op_id.
class QueueMutation extends $pb.GeneratedMessage {
  factory QueueMutation({
    $core.String? sessionId,
    $core.String? queueId,
    QueueMutation_Action? action,
    $core.int? targetIndex,
    $core.bool? held,
    $fixnum.Int64? expectedRev,
  }) {
    final result = QueueMutation._();
    if (sessionId != null) result.sessionId = sessionId;
    if (queueId != null) result.queueId = queueId;
    if (action != null) result.action = action;
    if (targetIndex != null) result.targetIndex = targetIndex;
    if (held != null) result.held = held;
    if (expectedRev != null) result.expectedRev = expectedRev;
    return result;
  }

  QueueMutation._();

  factory QueueMutation.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      QueueMutation()..mergeFromBuffer(data, registry);
  factory QueueMutation.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      QueueMutation()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'QueueMutation',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: QueueMutation.$_createMessage)
    ..aOS(2, _omitFieldNames ? '' : 'sessionId')
    ..aOS(3, _omitFieldNames ? '' : 'queueId')
    ..aE<QueueMutation_Action>(4, _omitFieldNames ? '' : 'action',
        enumValues: QueueMutation_Action.values)
    ..aI(5, _omitFieldNames ? '' : 'targetIndex',
        fieldType: $pb.PbFieldType.OU3)
    ..aOB(6, _omitFieldNames ? '' : 'held')
    ..a<$fixnum.Int64>(
        7, _omitFieldNames ? '' : 'expectedRev', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  QueueMutation clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  QueueMutation copyWith(void Function(QueueMutation) updates) =>
      super.copyWith((message) => updates(message as QueueMutation))
          as QueueMutation;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use QueueMutation() / QueueMutation.new instead')
  static QueueMutation create() => QueueMutation._();
  static $pb.GeneratedMessage $_createMessage() => QueueMutation._();
  @$core.override
  QueueMutation createEmptyInstance() => QueueMutation._();
  @$core.pragma('dart2js:noInline')
  static QueueMutation getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<QueueMutation>(
          QueueMutation.$_createMessage);
  static QueueMutation? _defaultInstance;

  @$pb.TagNumber(2)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(2)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(2)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(2)
  void clearSessionId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get queueId => $_getSZ(1);
  @$pb.TagNumber(3)
  set queueId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(3)
  $core.bool hasQueueId() => $_has(1);
  @$pb.TagNumber(3)
  void clearQueueId() => $_clearField(3);

  @$pb.TagNumber(4)
  QueueMutation_Action get action => $_getN(2);
  @$pb.TagNumber(4)
  set action(QueueMutation_Action value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasAction() => $_has(2);
  @$pb.TagNumber(4)
  void clearAction() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.int get targetIndex => $_getIZ(3);
  @$pb.TagNumber(5)
  set targetIndex($core.int value) => $_setUnsignedInt32(3, value);
  @$pb.TagNumber(5)
  $core.bool hasTargetIndex() => $_has(3);
  @$pb.TagNumber(5)
  void clearTargetIndex() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.bool get held => $_getBF(4);
  @$pb.TagNumber(6)
  set held($core.bool value) => $_setBool(4, value);
  @$pb.TagNumber(6)
  $core.bool hasHeld() => $_has(4);
  @$pb.TagNumber(6)
  void clearHeld() => $_clearField(6);

  @$pb.TagNumber(7)
  $fixnum.Int64 get expectedRev => $_getI64(5);
  @$pb.TagNumber(7)
  set expectedRev($fixnum.Int64 value) => $_setInt64(5, value);
  @$pb.TagNumber(7)
  $core.bool hasExpectedRev() => $_has(5);
  @$pb.TagNumber(7)
  void clearExpectedRev() => $_clearField(7);
}

/// InteractionAnswerRequest resolves a pending approval/question card.
/// Host enforces First-Writer-Wins (#520).
/// Idempotency key is carried exclusively in FrameEnvelope.client_op_id.
class InteractionAnswerRequest extends $pb.GeneratedMessage {
  factory InteractionAnswerRequest({
    $core.String? sessionId,
    $core.String? interactionId,
    $core.String? chosenOptionId,
    $core.String? freeformText,
    $core.bool? approved,
  }) {
    final result = InteractionAnswerRequest._();
    if (sessionId != null) result.sessionId = sessionId;
    if (interactionId != null) result.interactionId = interactionId;
    if (chosenOptionId != null) result.chosenOptionId = chosenOptionId;
    if (freeformText != null) result.freeformText = freeformText;
    if (approved != null) result.approved = approved;
    return result;
  }

  InteractionAnswerRequest._();

  factory InteractionAnswerRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      InteractionAnswerRequest()..mergeFromBuffer(data, registry);
  factory InteractionAnswerRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      InteractionAnswerRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'InteractionAnswerRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: InteractionAnswerRequest.$_createMessage)
    ..aOS(2, _omitFieldNames ? '' : 'sessionId')
    ..aOS(3, _omitFieldNames ? '' : 'interactionId')
    ..aOS(4, _omitFieldNames ? '' : 'chosenOptionId')
    ..aOS(5, _omitFieldNames ? '' : 'freeformText')
    ..aOB(6, _omitFieldNames ? '' : 'approved')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  InteractionAnswerRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  InteractionAnswerRequest copyWith(
          void Function(InteractionAnswerRequest) updates) =>
      super.copyWith((message) => updates(message as InteractionAnswerRequest))
          as InteractionAnswerRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use InteractionAnswerRequest() / InteractionAnswerRequest.new instead')
  static InteractionAnswerRequest create() => InteractionAnswerRequest._();
  static $pb.GeneratedMessage $_createMessage() => InteractionAnswerRequest._();
  @$core.override
  InteractionAnswerRequest createEmptyInstance() =>
      InteractionAnswerRequest._();
  @$core.pragma('dart2js:noInline')
  static InteractionAnswerRequest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<InteractionAnswerRequest>(
          InteractionAnswerRequest.$_createMessage);
  static InteractionAnswerRequest? _defaultInstance;

  @$pb.TagNumber(2)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(2)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(2)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(2)
  void clearSessionId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get interactionId => $_getSZ(1);
  @$pb.TagNumber(3)
  set interactionId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(3)
  $core.bool hasInteractionId() => $_has(1);
  @$pb.TagNumber(3)
  void clearInteractionId() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get chosenOptionId => $_getSZ(2);
  @$pb.TagNumber(4)
  set chosenOptionId($core.String value) => $_setString(2, value);
  @$pb.TagNumber(4)
  $core.bool hasChosenOptionId() => $_has(2);
  @$pb.TagNumber(4)
  void clearChosenOptionId() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get freeformText => $_getSZ(3);
  @$pb.TagNumber(5)
  set freeformText($core.String value) => $_setString(3, value);
  @$pb.TagNumber(5)
  $core.bool hasFreeformText() => $_has(3);
  @$pb.TagNumber(5)
  void clearFreeformText() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.bool get approved => $_getBF(4);
  @$pb.TagNumber(6)
  set approved($core.bool value) => $_setBool(4, value);
  @$pb.TagNumber(6)
  $core.bool hasApproved() => $_has(4);
  @$pb.TagNumber(6)
  void clearApproved() => $_clearField(6);
}

/// InteractionResolution reports the authoritative outcome of an approval.
class InteractionResolution extends $pb.GeneratedMessage {
  factory InteractionResolution({
    $core.String? interactionId,
    InteractionStatus? status,
    $core.bool? wonRace,
    $core.List<$core.int>? resolvedByDeviceId,
    $core.String? chosenOptionId,
    $fixnum.Int64? resolvedAtMs,
  }) {
    final result = InteractionResolution._();
    if (interactionId != null) result.interactionId = interactionId;
    if (status != null) result.status = status;
    if (wonRace != null) result.wonRace = wonRace;
    if (resolvedByDeviceId != null)
      result.resolvedByDeviceId = resolvedByDeviceId;
    if (chosenOptionId != null) result.chosenOptionId = chosenOptionId;
    if (resolvedAtMs != null) result.resolvedAtMs = resolvedAtMs;
    return result;
  }

  InteractionResolution._();

  factory InteractionResolution.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      InteractionResolution()..mergeFromBuffer(data, registry);
  factory InteractionResolution.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      InteractionResolution()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'InteractionResolution',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: InteractionResolution.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'interactionId')
    ..aE<InteractionStatus>(2, _omitFieldNames ? '' : 'status',
        enumValues: InteractionStatus.values)
    ..aOB(3, _omitFieldNames ? '' : 'wonRace')
    ..a<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'resolvedByDeviceId', $pb.PbFieldType.OY)
    ..aOS(5, _omitFieldNames ? '' : 'chosenOptionId')
    ..aInt64(6, _omitFieldNames ? '' : 'resolvedAtMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  InteractionResolution clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  InteractionResolution copyWith(
          void Function(InteractionResolution) updates) =>
      super.copyWith((message) => updates(message as InteractionResolution))
          as InteractionResolution;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use InteractionResolution() / InteractionResolution.new instead')
  static InteractionResolution create() => InteractionResolution._();
  static $pb.GeneratedMessage $_createMessage() => InteractionResolution._();
  @$core.override
  InteractionResolution createEmptyInstance() => InteractionResolution._();
  @$core.pragma('dart2js:noInline')
  static InteractionResolution getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<InteractionResolution>(
          InteractionResolution.$_createMessage);
  static InteractionResolution? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get interactionId => $_getSZ(0);
  @$pb.TagNumber(1)
  set interactionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasInteractionId() => $_has(0);
  @$pb.TagNumber(1)
  void clearInteractionId() => $_clearField(1);

  @$pb.TagNumber(2)
  InteractionStatus get status => $_getN(1);
  @$pb.TagNumber(2)
  set status(InteractionStatus value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasStatus() => $_has(1);
  @$pb.TagNumber(2)
  void clearStatus() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.bool get wonRace => $_getBF(2);
  @$pb.TagNumber(3)
  set wonRace($core.bool value) => $_setBool(2, value);
  @$pb.TagNumber(3)
  $core.bool hasWonRace() => $_has(2);
  @$pb.TagNumber(3)
  void clearWonRace() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.List<$core.int> get resolvedByDeviceId => $_getN(3);
  @$pb.TagNumber(4)
  set resolvedByDeviceId($core.List<$core.int> value) => $_setBytes(3, value);
  @$pb.TagNumber(4)
  $core.bool hasResolvedByDeviceId() => $_has(3);
  @$pb.TagNumber(4)
  void clearResolvedByDeviceId() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get chosenOptionId => $_getSZ(4);
  @$pb.TagNumber(5)
  set chosenOptionId($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasChosenOptionId() => $_has(4);
  @$pb.TagNumber(5)
  void clearChosenOptionId() => $_clearField(5);

  @$pb.TagNumber(6)
  $fixnum.Int64 get resolvedAtMs => $_getI64(5);
  @$pb.TagNumber(6)
  set resolvedAtMs($fixnum.Int64 value) => $_setInt64(5, value);
  @$pb.TagNumber(6)
  $core.bool hasResolvedAtMs() => $_has(5);
  @$pb.TagNumber(6)
  void clearResolvedAtMs() => $_clearField(6);
}

/// SendGroupMessageRequest sends an idempotent message to a bot group chat.
/// Idempotency key is carried exclusively in FrameEnvelope.client_op_id.
class SendGroupMessageRequest extends $pb.GeneratedMessage {
  factory SendGroupMessageRequest({
    $core.String? groupId,
    $core.String? text,
    $core.Iterable<$0.BlobRef>? images,
    $fixnum.Int64? refSeq,
  }) {
    final result = SendGroupMessageRequest._();
    if (groupId != null) result.groupId = groupId;
    if (text != null) result.text = text;
    if (images != null) result.images.addAll(images);
    if (refSeq != null) result.refSeq = refSeq;
    return result;
  }

  SendGroupMessageRequest._();

  factory SendGroupMessageRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SendGroupMessageRequest()..mergeFromBuffer(data, registry);
  factory SendGroupMessageRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SendGroupMessageRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SendGroupMessageRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SendGroupMessageRequest.$_createMessage)
    ..aOS(2, _omitFieldNames ? '' : 'groupId')
    ..aOS(3, _omitFieldNames ? '' : 'text')
    ..pPM<$0.BlobRef>(4, _omitFieldNames ? '' : 'images',
        subBuilder: $0.BlobRef.$_createMessage)
    ..a<$fixnum.Int64>(5, _omitFieldNames ? '' : 'refSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SendGroupMessageRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SendGroupMessageRequest copyWith(
          void Function(SendGroupMessageRequest) updates) =>
      super.copyWith((message) => updates(message as SendGroupMessageRequest))
          as SendGroupMessageRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use SendGroupMessageRequest() / SendGroupMessageRequest.new instead')
  static SendGroupMessageRequest create() => SendGroupMessageRequest._();
  static $pb.GeneratedMessage $_createMessage() => SendGroupMessageRequest._();
  @$core.override
  SendGroupMessageRequest createEmptyInstance() => SendGroupMessageRequest._();
  @$core.pragma('dart2js:noInline')
  static SendGroupMessageRequest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<SendGroupMessageRequest>(
          SendGroupMessageRequest.$_createMessage);
  static SendGroupMessageRequest? _defaultInstance;

  @$pb.TagNumber(2)
  $core.String get groupId => $_getSZ(0);
  @$pb.TagNumber(2)
  set groupId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(2)
  $core.bool hasGroupId() => $_has(0);
  @$pb.TagNumber(2)
  void clearGroupId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get text => $_getSZ(1);
  @$pb.TagNumber(3)
  set text($core.String value) => $_setString(1, value);
  @$pb.TagNumber(3)
  $core.bool hasText() => $_has(1);
  @$pb.TagNumber(3)
  void clearText() => $_clearField(3);

  @$pb.TagNumber(4)
  $pb.PbList<$0.BlobRef> get images => $_getList(2);

  @$pb.TagNumber(5)
  $fixnum.Int64 get refSeq => $_getI64(3);
  @$pb.TagNumber(5)
  set refSeq($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(5)
  $core.bool hasRefSeq() => $_has(3);
  @$pb.TagNumber(5)
  void clearRefSeq() => $_clearField(5);
}

/// SessionConfigPatch mutates pin/rename/model/mode using CAS expected_rev.
/// Idempotency key is carried exclusively in FrameEnvelope.client_op_id.
class SessionConfigPatch extends $pb.GeneratedMessage {
  factory SessionConfigPatch({
    $core.String? sessionId,
    $fixnum.Int64? expectedRev,
    $core.String? title,
    $core.bool? pinned,
    $core.String? modelId,
    $core.String? modeId,
    $core.String? permissionMode,
    $core.bool? archived,
  }) {
    final result = SessionConfigPatch._();
    if (sessionId != null) result.sessionId = sessionId;
    if (expectedRev != null) result.expectedRev = expectedRev;
    if (title != null) result.title = title;
    if (pinned != null) result.pinned = pinned;
    if (modelId != null) result.modelId = modelId;
    if (modeId != null) result.modeId = modeId;
    if (permissionMode != null) result.permissionMode = permissionMode;
    if (archived != null) result.archived = archived;
    return result;
  }

  SessionConfigPatch._();

  factory SessionConfigPatch.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SessionConfigPatch()..mergeFromBuffer(data, registry);
  factory SessionConfigPatch.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SessionConfigPatch()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SessionConfigPatch',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: SessionConfigPatch.$_createMessage)
    ..aOS(2, _omitFieldNames ? '' : 'sessionId')
    ..a<$fixnum.Int64>(
        3, _omitFieldNames ? '' : 'expectedRev', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(4, _omitFieldNames ? '' : 'title')
    ..aOB(5, _omitFieldNames ? '' : 'pinned')
    ..aOS(6, _omitFieldNames ? '' : 'modelId')
    ..aOS(7, _omitFieldNames ? '' : 'modeId')
    ..aOS(8, _omitFieldNames ? '' : 'permissionMode')
    ..aOB(9, _omitFieldNames ? '' : 'archived')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SessionConfigPatch clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SessionConfigPatch copyWith(void Function(SessionConfigPatch) updates) =>
      super.copyWith((message) => updates(message as SessionConfigPatch))
          as SessionConfigPatch;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SessionConfigPatch() / SessionConfigPatch.new instead')
  static SessionConfigPatch create() => SessionConfigPatch._();
  static $pb.GeneratedMessage $_createMessage() => SessionConfigPatch._();
  @$core.override
  SessionConfigPatch createEmptyInstance() => SessionConfigPatch._();
  @$core.pragma('dart2js:noInline')
  static SessionConfigPatch getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<SessionConfigPatch>(
          SessionConfigPatch.$_createMessage);
  static SessionConfigPatch? _defaultInstance;

  @$pb.TagNumber(2)
  $core.String get sessionId => $_getSZ(0);
  @$pb.TagNumber(2)
  set sessionId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(2)
  $core.bool hasSessionId() => $_has(0);
  @$pb.TagNumber(2)
  void clearSessionId() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get expectedRev => $_getI64(1);
  @$pb.TagNumber(3)
  set expectedRev($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(3)
  $core.bool hasExpectedRev() => $_has(1);
  @$pb.TagNumber(3)
  void clearExpectedRev() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get title => $_getSZ(2);
  @$pb.TagNumber(4)
  set title($core.String value) => $_setString(2, value);
  @$pb.TagNumber(4)
  $core.bool hasTitle() => $_has(2);
  @$pb.TagNumber(4)
  void clearTitle() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.bool get pinned => $_getBF(3);
  @$pb.TagNumber(5)
  set pinned($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(5)
  $core.bool hasPinned() => $_has(3);
  @$pb.TagNumber(5)
  void clearPinned() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get modelId => $_getSZ(4);
  @$pb.TagNumber(6)
  set modelId($core.String value) => $_setString(4, value);
  @$pb.TagNumber(6)
  $core.bool hasModelId() => $_has(4);
  @$pb.TagNumber(6)
  void clearModelId() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.String get modeId => $_getSZ(5);
  @$pb.TagNumber(7)
  set modeId($core.String value) => $_setString(5, value);
  @$pb.TagNumber(7)
  $core.bool hasModeId() => $_has(5);
  @$pb.TagNumber(7)
  void clearModeId() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.String get permissionMode => $_getSZ(6);
  @$pb.TagNumber(8)
  set permissionMode($core.String value) => $_setString(6, value);
  @$pb.TagNumber(8)
  $core.bool hasPermissionMode() => $_has(6);
  @$pb.TagNumber(8)
  void clearPermissionMode() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.bool get archived => $_getBF(7);
  @$pb.TagNumber(9)
  set archived($core.bool value) => $_setBool(7, value);
  @$pb.TagNumber(9)
  $core.bool hasArchived() => $_has(7);
  @$pb.TagNumber(9)
  void clearArchived() => $_clearField(9);
}

/// OutboxEntry models the durable client-side persistent outbox record (also
/// mirrored in local SQLite).
class OutboxEntry extends $pb.GeneratedMessage {
  factory OutboxEntry({
    $core.List<$core.int>? clientOpId,
    OutboxOpKind? kind,
    $core.String? streamId,
    $core.List<$core.int>? serializedRequest,
    $fixnum.Int64? createdAtMs,
    $core.int? attempts,
    $fixnum.Int64? nextRetryAtMs,
    $core.String? lastError,
  }) {
    final result = OutboxEntry._();
    if (clientOpId != null) result.clientOpId = clientOpId;
    if (kind != null) result.kind = kind;
    if (streamId != null) result.streamId = streamId;
    if (serializedRequest != null) result.serializedRequest = serializedRequest;
    if (createdAtMs != null) result.createdAtMs = createdAtMs;
    if (attempts != null) result.attempts = attempts;
    if (nextRetryAtMs != null) result.nextRetryAtMs = nextRetryAtMs;
    if (lastError != null) result.lastError = lastError;
    return result;
  }

  OutboxEntry._();

  factory OutboxEntry.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxEntry()..mergeFromBuffer(data, registry);
  factory OutboxEntry.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxEntry()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'OutboxEntry',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: OutboxEntry.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'clientOpId', $pb.PbFieldType.OY)
    ..aE<OutboxOpKind>(2, _omitFieldNames ? '' : 'kind',
        enumValues: OutboxOpKind.values)
    ..aOS(3, _omitFieldNames ? '' : 'streamId')
    ..a<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'serializedRequest', $pb.PbFieldType.OY)
    ..aInt64(5, _omitFieldNames ? '' : 'createdAtMs')
    ..aI(6, _omitFieldNames ? '' : 'attempts', fieldType: $pb.PbFieldType.OU3)
    ..aInt64(7, _omitFieldNames ? '' : 'nextRetryAtMs')
    ..aOS(8, _omitFieldNames ? '' : 'lastError')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxEntry clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxEntry copyWith(void Function(OutboxEntry) updates) =>
      super.copyWith((message) => updates(message as OutboxEntry))
          as OutboxEntry;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use OutboxEntry() / OutboxEntry.new instead')
  static OutboxEntry create() => OutboxEntry._();
  static $pb.GeneratedMessage $_createMessage() => OutboxEntry._();
  @$core.override
  OutboxEntry createEmptyInstance() => OutboxEntry._();
  @$core.pragma('dart2js:noInline')
  static OutboxEntry getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<OutboxEntry>(
          OutboxEntry.$_createMessage);
  static OutboxEntry? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get clientOpId => $_getN(0);
  @$pb.TagNumber(1)
  set clientOpId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasClientOpId() => $_has(0);
  @$pb.TagNumber(1)
  void clearClientOpId() => $_clearField(1);

  @$pb.TagNumber(2)
  OutboxOpKind get kind => $_getN(1);
  @$pb.TagNumber(2)
  set kind(OutboxOpKind value) => $_setField(2, value);
  @$pb.TagNumber(2)
  $core.bool hasKind() => $_has(1);
  @$pb.TagNumber(2)
  void clearKind() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get streamId => $_getSZ(2);
  @$pb.TagNumber(3)
  set streamId($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasStreamId() => $_has(2);
  @$pb.TagNumber(3)
  void clearStreamId() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.List<$core.int> get serializedRequest => $_getN(3);
  @$pb.TagNumber(4)
  set serializedRequest($core.List<$core.int> value) => $_setBytes(3, value);
  @$pb.TagNumber(4)
  $core.bool hasSerializedRequest() => $_has(3);
  @$pb.TagNumber(4)
  void clearSerializedRequest() => $_clearField(4);

  @$pb.TagNumber(5)
  $fixnum.Int64 get createdAtMs => $_getI64(4);
  @$pb.TagNumber(5)
  set createdAtMs($fixnum.Int64 value) => $_setInt64(4, value);
  @$pb.TagNumber(5)
  $core.bool hasCreatedAtMs() => $_has(4);
  @$pb.TagNumber(5)
  void clearCreatedAtMs() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.int get attempts => $_getIZ(5);
  @$pb.TagNumber(6)
  set attempts($core.int value) => $_setUnsignedInt32(5, value);
  @$pb.TagNumber(6)
  $core.bool hasAttempts() => $_has(5);
  @$pb.TagNumber(6)
  void clearAttempts() => $_clearField(6);

  @$pb.TagNumber(7)
  $fixnum.Int64 get nextRetryAtMs => $_getI64(6);
  @$pb.TagNumber(7)
  set nextRetryAtMs($fixnum.Int64 value) => $_setInt64(6, value);
  @$pb.TagNumber(7)
  $core.bool hasNextRetryAtMs() => $_has(6);
  @$pb.TagNumber(7)
  void clearNextRetryAtMs() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.String get lastError => $_getSZ(7);
  @$pb.TagNumber(8)
  set lastError($core.String value) => $_setString(7, value);
  @$pb.TagNumber(8)
  $core.bool hasLastError() => $_has(7);
  @$pb.TagNumber(8)
  void clearLastError() => $_clearField(8);
}

/// OpReceipt is persisted by the host in SQLite (keyed by peer_id +
/// FrameEnvelope.client_op_id) and returned to reconcile the client's outbox.
class OpReceipt extends $pb.GeneratedMessage {
  factory OpReceipt({
    $core.List<$core.int>? clientOpId,
    $core.bool? accepted,
    $core.bool? deduplicated,
    $fixnum.Int64? assignedSeq,
    $core.String? createdSessionId,
    $core.String? createdItemId,
    $fixnum.Int64? updatedRev,
    $2.ProtocolError? error,
  }) {
    final result = OpReceipt._();
    if (clientOpId != null) result.clientOpId = clientOpId;
    if (accepted != null) result.accepted = accepted;
    if (deduplicated != null) result.deduplicated = deduplicated;
    if (assignedSeq != null) result.assignedSeq = assignedSeq;
    if (createdSessionId != null) result.createdSessionId = createdSessionId;
    if (createdItemId != null) result.createdItemId = createdItemId;
    if (updatedRev != null) result.updatedRev = updatedRev;
    if (error != null) result.error = error;
    return result;
  }

  OpReceipt._();

  factory OpReceipt.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OpReceipt()..mergeFromBuffer(data, registry);
  factory OpReceipt.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OpReceipt()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'OpReceipt',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: OpReceipt.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'clientOpId', $pb.PbFieldType.OY)
    ..aOB(2, _omitFieldNames ? '' : 'accepted')
    ..aOB(3, _omitFieldNames ? '' : 'deduplicated')
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'assignedSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOS(5, _omitFieldNames ? '' : 'createdSessionId')
    ..aOS(6, _omitFieldNames ? '' : 'createdItemId')
    ..a<$fixnum.Int64>(
        7, _omitFieldNames ? '' : 'updatedRev', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOM<$2.ProtocolError>(8, _omitFieldNames ? '' : 'error',
        subBuilder: $2.ProtocolError.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OpReceipt clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OpReceipt copyWith(void Function(OpReceipt) updates) =>
      super.copyWith((message) => updates(message as OpReceipt)) as OpReceipt;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use OpReceipt() / OpReceipt.new instead')
  static OpReceipt create() => OpReceipt._();
  static $pb.GeneratedMessage $_createMessage() => OpReceipt._();
  @$core.override
  OpReceipt createEmptyInstance() => OpReceipt._();
  @$core.pragma('dart2js:noInline')
  static OpReceipt getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<OpReceipt>(OpReceipt.$_createMessage);
  static OpReceipt? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get clientOpId => $_getN(0);
  @$pb.TagNumber(1)
  set clientOpId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasClientOpId() => $_has(0);
  @$pb.TagNumber(1)
  void clearClientOpId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.bool get accepted => $_getBF(1);
  @$pb.TagNumber(2)
  set accepted($core.bool value) => $_setBool(1, value);
  @$pb.TagNumber(2)
  $core.bool hasAccepted() => $_has(1);
  @$pb.TagNumber(2)
  void clearAccepted() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.bool get deduplicated => $_getBF(2);
  @$pb.TagNumber(3)
  set deduplicated($core.bool value) => $_setBool(2, value);
  @$pb.TagNumber(3)
  $core.bool hasDeduplicated() => $_has(2);
  @$pb.TagNumber(3)
  void clearDeduplicated() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get assignedSeq => $_getI64(3);
  @$pb.TagNumber(4)
  set assignedSeq($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasAssignedSeq() => $_has(3);
  @$pb.TagNumber(4)
  void clearAssignedSeq() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get createdSessionId => $_getSZ(4);
  @$pb.TagNumber(5)
  set createdSessionId($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasCreatedSessionId() => $_has(4);
  @$pb.TagNumber(5)
  void clearCreatedSessionId() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get createdItemId => $_getSZ(5);
  @$pb.TagNumber(6)
  set createdItemId($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasCreatedItemId() => $_has(5);
  @$pb.TagNumber(6)
  void clearCreatedItemId() => $_clearField(6);

  @$pb.TagNumber(7)
  $fixnum.Int64 get updatedRev => $_getI64(6);
  @$pb.TagNumber(7)
  set updatedRev($fixnum.Int64 value) => $_setInt64(6, value);
  @$pb.TagNumber(7)
  $core.bool hasUpdatedRev() => $_has(6);
  @$pb.TagNumber(7)
  void clearUpdatedRev() => $_clearField(7);

  @$pb.TagNumber(8)
  $2.ProtocolError get error => $_getN(7);
  @$pb.TagNumber(8)
  set error($2.ProtocolError value) => $_setField(8, value);
  @$pb.TagNumber(8)
  $core.bool hasError() => $_has(7);
  @$pb.TagNumber(8)
  void clearError() => $_clearField(8);
  @$pb.TagNumber(8)
  $2.ProtocolError ensureError() => $_ensure(7);
}

const $core.bool _omitFieldNames =
    $core.bool.fromEnvironment('protobuf.omit_field_names');
const $core.bool _omitMessageNames =
    $core.bool.fromEnvironment('protobuf.omit_message_names');
