// This is a generated file - do not edit.
//
// Generated from baocode/v3/session.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports
// ignore_for_file: unused_import

import 'dart:convert' as $convert;
import 'dart:core' as $core;
import 'dart:typed_data' as $typed_data;

@$core.Deprecated('Use chatRoleDescriptor instead')
const ChatRole$json = {
  '1': 'ChatRole',
  '2': [
    {'1': 'CHAT_ROLE_UNSPECIFIED', '2': 0},
    {'1': 'CHAT_ROLE_USER', '2': 1},
    {'1': 'CHAT_ROLE_ASSISTANT', '2': 2},
    {'1': 'CHAT_ROLE_SYSTEM', '2': 3},
    {'1': 'CHAT_ROLE_TOOL', '2': 4},
  ],
};

/// Descriptor for `ChatRole`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List chatRoleDescriptor = $convert.base64Decode(
    'CghDaGF0Um9sZRIZChVDSEFUX1JPTEVfVU5TUEVDSUZJRUQQABISCg5DSEFUX1JPTEVfVVNFUh'
    'ABEhcKE0NIQVRfUk9MRV9BU1NJU1RBTlQQAhIUChBDSEFUX1JPTEVfU1lTVEVNEAMSEgoOQ0hB'
    'VF9ST0xFX1RPT0wQBA==');

@$core.Deprecated('Use interactionKindDescriptor instead')
const InteractionKind$json = {
  '1': 'InteractionKind',
  '2': [
    {'1': 'INTERACTION_KIND_UNSPECIFIED', '2': 0},
    {'1': 'INTERACTION_KIND_PERMISSION', '2': 1},
    {'1': 'INTERACTION_KIND_PLAN_APPROVAL', '2': 2},
    {'1': 'INTERACTION_KIND_QUESTION', '2': 3},
    {'1': 'INTERACTION_KIND_CONFIRMATION', '2': 4},
  ],
};

/// Descriptor for `InteractionKind`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List interactionKindDescriptor = $convert.base64Decode(
    'Cg9JbnRlcmFjdGlvbktpbmQSIAocSU5URVJBQ1RJT05fS0lORF9VTlNQRUNJRklFRBAAEh8KG0'
    'lOVEVSQUNUSU9OX0tJTkRfUEVSTUlTU0lPThABEiIKHklOVEVSQUNUSU9OX0tJTkRfUExBTl9B'
    'UFBST1ZBTBACEh0KGUlOVEVSQUNUSU9OX0tJTkRfUVVFU1RJT04QAxIhCh1JTlRFUkFDVElPTl'
    '9LSU5EX0NPTkZJUk1BVElPThAE');

@$core.Deprecated('Use interactionStatusDescriptor instead')
const InteractionStatus$json = {
  '1': 'InteractionStatus',
  '2': [
    {'1': 'INTERACTION_STATUS_UNSPECIFIED', '2': 0},
    {'1': 'INTERACTION_STATUS_PENDING', '2': 1},
    {'1': 'INTERACTION_STATUS_RESOLVED', '2': 2},
    {'1': 'INTERACTION_STATUS_EXPIRED', '2': 3},
    {'1': 'INTERACTION_STATUS_CANCELLED', '2': 4},
  ],
};

/// Descriptor for `InteractionStatus`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List interactionStatusDescriptor = $convert.base64Decode(
    'ChFJbnRlcmFjdGlvblN0YXR1cxIiCh5JTlRFUkFDVElPTl9TVEFUVVNfVU5TUEVDSUZJRUQQAB'
    'IeChpJTlRFUkFDVElPTl9TVEFUVVNfUEVORElORxABEh8KG0lOVEVSQUNUSU9OX1NUQVRVU19S'
    'RVNPTFZFRBACEh4KGklOVEVSQUNUSU9OX1NUQVRVU19FWFBJUkVEEAMSIAocSU5URVJBQ1RJT0'
    '5fU1RBVFVTX0NBTkNFTExFRBAE');

@$core.Deprecated('Use itemPatchFieldDescriptor instead')
const ItemPatchField$json = {
  '1': 'ItemPatchField',
  '2': [
    {'1': 'ITEM_PATCH_FIELD_UNSPECIFIED', '2': 0},
    {'1': 'ITEM_PATCH_FIELD_TEXT', '2': 1},
    {'1': 'ITEM_PATCH_FIELD_THINKING', '2': 2},
    {'1': 'ITEM_PATCH_FIELD_TOOL_OUTPUT', '2': 3},
    {'1': 'ITEM_PATCH_FIELD_TOOL_INPUT', '2': 4},
    {'1': 'ITEM_PATCH_FIELD_DIFF_CONTENT', '2': 5},
    {'1': 'ITEM_PATCH_FIELD_RESULT', '2': 6},
    {'1': 'ITEM_PATCH_FIELD_TITLE', '2': 7},
  ],
};

/// Descriptor for `ItemPatchField`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List itemPatchFieldDescriptor = $convert.base64Decode(
    'Cg5JdGVtUGF0Y2hGaWVsZBIgChxJVEVNX1BBVENIX0ZJRUxEX1VOU1BFQ0lGSUVEEAASGQoVSV'
    'RFTV9QQVRDSF9GSUVMRF9URVhUEAESHQoZSVRFTV9QQVRDSF9GSUVMRF9USElOS0lORxACEiAK'
    'HElURU1fUEFUQ0hfRklFTERfVE9PTF9PVVRQVVQQAxIfChtJVEVNX1BBVENIX0ZJRUxEX1RPT0'
    'xfSU5QVVQQBBIhCh1JVEVNX1BBVENIX0ZJRUxEX0RJRkZfQ09OVEVOVBAFEhsKF0lURU1fUEFU'
    'Q0hfRklFTERfUkVTVUxUEAYSGgoWSVRFTV9QQVRDSF9GSUVMRF9USVRMRRAH');

@$core.Deprecated('Use diffLineKindDescriptor instead')
const DiffLineKind$json = {
  '1': 'DiffLineKind',
  '2': [
    {'1': 'DIFF_LINE_KIND_UNSPECIFIED', '2': 0},
    {'1': 'DIFF_LINE_KIND_CONTEXT', '2': 1},
    {'1': 'DIFF_LINE_KIND_ADD', '2': 2},
    {'1': 'DIFF_LINE_KIND_REMOVE', '2': 3},
    {'1': 'DIFF_LINE_KIND_HUNK_HEADER', '2': 4},
  ],
};

/// Descriptor for `DiffLineKind`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List diffLineKindDescriptor = $convert.base64Decode(
    'CgxEaWZmTGluZUtpbmQSHgoaRElGRl9MSU5FX0tJTkRfVU5TUEVDSUZJRUQQABIaChZESUZGX0'
    'xJTkVfS0lORF9DT05URVhUEAESFgoSRElGRl9MSU5FX0tJTkRfQUREEAISGQoVRElGRl9MSU5F'
    'X0tJTkRfUkVNT1ZFEAMSHgoaRElGRl9MSU5FX0tJTkRfSFVOS19IRUFERVIQBA==');

@$core.Deprecated('Use outboxOpKindDescriptor instead')
const OutboxOpKind$json = {
  '1': 'OutboxOpKind',
  '2': [
    {'1': 'OUTBOX_OP_KIND_UNSPECIFIED', '2': 0},
    {'1': 'OUTBOX_OP_KIND_SEND_MESSAGE', '2': 1},
    {'1': 'OUTBOX_OP_KIND_ENQUEUE_MESSAGE', '2': 2},
    {'1': 'OUTBOX_OP_KIND_QUEUE_MUTATE', '2': 3},
    {'1': 'OUTBOX_OP_KIND_SEND_GROUP', '2': 4},
    {'1': 'OUTBOX_OP_KIND_INTERACTION_ANSWER', '2': 5},
    {'1': 'OUTBOX_OP_KIND_BOARD_POST', '2': 6},
    {'1': 'OUTBOX_OP_KIND_BOARD_CONTROL', '2': 7},
    {'1': 'OUTBOX_OP_KIND_SESSION_CONFIG', '2': 8},
  ],
};

/// Descriptor for `OutboxOpKind`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List outboxOpKindDescriptor = $convert.base64Decode(
    'CgxPdXRib3hPcEtpbmQSHgoaT1VUQk9YX09QX0tJTkRfVU5TUEVDSUZJRUQQABIfChtPVVRCT1'
    'hfT1BfS0lORF9TRU5EX01FU1NBR0UQARIiCh5PVVRCT1hfT1BfS0lORF9FTlFVRVVFX01FU1NB'
    'R0UQAhIfChtPVVRCT1hfT1BfS0lORF9RVUVVRV9NVVRBVEUQAxIdChlPVVRCT1hfT1BfS0lORF'
    '9TRU5EX0dST1VQEAQSJQohT1VUQk9YX09QX0tJTkRfSU5URVJBQ1RJT05fQU5TV0VSEAUSHQoZ'
    'T1VUQk9YX09QX0tJTkRfQk9BUkRfUE9TVBAGEiAKHE9VVEJPWF9PUF9LSU5EX0JPQVJEX0NPTl'
    'RST0wQBxIhCh1PVVRCT1hfT1BfS0lORF9TRVNTSU9OX0NPTkZJRxAI');

