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

import 'package:protobuf/protobuf.dart' as $pb;

/// OrchestratorEventType mirrors the append-only event kinds in BaoCode's
/// event-sourced orchestrator board log (Issue #1785).
class OrchestratorEventType extends $pb.ProtobufEnum {
  static const OrchestratorEventType ORCHESTRATOR_EVENT_TYPE_UNSPECIFIED =
      OrchestratorEventType._(
          0, _omitEnumNames ? '' : 'ORCHESTRATOR_EVENT_TYPE_UNSPECIFIED');
  static const OrchestratorEventType ORCHESTRATOR_EVENT_TYPE_TITLE =
      OrchestratorEventType._(
          1, _omitEnumNames ? '' : 'ORCHESTRATOR_EVENT_TYPE_TITLE');
  static const OrchestratorEventType ORCHESTRATOR_EVENT_TYPE_SPAWN =
      OrchestratorEventType._(
          2, _omitEnumNames ? '' : 'ORCHESTRATOR_EVENT_TYPE_SPAWN');
  static const OrchestratorEventType ORCHESTRATOR_EVENT_TYPE_POST =
      OrchestratorEventType._(
          3, _omitEnumNames ? '' : 'ORCHESTRATOR_EVENT_TYPE_POST');
  static const OrchestratorEventType ORCHESTRATOR_EVENT_TYPE_MODEL =
      OrchestratorEventType._(
          4, _omitEnumNames ? '' : 'ORCHESTRATOR_EVENT_TYPE_MODEL');
  static const OrchestratorEventType ORCHESTRATOR_EVENT_TYPE_PAUSE =
      OrchestratorEventType._(
          5, _omitEnumNames ? '' : 'ORCHESTRATOR_EVENT_TYPE_PAUSE');
  static const OrchestratorEventType ORCHESTRATOR_EVENT_TYPE_RESUME =
      OrchestratorEventType._(
          6, _omitEnumNames ? '' : 'ORCHESTRATOR_EVENT_TYPE_RESUME');
  static const OrchestratorEventType ORCHESTRATOR_EVENT_TYPE_MERGE =
      OrchestratorEventType._(
          7, _omitEnumNames ? '' : 'ORCHESTRATOR_EVENT_TYPE_MERGE');
  static const OrchestratorEventType ORCHESTRATOR_EVENT_TYPE_KILL =
      OrchestratorEventType._(
          8, _omitEnumNames ? '' : 'ORCHESTRATOR_EVENT_TYPE_KILL');
  static const OrchestratorEventType ORCHESTRATOR_EVENT_TYPE_CLOSE =
      OrchestratorEventType._(
          9, _omitEnumNames ? '' : 'ORCHESTRATOR_EVENT_TYPE_CLOSE');

  static const $core.List<OrchestratorEventType> values =
      <OrchestratorEventType>[
    ORCHESTRATOR_EVENT_TYPE_UNSPECIFIED,
    ORCHESTRATOR_EVENT_TYPE_TITLE,
    ORCHESTRATOR_EVENT_TYPE_SPAWN,
    ORCHESTRATOR_EVENT_TYPE_POST,
    ORCHESTRATOR_EVENT_TYPE_MODEL,
    ORCHESTRATOR_EVENT_TYPE_PAUSE,
    ORCHESTRATOR_EVENT_TYPE_RESUME,
    ORCHESTRATOR_EVENT_TYPE_MERGE,
    ORCHESTRATOR_EVENT_TYPE_KILL,
    ORCHESTRATOR_EVENT_TYPE_CLOSE,
  ];

  static final $core.List<OrchestratorEventType?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 9);
  static OrchestratorEventType? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const OrchestratorEventType._(super.value, super.name);
}

