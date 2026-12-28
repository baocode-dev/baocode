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

import 'package:protobuf/protobuf.dart' as $pb;

/// ChatRole identifies the author role of a conversation item.
class ChatRole extends $pb.ProtobufEnum {
  static const ChatRole CHAT_ROLE_UNSPECIFIED =
      ChatRole._(0, _omitEnumNames ? '' : 'CHAT_ROLE_UNSPECIFIED');
  static const ChatRole CHAT_ROLE_USER =
      ChatRole._(1, _omitEnumNames ? '' : 'CHAT_ROLE_USER');
  static const ChatRole CHAT_ROLE_ASSISTANT =
      ChatRole._(2, _omitEnumNames ? '' : 'CHAT_ROLE_ASSISTANT');
  static const ChatRole CHAT_ROLE_SYSTEM =
      ChatRole._(3, _omitEnumNames ? '' : 'CHAT_ROLE_SYSTEM');
  static const ChatRole CHAT_ROLE_TOOL =
      ChatRole._(4, _omitEnumNames ? '' : 'CHAT_ROLE_TOOL');

  static const $core.List<ChatRole> values = <ChatRole>[
    CHAT_ROLE_UNSPECIFIED,
    CHAT_ROLE_USER,
    CHAT_ROLE_ASSISTANT,
    CHAT_ROLE_SYSTEM,
    CHAT_ROLE_TOOL,
  ];

  static final $core.List<ChatRole?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static ChatRole? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const ChatRole._(super.value, super.name);
}

/// InteractionKind classifies blocking user prompts / approvals inside a turn.
class InteractionKind extends $pb.ProtobufEnum {
  static const InteractionKind INTERACTION_KIND_UNSPECIFIED = InteractionKind._(
      0, _omitEnumNames ? '' : 'INTERACTION_KIND_UNSPECIFIED');
  static const InteractionKind INTERACTION_KIND_PERMISSION =
      InteractionKind._(1, _omitEnumNames ? '' : 'INTERACTION_KIND_PERMISSION');
  static const InteractionKind INTERACTION_KIND_PLAN_APPROVAL =
      InteractionKind._(
          2, _omitEnumNames ? '' : 'INTERACTION_KIND_PLAN_APPROVAL');
  static const InteractionKind INTERACTION_KIND_QUESTION =
      InteractionKind._(3, _omitEnumNames ? '' : 'INTERACTION_KIND_QUESTION');
  static const InteractionKind INTERACTION_KIND_CONFIRMATION =
      InteractionKind._(
          4, _omitEnumNames ? '' : 'INTERACTION_KIND_CONFIRMATION');

  static const $core.List<InteractionKind> values = <InteractionKind>[
    INTERACTION_KIND_UNSPECIFIED,
    INTERACTION_KIND_PERMISSION,
    INTERACTION_KIND_PLAN_APPROVAL,
    INTERACTION_KIND_QUESTION,
    INTERACTION_KIND_CONFIRMATION,
  ];

  static final $core.List<InteractionKind?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static InteractionKind? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const InteractionKind._(super.value, super.name);
}

/// InteractionStatus reports the authoritative resolution state of a pending
/// interaction (#520 First-Writer-Wins convergence).
class InteractionStatus extends $pb.ProtobufEnum {
  static const InteractionStatus INTERACTION_STATUS_UNSPECIFIED =
      InteractionStatus._(
          0, _omitEnumNames ? '' : 'INTERACTION_STATUS_UNSPECIFIED');
  static const InteractionStatus INTERACTION_STATUS_PENDING =
      InteractionStatus._(
          1, _omitEnumNames ? '' : 'INTERACTION_STATUS_PENDING');
  static const InteractionStatus INTERACTION_STATUS_RESOLVED =
      InteractionStatus._(
          2, _omitEnumNames ? '' : 'INTERACTION_STATUS_RESOLVED');
  static const InteractionStatus INTERACTION_STATUS_EXPIRED =
      InteractionStatus._(
          3, _omitEnumNames ? '' : 'INTERACTION_STATUS_EXPIRED');
  static const InteractionStatus INTERACTION_STATUS_CANCELLED =
      InteractionStatus._(
          4, _omitEnumNames ? '' : 'INTERACTION_STATUS_CANCELLED');

  static const $core.List<InteractionStatus> values = <InteractionStatus>[
    INTERACTION_STATUS_UNSPECIFIED,
    INTERACTION_STATUS_PENDING,
    INTERACTION_STATUS_RESOLVED,
    INTERACTION_STATUS_EXPIRED,
    INTERACTION_STATUS_CANCELLED,
  ];