@$core.Deprecated('Use diffLineDescriptor instead')
const DiffLine$json = {
  '1': 'DiffLine',
  '2': [
    {
      '1': 'kind',
      '3': 1,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.DiffLineKind',
      '10': 'kind'
    },
    {'1': 'old_line', '3': 2, '4': 1, '5': 13, '10': 'oldLine'},
    {'1': 'new_line', '3': 3, '4': 1, '5': 13, '10': 'newLine'},
    {'1': 'text', '3': 4, '4': 1, '5': 9, '10': 'text'},
  ],
};

/// Descriptor for `DiffLine`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List diffLineDescriptor = $convert.base64Decode(
    'CghEaWZmTGluZRIsCgRraW5kGAEgASgOMhguYmFvY29kZS52My5EaWZmTGluZUtpbmRSBGtpbm'
    'QSGQoIb2xkX2xpbmUYAiABKA1SB29sZExpbmUSGQoIbmV3X2xpbmUYAyABKA1SB25ld0xpbmUS'
    'EgoEdGV4dBgEIAEoCVIEdGV4dA==');

@$core.Deprecated('Use tokenUsageDescriptor instead')
const TokenUsage$json = {
  '1': 'TokenUsage',
  '2': [
    {'1': 'input_tokens', '3': 1, '4': 1, '5': 4, '10': 'inputTokens'},
    {'1': 'output_tokens', '3': 2, '4': 1, '5': 4, '10': 'outputTokens'},
    {'1': 'cache_read_tokens', '3': 3, '4': 1, '5': 4, '10': 'cacheReadTokens'},
    {
      '1': 'cache_write_tokens',
      '3': 4,
      '4': 1,
      '5': 4,
      '10': 'cacheWriteTokens'
    },
    {'1': 'cost_usd', '3': 5, '4': 1, '5': 1, '10': 'costUsd'},
  ],
};

/// Descriptor for `TokenUsage`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List tokenUsageDescriptor = $convert.base64Decode(
    'CgpUb2tlblVzYWdlEiEKDGlucHV0X3Rva2VucxgBIAEoBFILaW5wdXRUb2tlbnMSIwoNb3V0cH'
    'V0X3Rva2VucxgCIAEoBFIMb3V0cHV0VG9rZW5zEioKEWNhY2hlX3JlYWRfdG9rZW5zGAMgASgE'
    'Ug9jYWNoZVJlYWRUb2tlbnMSLAoSY2FjaGVfd3JpdGVfdG9rZW5zGAQgASgEUhBjYWNoZVdyaX'
    'RlVG9rZW5zEhkKCGNvc3RfdXNkGAUgASgBUgdjb3N0VXNk');

@$core.Deprecated('Use userMessageBodyDescriptor instead')
const UserMessageBody$json = {
  '1': 'UserMessageBody',
  '2': [
    {'1': 'text', '3': 1, '4': 1, '5': 9, '10': 'text'},
    {
      '1': 'images',
      '3': 2,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'images'
    },
    {
      '1': 'attachments',
      '3': 3,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'attachments'
    },
    {'1': 'client_op_id', '3': 4, '4': 1, '5': 12, '10': 'clientOpId'},
  ],
};

/// Descriptor for `UserMessageBody`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List userMessageBodyDescriptor = $convert.base64Decode(
    'Cg9Vc2VyTWVzc2FnZUJvZHkSEgoEdGV4dBgBIAEoCVIEdGV4dBIrCgZpbWFnZXMYAiADKAsyEy'
    '5iYW9jb2RlLnYzLkJsb2JSZWZSBmltYWdlcxI1CgthdHRhY2htZW50cxgDIAMoCzITLmJhb2Nv'
    'ZGUudjMuQmxvYlJlZlILYXR0YWNobWVudHMSIAoMY2xpZW50X29wX2lkGAQgASgMUgpjbGllbn'
    'RPcElk');

@$core.Deprecated('Use assistantTextBodyDescriptor instead')
const AssistantTextBody$json = {
  '1': 'AssistantTextBody',
  '2': [
    {'1': 'text', '3': 1, '4': 1, '5': 9, '10': 'text'},
    {'1': 'streaming', '3': 2, '4': 1, '5': 8, '10': 'streaming'},
    {
      '1': 'overflow_blob',
      '3': 3,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'overflowBlob'
    },
  ],
};

/// Descriptor for `AssistantTextBody`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List assistantTextBodyDescriptor = $convert.base64Decode(
    'ChFBc3Npc3RhbnRUZXh0Qm9keRISCgR0ZXh0GAEgASgJUgR0ZXh0EhwKCXN0cmVhbWluZxgCIA'
    'EoCFIJc3RyZWFtaW5nEjgKDW92ZXJmbG93X2Jsb2IYAyABKAsyEy5iYW9jb2RlLnYzLkJsb2JS'
    'ZWZSDG92ZXJmbG93QmxvYg==');

@$core.Deprecated('Use thinkingBodyDescriptor instead')
const ThinkingBody$json = {
  '1': 'ThinkingBody',
  '2': [
    {'1': 'text', '3': 1, '4': 1, '5': 9, '10': 'text'},
    {'1': 'streaming', '3': 2, '4': 1, '5': 8, '10': 'streaming'},
    {'1': 'duration_ms', '3': 3, '4': 1, '5': 13, '10': 'durationMs'},
    {
      '1': 'overflow_blob',
      '3': 4,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'overflowBlob'
    },
  ],
};

/// Descriptor for `ThinkingBody`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List thinkingBodyDescriptor = $convert.base64Decode(
    'CgxUaGlua2luZ0JvZHkSEgoEdGV4dBgBIAEoCVIEdGV4dBIcCglzdHJlYW1pbmcYAiABKAhSCX'
    'N0cmVhbWluZxIfCgtkdXJhdGlvbl9tcxgDIAEoDVIKZHVyYXRpb25NcxI4Cg1vdmVyZmxvd19i'
    'bG9iGAQgASgLMhMuYmFvY29kZS52My5CbG9iUmVmUgxvdmVyZmxvd0Jsb2I=');

@$core.Deprecated('Use toolCallBodyDescriptor instead')
const ToolCallBody$json = {
  '1': 'ToolCallBody',
  '2': [
    {'1': 'call_id', '3': 1, '4': 1, '5': 9, '10': 'callId'},
    {'1': 'tool_name', '3': 2, '4': 1, '5': 9, '10': 'toolName'},
    {'1': 'summary', '3': 3, '4': 1, '5': 9, '10': 'summary'},
    {'1': 'input_preview', '3': 4, '4': 1, '5': 9, '10': 'inputPreview'},
    {
      '1': 'input_blob',
      '3': 5,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'inputBlob'
    },
    {'1': 'output_preview', '3': 6, '4': 1, '5': 9, '10': 'outputPreview'},
    {
      '1': 'output_blob',
      '3': 7,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'outputBlob'
    },
    {'1': 'failed', '3': 8, '4': 1, '5': 8, '10': 'failed'},
    {'1': 'finished', '3': 9, '4': 1, '5': 8, '10': 'finished'},
    {'1': 'duration_ms', '3': 10, '4': 1, '5': 13, '10': 'durationMs'},
    {
      '1': 'images',
      '3': 11,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'images'
    },
  ],
};

/// Descriptor for `ToolCallBody`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List toolCallBodyDescriptor = $convert.base64Decode(
    'CgxUb29sQ2FsbEJvZHkSFwoHY2FsbF9pZBgBIAEoCVIGY2FsbElkEhsKCXRvb2xfbmFtZRgCIA'
    'EoCVIIdG9vbE5hbWUSGAoHc3VtbWFyeRgDIAEoCVIHc3VtbWFyeRIjCg1pbnB1dF9wcmV2aWV3'
    'GAQgASgJUgxpbnB1dFByZXZpZXcSMgoKaW5wdXRfYmxvYhgFIAEoCzITLmJhb2NvZGUudjMuQm'
    'xvYlJlZlIJaW5wdXRCbG9iEiUKDm91dHB1dF9wcmV2aWV3GAYgASgJUg1vdXRwdXRQcmV2aWV3'
    'EjQKC291dHB1dF9ibG9iGAcgASgLMhMuYmFvY29kZS52My5CbG9iUmVmUgpvdXRwdXRCbG9iEh'
    'YKBmZhaWxlZBgIIAEoCFIGZmFpbGVkEhoKCGZpbmlzaGVkGAkgASgIUghmaW5pc2hlZBIfCgtk'
    'dXJhdGlvbl9tcxgKIAEoDVIKZHVyYXRpb25NcxIrCgZpbWFnZXMYCyADKAsyEy5iYW9jb2RlLn'
    'YzLkJsb2JSZWZSBmltYWdlcw==');