/// OrchestratorLiveStatus represents the ephemeral runtime state of a board
/// member derived from live execution probes (never persisted as mutable state).
class OrchestratorLiveStatus extends $pb.ProtobufEnum {
  static const OrchestratorLiveStatus ORCHESTRATOR_LIVE_STATUS_UNSPECIFIED =
      OrchestratorLiveStatus._(
          0, _omitEnumNames ? '' : 'ORCHESTRATOR_LIVE_STATUS_UNSPECIFIED');
  static const OrchestratorLiveStatus ORCHESTRATOR_LIVE_STATUS_WORKING =
      OrchestratorLiveStatus._(
          1, _omitEnumNames ? '' : 'ORCHESTRATOR_LIVE_STATUS_WORKING');
  static const OrchestratorLiveStatus ORCHESTRATOR_LIVE_STATUS_WAITING =
      OrchestratorLiveStatus._(
          2, _omitEnumNames ? '' : 'ORCHESTRATOR_LIVE_STATUS_WAITING');
  static const OrchestratorLiveStatus ORCHESTRATOR_LIVE_STATUS_STOPPED =
      OrchestratorLiveStatus._(
          3, _omitEnumNames ? '' : 'ORCHESTRATOR_LIVE_STATUS_STOPPED');
  static const OrchestratorLiveStatus ORCHESTRATOR_LIVE_STATUS_KILLED =
      OrchestratorLiveStatus._(
          4, _omitEnumNames ? '' : 'ORCHESTRATOR_LIVE_STATUS_KILLED');

  static const $core.List<OrchestratorLiveStatus> values =
      <OrchestratorLiveStatus>[
    ORCHESTRATOR_LIVE_STATUS_UNSPECIFIED,
    ORCHESTRATOR_LIVE_STATUS_WORKING,
    ORCHESTRATOR_LIVE_STATUS_WAITING,
    ORCHESTRATOR_LIVE_STATUS_STOPPED,
    ORCHESTRATOR_LIVE_STATUS_KILLED,
  ];

  static final $core.List<OrchestratorLiveStatus?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static OrchestratorLiveStatus? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const OrchestratorLiveStatus._(super.value, super.name);
}

/// BoardControlAction enumerates controlled orchestrator actions exposed to
/// authorized peers (guarded by AuthGuard scopes).
class BoardControlAction extends $pb.ProtobufEnum {
  static const BoardControlAction BOARD_CONTROL_ACTION_UNSPECIFIED =
      BoardControlAction._(
          0, _omitEnumNames ? '' : 'BOARD_CONTROL_ACTION_UNSPECIFIED');
  static const BoardControlAction BOARD_CONTROL_ACTION_PAUSE =
      BoardControlAction._(
          1, _omitEnumNames ? '' : 'BOARD_CONTROL_ACTION_PAUSE');
  static const BoardControlAction BOARD_CONTROL_ACTION_RESUME =
      BoardControlAction._(
          2, _omitEnumNames ? '' : 'BOARD_CONTROL_ACTION_RESUME');
  static const BoardControlAction BOARD_CONTROL_ACTION_MODEL =
      BoardControlAction._(
          3, _omitEnumNames ? '' : 'BOARD_CONTROL_ACTION_MODEL');
  static const BoardControlAction BOARD_CONTROL_ACTION_KILL =
      BoardControlAction._(
          4, _omitEnumNames ? '' : 'BOARD_CONTROL_ACTION_KILL');
  static const BoardControlAction BOARD_CONTROL_ACTION_CLOSE =
      BoardControlAction._(
          5, _omitEnumNames ? '' : 'BOARD_CONTROL_ACTION_CLOSE');
  static const BoardControlAction BOARD_CONTROL_ACTION_MERGE =
      BoardControlAction._(
          6, _omitEnumNames ? '' : 'BOARD_CONTROL_ACTION_MERGE');
  static const BoardControlAction BOARD_CONTROL_ACTION_TITLE =
      BoardControlAction._(
          7, _omitEnumNames ? '' : 'BOARD_CONTROL_ACTION_TITLE');

  static const $core.List<BoardControlAction> values = <BoardControlAction>[
    BOARD_CONTROL_ACTION_UNSPECIFIED,
    BOARD_CONTROL_ACTION_PAUSE,
    BOARD_CONTROL_ACTION_RESUME,
    BOARD_CONTROL_ACTION_MODEL,
    BOARD_CONTROL_ACTION_KILL,
    BOARD_CONTROL_ACTION_CLOSE,
    BOARD_CONTROL_ACTION_MERGE,
    BOARD_CONTROL_ACTION_TITLE,
  ];

  static final $core.List<BoardControlAction?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 7);
  static BoardControlAction? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const BoardControlAction._(super.value, super.name);
}

const $core.bool _omitEnumNames =
    $core.bool.fromEnvironment('protobuf.omit_enum_names');
