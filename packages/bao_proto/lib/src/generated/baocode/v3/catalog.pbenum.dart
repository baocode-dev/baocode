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

import 'package:protobuf/protobuf.dart' as $pb;

/// SessionStatus represents the live execution state of an agent session.
class SessionStatus extends $pb.ProtobufEnum {
  static const SessionStatus SESSION_STATUS_UNSPECIFIED =
      SessionStatus._(0, _omitEnumNames ? '' : 'SESSION_STATUS_UNSPECIFIED');
  static const SessionStatus SESSION_STATUS_IDLE =
      SessionStatus._(1, _omitEnumNames ? '' : 'SESSION_STATUS_IDLE');
  static const SessionStatus SESSION_STATUS_RUNNING =
      SessionStatus._(2, _omitEnumNames ? '' : 'SESSION_STATUS_RUNNING');
  static const SessionStatus SESSION_STATUS_NEEDS_INPUT =
      SessionStatus._(3, _omitEnumNames ? '' : 'SESSION_STATUS_NEEDS_INPUT');
  static const SessionStatus SESSION_STATUS_ERROR =
      SessionStatus._(4, _omitEnumNames ? '' : 'SESSION_STATUS_ERROR');
  static const SessionStatus SESSION_STATUS_ARCHIVED =
      SessionStatus._(5, _omitEnumNames ? '' : 'SESSION_STATUS_ARCHIVED');

  static const $core.List<SessionStatus> values = <SessionStatus>[
    SESSION_STATUS_UNSPECIFIED,
    SESSION_STATUS_IDLE,
    SESSION_STATUS_RUNNING,
    SESSION_STATUS_NEEDS_INPUT,
    SESSION_STATUS_ERROR,
    SESSION_STATUS_ARCHIVED,
  ];

  static final $core.List<SessionStatus?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 5);
  static SessionStatus? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const SessionStatus._(super.value, super.name);
}

/// BotAbility lists optional permissions granted to a user-defined bot.
class BotAbility extends $pb.ProtobufEnum {
  static const BotAbility BOT_ABILITY_UNSPECIFIED =
      BotAbility._(0, _omitEnumNames ? '' : 'BOT_ABILITY_UNSPECIFIED');
  static const BotAbility BOT_ABILITY_AGENTS =
      BotAbility._(1, _omitEnumNames ? '' : 'BOT_ABILITY_AGENTS');
  static const BotAbility BOT_ABILITY_BROWSER =
      BotAbility._(2, _omitEnumNames ? '' : 'BOT_ABILITY_BROWSER');
  static const BotAbility BOT_ABILITY_PROACTIVE =
      BotAbility._(3, _omitEnumNames ? '' : 'BOT_ABILITY_PROACTIVE');

  static const $core.List<BotAbility> values = <BotAbility>[
    BOT_ABILITY_UNSPECIFIED,
    BOT_ABILITY_AGENTS,
    BOT_ABILITY_BROWSER,
    BOT_ABILITY_PROACTIVE,
  ];

  static final $core.List<BotAbility?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 3);
  static BotAbility? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const BotAbility._(super.value, super.name);
}

/// BotStatus represents a bot's live reply state.
class BotStatus extends $pb.ProtobufEnum {
  static const BotStatus BOT_STATUS_UNSPECIFIED =
      BotStatus._(0, _omitEnumNames ? '' : 'BOT_STATUS_UNSPECIFIED');
  static const BotStatus BOT_STATUS_IDLE =
      BotStatus._(1, _omitEnumNames ? '' : 'BOT_STATUS_IDLE');
  static const BotStatus BOT_STATUS_THINKING =
      BotStatus._(2, _omitEnumNames ? '' : 'BOT_STATUS_THINKING');
  static const BotStatus BOT_STATUS_TYPING =
      BotStatus._(3, _omitEnumNames ? '' : 'BOT_STATUS_TYPING');

  static const $core.List<BotStatus> values = <BotStatus>[
    BOT_STATUS_UNSPECIFIED,
    BOT_STATUS_IDLE,
    BOT_STATUS_THINKING,
    BOT_STATUS_TYPING,
  ];

  static final $core.List<BotStatus?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 3);
  static BotStatus? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const BotStatus._(super.value, super.name);
}

class ProjectIcon_Kind extends $pb.ProtobufEnum {
  static const ProjectIcon_Kind KIND_UNSPECIFIED =
      ProjectIcon_Kind._(0, _omitEnumNames ? '' : 'KIND_UNSPECIFIED');
  static const ProjectIcon_Kind KIND_FOLDER =
      ProjectIcon_Kind._(1, _omitEnumNames ? '' : 'KIND_FOLDER');
  static const ProjectIcon_Kind KIND_EMOJI =
      ProjectIcon_Kind._(2, _omitEnumNames ? '' : 'KIND_EMOJI');
  static const ProjectIcon_Kind KIND_CODICON =
      ProjectIcon_Kind._(3, _omitEnumNames ? '' : 'KIND_CODICON');
  static const ProjectIcon_Kind KIND_BRAND =
      ProjectIcon_Kind._(4, _omitEnumNames ? '' : 'KIND_BRAND');
  static const ProjectIcon_Kind KIND_IMAGE_BLOB =
      ProjectIcon_Kind._(5, _omitEnumNames ? '' : 'KIND_IMAGE_BLOB');

  static const $core.List<ProjectIcon_Kind> values = <ProjectIcon_Kind>[
    KIND_UNSPECIFIED,
    KIND_FOLDER,
    KIND_EMOJI,
    KIND_CODICON,
    KIND_BRAND,
    KIND_IMAGE_BLOB,
  ];

  static final $core.List<ProjectIcon_Kind?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 5);
  static ProjectIcon_Kind? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const ProjectIcon_Kind._(super.value, super.name);
}

const $core.bool _omitEnumNames =
    $core.bool.fromEnvironment('protobuf.omit_enum_names');