@$core.Deprecated('Use codeDiffBodyDescriptor instead')
const CodeDiffBody$json = {
  '1': 'CodeDiffBody',
  '2': [
    {'1': 'file_path', '3': 1, '4': 1, '5': 9, '10': 'filePath'},
    {'1': 'additions', '3': 2, '4': 1, '5': 13, '10': 'additions'},
    {'1': 'deletions', '3': 3, '4': 1, '5': 13, '10': 'deletions'},
    {
      '1': 'preview_lines',
      '3': 4,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.DiffLine',
      '10': 'previewLines'
    },
    {
      '1': 'diff_blob',
      '3': 5,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'diffBlob'
    },
    {'1': 'truncated', '3': 6, '4': 1, '5': 8, '10': 'truncated'},
  ],
};

/// Descriptor for `CodeDiffBody`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List codeDiffBodyDescriptor = $convert.base64Decode(
    'CgxDb2RlRGlmZkJvZHkSGwoJZmlsZV9wYXRoGAEgASgJUghmaWxlUGF0aBIcCglhZGRpdGlvbn'
    'MYAiABKA1SCWFkZGl0aW9ucxIcCglkZWxldGlvbnMYAyABKA1SCWRlbGV0aW9ucxI5Cg1wcmV2'
    'aWV3X2xpbmVzGAQgAygLMhQuYmFvY29kZS52My5EaWZmTGluZVIMcHJldmlld0xpbmVzEjAKCW'
    'RpZmZfYmxvYhgFIAEoCzITLmJhb2NvZGUudjMuQmxvYlJlZlIIZGlmZkJsb2ISHAoJdHJ1bmNh'
    'dGVkGAYgASgIUgl0cnVuY2F0ZWQ=');

@$core.Deprecated('Use subAgentBodyDescriptor instead')
const SubAgentBody$json = {
  '1': 'SubAgentBody',
  '2': [
    {'1': 'sub_agent_id', '3': 1, '4': 1, '5': 9, '10': 'subAgentId'},
    {'1': 'role', '3': 2, '4': 1, '5': 9, '10': 'role'},
    {'1': 'prompt_preview', '3': 3, '4': 1, '5': 9, '10': 'promptPreview'},
    {
      '1': 'prompt_blob',
      '3': 4,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'promptBlob'
    },
    {'1': 'result_preview', '3': 5, '4': 1, '5': 9, '10': 'resultPreview'},
    {
      '1': 'result_blob',
      '3': 6,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'resultBlob'
    },
    {
      '1': 'status',
      '3': 7,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.SessionStatus',
      '10': 'status'
    },
    {
      '1': 'preview_children',
      '3': 8,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.ChatItem',
      '10': 'previewChildren'
    },
    {
      '1': 'children_blob',
      '3': 9,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'childrenBlob'
    },
    {
      '1': 'usage',
      '3': 10,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.TokenUsage',
      '10': 'usage'
    },
  ],
};

/// Descriptor for `SubAgentBody`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List subAgentBodyDescriptor = $convert.base64Decode(
    'CgxTdWJBZ2VudEJvZHkSIAoMc3ViX2FnZW50X2lkGAEgASgJUgpzdWJBZ2VudElkEhIKBHJvbG'
    'UYAiABKAlSBHJvbGUSJQoOcHJvbXB0X3ByZXZpZXcYAyABKAlSDXByb21wdFByZXZpZXcSNAoL'
    'cHJvbXB0X2Jsb2IYBCABKAsyEy5iYW9jb2RlLnYzLkJsb2JSZWZSCnByb21wdEJsb2ISJQoOcm'
    'VzdWx0X3ByZXZpZXcYBSABKAlSDXJlc3VsdFByZXZpZXcSNAoLcmVzdWx0X2Jsb2IYBiABKAsy'
    'Ey5iYW9jb2RlLnYzLkJsb2JSZWZSCnJlc3VsdEJsb2ISMQoGc3RhdHVzGAcgASgOMhkuYmFvY2'
    '9kZS52My5TZXNzaW9uU3RhdHVzUgZzdGF0dXMSPwoQcHJldmlld19jaGlsZHJlbhgIIAMoCzIU'
    'LmJhb2NvZGUudjMuQ2hhdEl0ZW1SD3ByZXZpZXdDaGlsZHJlbhI4Cg1jaGlsZHJlbl9ibG9iGA'
    'kgASgLMhMuYmFvY29kZS52My5CbG9iUmVmUgxjaGlsZHJlbkJsb2ISLAoFdXNhZ2UYCiABKAsy'
    'Fi5iYW9jb2RlLnYzLlRva2VuVXNhZ2VSBXVzYWdl');

@$core.Deprecated('Use interactionOptionDescriptor instead')
const InteractionOption$json = {
  '1': 'InteractionOption',
  '2': [
    {'1': 'id', '3': 1, '4': 1, '5': 9, '10': 'id'},
    {'1': 'label', '3': 2, '4': 1, '5': 9, '10': 'label'},
    {'1': 'description', '3': 3, '4': 1, '5': 9, '10': 'description'},
    {'1': 'recommended', '3': 4, '4': 1, '5': 8, '10': 'recommended'},
  ],
};

/// Descriptor for `InteractionOption`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List interactionOptionDescriptor = $convert.base64Decode(
    'ChFJbnRlcmFjdGlvbk9wdGlvbhIOCgJpZBgBIAEoCVICaWQSFAoFbGFiZWwYAiABKAlSBWxhYm'
    'VsEiAKC2Rlc2NyaXB0aW9uGAMgASgJUgtkZXNjcmlwdGlvbhIgCgtyZWNvbW1lbmRlZBgEIAEo'
    'CFILcmVjb21tZW5kZWQ=');

@$core.Deprecated('Use interactionBodyDescriptor instead')
const InteractionBody$json = {
  '1': 'InteractionBody',
  '2': [
    {'1': 'interaction_id', '3': 1, '4': 1, '5': 9, '10': 'interactionId'},
    {
      '1': 'kind',
      '3': 2,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.InteractionKind',
      '10': 'kind'
    },
    {'1': 'title', '3': 3, '4': 1, '5': 9, '10': 'title'},
    {'1': 'description', '3': 4, '4': 1, '5': 9, '10': 'description'},
    {'1': 'preview_text', '3': 5, '4': 1, '5': 9, '10': 'previewText'},
    {
      '1': 'preview_blob',
      '3': 6,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'previewBlob'
    },
    {
      '1': 'options',
      '3': 7,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.InteractionOption',
      '10': 'options'
    },
    {
      '1': 'status',
      '3': 8,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.InteractionStatus',
      '10': 'status'
    },
    {
      '1': 'resolved_by_device_id',
      '3': 9,
      '4': 1,
      '5': 12,
      '10': 'resolvedByDeviceId'
    },
    {'1': 'chosen_option_id', '3': 10, '4': 1, '5': 9, '10': 'chosenOptionId'},
    {'1': 'resolved_at_ms', '3': 11, '4': 1, '5': 3, '10': 'resolvedAtMs'},
  ],
};

/// Descriptor for `InteractionBody`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List interactionBodyDescriptor = $convert.base64Decode(
    'Cg9JbnRlcmFjdGlvbkJvZHkSJQoOaW50ZXJhY3Rpb25faWQYASABKAlSDWludGVyYWN0aW9uSW'
    'QSLwoEa2luZBgCIAEoDjIbLmJhb2NvZGUudjMuSW50ZXJhY3Rpb25LaW5kUgRraW5kEhQKBXRp'
    'dGxlGAMgASgJUgV0aXRsZRIgCgtkZXNjcmlwdGlvbhgEIAEoCVILZGVzY3JpcHRpb24SIQoMcH'
    'Jldmlld190ZXh0GAUgASgJUgtwcmV2aWV3VGV4dBI2CgxwcmV2aWV3X2Jsb2IYBiABKAsyEy5i'
    'YW9jb2RlLnYzLkJsb2JSZWZSC3ByZXZpZXdCbG9iEjcKB29wdGlvbnMYByADKAsyHS5iYW9jb2'
    'RlLnYzLkludGVyYWN0aW9uT3B0aW9uUgdvcHRpb25zEjUKBnN0YXR1cxgIIAEoDjIdLmJhb2Nv'
    'ZGUudjMuSW50ZXJhY3Rpb25TdGF0dXNSBnN0YXR1cxIxChVyZXNvbHZlZF9ieV9kZXZpY2VfaW'
    'QYCSABKAxSEnJlc29sdmVkQnlEZXZpY2VJZBIoChBjaG9zZW5fb3B0aW9uX2lkGAogASgJUg5j'
    'aG9zZW5PcHRpb25JZBIkCg5yZXNvbHZlZF9hdF9tcxgLIAEoA1IMcmVzb2x2ZWRBdE1z');

