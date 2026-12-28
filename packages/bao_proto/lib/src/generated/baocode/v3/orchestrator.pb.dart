// This is a generated file - do not edit.
//
// Generated from baocode/v3/orchestrator.proto.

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
import 'orchestrator.pbenum.dart';

export 'package:protobuf/protobuf.dart' show GeneratedMessageGenericExtensions;

export 'orchestrator.pbenum.dart';

class BoardTitlePayload extends $pb.GeneratedMessage {
  factory BoardTitlePayload({
    $core.String? title,
  }) {
    final result = BoardTitlePayload._();
    if (title != null) result.title = title;
    return result;
  }

  BoardTitlePayload._();

  factory BoardTitlePayload.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardTitlePayload()..mergeFromBuffer(data, registry);
  factory BoardTitlePayload.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardTitlePayload()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardTitlePayload',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardTitlePayload.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'title')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardTitlePayload clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardTitlePayload copyWith(void Function(BoardTitlePayload) updates) =>
      super.copyWith((message) => updates(message as BoardTitlePayload))
          as BoardTitlePayload;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BoardTitlePayload() / BoardTitlePayload.new instead')
  static BoardTitlePayload create() => BoardTitlePayload._();
  static $pb.GeneratedMessage $_createMessage() => BoardTitlePayload._();
  @$core.override
  BoardTitlePayload createEmptyInstance() => BoardTitlePayload._();
  @$core.pragma('dart2js:noInline')
  static BoardTitlePayload getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BoardTitlePayload>(
          BoardTitlePayload.$_createMessage);
  static BoardTitlePayload? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get title => $_getSZ(0);
  @$pb.TagNumber(1)
  set title($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasTitle() => $_has(0);
  @$pb.TagNumber(1)
  void clearTitle() => $_clearField(1);
}

class BoardSpawnPayload extends $pb.GeneratedMessage {
  factory BoardSpawnPayload({
    $core.String? name,
    $core.String? sessionId,
    $core.String? agent,
    $core.String? model,
    $core.String? effort,
    $core.String? worktreeBranch,
    $core.String? worktreePath,
    $core.Iterable<$core.String>? filesOwned,
    $core.String? brief,
  }) {
    final result = BoardSpawnPayload._();
    if (name != null) result.name = name;
    if (sessionId != null) result.sessionId = sessionId;
    if (agent != null) result.agent = agent;
    if (model != null) result.model = model;
    if (effort != null) result.effort = effort;
    if (worktreeBranch != null) result.worktreeBranch = worktreeBranch;
    if (worktreePath != null) result.worktreePath = worktreePath;
    if (filesOwned != null) result.filesOwned.addAll(filesOwned);
    if (brief != null) result.brief = brief;
    return result;
  }

  BoardSpawnPayload._();