  static final $core.List<InteractionStatus?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static InteractionStatus? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const InteractionStatus._(super.value, super.name);
}

/// ItemPatchField identifies the target field for an explicit streaming append
/// delta (ITEM_TEXT_DELTA), eliminating fragile array-index JSON patches.
class ItemPatchField extends $pb.ProtobufEnum {
  static const ItemPatchField ITEM_PATCH_FIELD_UNSPECIFIED =
      ItemPatchField._(0, _omitEnumNames ? '' : 'ITEM_PATCH_FIELD_UNSPECIFIED');
  static const ItemPatchField ITEM_PATCH_FIELD_TEXT =
      ItemPatchField._(1, _omitEnumNames ? '' : 'ITEM_PATCH_FIELD_TEXT');
  static const ItemPatchField ITEM_PATCH_FIELD_THINKING =
      ItemPatchField._(2, _omitEnumNames ? '' : 'ITEM_PATCH_FIELD_THINKING');
  static const ItemPatchField ITEM_PATCH_FIELD_TOOL_OUTPUT =
      ItemPatchField._(3, _omitEnumNames ? '' : 'ITEM_PATCH_FIELD_TOOL_OUTPUT');
  static const ItemPatchField ITEM_PATCH_FIELD_TOOL_INPUT =
      ItemPatchField._(4, _omitEnumNames ? '' : 'ITEM_PATCH_FIELD_TOOL_INPUT');
  static const ItemPatchField ITEM_PATCH_FIELD_DIFF_CONTENT = ItemPatchField._(
      5, _omitEnumNames ? '' : 'ITEM_PATCH_FIELD_DIFF_CONTENT');
  static const ItemPatchField ITEM_PATCH_FIELD_RESULT =
      ItemPatchField._(6, _omitEnumNames ? '' : 'ITEM_PATCH_FIELD_RESULT');
  static const ItemPatchField ITEM_PATCH_FIELD_TITLE =
      ItemPatchField._(7, _omitEnumNames ? '' : 'ITEM_PATCH_FIELD_TITLE');

  static const $core.List<ItemPatchField> values = <ItemPatchField>[
    ITEM_PATCH_FIELD_UNSPECIFIED,
    ITEM_PATCH_FIELD_TEXT,
    ITEM_PATCH_FIELD_THINKING,
    ITEM_PATCH_FIELD_TOOL_OUTPUT,
    ITEM_PATCH_FIELD_TOOL_INPUT,
    ITEM_PATCH_FIELD_DIFF_CONTENT,
    ITEM_PATCH_FIELD_RESULT,
    ITEM_PATCH_FIELD_TITLE,
  ];

  static final $core.List<ItemPatchField?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 7);
  static ItemPatchField? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const ItemPatchField._(super.value, super.name);
}

/// DiffLineKind represents a single line type in a compact code diff preview.
class DiffLineKind extends $pb.ProtobufEnum {
  static const DiffLineKind DIFF_LINE_KIND_UNSPECIFIED =
      DiffLineKind._(0, _omitEnumNames ? '' : 'DIFF_LINE_KIND_UNSPECIFIED');
  static const DiffLineKind DIFF_LINE_KIND_CONTEXT =
      DiffLineKind._(1, _omitEnumNames ? '' : 'DIFF_LINE_KIND_CONTEXT');
  static const DiffLineKind DIFF_LINE_KIND_ADD =
      DiffLineKind._(2, _omitEnumNames ? '' : 'DIFF_LINE_KIND_ADD');
  static const DiffLineKind DIFF_LINE_KIND_REMOVE =
      DiffLineKind._(3, _omitEnumNames ? '' : 'DIFF_LINE_KIND_REMOVE');
  static const DiffLineKind DIFF_LINE_KIND_HUNK_HEADER =
      DiffLineKind._(4, _omitEnumNames ? '' : 'DIFF_LINE_KIND_HUNK_HEADER');

  static const $core.List<DiffLineKind> values = <DiffLineKind>[
    DIFF_LINE_KIND_UNSPECIFIED,
    DIFF_LINE_KIND_CONTEXT,
    DIFF_LINE_KIND_ADD,
    DIFF_LINE_KIND_REMOVE,
    DIFF_LINE_KIND_HUNK_HEADER,
  ];

  static final $core.List<DiffLineKind?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static DiffLineKind? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const DiffLineKind._(super.value, super.name);
}