@$core.Deprecated('Use chatItemDescriptor instead')
const ChatItem$json = {
  '1': 'ChatItem',
  '2': [
    {'1': 'item_id', '3': 1, '4': 1, '5': 9, '10': 'itemId'},
    {'1': 'seq', '3': 2, '4': 1, '5': 4, '10': 'seq'},
    {'1': 'turn_id', '3': 3, '4': 1, '5': 9, '10': 'turnId'},
    {
      '1': 'role',
      '3': 4,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.ChatRole',
      '10': 'role'
    },
    {'1': 'created_at_ms', '3': 5, '4': 1, '5': 3, '10': 'createdAtMs'},
    {'1': 'finished_at_ms', '3': 6, '4': 1, '5': 3, '10': 'finishedAtMs'},
    {'1': 'delta_seq', '3': 7, '4': 1, '5': 4, '10': 'deltaSeq'},
    {'1': 'mutable_tail', '3': 8, '4': 1, '5': 8, '10': 'mutableTail'},
    {
      '1': 'user_message',
      '3': 16,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.UserMessageBody',
      '9': 0,
      '10': 'userMessage'
    },
    {
      '1': 'assistant_text',
      '3': 17,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.AssistantTextBody',
      '9': 0,
      '10': 'assistantText'
    },
    {
      '1': 'thinking',
      '3': 18,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ThinkingBody',
      '9': 0,
      '10': 'thinking'
    },
    {
      '1': 'tool_call',
      '3': 19,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ToolCallBody',
      '9': 0,
      '10': 'toolCall'
    },
    {
      '1': 'code_diff',
      '3': 20,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.CodeDiffBody',
      '9': 0,
      '10': 'codeDiff'
    },
    {
      '1': 'sub_agent',
      '3': 21,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.SubAgentBody',
      '9': 0,
      '10': 'subAgent'
    },
    {
      '1': 'interaction',
      '3': 22,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.InteractionBody',
      '9': 0,
      '10': 'interaction'
    },
    {
      '1': 'system_notice',
      '3': 23,
      '4': 1,
      '5': 9,
      '9': 0,
      '10': 'systemNotice'
    },
    {
      '1': 'usage',
      '3': 30,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.TokenUsage',
      '10': 'usage'
    },
  ],
  '8': [
    {'1': 'body'},
  ],
};

/// Descriptor for `ChatItem`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List chatItemDescriptor = $convert.base64Decode(
    'CghDaGF0SXRlbRIXCgdpdGVtX2lkGAEgASgJUgZpdGVtSWQSEAoDc2VxGAIgASgEUgNzZXESFw'
    'oHdHVybl9pZBgDIAEoCVIGdHVybklkEigKBHJvbGUYBCABKA4yFC5iYW9jb2RlLnYzLkNoYXRS'
    'b2xlUgRyb2xlEiIKDWNyZWF0ZWRfYXRfbXMYBSABKANSC2NyZWF0ZWRBdE1zEiQKDmZpbmlzaG'
    'VkX2F0X21zGAYgASgDUgxmaW5pc2hlZEF0TXMSGwoJZGVsdGFfc2VxGAcgASgEUghkZWx0YVNl'
    'cRIhCgxtdXRhYmxlX3RhaWwYCCABKAhSC211dGFibGVUYWlsEkAKDHVzZXJfbWVzc2FnZRgQIA'
    'EoCzIbLmJhb2NvZGUudjMuVXNlck1lc3NhZ2VCb2R5SABSC3VzZXJNZXNzYWdlEkYKDmFzc2lz'
    'dGFudF90ZXh0GBEgASgLMh0uYmFvY29kZS52My5Bc3Npc3RhbnRUZXh0Qm9keUgAUg1hc3Npc3'
    'RhbnRUZXh0EjYKCHRoaW5raW5nGBIgASgLMhguYmFvY29kZS52My5UaGlua2luZ0JvZHlIAFII'
    'dGhpbmtpbmcSNwoJdG9vbF9jYWxsGBMgASgLMhguYmFvY29kZS52My5Ub29sQ2FsbEJvZHlIAF'
    'IIdG9vbENhbGwSNwoJY29kZV9kaWZmGBQgASgLMhguYmFvY29kZS52My5Db2RlRGlmZkJvZHlI'
    'AFIIY29kZURpZmYSNwoJc3ViX2FnZW50GBUgASgLMhguYmFvY29kZS52My5TdWJBZ2VudEJvZH'
    'lIAFIIc3ViQWdlbnQSPwoLaW50ZXJhY3Rpb24YFiABKAsyGy5iYW9jb2RlLnYzLkludGVyYWN0'
    'aW9uQm9keUgAUgtpbnRlcmFjdGlvbhIlCg1zeXN0ZW1fbm90aWNlGBcgASgJSABSDHN5c3RlbU'
    '5vdGljZRIsCgV1c2FnZRgeIAEoCzIWLmJhb2NvZGUudjMuVG9rZW5Vc2FnZVIFdXNhZ2VCBgoE'
    'Ym9keQ==');

@$core.Deprecated('Use chunkMetaDescriptor instead')
const ChunkMeta$json = {
  '1': 'ChunkMeta',
  '2': [
    {'1': 'chunk_id', '3': 1, '4': 1, '5': 9, '10': 'chunkId'},
    {'1': 'start_seq', '3': 2, '4': 1, '5': 4, '10': 'startSeq'},
    {'1': 'end_seq', '3': 3, '4': 1, '5': 4, '10': 'endSeq'},
    {'1': 'chunk_hash', '3': 4, '4': 1, '5': 12, '10': 'chunkHash'},
    {'1': 'item_count', '3': 5, '4': 1, '5': 13, '10': 'itemCount'},
  ],
};

/// Descriptor for `ChunkMeta`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List chunkMetaDescriptor = $convert.base64Decode(
    'CglDaHVua01ldGESGQoIY2h1bmtfaWQYASABKAlSB2NodW5rSWQSGwoJc3RhcnRfc2VxGAIgAS'
    'gEUghzdGFydFNlcRIXCgdlbmRfc2VxGAMgASgEUgZlbmRTZXESHQoKY2h1bmtfaGFzaBgEIAEo'
    'DFIJY2h1bmtIYXNoEh0KCml0ZW1fY291bnQYBSABKA1SCWl0ZW1Db3VudA==');

@$core.Deprecated('Use sessionChunkDescriptor instead')
const SessionChunk$json = {
  '1': 'SessionChunk',
  '2': [
    {
      '1': 'meta',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ChunkMeta',
      '10': 'meta'
    },
    {
      '1': 'items',
      '3': 2,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.ChatItem',
      '10': 'items'
    },
  ],
};

/// Descriptor for `SessionChunk`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List sessionChunkDescriptor = $convert.base64Decode(
    'CgxTZXNzaW9uQ2h1bmsSKQoEbWV0YRgBIAEoCzIVLmJhb2NvZGUudjMuQ2h1bmtNZXRhUgRtZX'
    'RhEioKBWl0ZW1zGAIgAygLMhQuYmFvY29kZS52My5DaGF0SXRlbVIFaXRlbXM=');

@$core.Deprecated('Use queuedMessageDescriptor instead')
const QueuedMessage$json = {
  '1': 'QueuedMessage',
  '2': [
    {'1': 'queue_id', '3': 1, '4': 1, '5': 9, '10': 'queueId'},
    {'1': 'client_op_id', '3': 2, '4': 1, '5': 12, '10': 'clientOpId'},
    {'1': 'text', '3': 3, '4': 1, '5': 9, '10': 'text'},
    {
      '1': 'images',
      '3': 4,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'images'
    },
    {'1': 'held', '3': 5, '4': 1, '5': 8, '10': 'held'},
    {'1': 'enqueued_at_ms', '3': 6, '4': 1, '5': 3, '10': 'enqueuedAtMs'},
  ],
};

/// Descriptor for `QueuedMessage`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List queuedMessageDescriptor = $convert.base64Decode(
    'Cg1RdWV1ZWRNZXNzYWdlEhkKCHF1ZXVlX2lkGAEgASgJUgdxdWV1ZUlkEiAKDGNsaWVudF9vcF'
    '9pZBgCIAEoDFIKY2xpZW50T3BJZBISCgR0ZXh0GAMgASgJUgR0ZXh0EisKBmltYWdlcxgEIAMo'
    'CzITLmJhb2NvZGUudjMuQmxvYlJlZlIGaW1hZ2VzEhIKBGhlbGQYBSABKAhSBGhlbGQSJAoOZW'
    '5xdWV1ZWRfYXRfbXMYBiABKANSDGVucXVldWVkQXRNcw==');