  factory BoardSpawnPayload.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardSpawnPayload()..mergeFromBuffer(data, registry);
  factory BoardSpawnPayload.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardSpawnPayload()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardSpawnPayload',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardSpawnPayload.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'name')
    ..aOS(2, _omitFieldNames ? '' : 'sessionId')
    ..aOS(3, _omitFieldNames ? '' : 'agent')
    ..aOS(4, _omitFieldNames ? '' : 'model')
    ..aOS(5, _omitFieldNames ? '' : 'effort')
    ..aOS(6, _omitFieldNames ? '' : 'worktreeBranch')
    ..aOS(7, _omitFieldNames ? '' : 'worktreePath')
    ..pPS(8, _omitFieldNames ? '' : 'filesOwned')
    ..aOS(9, _omitFieldNames ? '' : 'brief')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardSpawnPayload clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardSpawnPayload copyWith(void Function(BoardSpawnPayload) updates) =>
      super.copyWith((message) => updates(message as BoardSpawnPayload))
          as BoardSpawnPayload;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BoardSpawnPayload() / BoardSpawnPayload.new instead')
  static BoardSpawnPayload create() => BoardSpawnPayload._();
  static $pb.GeneratedMessage $_createMessage() => BoardSpawnPayload._();
  @$core.override
  BoardSpawnPayload createEmptyInstance() => BoardSpawnPayload._();
  @$core.pragma('dart2js:noInline')
  static BoardSpawnPayload getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BoardSpawnPayload>(
          BoardSpawnPayload.$_createMessage);
  static BoardSpawnPayload? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get name => $_getSZ(0);
  @$pb.TagNumber(1)
  set name($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasName() => $_has(0);
  @$pb.TagNumber(1)
  void clearName() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get sessionId => $_getSZ(1);
  @$pb.TagNumber(2)
  set sessionId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasSessionId() => $_has(1);
  @$pb.TagNumber(2)
  void clearSessionId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get agent => $_getSZ(2);
  @$pb.TagNumber(3)
  set agent($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasAgent() => $_has(2);
  @$pb.TagNumber(3)
  void clearAgent() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get model => $_getSZ(3);
  @$pb.TagNumber(4)
  set model($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasModel() => $_has(3);
  @$pb.TagNumber(4)
  void clearModel() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get effort => $_getSZ(4);
  @$pb.TagNumber(5)
  set effort($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasEffort() => $_has(4);
  @$pb.TagNumber(5)
  void clearEffort() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get worktreeBranch => $_getSZ(5);
  @$pb.TagNumber(6)
  set worktreeBranch($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasWorktreeBranch() => $_has(5);
  @$pb.TagNumber(6)
  void clearWorktreeBranch() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.String get worktreePath => $_getSZ(6);
  @$pb.TagNumber(7)
  set worktreePath($core.String value) => $_setString(6, value);
  @$pb.TagNumber(7)
  $core.bool hasWorktreePath() => $_has(6);
  @$pb.TagNumber(7)
  void clearWorktreePath() => $_clearField(7);

  @$pb.TagNumber(8)
  $pb.PbList<$core.String> get filesOwned => $_getList(7);

  @$pb.TagNumber(9)
  $core.String get brief => $_getSZ(8);
  @$pb.TagNumber(9)
  set brief($core.String value) => $_setString(8, value);
  @$pb.TagNumber(9)
  $core.bool hasBrief() => $_has(8);
  @$pb.TagNumber(9)
  void clearBrief() => $_clearField(9);
}

class BoardPostPayload extends $pb.GeneratedMessage {
  factory BoardPostPayload({
    $core.String? from,
    $core.String? text,
    $core.Iterable<$core.String>? mentions,
    $core.bool? isAll,
    $core.bool? isDone,
    $core.bool? hasBroadcastTargets,
    $core.Iterable<$core.String>? broadcastTargets,
  }) {
    final result = BoardPostPayload._();
    if (from != null) result.from = from;
    if (text != null) result.text = text;
    if (mentions != null) result.mentions.addAll(mentions);
    if (isAll != null) result.isAll = isAll;
    if (isDone != null) result.isDone = isDone;
    if (hasBroadcastTargets != null)
      result.hasBroadcastTargets = hasBroadcastTargets;
    if (broadcastTargets != null)
      result.broadcastTargets.addAll(broadcastTargets);
    return result;
  }

  BoardPostPayload._();

  factory BoardPostPayload.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardPostPayload()..mergeFromBuffer(data, registry);
  factory BoardPostPayload.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardPostPayload()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardPostPayload',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardPostPayload.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'from')
    ..aOS(2, _omitFieldNames ? '' : 'text')
    ..pPS(3, _omitFieldNames ? '' : 'mentions')
    ..aOB(4, _omitFieldNames ? '' : 'isAll')
    ..aOB(5, _omitFieldNames ? '' : 'isDone')
    ..aOB(6, _omitFieldNames ? '' : 'hasBroadcastTargets')
    ..pPS(7, _omitFieldNames ? '' : 'broadcastTargets')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardPostPayload clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardPostPayload copyWith(void Function(BoardPostPayload) updates) =>
      super.copyWith((message) => updates(message as BoardPostPayload))
          as BoardPostPayload;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BoardPostPayload() / BoardPostPayload.new instead')
  static BoardPostPayload create() => BoardPostPayload._();
  static $pb.GeneratedMessage $_createMessage() => BoardPostPayload._();
  @$core.override
  BoardPostPayload createEmptyInstance() => BoardPostPayload._();
  @$core.pragma('dart2js:noInline')
  static BoardPostPayload getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BoardPostPayload>(
          BoardPostPayload.$_createMessage);
  static BoardPostPayload? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get from => $_getSZ(0);
  @$pb.TagNumber(1)
  set from($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasFrom() => $_has(0);
  @$pb.TagNumber(1)
  void clearFrom() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get text => $_getSZ(1);
  @$pb.TagNumber(2)
  set text($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasText() => $_has(1);
  @$pb.TagNumber(2)
  void clearText() => $_clearField(2);

  @$pb.TagNumber(3)
  $pb.PbList<$core.String> get mentions => $_getList(2);

  @$pb.TagNumber(4)
  $core.bool get isAll => $_getBF(3);
  @$pb.TagNumber(4)
  set isAll($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasIsAll() => $_has(3);
  @$pb.TagNumber(4)
  void clearIsAll() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.bool get isDone => $_getBF(4);
  @$pb.TagNumber(5)
  set isDone($core.bool value) => $_setBool(4, value);
  @$pb.TagNumber(5)
  $core.bool hasIsDone() => $_has(4);
  @$pb.TagNumber(5)
  void clearIsDone() => $_clearField(5);

  /// Deterministic broadcast targets resolved at post time so replay never
  /// ambiguously wakes completed workers.
  @$pb.TagNumber(6)
  $core.bool get hasBroadcastTargets => $_getBF(5);
  @$pb.TagNumber(6)
  set hasBroadcastTargets($core.bool value) => $_setBool(5, value);
  @$pb.TagNumber(6)
  $core.bool hasHasBroadcastTargets() => $_has(5);
  @$pb.TagNumber(6)
  void clearHasBroadcastTargets() => $_clearField(6);

  @$pb.TagNumber(7)
  $pb.PbList<$core.String> get broadcastTargets => $_getList(6);
}

class BoardModelPayload extends $pb.GeneratedMessage {
  factory BoardModelPayload({
    $core.String? name,
    $core.String? model,
    $core.String? effort,
    $core.String? reason,
  }) {
    final result = BoardModelPayload._();
    if (name != null) result.name = name;
    if (model != null) result.model = model;
    if (effort != null) result.effort = effort;
    if (reason != null) result.reason = reason;
    return result;
  }

  BoardModelPayload._();

  factory BoardModelPayload.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardModelPayload()..mergeFromBuffer(data, registry);
  factory BoardModelPayload.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardModelPayload()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardModelPayload',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardModelPayload.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'name')
    ..aOS(2, _omitFieldNames ? '' : 'model')
    ..aOS(3, _omitFieldNames ? '' : 'effort')
    ..aOS(4, _omitFieldNames ? '' : 'reason')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardModelPayload clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardModelPayload copyWith(void Function(BoardModelPayload) updates) =>
      super.copyWith((message) => updates(message as BoardModelPayload))
          as BoardModelPayload;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BoardModelPayload() / BoardModelPayload.new instead')
  static BoardModelPayload create() => BoardModelPayload._();
  static $pb.GeneratedMessage $_createMessage() => BoardModelPayload._();
  @$core.override
  BoardModelPayload createEmptyInstance() => BoardModelPayload._();
  @$core.pragma('dart2js:noInline')
  static BoardModelPayload getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BoardModelPayload>(
          BoardModelPayload.$_createMessage);
  static BoardModelPayload? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get name => $_getSZ(0);
  @$pb.TagNumber(1)
  set name($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasName() => $_has(0);
  @$pb.TagNumber(1)
  void clearName() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get model => $_getSZ(1);
  @$pb.TagNumber(2)
  set model($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasModel() => $_has(1);
  @$pb.TagNumber(2)
  void clearModel() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get effort => $_getSZ(2);
  @$pb.TagNumber(3)
  set effort($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasEffort() => $_has(2);
  @$pb.TagNumber(3)
  void clearEffort() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get reason => $_getSZ(3);
  @$pb.TagNumber(4)
  set reason($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasReason() => $_has(3);
  @$pb.TagNumber(4)
  void clearReason() => $_clearField(4);
}

class BoardPausePayload extends $pb.GeneratedMessage {
  factory BoardPausePayload({
    $core.String? name,
    $core.String? reason,
  }) {
    final result = BoardPausePayload._();
    if (name != null) result.name = name;
    if (reason != null) result.reason = reason;
    return result;
  }

  BoardPausePayload._();

  factory BoardPausePayload.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardPausePayload()..mergeFromBuffer(data, registry);
  factory BoardPausePayload.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardPausePayload()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardPausePayload',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardPausePayload.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'name')
    ..aOS(2, _omitFieldNames ? '' : 'reason')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardPausePayload clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardPausePayload copyWith(void Function(BoardPausePayload) updates) =>
      super.copyWith((message) => updates(message as BoardPausePayload))
          as BoardPausePayload;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BoardPausePayload() / BoardPausePayload.new instead')
  static BoardPausePayload create() => BoardPausePayload._();
  static $pb.GeneratedMessage $_createMessage() => BoardPausePayload._();
  @$core.override
  BoardPausePayload createEmptyInstance() => BoardPausePayload._();
  @$core.pragma('dart2js:noInline')
  static BoardPausePayload getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BoardPausePayload>(
          BoardPausePayload.$_createMessage);
  static BoardPausePayload? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get name => $_getSZ(0);
  @$pb.TagNumber(1)
  set name($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasName() => $_has(0);
  @$pb.TagNumber(1)
  void clearName() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get reason => $_getSZ(1);
  @$pb.TagNumber(2)
  set reason($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasReason() => $_has(1);
  @$pb.TagNumber(2)
  void clearReason() => $_clearField(2);
}

class BoardResumePayload extends $pb.GeneratedMessage {
  factory BoardResumePayload({
    $core.String? name,
    $core.String? reason,
  }) {
    final result = BoardResumePayload._();
    if (name != null) result.name = name;
    if (reason != null) result.reason = reason;
    return result;
  }

  BoardResumePayload._();

  factory BoardResumePayload.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardResumePayload()..mergeFromBuffer(data, registry);
  factory BoardResumePayload.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardResumePayload()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardResumePayload',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardResumePayload.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'name')
    ..aOS(2, _omitFieldNames ? '' : 'reason')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardResumePayload clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardResumePayload copyWith(void Function(BoardResumePayload) updates) =>
      super.copyWith((message) => updates(message as BoardResumePayload))
          as BoardResumePayload;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BoardResumePayload() / BoardResumePayload.new instead')
  static BoardResumePayload create() => BoardResumePayload._();
  static $pb.GeneratedMessage $_createMessage() => BoardResumePayload._();
  @$core.override
  BoardResumePayload createEmptyInstance() => BoardResumePayload._();
  @$core.pragma('dart2js:noInline')
  static BoardResumePayload getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BoardResumePayload>(
          BoardResumePayload.$_createMessage);
  static BoardResumePayload? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get name => $_getSZ(0);
  @$pb.TagNumber(1)
  set name($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasName() => $_has(0);
  @$pb.TagNumber(1)
  void clearName() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get reason => $_getSZ(1);
  @$pb.TagNumber(2)
  set reason($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasReason() => $_has(1);
  @$pb.TagNumber(2)
  void clearReason() => $_clearField(2);
}

class BoardMergePayload extends $pb.GeneratedMessage {
  factory BoardMergePayload({
    $core.String? name,
    $core.String? worktreeBranch,
    $core.String? summary,
  }) {
    final result = BoardMergePayload._();
    if (name != null) result.name = name;
    if (worktreeBranch != null) result.worktreeBranch = worktreeBranch;
    if (summary != null) result.summary = summary;
    return result;
  }

  BoardMergePayload._();

  factory BoardMergePayload.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardMergePayload()..mergeFromBuffer(data, registry);
  factory BoardMergePayload.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardMergePayload()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardMergePayload',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardMergePayload.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'name')
    ..aOS(2, _omitFieldNames ? '' : 'worktreeBranch')
    ..aOS(3, _omitFieldNames ? '' : 'summary')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardMergePayload clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardMergePayload copyWith(void Function(BoardMergePayload) updates) =>
      super.copyWith((message) => updates(message as BoardMergePayload))
          as BoardMergePayload;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BoardMergePayload() / BoardMergePayload.new instead')
  static BoardMergePayload create() => BoardMergePayload._();
  static $pb.GeneratedMessage $_createMessage() => BoardMergePayload._();
  @$core.override
  BoardMergePayload createEmptyInstance() => BoardMergePayload._();
  @$core.pragma('dart2js:noInline')
  static BoardMergePayload getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BoardMergePayload>(
          BoardMergePayload.$_createMessage);
  static BoardMergePayload? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get name => $_getSZ(0);
  @$pb.TagNumber(1)
  set name($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasName() => $_has(0);
  @$pb.TagNumber(1)
  void clearName() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get worktreeBranch => $_getSZ(1);
  @$pb.TagNumber(2)
  set worktreeBranch($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasWorktreeBranch() => $_has(1);
  @$pb.TagNumber(2)
  void clearWorktreeBranch() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get summary => $_getSZ(2);
  @$pb.TagNumber(3)
  set summary($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasSummary() => $_has(2);
  @$pb.TagNumber(3)
  void clearSummary() => $_clearField(3);
}

class BoardKillPayload extends $pb.GeneratedMessage {
  factory BoardKillPayload({
    $core.String? name,
    $core.String? reason,
  }) {
    final result = BoardKillPayload._();
    if (name != null) result.name = name;
    if (reason != null) result.reason = reason;
    return result;
  }

  BoardKillPayload._();

  factory BoardKillPayload.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardKillPayload()..mergeFromBuffer(data, registry);
  factory BoardKillPayload.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardKillPayload()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardKillPayload',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardKillPayload.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'name')
    ..aOS(2, _omitFieldNames ? '' : 'reason')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardKillPayload clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardKillPayload copyWith(void Function(BoardKillPayload) updates) =>
      super.copyWith((message) => updates(message as BoardKillPayload))
          as BoardKillPayload;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BoardKillPayload() / BoardKillPayload.new instead')
  static BoardKillPayload create() => BoardKillPayload._();
  static $pb.GeneratedMessage $_createMessage() => BoardKillPayload._();
  @$core.override
  BoardKillPayload createEmptyInstance() => BoardKillPayload._();
  @$core.pragma('dart2js:noInline')
  static BoardKillPayload getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BoardKillPayload>(
          BoardKillPayload.$_createMessage);
  static BoardKillPayload? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get name => $_getSZ(0);
  @$pb.TagNumber(1)
  set name($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasName() => $_has(0);
  @$pb.TagNumber(1)
  void clearName() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get reason => $_getSZ(1);
  @$pb.TagNumber(2)
  set reason($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasReason() => $_has(1);
  @$pb.TagNumber(2)
  void clearReason() => $_clearField(2);
}

class BoardClosePayload extends $pb.GeneratedMessage {
  factory BoardClosePayload({
    $core.String? summary,
    $core.String? reason,
  }) {
    final result = BoardClosePayload._();
    if (summary != null) result.summary = summary;
    if (reason != null) result.reason = reason;
    return result;
  }

  BoardClosePayload._();

  factory BoardClosePayload.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardClosePayload()..mergeFromBuffer(data, registry);
  factory BoardClosePayload.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardClosePayload()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardClosePayload',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardClosePayload.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'summary')
    ..aOS(2, _omitFieldNames ? '' : 'reason')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardClosePayload clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardClosePayload copyWith(void Function(BoardClosePayload) updates) =>
      super.copyWith((message) => updates(message as BoardClosePayload))
          as BoardClosePayload;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BoardClosePayload() / BoardClosePayload.new instead')
  static BoardClosePayload create() => BoardClosePayload._();
  static $pb.GeneratedMessage $_createMessage() => BoardClosePayload._();
  @$core.override
  BoardClosePayload createEmptyInstance() => BoardClosePayload._();
  @$core.pragma('dart2js:noInline')
  static BoardClosePayload getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BoardClosePayload>(
          BoardClosePayload.$_createMessage);
  static BoardClosePayload? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get summary => $_getSZ(0);
  @$pb.TagNumber(1)
  set summary($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSummary() => $_has(0);
  @$pb.TagNumber(1)
  void clearSummary() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get reason => $_getSZ(1);
  @$pb.TagNumber(2)
  set reason($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasReason() => $_has(1);
  @$pb.TagNumber(2)
  void clearReason() => $_clearField(2);
}

enum OrchestratorEvent_Payload {
  title,
  spawn,
  post,
  model,
  pause,
  resume,
  merge,
  kill,
  close,
  notSet
}

/// OrchestratorEvent is one immutable event appended to a board's monotonic
/// event log, discriminated cleanly via `oneof payload`.
class OrchestratorEvent extends $pb.GeneratedMessage {
  factory OrchestratorEvent({
    $fixnum.Int64? seq,
    $fixnum.Int64? tsMs,
    OrchestratorEventType? type,
    $core.List<$core.int>? clientOpId,
    BoardTitlePayload? title,
    BoardSpawnPayload? spawn,
    BoardPostPayload? post,
    BoardModelPayload? model,
    BoardPausePayload? pause,
    BoardResumePayload? resume,
    BoardMergePayload? merge,
    BoardKillPayload? kill,
    BoardClosePayload? close,
  }) {
    final result = OrchestratorEvent._();
    if (seq != null) result.seq = seq;
    if (tsMs != null) result.tsMs = tsMs;
    if (type != null) result.type = type;
    if (clientOpId != null) result.clientOpId = clientOpId;
    if (title != null) result.title = title;
    if (spawn != null) result.spawn = spawn;
    if (post != null) result.post = post;
    if (model != null) result.model = model;
    if (pause != null) result.pause = pause;
    if (resume != null) result.resume = resume;
    if (merge != null) result.merge = merge;
    if (kill != null) result.kill = kill;
    if (close != null) result.close = close;
    return result;
  }

  OrchestratorEvent._();

  factory OrchestratorEvent.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OrchestratorEvent()..mergeFromBuffer(data, registry);
  factory OrchestratorEvent.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OrchestratorEvent()..mergeFromJson(json, registry);

  static const $core.Map<$core.int, OrchestratorEvent_Payload>
      _OrchestratorEvent_PayloadByTag = {
    10: OrchestratorEvent_Payload.title,
    11: OrchestratorEvent_Payload.spawn,
    12: OrchestratorEvent_Payload.post,
    13: OrchestratorEvent_Payload.model,
    14: OrchestratorEvent_Payload.pause,
    15: OrchestratorEvent_Payload.resume,
    16: OrchestratorEvent_Payload.merge,
    17: OrchestratorEvent_Payload.kill,
    18: OrchestratorEvent_Payload.close,
    0: OrchestratorEvent_Payload.notSet
  };
  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'OrchestratorEvent',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: OrchestratorEvent.$_createMessage)
    ..oo(0, [10, 11, 12, 13, 14, 15, 16, 17, 18])
    ..a<$fixnum.Int64>(1, _omitFieldNames ? '' : 'seq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aInt64(2, _omitFieldNames ? '' : 'tsMs')
    ..aE<OrchestratorEventType>(3, _omitFieldNames ? '' : 'type',
        enumValues: OrchestratorEventType.values)
    ..a<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'clientOpId', $pb.PbFieldType.OY)
    ..aOM<BoardTitlePayload>(10, _omitFieldNames ? '' : 'title',
        subBuilder: BoardTitlePayload.$_createMessage)
    ..aOM<BoardSpawnPayload>(11, _omitFieldNames ? '' : 'spawn',
        subBuilder: BoardSpawnPayload.$_createMessage)
    ..aOM<BoardPostPayload>(12, _omitFieldNames ? '' : 'post',
        subBuilder: BoardPostPayload.$_createMessage)
    ..aOM<BoardModelPayload>(13, _omitFieldNames ? '' : 'model',
        subBuilder: BoardModelPayload.$_createMessage)
    ..aOM<BoardPausePayload>(14, _omitFieldNames ? '' : 'pause',
        subBuilder: BoardPausePayload.$_createMessage)
    ..aOM<BoardResumePayload>(15, _omitFieldNames ? '' : 'resume',
        subBuilder: BoardResumePayload.$_createMessage)
    ..aOM<BoardMergePayload>(16, _omitFieldNames ? '' : 'merge',
        subBuilder: BoardMergePayload.$_createMessage)
    ..aOM<BoardKillPayload>(17, _omitFieldNames ? '' : 'kill',
        subBuilder: BoardKillPayload.$_createMessage)
    ..aOM<BoardClosePayload>(18, _omitFieldNames ? '' : 'close',
        subBuilder: BoardClosePayload.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OrchestratorEvent clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OrchestratorEvent copyWith(void Function(OrchestratorEvent) updates) =>
      super.copyWith((message) => updates(message as OrchestratorEvent))
          as OrchestratorEvent;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use OrchestratorEvent() / OrchestratorEvent.new instead')
  static OrchestratorEvent create() => OrchestratorEvent._();
  static $pb.GeneratedMessage $_createMessage() => OrchestratorEvent._();
  @$core.override
  OrchestratorEvent createEmptyInstance() => OrchestratorEvent._();
  @$core.pragma('dart2js:noInline')
  static OrchestratorEvent getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<OrchestratorEvent>(
          OrchestratorEvent.$_createMessage);
  static OrchestratorEvent? _defaultInstance;

  @$pb.TagNumber(10)
  @$pb.TagNumber(11)
  @$pb.TagNumber(12)
  @$pb.TagNumber(13)
  @$pb.TagNumber(14)
  @$pb.TagNumber(15)
  @$pb.TagNumber(16)
  @$pb.TagNumber(17)
  @$pb.TagNumber(18)
  OrchestratorEvent_Payload whichPayload() =>
      _OrchestratorEvent_PayloadByTag[$_whichOneof(0)]!;
  @$pb.TagNumber(10)
  @$pb.TagNumber(11)
  @$pb.TagNumber(12)
  @$pb.TagNumber(13)
  @$pb.TagNumber(14)
  @$pb.TagNumber(15)
  @$pb.TagNumber(16)
  @$pb.TagNumber(17)
  @$pb.TagNumber(18)
  void clearPayload() => $_clearField($_whichOneof(0));

  @$pb.TagNumber(1)
  $fixnum.Int64 get seq => $_getI64(0);
  @$pb.TagNumber(1)
  set seq($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSeq() => $_has(0);
  @$pb.TagNumber(1)
  void clearSeq() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get tsMs => $_getI64(1);
  @$pb.TagNumber(2)
  set tsMs($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTsMs() => $_has(1);
  @$pb.TagNumber(2)
  void clearTsMs() => $_clearField(2);

  @$pb.TagNumber(3)
  OrchestratorEventType get type => $_getN(2);
  @$pb.TagNumber(3)
  set type(OrchestratorEventType value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasType() => $_has(2);
  @$pb.TagNumber(3)
  void clearType() => $_clearField(3);

  /// Echoed from originating FrameEnvelope.client_op_id for outbox reconcile.
  @$pb.TagNumber(4)
  $core.List<$core.int> get clientOpId => $_getN(3);
  @$pb.TagNumber(4)
  set clientOpId($core.List<$core.int> value) => $_setBytes(3, value);
  @$pb.TagNumber(4)
  $core.bool hasClientOpId() => $_has(3);
  @$pb.TagNumber(4)
  void clearClientOpId() => $_clearField(4);

  @$pb.TagNumber(10)
  BoardTitlePayload get title => $_getN(4);
  @$pb.TagNumber(10)
  set title(BoardTitlePayload value) => $_setField(10, value);
  @$pb.TagNumber(10)
  $core.bool hasTitle() => $_has(4);
  @$pb.TagNumber(10)
  void clearTitle() => $_clearField(10);
  @$pb.TagNumber(10)
  BoardTitlePayload ensureTitle() => $_ensure(4);

  @$pb.TagNumber(11)
  BoardSpawnPayload get spawn => $_getN(5);
  @$pb.TagNumber(11)
  set spawn(BoardSpawnPayload value) => $_setField(11, value);
  @$pb.TagNumber(11)
  $core.bool hasSpawn() => $_has(5);
  @$pb.TagNumber(11)
  void clearSpawn() => $_clearField(11);
  @$pb.TagNumber(11)
  BoardSpawnPayload ensureSpawn() => $_ensure(5);

  @$pb.TagNumber(12)
  BoardPostPayload get post => $_getN(6);
  @$pb.TagNumber(12)
  set post(BoardPostPayload value) => $_setField(12, value);
  @$pb.TagNumber(12)
  $core.bool hasPost() => $_has(6);
  @$pb.TagNumber(12)
  void clearPost() => $_clearField(12);
  @$pb.TagNumber(12)
  BoardPostPayload ensurePost() => $_ensure(6);

  @$pb.TagNumber(13)
  BoardModelPayload get model => $_getN(7);
  @$pb.TagNumber(13)
  set model(BoardModelPayload value) => $_setField(13, value);
  @$pb.TagNumber(13)
  $core.bool hasModel() => $_has(7);
  @$pb.TagNumber(13)
  void clearModel() => $_clearField(13);
  @$pb.TagNumber(13)
  BoardModelPayload ensureModel() => $_ensure(7);

  @$pb.TagNumber(14)
  BoardPausePayload get pause => $_getN(8);
  @$pb.TagNumber(14)
  set pause(BoardPausePayload value) => $_setField(14, value);
  @$pb.TagNumber(14)
  $core.bool hasPause() => $_has(8);
  @$pb.TagNumber(14)
  void clearPause() => $_clearField(14);
  @$pb.TagNumber(14)
  BoardPausePayload ensurePause() => $_ensure(8);

  @$pb.TagNumber(15)
  BoardResumePayload get resume => $_getN(9);
  @$pb.TagNumber(15)
  set resume(BoardResumePayload value) => $_setField(15, value);
  @$pb.TagNumber(15)
  $core.bool hasResume() => $_has(9);
  @$pb.TagNumber(15)
  void clearResume() => $_clearField(15);
  @$pb.TagNumber(15)
  BoardResumePayload ensureResume() => $_ensure(9);

  @$pb.TagNumber(16)
  BoardMergePayload get merge => $_getN(10);
  @$pb.TagNumber(16)
  set merge(BoardMergePayload value) => $_setField(16, value);
  @$pb.TagNumber(16)
  $core.bool hasMerge() => $_has(10);
  @$pb.TagNumber(16)
  void clearMerge() => $_clearField(16);
  @$pb.TagNumber(16)
  BoardMergePayload ensureMerge() => $_ensure(10);

  @$pb.TagNumber(17)
  BoardKillPayload get kill => $_getN(11);
  @$pb.TagNumber(17)
  set kill(BoardKillPayload value) => $_setField(17, value);
  @$pb.TagNumber(17)
  $core.bool hasKill() => $_has(11);
  @$pb.TagNumber(17)
  void clearKill() => $_clearField(17);
  @$pb.TagNumber(17)
  BoardKillPayload ensureKill() => $_ensure(11);

  @$pb.TagNumber(18)
  BoardClosePayload get close => $_getN(12);
  @$pb.TagNumber(18)
  set close(BoardClosePayload value) => $_setField(18, value);
  @$pb.TagNumber(18)
  $core.bool hasClose() => $_has(12);
  @$pb.TagNumber(18)
  void clearClose() => $_clearField(18);
  @$pb.TagNumber(18)
  BoardClosePayload ensureClose() => $_ensure(12);
}

/// MemberPresence is an ephemeral, non-persisted live execution status frame
/// pushed over STREAM_KIND_PUSH alongside board events.
class MemberPresence extends $pb.GeneratedMessage {
  factory MemberPresence({
    $core.String? boardKey,
    $core.String? memberName,
    $core.String? sessionId,
    OrchestratorLiveStatus? status,
    $core.String? activeTool,
    $fixnum.Int64? updatedAtMs,
  }) {
    final result = MemberPresence._();
    if (boardKey != null) result.boardKey = boardKey;
    if (memberName != null) result.memberName = memberName;
    if (sessionId != null) result.sessionId = sessionId;
    if (status != null) result.status = status;
    if (activeTool != null) result.activeTool = activeTool;
    if (updatedAtMs != null) result.updatedAtMs = updatedAtMs;
    return result;
  }

  MemberPresence._();

  factory MemberPresence.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      MemberPresence()..mergeFromBuffer(data, registry);
  factory MemberPresence.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      MemberPresence()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'MemberPresence',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: MemberPresence.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'boardKey')
    ..aOS(2, _omitFieldNames ? '' : 'memberName')
    ..aOS(3, _omitFieldNames ? '' : 'sessionId')
    ..aE<OrchestratorLiveStatus>(4, _omitFieldNames ? '' : 'status',
        enumValues: OrchestratorLiveStatus.values)
    ..aOS(5, _omitFieldNames ? '' : 'activeTool')
    ..aInt64(6, _omitFieldNames ? '' : 'updatedAtMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MemberPresence clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MemberPresence copyWith(void Function(MemberPresence) updates) =>
      super.copyWith((message) => updates(message as MemberPresence))
          as MemberPresence;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use MemberPresence() / MemberPresence.new instead')
  static MemberPresence create() => MemberPresence._();
  static $pb.GeneratedMessage $_createMessage() => MemberPresence._();
  @$core.override
  MemberPresence createEmptyInstance() => MemberPresence._();
  @$core.pragma('dart2js:noInline')
  static MemberPresence getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<MemberPresence>(
          MemberPresence.$_createMessage);
  static MemberPresence? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get boardKey => $_getSZ(0);
  @$pb.TagNumber(1)
  set boardKey($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasBoardKey() => $_has(0);
  @$pb.TagNumber(1)
  void clearBoardKey() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get memberName => $_getSZ(1);
  @$pb.TagNumber(2)
  set memberName($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasMemberName() => $_has(1);
  @$pb.TagNumber(2)
  void clearMemberName() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get sessionId => $_getSZ(2);
  @$pb.TagNumber(3)
  set sessionId($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasSessionId() => $_has(2);
  @$pb.TagNumber(3)
  void clearSessionId() => $_clearField(3);

  @$pb.TagNumber(4)
  OrchestratorLiveStatus get status => $_getN(3);
  @$pb.TagNumber(4)
  set status(OrchestratorLiveStatus value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasStatus() => $_has(3);
  @$pb.TagNumber(4)
  void clearStatus() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get activeTool => $_getSZ(4);
  @$pb.TagNumber(5)
  set activeTool($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasActiveTool() => $_has(4);
  @$pb.TagNumber(5)
  void clearActiveTool() => $_clearField(5);

  @$pb.TagNumber(6)
  $fixnum.Int64 get updatedAtMs => $_getI64(5);
  @$pb.TagNumber(6)
  set updatedAtMs($fixnum.Int64 value) => $_setInt64(5, value);
  @$pb.TagNumber(6)
  $core.bool hasUpdatedAtMs() => $_has(5);
  @$pb.TagNumber(6)
  void clearUpdatedAtMs() => $_clearField(6);
}

/// BoardPresenceBatch coalesces presence updates across members of a board.
class BoardPresenceBatch extends $pb.GeneratedMessage {
  factory BoardPresenceBatch({
    $core.String? boardKey,
    $core.Iterable<MemberPresence>? members,
  }) {
    final result = BoardPresenceBatch._();
    if (boardKey != null) result.boardKey = boardKey;
    if (members != null) result.members.addAll(members);
    return result;
  }

  BoardPresenceBatch._();

  factory BoardPresenceBatch.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardPresenceBatch()..mergeFromBuffer(data, registry);
  factory BoardPresenceBatch.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardPresenceBatch()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardPresenceBatch',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardPresenceBatch.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'boardKey')
    ..pPM<MemberPresence>(2, _omitFieldNames ? '' : 'members',
        subBuilder: MemberPresence.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardPresenceBatch clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardPresenceBatch copyWith(void Function(BoardPresenceBatch) updates) =>
      super.copyWith((message) => updates(message as BoardPresenceBatch))
          as BoardPresenceBatch;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BoardPresenceBatch() / BoardPresenceBatch.new instead')
  static BoardPresenceBatch create() => BoardPresenceBatch._();
  static $pb.GeneratedMessage $_createMessage() => BoardPresenceBatch._();
  @$core.override
  BoardPresenceBatch createEmptyInstance() => BoardPresenceBatch._();
  @$core.pragma('dart2js:noInline')
  static BoardPresenceBatch getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BoardPresenceBatch>(
          BoardPresenceBatch.$_createMessage);
  static BoardPresenceBatch? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get boardKey => $_getSZ(0);
  @$pb.TagNumber(1)
  set boardKey($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasBoardKey() => $_has(0);
  @$pb.TagNumber(1)
  void clearBoardKey() => $_clearField(1);

  @$pb.TagNumber(2)
  $pb.PbList<MemberPresence> get members => $_getList(1);
}

/// BoardSubscribeRequest subscribes to an orchestrator board's incremental
/// event-sourced stream.
class BoardSubscribeRequest extends $pb.GeneratedMessage {
  factory BoardSubscribeRequest({
    $core.String? boardKey,
    $fixnum.Int64? knownEpoch,
    $fixnum.Int64? sinceSeq,
    $core.bool? includePresence,
  }) {
    final result = BoardSubscribeRequest._();
    if (boardKey != null) result.boardKey = boardKey;
    if (knownEpoch != null) result.knownEpoch = knownEpoch;
    if (sinceSeq != null) result.sinceSeq = sinceSeq;
    if (includePresence != null) result.includePresence = includePresence;
    return result;
  }

  BoardSubscribeRequest._();

  factory BoardSubscribeRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardSubscribeRequest()..mergeFromBuffer(data, registry);
  factory BoardSubscribeRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardSubscribeRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardSubscribeRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardSubscribeRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'boardKey')
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'knownEpoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        3, _omitFieldNames ? '' : 'sinceSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOB(4, _omitFieldNames ? '' : 'includePresence')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardSubscribeRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardSubscribeRequest copyWith(
          void Function(BoardSubscribeRequest) updates) =>
      super.copyWith((message) => updates(message as BoardSubscribeRequest))
          as BoardSubscribeRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use BoardSubscribeRequest() / BoardSubscribeRequest.new instead')
  static BoardSubscribeRequest create() => BoardSubscribeRequest._();
  static $pb.GeneratedMessage $_createMessage() => BoardSubscribeRequest._();
  @$core.override
  BoardSubscribeRequest createEmptyInstance() => BoardSubscribeRequest._();
  @$core.pragma('dart2js:noInline')
  static BoardSubscribeRequest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BoardSubscribeRequest>(
          BoardSubscribeRequest.$_createMessage);
  static BoardSubscribeRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get boardKey => $_getSZ(0);
  @$pb.TagNumber(1)
  set boardKey($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasBoardKey() => $_has(0);
  @$pb.TagNumber(1)
  void clearBoardKey() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get knownEpoch => $_getI64(1);
  @$pb.TagNumber(2)
  set knownEpoch($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasKnownEpoch() => $_has(1);
  @$pb.TagNumber(2)
  void clearKnownEpoch() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get sinceSeq => $_getI64(2);
  @$pb.TagNumber(3)
  set sinceSeq($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasSinceSeq() => $_has(2);
  @$pb.TagNumber(3)
  void clearSinceSeq() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.bool get includePresence => $_getBF(3);
  @$pb.TagNumber(4)
  set includePresence($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasIncludePresence() => $_has(3);
  @$pb.TagNumber(4)
  void clearIncludePresence() => $_clearField(4);
}

/// BoardDelta delivers contiguous immutable board events since since_seq.
class BoardDelta extends $pb.GeneratedMessage {
  factory BoardDelta({
    $core.String? boardKey,
    $fixnum.Int64? epoch,
    $fixnum.Int64? fromSeq,
    $fixnum.Int64? toSeq,
    $core.Iterable<OrchestratorEvent>? events,
    $core.Iterable<MemberPresence>? presence,
    $core.bool? hasMore,
  }) {
    final result = BoardDelta._();
    if (boardKey != null) result.boardKey = boardKey;
    if (epoch != null) result.epoch = epoch;
    if (fromSeq != null) result.fromSeq = fromSeq;
    if (toSeq != null) result.toSeq = toSeq;
    if (events != null) result.events.addAll(events);
    if (presence != null) result.presence.addAll(presence);
    if (hasMore != null) result.hasMore = hasMore;
    return result;
  }

  BoardDelta._();

  factory BoardDelta.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardDelta()..mergeFromBuffer(data, registry);
  factory BoardDelta.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardDelta()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardDelta',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardDelta.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'boardKey')
    ..a<$fixnum.Int64>(2, _omitFieldNames ? '' : 'epoch', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(3, _omitFieldNames ? '' : 'fromSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(4, _omitFieldNames ? '' : 'toSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..pPM<OrchestratorEvent>(5, _omitFieldNames ? '' : 'events',
        subBuilder: OrchestratorEvent.$_createMessage)
    ..pPM<MemberPresence>(6, _omitFieldNames ? '' : 'presence',
        subBuilder: MemberPresence.$_createMessage)
    ..aOB(7, _omitFieldNames ? '' : 'hasMore')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardDelta clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardDelta copyWith(void Function(BoardDelta) updates) =>
      super.copyWith((message) => updates(message as BoardDelta)) as BoardDelta;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BoardDelta() / BoardDelta.new instead')
  static BoardDelta create() => BoardDelta._();
  static $pb.GeneratedMessage $_createMessage() => BoardDelta._();
  @$core.override
  BoardDelta createEmptyInstance() => BoardDelta._();
  @$core.pragma('dart2js:noInline')
  static BoardDelta getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BoardDelta>(BoardDelta.$_createMessage);
  static BoardDelta? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get boardKey => $_getSZ(0);
  @$pb.TagNumber(1)
  set boardKey($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasBoardKey() => $_has(0);
  @$pb.TagNumber(1)
  void clearBoardKey() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get epoch => $_getI64(1);
  @$pb.TagNumber(2)
  set epoch($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasEpoch() => $_has(1);
  @$pb.TagNumber(2)
  void clearEpoch() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get fromSeq => $_getI64(2);
  @$pb.TagNumber(3)
  set fromSeq($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasFromSeq() => $_has(2);
  @$pb.TagNumber(3)
  void clearFromSeq() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get toSeq => $_getI64(3);
  @$pb.TagNumber(4)
  set toSeq($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasToSeq() => $_has(3);
  @$pb.TagNumber(4)
  void clearToSeq() => $_clearField(4);

  @$pb.TagNumber(5)
  $pb.PbList<OrchestratorEvent> get events => $_getList(4);

  @$pb.TagNumber(6)
  $pb.PbList<MemberPresence> get presence => $_getList(5);

  @$pb.TagNumber(7)
  $core.bool get hasMore => $_getBF(6);
  @$pb.TagNumber(7)
  set hasMore($core.bool value) => $_setBool(6, value);
  @$pb.TagNumber(7)
  $core.bool hasHasMore() => $_has(6);
  @$pb.TagNumber(7)
  void clearHasMore() => $_clearField(7);
}

/// BoardPostRequest posts a message onto an orchestrator board.
/// Idempotency key is carried exclusively in FrameEnvelope.client_op_id.
class BoardPostRequest extends $pb.GeneratedMessage {
  factory BoardPostRequest({
    $core.String? boardKey,
    $core.String? text,
    $core.Iterable<$core.String>? mentions,
    $core.bool? isAll,
  }) {
    final result = BoardPostRequest._();
    if (boardKey != null) result.boardKey = boardKey;
    if (text != null) result.text = text;
    if (mentions != null) result.mentions.addAll(mentions);
    if (isAll != null) result.isAll = isAll;
    return result;
  }

  BoardPostRequest._();

  factory BoardPostRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardPostRequest()..mergeFromBuffer(data, registry);
  factory BoardPostRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardPostRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardPostRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardPostRequest.$_createMessage)
    ..aOS(2, _omitFieldNames ? '' : 'boardKey')
    ..aOS(3, _omitFieldNames ? '' : 'text')
    ..pPS(4, _omitFieldNames ? '' : 'mentions')
    ..aOB(5, _omitFieldNames ? '' : 'isAll')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardPostRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardPostRequest copyWith(void Function(BoardPostRequest) updates) =>
      super.copyWith((message) => updates(message as BoardPostRequest))
          as BoardPostRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use BoardPostRequest() / BoardPostRequest.new instead')
  static BoardPostRequest create() => BoardPostRequest._();
  static $pb.GeneratedMessage $_createMessage() => BoardPostRequest._();
  @$core.override
  BoardPostRequest createEmptyInstance() => BoardPostRequest._();
  @$core.pragma('dart2js:noInline')
  static BoardPostRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<BoardPostRequest>(
          BoardPostRequest.$_createMessage);
  static BoardPostRequest? _defaultInstance;

  @$pb.TagNumber(2)
  $core.String get boardKey => $_getSZ(0);
  @$pb.TagNumber(2)
  set boardKey($core.String value) => $_setString(0, value);
  @$pb.TagNumber(2)
  $core.bool hasBoardKey() => $_has(0);
  @$pb.TagNumber(2)
  void clearBoardKey() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get text => $_getSZ(1);
  @$pb.TagNumber(3)
  set text($core.String value) => $_setString(1, value);
  @$pb.TagNumber(3)
  $core.bool hasText() => $_has(1);
  @$pb.TagNumber(3)
  void clearText() => $_clearField(3);

  @$pb.TagNumber(4)
  $pb.PbList<$core.String> get mentions => $_getList(2);

  @$pb.TagNumber(5)
  $core.bool get isAll => $_getBF(3);
  @$pb.TagNumber(5)
  set isAll($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(5)
  $core.bool hasIsAll() => $_has(3);
  @$pb.TagNumber(5)
  void clearIsAll() => $_clearField(5);
}

/// BoardControlRequest issues a controlled operation against a board or member.
/// Idempotency key is carried exclusively in FrameEnvelope.client_op_id.
class BoardControlRequest extends $pb.GeneratedMessage {
  factory BoardControlRequest({
    $core.String? boardKey,
    BoardControlAction? action,
    $core.String? targetMember,
    $core.String? model,
    $core.String? effort,
    $core.String? title,
    $core.String? reason,
  }) {
    final result = BoardControlRequest._();
    if (boardKey != null) result.boardKey = boardKey;
    if (action != null) result.action = action;
    if (targetMember != null) result.targetMember = targetMember;
    if (model != null) result.model = model;
    if (effort != null) result.effort = effort;
    if (title != null) result.title = title;
    if (reason != null) result.reason = reason;
    return result;
  }

  BoardControlRequest._();

  factory BoardControlRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardControlRequest()..mergeFromBuffer(data, registry);
  factory BoardControlRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardControlRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardControlRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardControlRequest.$_createMessage)
    ..aOS(2, _omitFieldNames ? '' : 'boardKey')
    ..aE<BoardControlAction>(3, _omitFieldNames ? '' : 'action',
        enumValues: BoardControlAction.values)
    ..aOS(4, _omitFieldNames ? '' : 'targetMember')
    ..aOS(5, _omitFieldNames ? '' : 'model')
    ..aOS(6, _omitFieldNames ? '' : 'effort')
    ..aOS(7, _omitFieldNames ? '' : 'title')
    ..aOS(8, _omitFieldNames ? '' : 'reason')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardControlRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardControlRequest copyWith(void Function(BoardControlRequest) updates) =>
      super.copyWith((message) => updates(message as BoardControlRequest))
          as BoardControlRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core
      .Deprecated('Use BoardControlRequest() / BoardControlRequest.new instead')
  static BoardControlRequest create() => BoardControlRequest._();
  static $pb.GeneratedMessage $_createMessage() => BoardControlRequest._();
  @$core.override
  BoardControlRequest createEmptyInstance() => BoardControlRequest._();
  @$core.pragma('dart2js:noInline')
  static BoardControlRequest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BoardControlRequest>(
          BoardControlRequest.$_createMessage);
  static BoardControlRequest? _defaultInstance;

  @$pb.TagNumber(2)
  $core.String get boardKey => $_getSZ(0);
  @$pb.TagNumber(2)
  set boardKey($core.String value) => $_setString(0, value);
  @$pb.TagNumber(2)
  $core.bool hasBoardKey() => $_has(0);
  @$pb.TagNumber(2)
  void clearBoardKey() => $_clearField(2);

  @$pb.TagNumber(3)
  BoardControlAction get action => $_getN(1);
  @$pb.TagNumber(3)
  set action(BoardControlAction value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasAction() => $_has(1);
  @$pb.TagNumber(3)
  void clearAction() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get targetMember => $_getSZ(2);
  @$pb.TagNumber(4)
  set targetMember($core.String value) => $_setString(2, value);
  @$pb.TagNumber(4)
  $core.bool hasTargetMember() => $_has(2);
  @$pb.TagNumber(4)
  void clearTargetMember() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get model => $_getSZ(3);
  @$pb.TagNumber(5)
  set model($core.String value) => $_setString(3, value);
  @$pb.TagNumber(5)
  $core.bool hasModel() => $_has(3);
  @$pb.TagNumber(5)
  void clearModel() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get effort => $_getSZ(4);
  @$pb.TagNumber(6)
  set effort($core.String value) => $_setString(4, value);
  @$pb.TagNumber(6)
  $core.bool hasEffort() => $_has(4);
  @$pb.TagNumber(6)
  void clearEffort() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.String get title => $_getSZ(5);
  @$pb.TagNumber(7)
  set title($core.String value) => $_setString(5, value);
  @$pb.TagNumber(7)
  $core.bool hasTitle() => $_has(5);
  @$pb.TagNumber(7)
  void clearTitle() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.String get reason => $_getSZ(6);
  @$pb.TagNumber(8)
  set reason($core.String value) => $_setString(6, value);
  @$pb.TagNumber(8)
  $core.bool hasReason() => $_has(6);
  @$pb.TagNumber(8)
  void clearReason() => $_clearField(8);
}

/// BoardControlResponse confirms execution or returns a structured error.
class BoardControlResponse extends $pb.GeneratedMessage {
  factory BoardControlResponse({
    $core.List<$core.int>? clientOpId,
    $core.bool? ok,
    $core.bool? deduplicated,
    $fixnum.Int64? appendedSeq,
    $0.ProtocolError? error,
  }) {
    final result = BoardControlResponse._();
    if (clientOpId != null) result.clientOpId = clientOpId;
    if (ok != null) result.ok = ok;
    if (deduplicated != null) result.deduplicated = deduplicated;
    if (appendedSeq != null) result.appendedSeq = appendedSeq;
    if (error != null) result.error = error;
    return result;
  }

  BoardControlResponse._();

  factory BoardControlResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardControlResponse()..mergeFromBuffer(data, registry);
  factory BoardControlResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BoardControlResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BoardControlResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'baocode.v3'),
      createEmptyInstance: BoardControlResponse.$_createMessage)
    ..a<$core.List<$core.int>>(
        1, _omitFieldNames ? '' : 'clientOpId', $pb.PbFieldType.OY)
    ..aOB(2, _omitFieldNames ? '' : 'ok')
    ..aOB(3, _omitFieldNames ? '' : 'deduplicated')
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'appendedSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOM<$0.ProtocolError>(5, _omitFieldNames ? '' : 'error',
        subBuilder: $0.ProtocolError.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardControlResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BoardControlResponse copyWith(void Function(BoardControlResponse) updates) =>
      super.copyWith((message) => updates(message as BoardControlResponse))
          as BoardControlResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use BoardControlResponse() / BoardControlResponse.new instead')
  static BoardControlResponse create() => BoardControlResponse._();
  static $pb.GeneratedMessage $_createMessage() => BoardControlResponse._();
  @$core.override
  BoardControlResponse createEmptyInstance() => BoardControlResponse._();
  @$core.pragma('dart2js:noInline')
  static BoardControlResponse getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BoardControlResponse>(
          BoardControlResponse.$_createMessage);
  static BoardControlResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $core.List<$core.int> get clientOpId => $_getN(0);
  @$pb.TagNumber(1)
  set clientOpId($core.List<$core.int> value) => $_setBytes(0, value);
  @$pb.TagNumber(1)
  $core.bool hasClientOpId() => $_has(0);
  @$pb.TagNumber(1)
  void clearClientOpId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.bool get ok => $_getBF(1);
  @$pb.TagNumber(2)
  set ok($core.bool value) => $_setBool(1, value);
  @$pb.TagNumber(2)
  $core.bool hasOk() => $_has(1);
  @$pb.TagNumber(2)
  void clearOk() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.bool get deduplicated => $_getBF(2);
  @$pb.TagNumber(3)
  set deduplicated($core.bool value) => $_setBool(2, value);
  @$pb.TagNumber(3)
  $core.bool hasDeduplicated() => $_has(2);
  @$pb.TagNumber(3)
  void clearDeduplicated() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get appendedSeq => $_getI64(3);
  @$pb.TagNumber(4)
  set appendedSeq($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasAppendedSeq() => $_has(3);
  @$pb.TagNumber(4)
  void clearAppendedSeq() => $_clearField(4);

  @$pb.TagNumber(5)
  $0.ProtocolError get error => $_getN(4);
  @$pb.TagNumber(5)
  set error($0.ProtocolError value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasError() => $_has(4);
  @$pb.TagNumber(5)
  void clearError() => $_clearField(5);
  @$pb.TagNumber(5)
  $0.ProtocolError ensureError() => $_ensure(4);
}

const $core.bool _omitFieldNames =
    $core.bool.fromEnvironment('protobuf.omit_field_names');
const $core.bool _omitMessageNames =
    $core.bool.fromEnvironment('protobuf.omit_message_names');