/// OutboxOpKind identifies durable client-side queued mutations (stored in
/// local SQLite outbox and keyed by UUIDv7 FrameEnvelope.client_op_id).
class OutboxOpKind extends $pb.ProtobufEnum {
  static const OutboxOpKind OUTBOX_OP_KIND_UNSPECIFIED =
      OutboxOpKind._(0, _omitEnumNames ? '' : 'OUTBOX_OP_KIND_UNSPECIFIED');
  static const OutboxOpKind OUTBOX_OP_KIND_SEND_MESSAGE =
      OutboxOpKind._(1, _omitEnumNames ? '' : 'OUTBOX_OP_KIND_SEND_MESSAGE');
  static const OutboxOpKind OUTBOX_OP_KIND_ENQUEUE_MESSAGE =
      OutboxOpKind._(2, _omitEnumNames ? '' : 'OUTBOX_OP_KIND_ENQUEUE_MESSAGE');
  static const OutboxOpKind OUTBOX_OP_KIND_QUEUE_MUTATE =
      OutboxOpKind._(3, _omitEnumNames ? '' : 'OUTBOX_OP_KIND_QUEUE_MUTATE');
  static const OutboxOpKind OUTBOX_OP_KIND_SEND_GROUP =
      OutboxOpKind._(4, _omitEnumNames ? '' : 'OUTBOX_OP_KIND_SEND_GROUP');
  static const OutboxOpKind OUTBOX_OP_KIND_INTERACTION_ANSWER = OutboxOpKind._(
      5, _omitEnumNames ? '' : 'OUTBOX_OP_KIND_INTERACTION_ANSWER');
  static const OutboxOpKind OUTBOX_OP_KIND_BOARD_POST =
      OutboxOpKind._(6, _omitEnumNames ? '' : 'OUTBOX_OP_KIND_BOARD_POST');
  static const OutboxOpKind OUTBOX_OP_KIND_BOARD_CONTROL =
      OutboxOpKind._(7, _omitEnumNames ? '' : 'OUTBOX_OP_KIND_BOARD_CONTROL');
  static const OutboxOpKind OUTBOX_OP_KIND_SESSION_CONFIG =
      OutboxOpKind._(8, _omitEnumNames ? '' : 'OUTBOX_OP_KIND_SESSION_CONFIG');

  static const $core.List<OutboxOpKind> values = <OutboxOpKind>[
    OUTBOX_OP_KIND_UNSPECIFIED,
    OUTBOX_OP_KIND_SEND_MESSAGE,
    OUTBOX_OP_KIND_ENQUEUE_MESSAGE,
    OUTBOX_OP_KIND_QUEUE_MUTATE,
    OUTBOX_OP_KIND_SEND_GROUP,
    OUTBOX_OP_KIND_INTERACTION_ANSWER,
    OUTBOX_OP_KIND_BOARD_POST,
    OUTBOX_OP_KIND_BOARD_CONTROL,
    OUTBOX_OP_KIND_SESSION_CONFIG,
  ];

  static final $core.List<OutboxOpKind?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 8);
  static OutboxOpKind? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const OutboxOpKind._(super.value, super.name);
}

class QueueMutation_Action extends $pb.ProtobufEnum {
  static const QueueMutation_Action ACTION_UNSPECIFIED =
      QueueMutation_Action._(0, _omitEnumNames ? '' : 'ACTION_UNSPECIFIED');
  static const QueueMutation_Action ACTION_MOVE =
      QueueMutation_Action._(1, _omitEnumNames ? '' : 'ACTION_MOVE');
  static const QueueMutation_Action ACTION_SET_HELD =
      QueueMutation_Action._(2, _omitEnumNames ? '' : 'ACTION_SET_HELD');
  static const QueueMutation_Action ACTION_REMOVE =
      QueueMutation_Action._(3, _omitEnumNames ? '' : 'ACTION_REMOVE');
  static const QueueMutation_Action ACTION_SEND_NOW =
      QueueMutation_Action._(4, _omitEnumNames ? '' : 'ACTION_SEND_NOW');

  static const $core.List<QueueMutation_Action> values = <QueueMutation_Action>[
    ACTION_UNSPECIFIED,
    ACTION_MOVE,
    ACTION_SET_HELD,
    ACTION_REMOVE,
    ACTION_SEND_NOW,
  ];

  static final $core.List<QueueMutation_Action?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static QueueMutation_Action? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const QueueMutation_Action._(super.value, super.name);
}

const $core.bool _omitEnumNames =
    $core.bool.fromEnvironment('protobuf.omit_enum_names');