@$core.Deprecated('Use sessionMetaSnapshotDescriptor instead')
const SessionMetaSnapshot$json = {
  '1': 'SessionMetaSnapshot',
  '2': [
    {
      '1': 'summary',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.SessionSummary',
      '10': 'summary'
    },
    {'1': 'models_etag', '3': 2, '4': 1, '5': 9, '10': 'modelsEtag'},
    {
      '1': 'queued',
      '3': 3,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.QueuedMessage',
      '10': 'queued'
    },
    {'1': 'rev', '3': 4, '4': 1, '5': 4, '10': 'rev'},
  ],
};

/// Descriptor for `SessionMetaSnapshot`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List sessionMetaSnapshotDescriptor = $convert.base64Decode(
    'ChNTZXNzaW9uTWV0YVNuYXBzaG90EjQKB3N1bW1hcnkYASABKAsyGi5iYW9jb2RlLnYzLlNlc3'
    'Npb25TdW1tYXJ5UgdzdW1tYXJ5Eh8KC21vZGVsc19ldGFnGAIgASgJUgptb2RlbHNFdGFnEjEK'
    'BnF1ZXVlZBgDIAMoCzIZLmJhb2NvZGUudjMuUXVldWVkTWVzc2FnZVIGcXVldWVkEhAKA3Jldh'
    'gEIAEoBFIDcmV2');

@$core.Deprecated('Use sessionSyncRequestDescriptor instead')
const SessionSyncRequest$json = {
  '1': 'SessionSyncRequest',
  '2': [
    {'1': 'session_id', '3': 1, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'known_epoch', '3': 2, '4': 1, '5': 4, '10': 'knownEpoch'},
    {'1': 'tail_seq', '3': 3, '4': 1, '5': 4, '10': 'tailSeq'},
    {
      '1': 'known_chunk_hashes',
      '3': 4,
      '4': 3,
      '5': 12,
      '10': 'knownChunkHashes'
    },
    {'1': 'viewport_items', '3': 5, '4': 1, '5': 13, '10': 'viewportItems'},
    {'1': 'read_only', '3': 6, '4': 1, '5': 8, '10': 'readOnly'},
  ],
};

/// Descriptor for `SessionSyncRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List sessionSyncRequestDescriptor = $convert.base64Decode(
    'ChJTZXNzaW9uU3luY1JlcXVlc3QSHQoKc2Vzc2lvbl9pZBgBIAEoCVIJc2Vzc2lvbklkEh8KC2'
    'tub3duX2Vwb2NoGAIgASgEUgprbm93bkVwb2NoEhkKCHRhaWxfc2VxGAMgASgEUgd0YWlsU2Vx'
    'EiwKEmtub3duX2NodW5rX2hhc2hlcxgEIAMoDFIQa25vd25DaHVua0hhc2hlcxIlCg52aWV3cG'
    '9ydF9pdGVtcxgFIAEoDVINdmlld3BvcnRJdGVtcxIbCglyZWFkX29ubHkYBiABKAhSCHJlYWRP'
    'bmx5');

@$core.Deprecated('Use sessionSyncResponseDescriptor instead')
const SessionSyncResponse$json = {
  '1': 'SessionSyncResponse',
  '2': [
    {'1': 'session_id', '3': 1, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'epoch', '3': 2, '4': 1, '5': 4, '10': 'epoch'},
    {'1': 'head_seq', '3': 3, '4': 1, '5': 4, '10': 'headSeq'},
    {
      '1': 'kept_chunk_hashes',
      '3': 4,
      '4': 3,
      '5': 12,
      '10': 'keptChunkHashes'
    },
    {
      '1': 'missing_chunks',
      '3': 5,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.SessionChunk',
      '10': 'missingChunks'
    },
    {
      '1': 'tail_items',
      '3': 6,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.ChatItem',
      '10': 'tailItems'
    },
    {
      '1': 'older_chunks',
      '3': 7,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.ChunkMeta',
      '10': 'olderChunks'
    },
    {'1': 'has_more_before', '3': 8, '4': 1, '5': 8, '10': 'hasMoreBefore'},
    {
      '1': 'meta',
      '3': 9,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.SessionMetaSnapshot',
      '10': 'meta'
    },
    {'1': 'server_sync_us', '3': 10, '4': 1, '5': 13, '10': 'serverSyncUs'},
  ],
};

/// Descriptor for `SessionSyncResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List sessionSyncResponseDescriptor = $convert.base64Decode(
    'ChNTZXNzaW9uU3luY1Jlc3BvbnNlEh0KCnNlc3Npb25faWQYASABKAlSCXNlc3Npb25JZBIUCg'
    'VlcG9jaBgCIAEoBFIFZXBvY2gSGQoIaGVhZF9zZXEYAyABKARSB2hlYWRTZXESKgoRa2VwdF9j'
    'aHVua19oYXNoZXMYBCADKAxSD2tlcHRDaHVua0hhc2hlcxI/Cg5taXNzaW5nX2NodW5rcxgFIA'
    'MoCzIYLmJhb2NvZGUudjMuU2Vzc2lvbkNodW5rUg1taXNzaW5nQ2h1bmtzEjMKCnRhaWxfaXRl'
    'bXMYBiADKAsyFC5iYW9jb2RlLnYzLkNoYXRJdGVtUgl0YWlsSXRlbXMSOAoMb2xkZXJfY2h1bm'
    'tzGAcgAygLMhUuYmFvY29kZS52My5DaHVua01ldGFSC29sZGVyQ2h1bmtzEiYKD2hhc19tb3Jl'
    'X2JlZm9yZRgIIAEoCFINaGFzTW9yZUJlZm9yZRIzCgRtZXRhGAkgASgLMh8uYmFvY29kZS52My'
    '5TZXNzaW9uTWV0YVNuYXBzaG90UgRtZXRhEiQKDnNlcnZlcl9zeW5jX3VzGAogASgNUgxzZXJ2'
    'ZXJTeW5jVXM=');

@$core.Deprecated('Use chunkRangeRequestDescriptor instead')
const ChunkRangeRequest$json = {
  '1': 'ChunkRangeRequest',
  '2': [
    {'1': 'session_id', '3': 1, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'epoch', '3': 2, '4': 1, '5': 4, '10': 'epoch'},
    {'1': 'chunk_ids', '3': 3, '4': 3, '5': 9, '10': 'chunkIds'},
    {'1': 'before_seq', '3': 4, '4': 1, '5': 4, '10': 'beforeSeq'},
    {'1': 'max_chunks', '3': 5, '4': 1, '5': 13, '10': 'maxChunks'},
  ],
};

/// Descriptor for `ChunkRangeRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List chunkRangeRequestDescriptor = $convert.base64Decode(
    'ChFDaHVua1JhbmdlUmVxdWVzdBIdCgpzZXNzaW9uX2lkGAEgASgJUglzZXNzaW9uSWQSFAoFZX'
    'BvY2gYAiABKARSBWVwb2NoEhsKCWNodW5rX2lkcxgDIAMoCVIIY2h1bmtJZHMSHQoKYmVmb3Jl'
    'X3NlcRgEIAEoBFIJYmVmb3JlU2VxEh0KCm1heF9jaHVua3MYBSABKA1SCW1heENodW5rcw==');

@$core.Deprecated('Use chunkRangeResponseDescriptor instead')
const ChunkRangeResponse$json = {
  '1': 'ChunkRangeResponse',
  '2': [
    {'1': 'session_id', '3': 1, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'epoch', '3': 2, '4': 1, '5': 4, '10': 'epoch'},
    {
      '1': 'chunks',
      '3': 3,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.SessionChunk',
      '10': 'chunks'
    },
    {'1': 'has_more_before', '3': 4, '4': 1, '5': 8, '10': 'hasMoreBefore'},
  ],
};

/// Descriptor for `ChunkRangeResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List chunkRangeResponseDescriptor = $convert.base64Decode(
    'ChJDaHVua1JhbmdlUmVzcG9uc2USHQoKc2Vzc2lvbl9pZBgBIAEoCVIJc2Vzc2lvbklkEhQKBW'
    'Vwb2NoGAIgASgEUgVlcG9jaBIwCgZjaHVua3MYAyADKAsyGC5iYW9jb2RlLnYzLlNlc3Npb25D'
    'aHVua1IGY2h1bmtzEiYKD2hhc19tb3JlX2JlZm9yZRgEIAEoCFINaGFzTW9yZUJlZm9yZQ==');

@$core.Deprecated('Use itemTextDeltaDescriptor instead')
const ItemTextDelta$json = {
  '1': 'ItemTextDelta',
  '2': [
    {'1': 'item_id', '3': 1, '4': 1, '5': 9, '10': 'itemId'},
    {'1': 'seq', '3': 2, '4': 1, '5': 4, '10': 'seq'},
    {'1': 'prev_delta_seq', '3': 3, '4': 1, '5': 4, '10': 'prevDeltaSeq'},
    {'1': 'new_delta_seq', '3': 4, '4': 1, '5': 4, '10': 'newDeltaSeq'},
    {
      '1': 'field',
      '3': 5,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.ItemPatchField',
      '10': 'field'
    },
    {'1': 'append_utf8', '3': 6, '4': 1, '5': 12, '10': 'appendUtf8'},
  ],
};

/// Descriptor for `ItemTextDelta`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List itemTextDeltaDescriptor = $convert.base64Decode(
    'Cg1JdGVtVGV4dERlbHRhEhcKB2l0ZW1faWQYASABKAlSBml0ZW1JZBIQCgNzZXEYAiABKARSA3'
    'NlcRIkCg5wcmV2X2RlbHRhX3NlcRgDIAEoBFIMcHJldkRlbHRhU2VxEiIKDW5ld19kZWx0YV9z'
    'ZXEYBCABKARSC25ld0RlbHRhU2VxEjAKBWZpZWxkGAUgASgOMhouYmFvY29kZS52My5JdGVtUG'
    'F0Y2hGaWVsZFIFZmllbGQSHwoLYXBwZW5kX3V0ZjgYBiABKAxSCmFwcGVuZFV0Zjg=');

@$core.Deprecated('Use itemPatchDescriptor instead')
const ItemPatch$json = {
  '1': 'ItemPatch',
  '2': [
    {
      '1': 'item',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ChatItem',
      '10': 'item'
    },
    {'1': 'prev_delta_seq', '3': 2, '4': 1, '5': 4, '10': 'prevDeltaSeq'},
  ],
};

/// Descriptor for `ItemPatch`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List itemPatchDescriptor = $convert.base64Decode(
    'CglJdGVtUGF0Y2gSKAoEaXRlbRgBIAEoCzIULmJhb2NvZGUudjMuQ2hhdEl0ZW1SBGl0ZW0SJA'
    'oOcHJldl9kZWx0YV9zZXEYAiABKARSDHByZXZEZWx0YVNlcQ==');

@$core.Deprecated('Use truncateEventDescriptor instead')
const TruncateEvent$json = {
  '1': 'TruncateEvent',
  '2': [
    {'1': 'after_turn_id', '3': 1, '4': 1, '5': 9, '10': 'afterTurnId'},
    {'1': 'new_head_seq', '3': 2, '4': 1, '5': 4, '10': 'newHeadSeq'},
    {'1': 'removed_item_ids', '3': 3, '4': 3, '5': 9, '10': 'removedItemIds'},
  ],
};

/// Descriptor for `TruncateEvent`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List truncateEventDescriptor = $convert.base64Decode(
    'Cg1UcnVuY2F0ZUV2ZW50EiIKDWFmdGVyX3R1cm5faWQYASABKAlSC2FmdGVyVHVybklkEiAKDG'
    '5ld19oZWFkX3NlcRgCIAEoBFIKbmV3SGVhZFNlcRIoChByZW1vdmVkX2l0ZW1faWRzGAMgAygJ'
    'Ug5yZW1vdmVkSXRlbUlkcw==');

@$core.Deprecated('Use sessionEventDescriptor instead')
const SessionEvent$json = {
  '1': 'SessionEvent',
  '2': [
    {'1': 'session_id', '3': 1, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'epoch', '3': 2, '4': 1, '5': 4, '10': 'epoch'},
    {'1': 'event_seq', '3': 3, '4': 1, '5': 4, '10': 'eventSeq'},
    {'1': 'ts_ms', '3': 4, '4': 1, '5': 3, '10': 'tsMs'},
    {
      '1': 'item_append',
      '3': 10,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ChatItem',
      '9': 0,
      '10': 'itemAppend'
    },
    {
      '1': 'item_text_delta',
      '3': 11,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ItemTextDelta',
      '9': 0,
      '10': 'itemTextDelta'
    },
    {
      '1': 'item_patch',
      '3': 12,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ItemPatch',
      '9': 0,
      '10': 'itemPatch'
    },
    {
      '1': 'chunk_sealed',
      '3': 13,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ChunkMeta',
      '9': 0,
      '10': 'chunkSealed'
    },
    {
      '1': 'truncate',
      '3': 14,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.TruncateEvent',
      '9': 0,
      '10': 'truncate'
    },
    {
      '1': 'meta_update',
      '3': 15,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.SessionMetaSnapshot',
      '9': 0,
      '10': 'metaUpdate'
    },
    {
      '1': 'read_watermark',
      '3': 16,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ReadWatermarkUpdate',
      '9': 0,
      '10': 'readWatermark'
    },
    {
      '1': 'interaction_updated',
      '3': 17,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.InteractionBody',
      '9': 0,
      '10': 'interactionUpdated'
    },
  ],
  '8': [
    {'1': 'event'},
  ],
};

/// Descriptor for `SessionEvent`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List sessionEventDescriptor = $convert.base64Decode(
    'CgxTZXNzaW9uRXZlbnQSHQoKc2Vzc2lvbl9pZBgBIAEoCVIJc2Vzc2lvbklkEhQKBWVwb2NoGA'
    'IgASgEUgVlcG9jaBIbCglldmVudF9zZXEYAyABKARSCGV2ZW50U2VxEhMKBXRzX21zGAQgASgD'
    'UgR0c01zEjcKC2l0ZW1fYXBwZW5kGAogASgLMhQuYmFvY29kZS52My5DaGF0SXRlbUgAUgppdG'
    'VtQXBwZW5kEkMKD2l0ZW1fdGV4dF9kZWx0YRgLIAEoCzIZLmJhb2NvZGUudjMuSXRlbVRleHRE'
    'ZWx0YUgAUg1pdGVtVGV4dERlbHRhEjYKCml0ZW1fcGF0Y2gYDCABKAsyFS5iYW9jb2RlLnYzLk'
    'l0ZW1QYXRjaEgAUglpdGVtUGF0Y2gSOgoMY2h1bmtfc2VhbGVkGA0gASgLMhUuYmFvY29kZS52'
    'My5DaHVua01ldGFIAFILY2h1bmtTZWFsZWQSNwoIdHJ1bmNhdGUYDiABKAsyGS5iYW9jb2RlLn'
    'YzLlRydW5jYXRlRXZlbnRIAFIIdHJ1bmNhdGUSQgoLbWV0YV91cGRhdGUYDyABKAsyHy5iYW9j'
    'b2RlLnYzLlNlc3Npb25NZXRhU25hcHNob3RIAFIKbWV0YVVwZGF0ZRJICg5yZWFkX3dhdGVybW'
    'FyaxgQIAEoCzIfLmJhb2NvZGUudjMuUmVhZFdhdGVybWFya1VwZGF0ZUgAUg1yZWFkV2F0ZXJt'
    'YXJrEk4KE2ludGVyYWN0aW9uX3VwZGF0ZWQYESABKAsyGy5iYW9jb2RlLnYzLkludGVyYWN0aW'
    '9uQm9keUgAUhJpbnRlcmFjdGlvblVwZGF0ZWRCBwoFZXZlbnQ=');

@$core.Deprecated('Use sendMessageRequestDescriptor instead')
const SendMessageRequest$json = {
  '1': 'SendMessageRequest',
  '2': [
    {'1': 'session_id', '3': 2, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'project_id', '3': 3, '4': 1, '5': 9, '10': 'projectId'},
    {'1': 'text', '3': 4, '4': 1, '5': 9, '10': 'text'},
    {
      '1': 'images',
      '3': 5,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'images'
    },
    {
      '1': 'attachments',
      '3': 6,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'attachments'
    },
    {'1': 'model_id', '3': 7, '4': 1, '5': 9, '10': 'modelId'},
    {'1': 'mode_id', '3': 8, '4': 1, '5': 9, '10': 'modeId'},
    {'1': 'permission_mode', '3': 9, '4': 1, '5': 9, '10': 'permissionMode'},
    {'1': 'bot_id', '3': 10, '4': 1, '5': 9, '10': 'botId'},
  ],
  '9': [
    {'1': 1, '2': 2},
  ],
  '10': ['client_op_id'],
};

/// Descriptor for `SendMessageRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List sendMessageRequestDescriptor = $convert.base64Decode(
    'ChJTZW5kTWVzc2FnZVJlcXVlc3QSHQoKc2Vzc2lvbl9pZBgCIAEoCVIJc2Vzc2lvbklkEh0KCn'
    'Byb2plY3RfaWQYAyABKAlSCXByb2plY3RJZBISCgR0ZXh0GAQgASgJUgR0ZXh0EisKBmltYWdl'
    'cxgFIAMoCzITLmJhb2NvZGUudjMuQmxvYlJlZlIGaW1hZ2VzEjUKC2F0dGFjaG1lbnRzGAYgAy'
    'gLMhMuYmFvY29kZS52My5CbG9iUmVmUgthdHRhY2htZW50cxIZCghtb2RlbF9pZBgHIAEoCVIH'
    'bW9kZWxJZBIXCgdtb2RlX2lkGAggASgJUgZtb2RlSWQSJwoPcGVybWlzc2lvbl9tb2RlGAkgAS'
    'gJUg5wZXJtaXNzaW9uTW9kZRIVCgZib3RfaWQYCiABKAlSBWJvdElkSgQIARACUgxjbGllbnRf'
    'b3BfaWQ=');

@$core.Deprecated('Use enqueueMessageRequestDescriptor instead')
const EnqueueMessageRequest$json = {
  '1': 'EnqueueMessageRequest',
  '2': [
    {'1': 'session_id', '3': 2, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'text', '3': 3, '4': 1, '5': 9, '10': 'text'},
    {
      '1': 'images',
      '3': 4,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'images'
    },
    {'1': 'held', '3': 5, '4': 1, '5': 8, '10': 'held'},
    {
      '1': 'target_index',
      '3': 6,
      '4': 1,
      '5': 13,
      '9': 0,
      '10': 'targetIndex',
      '17': true
    },
  ],
  '8': [
    {'1': '_target_index'},
  ],
  '9': [
    {'1': 1, '2': 2},
  ],
  '10': ['client_op_id'],
};

/// Descriptor for `EnqueueMessageRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List enqueueMessageRequestDescriptor = $convert.base64Decode(
    'ChVFbnF1ZXVlTWVzc2FnZVJlcXVlc3QSHQoKc2Vzc2lvbl9pZBgCIAEoCVIJc2Vzc2lvbklkEh'
    'IKBHRleHQYAyABKAlSBHRleHQSKwoGaW1hZ2VzGAQgAygLMhMuYmFvY29kZS52My5CbG9iUmVm'
    'UgZpbWFnZXMSEgoEaGVsZBgFIAEoCFIEaGVsZBImCgx0YXJnZXRfaW5kZXgYBiABKA1IAFILdG'
    'FyZ2V0SW5kZXiIAQFCDwoNX3RhcmdldF9pbmRleEoECAEQAlIMY2xpZW50X29wX2lk');

@$core.Deprecated('Use queueMutationDescriptor instead')
const QueueMutation$json = {
  '1': 'QueueMutation',
  '2': [
    {'1': 'session_id', '3': 2, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'queue_id', '3': 3, '4': 1, '5': 9, '10': 'queueId'},
    {
      '1': 'action',
      '3': 4,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.QueueMutation.Action',
      '10': 'action'
    },
    {'1': 'target_index', '3': 5, '4': 1, '5': 13, '10': 'targetIndex'},
    {'1': 'held', '3': 6, '4': 1, '5': 8, '10': 'held'},
    {'1': 'expected_rev', '3': 7, '4': 1, '5': 4, '10': 'expectedRev'},
  ],
  '4': [QueueMutation_Action$json],
  '9': [
    {'1': 1, '2': 2},
  ],
  '10': ['client_op_id'],
};

@$core.Deprecated('Use queueMutationDescriptor instead')
const QueueMutation_Action$json = {
  '1': 'Action',
  '2': [
    {'1': 'ACTION_UNSPECIFIED', '2': 0},
    {'1': 'ACTION_MOVE', '2': 1},
    {'1': 'ACTION_SET_HELD', '2': 2},
    {'1': 'ACTION_REMOVE', '2': 3},
    {'1': 'ACTION_SEND_NOW', '2': 4},
  ],
};

/// Descriptor for `QueueMutation`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List queueMutationDescriptor = $convert.base64Decode(
    'Cg1RdWV1ZU11dGF0aW9uEh0KCnNlc3Npb25faWQYAiABKAlSCXNlc3Npb25JZBIZCghxdWV1ZV'
    '9pZBgDIAEoCVIHcXVldWVJZBI4CgZhY3Rpb24YBCABKA4yIC5iYW9jb2RlLnYzLlF1ZXVlTXV0'
    'YXRpb24uQWN0aW9uUgZhY3Rpb24SIQoMdGFyZ2V0X2luZGV4GAUgASgNUgt0YXJnZXRJbmRleB'
    'ISCgRoZWxkGAYgASgIUgRoZWxkEiEKDGV4cGVjdGVkX3JldhgHIAEoBFILZXhwZWN0ZWRSZXYi'
    'bgoGQWN0aW9uEhYKEkFDVElPTl9VTlNQRUNJRklFRBAAEg8KC0FDVElPTl9NT1ZFEAESEwoPQU'
    'NUSU9OX1NFVF9IRUxEEAISEQoNQUNUSU9OX1JFTU9WRRADEhMKD0FDVElPTl9TRU5EX05PVxAE'
    'SgQIARACUgxjbGllbnRfb3BfaWQ=');

@$core.Deprecated('Use interactionAnswerRequestDescriptor instead')
const InteractionAnswerRequest$json = {
  '1': 'InteractionAnswerRequest',
  '2': [
    {'1': 'session_id', '3': 2, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'interaction_id', '3': 3, '4': 1, '5': 9, '10': 'interactionId'},
    {'1': 'chosen_option_id', '3': 4, '4': 1, '5': 9, '10': 'chosenOptionId'},
    {'1': 'freeform_text', '3': 5, '4': 1, '5': 9, '10': 'freeformText'},
    {'1': 'approved', '3': 6, '4': 1, '5': 8, '10': 'approved'},
  ],
  '9': [
    {'1': 1, '2': 2},
  ],
  '10': ['client_op_id'],
};

/// Descriptor for `InteractionAnswerRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List interactionAnswerRequestDescriptor = $convert.base64Decode(
    'ChhJbnRlcmFjdGlvbkFuc3dlclJlcXVlc3QSHQoKc2Vzc2lvbl9pZBgCIAEoCVIJc2Vzc2lvbk'
    'lkEiUKDmludGVyYWN0aW9uX2lkGAMgASgJUg1pbnRlcmFjdGlvbklkEigKEGNob3Nlbl9vcHRp'
    'b25faWQYBCABKAlSDmNob3Nlbk9wdGlvbklkEiMKDWZyZWVmb3JtX3RleHQYBSABKAlSDGZyZW'
    'Vmb3JtVGV4dBIaCghhcHByb3ZlZBgGIAEoCFIIYXBwcm92ZWRKBAgBEAJSDGNsaWVudF9vcF9p'
    'ZA==');

@$core.Deprecated('Use interactionResolutionDescriptor instead')
const InteractionResolution$json = {
  '1': 'InteractionResolution',
  '2': [
    {'1': 'interaction_id', '3': 1, '4': 1, '5': 9, '10': 'interactionId'},
    {
      '1': 'status',
      '3': 2,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.InteractionStatus',
      '10': 'status'
    },
    {'1': 'won_race', '3': 3, '4': 1, '5': 8, '10': 'wonRace'},
    {
      '1': 'resolved_by_device_id',
      '3': 4,
      '4': 1,
      '5': 12,
      '10': 'resolvedByDeviceId'
    },
    {'1': 'chosen_option_id', '3': 5, '4': 1, '5': 9, '10': 'chosenOptionId'},
    {'1': 'resolved_at_ms', '3': 6, '4': 1, '5': 3, '10': 'resolvedAtMs'},
  ],
};

/// Descriptor for `InteractionResolution`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List interactionResolutionDescriptor = $convert.base64Decode(
    'ChVJbnRlcmFjdGlvblJlc29sdXRpb24SJQoOaW50ZXJhY3Rpb25faWQYASABKAlSDWludGVyYW'
    'N0aW9uSWQSNQoGc3RhdHVzGAIgASgOMh0uYmFvY29kZS52My5JbnRlcmFjdGlvblN0YXR1c1IG'
    'c3RhdHVzEhkKCHdvbl9yYWNlGAMgASgIUgd3b25SYWNlEjEKFXJlc29sdmVkX2J5X2RldmljZV'
    '9pZBgEIAEoDFIScmVzb2x2ZWRCeURldmljZUlkEigKEGNob3Nlbl9vcHRpb25faWQYBSABKAlS'
    'DmNob3Nlbk9wdGlvbklkEiQKDnJlc29sdmVkX2F0X21zGAYgASgDUgxyZXNvbHZlZEF0TXM=');

@$core.Deprecated('Use sendGroupMessageRequestDescriptor instead')
const SendGroupMessageRequest$json = {
  '1': 'SendGroupMessageRequest',
  '2': [
    {'1': 'group_id', '3': 2, '4': 1, '5': 9, '10': 'groupId'},
    {'1': 'text', '3': 3, '4': 1, '5': 9, '10': 'text'},
    {
      '1': 'images',
      '3': 4,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'images'
    },
    {'1': 'ref_seq', '3': 5, '4': 1, '5': 4, '10': 'refSeq'},
  ],
  '9': [
    {'1': 1, '2': 2},
  ],
  '10': ['client_op_id'],
};

/// Descriptor for `SendGroupMessageRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List sendGroupMessageRequestDescriptor = $convert.base64Decode(
    'ChdTZW5kR3JvdXBNZXNzYWdlUmVxdWVzdBIZCghncm91cF9pZBgCIAEoCVIHZ3JvdXBJZBISCg'
    'R0ZXh0GAMgASgJUgR0ZXh0EisKBmltYWdlcxgEIAMoCzITLmJhb2NvZGUudjMuQmxvYlJlZlIG'
    'aW1hZ2VzEhcKB3JlZl9zZXEYBSABKARSBnJlZlNlcUoECAEQAlIMY2xpZW50X29wX2lk');

@$core.Deprecated('Use sessionConfigPatchDescriptor instead')
const SessionConfigPatch$json = {
  '1': 'SessionConfigPatch',
  '2': [
    {'1': 'session_id', '3': 2, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'expected_rev', '3': 3, '4': 1, '5': 4, '10': 'expectedRev'},
    {'1': 'title', '3': 4, '4': 1, '5': 9, '9': 0, '10': 'title', '17': true},
    {'1': 'pinned', '3': 5, '4': 1, '5': 8, '9': 1, '10': 'pinned', '17': true},
    {
      '1': 'model_id',
      '3': 6,
      '4': 1,
      '5': 9,
      '9': 2,
      '10': 'modelId',
      '17': true
    },
    {
      '1': 'mode_id',
      '3': 7,
      '4': 1,
      '5': 9,
      '9': 3,
      '10': 'modeId',
      '17': true
    },
    {
      '1': 'permission_mode',
      '3': 8,
      '4': 1,
      '5': 9,
      '9': 4,
      '10': 'permissionMode',
      '17': true
    },
    {
      '1': 'archived',
      '3': 9,
      '4': 1,
      '5': 8,
      '9': 5,
      '10': 'archived',
      '17': true
    },
  ],
  '8': [
    {'1': '_title'},
    {'1': '_pinned'},
    {'1': '_model_id'},
    {'1': '_mode_id'},
    {'1': '_permission_mode'},
    {'1': '_archived'},
  ],
  '9': [
    {'1': 1, '2': 2},
  ],
  '10': ['client_op_id'],
};

/// Descriptor for `SessionConfigPatch`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List sessionConfigPatchDescriptor = $convert.base64Decode(
    'ChJTZXNzaW9uQ29uZmlnUGF0Y2gSHQoKc2Vzc2lvbl9pZBgCIAEoCVIJc2Vzc2lvbklkEiEKDG'
    'V4cGVjdGVkX3JldhgDIAEoBFILZXhwZWN0ZWRSZXYSGQoFdGl0bGUYBCABKAlIAFIFdGl0bGWI'
    'AQESGwoGcGlubmVkGAUgASgISAFSBnBpbm5lZIgBARIeCghtb2RlbF9pZBgGIAEoCUgCUgdtb2'
    'RlbElkiAEBEhwKB21vZGVfaWQYByABKAlIA1IGbW9kZUlkiAEBEiwKD3Blcm1pc3Npb25fbW9k'
    'ZRgIIAEoCUgEUg5wZXJtaXNzaW9uTW9kZYgBARIfCghhcmNoaXZlZBgJIAEoCEgFUghhcmNoaX'
    'ZlZIgBAUIICgZfdGl0bGVCCQoHX3Bpbm5lZEILCglfbW9kZWxfaWRCCgoIX21vZGVfaWRCEgoQ'
    'X3Blcm1pc3Npb25fbW9kZUILCglfYXJjaGl2ZWRKBAgBEAJSDGNsaWVudF9vcF9pZA==');

@$core.Deprecated('Use outboxEntryDescriptor instead')
const OutboxEntry$json = {
  '1': 'OutboxEntry',
  '2': [
    {'1': 'client_op_id', '3': 1, '4': 1, '5': 12, '10': 'clientOpId'},
    {
      '1': 'kind',
      '3': 2,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.OutboxOpKind',
      '10': 'kind'
    },
    {'1': 'stream_id', '3': 3, '4': 1, '5': 9, '10': 'streamId'},
    {
      '1': 'serialized_request',
      '3': 4,
      '4': 1,
      '5': 12,
      '10': 'serializedRequest'
    },
    {'1': 'created_at_ms', '3': 5, '4': 1, '5': 3, '10': 'createdAtMs'},
    {'1': 'attempts', '3': 6, '4': 1, '5': 13, '10': 'attempts'},
    {'1': 'next_retry_at_ms', '3': 7, '4': 1, '5': 3, '10': 'nextRetryAtMs'},
    {'1': 'last_error', '3': 8, '4': 1, '5': 9, '10': 'lastError'},
  ],
};

/// Descriptor for `OutboxEntry`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List outboxEntryDescriptor = $convert.base64Decode(
    'CgtPdXRib3hFbnRyeRIgCgxjbGllbnRfb3BfaWQYASABKAxSCmNsaWVudE9wSWQSLAoEa2luZB'
    'gCIAEoDjIYLmJhb2NvZGUudjMuT3V0Ym94T3BLaW5kUgRraW5kEhsKCXN0cmVhbV9pZBgDIAEo'
    'CVIIc3RyZWFtSWQSLQoSc2VyaWFsaXplZF9yZXF1ZXN0GAQgASgMUhFzZXJpYWxpemVkUmVxdW'
    'VzdBIiCg1jcmVhdGVkX2F0X21zGAUgASgDUgtjcmVhdGVkQXRNcxIaCghhdHRlbXB0cxgGIAEo'
    'DVIIYXR0ZW1wdHMSJwoQbmV4dF9yZXRyeV9hdF9tcxgHIAEoA1INbmV4dFJldHJ5QXRNcxIdCg'
    'psYXN0X2Vycm9yGAggASgJUglsYXN0RXJyb3I=');

@$core.Deprecated('Use opReceiptDescriptor instead')
const OpReceipt$json = {
  '1': 'OpReceipt',
  '2': [
    {'1': 'client_op_id', '3': 1, '4': 1, '5': 12, '10': 'clientOpId'},
    {'1': 'accepted', '3': 2, '4': 1, '5': 8, '10': 'accepted'},
    {'1': 'deduplicated', '3': 3, '4': 1, '5': 8, '10': 'deduplicated'},
    {'1': 'assigned_seq', '3': 4, '4': 1, '5': 4, '10': 'assignedSeq'},
    {
      '1': 'created_session_id',
      '3': 5,
      '4': 1,
      '5': 9,
      '10': 'createdSessionId'
    },
    {'1': 'created_item_id', '3': 6, '4': 1, '5': 9, '10': 'createdItemId'},
    {'1': 'updated_rev', '3': 7, '4': 1, '5': 4, '10': 'updatedRev'},
    {
      '1': 'error',
      '3': 8,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ProtocolError',
      '10': 'error'
    },
  ],
};

/// Descriptor for `OpReceipt`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List opReceiptDescriptor = $convert.base64Decode(
    'CglPcFJlY2VpcHQSIAoMY2xpZW50X29wX2lkGAEgASgMUgpjbGllbnRPcElkEhoKCGFjY2VwdG'
    'VkGAIgASgIUghhY2NlcHRlZBIiCgxkZWR1cGxpY2F0ZWQYAyABKAhSDGRlZHVwbGljYXRlZBIh'
    'Cgxhc3NpZ25lZF9zZXEYBCABKARSC2Fzc2lnbmVkU2VxEiwKEmNyZWF0ZWRfc2Vzc2lvbl9pZB'
    'gFIAEoCVIQY3JlYXRlZFNlc3Npb25JZBImCg9jcmVhdGVkX2l0ZW1faWQYBiABKAlSDWNyZWF0'
    'ZWRJdGVtSWQSHwoLdXBkYXRlZF9yZXYYByABKARSCnVwZGF0ZWRSZXYSLwoFZXJyb3IYCCABKA'
    'syGS5iYW9jb2RlLnYzLlByb3RvY29sRXJyb3JSBWVycm9y');
