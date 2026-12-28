// This is a generated file - do not edit.
//
// Generated from baocode/v3/catalog.proto.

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

@$core.Deprecated('Use sessionStatusDescriptor instead')
const SessionStatus$json = {
  '1': 'SessionStatus',
  '2': [
    {'1': 'SESSION_STATUS_UNSPECIFIED', '2': 0},
    {'1': 'SESSION_STATUS_IDLE', '2': 1},
    {'1': 'SESSION_STATUS_RUNNING', '2': 2},
    {'1': 'SESSION_STATUS_NEEDS_INPUT', '2': 3},
    {'1': 'SESSION_STATUS_ERROR', '2': 4},
    {'1': 'SESSION_STATUS_ARCHIVED', '2': 5},
  ],
};

/// Descriptor for `SessionStatus`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List sessionStatusDescriptor = $convert.base64Decode(
    'Cg1TZXNzaW9uU3RhdHVzEh4KGlNFU1NJT05fU1RBVFVTX1VOU1BFQ0lGSUVEEAASFwoTU0VTU0'
    'lPTl9TVEFUVVNfSURMRRABEhoKFlNFU1NJT05fU1RBVFVTX1JVTk5JTkcQAhIeChpTRVNTSU9O'
    'X1NUQVRVU19ORUVEU19JTlBVVBADEhgKFFNFU1NJT05fU1RBVFVTX0VSUk9SEAQSGwoXU0VTU0'
    'lPTl9TVEFUVVNfQVJDSElWRUQQBQ==');

@$core.Deprecated('Use botAbilityDescriptor instead')
const BotAbility$json = {
  '1': 'BotAbility',
  '2': [
    {'1': 'BOT_ABILITY_UNSPECIFIED', '2': 0},
    {'1': 'BOT_ABILITY_AGENTS', '2': 1},
    {'1': 'BOT_ABILITY_BROWSER', '2': 2},
    {'1': 'BOT_ABILITY_PROACTIVE', '2': 3},
  ],
};

/// Descriptor for `BotAbility`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List botAbilityDescriptor = $convert.base64Decode(
    'CgpCb3RBYmlsaXR5EhsKF0JPVF9BQklMSVRZX1VOU1BFQ0lGSUVEEAASFgoSQk9UX0FCSUxJVF'
    'lfQUdFTlRTEAESFwoTQk9UX0FCSUxJVFlfQlJPV1NFUhACEhkKFUJPVF9BQklMSVRZX1BST0FD'
    'VElWRRAD');

@$core.Deprecated('Use botStatusDescriptor instead')
const BotStatus$json = {
  '1': 'BotStatus',
  '2': [
    {'1': 'BOT_STATUS_UNSPECIFIED', '2': 0},
    {'1': 'BOT_STATUS_IDLE', '2': 1},
    {'1': 'BOT_STATUS_THINKING', '2': 2},
    {'1': 'BOT_STATUS_TYPING', '2': 3},
  ],
};

/// Descriptor for `BotStatus`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List botStatusDescriptor = $convert.base64Decode(
    'CglCb3RTdGF0dXMSGgoWQk9UX1NUQVRVU19VTlNQRUNJRklFRBAAEhMKD0JPVF9TVEFUVVNfSU'
    'RMRRABEhcKE0JPVF9TVEFUVVNfVEhJTktJTkcQAhIVChFCT1RfU1RBVFVTX1RZUElORxAD');

@$core.Deprecated('Use projectIconDescriptor instead')
const ProjectIcon$json = {
  '1': 'ProjectIcon',
  '2': [
    {
      '1': 'kind',
      '3': 1,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.ProjectIcon.Kind',
      '10': 'kind'
    },
    {'1': 'value', '3': 2, '4': 1, '5': 9, '10': 'value'},
    {'1': 'color', '3': 3, '4': 1, '5': 9, '10': 'color'},
    {
      '1': 'blob',
      '3': 4,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'blob'
    },
  ],
  '4': [ProjectIcon_Kind$json],
};

@$core.Deprecated('Use projectIconDescriptor instead')
const ProjectIcon_Kind$json = {
  '1': 'Kind',
  '2': [
    {'1': 'KIND_UNSPECIFIED', '2': 0},
    {'1': 'KIND_FOLDER', '2': 1},
    {'1': 'KIND_EMOJI', '2': 2},
    {'1': 'KIND_CODICON', '2': 3},
    {'1': 'KIND_BRAND', '2': 4},
    {'1': 'KIND_IMAGE_BLOB', '2': 5},
  ],
};

/// Descriptor for `ProjectIcon`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List projectIconDescriptor = $convert.base64Decode(
    'CgtQcm9qZWN0SWNvbhIwCgRraW5kGAEgASgOMhwuYmFvY29kZS52My5Qcm9qZWN0SWNvbi5LaW'
    '5kUgRraW5kEhQKBXZhbHVlGAIgASgJUgV2YWx1ZRIUCgVjb2xvchgDIAEoCVIFY29sb3ISJwoE'
    'YmxvYhgEIAEoCzITLmJhb2NvZGUudjMuQmxvYlJlZlIEYmxvYiJ0CgRLaW5kEhQKEEtJTkRfVU'
    '5TUEVDSUZJRUQQABIPCgtLSU5EX0ZPTERFUhABEg4KCktJTkRfRU1PSkkQAhIQCgxLSU5EX0NP'
    'RElDT04QAxIOCgpLSU5EX0JSQU5EEAQSEwoPS0lORF9JTUFHRV9CTE9CEAU=');

@$core.Deprecated('Use projectInfoDescriptor instead')
const ProjectInfo$json = {
  '1': 'ProjectInfo',
  '2': [
    {'1': 'id', '3': 1, '4': 1, '5': 9, '10': 'id'},
    {'1': 'name', '3': 2, '4': 1, '5': 9, '10': 'name'},
    {'1': 'path', '3': 3, '4': 1, '5': 9, '10': 'path'},
    {'1': 'branch', '3': 4, '4': 1, '5': 9, '10': 'branch'},
    {
      '1': 'icon',
      '3': 5,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ProjectIcon',
      '10': 'icon'
    },
    {'1': 'pinned', '3': 6, '4': 1, '5': 8, '10': 'pinned'},
    {'1': 'location_uri', '3': 7, '4': 1, '5': 9, '10': 'locationUri'},
    {'1': 'rev', '3': 8, '4': 1, '5': 4, '10': 'rev'},
  ],
};

/// Descriptor for `ProjectInfo`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List projectInfoDescriptor = $convert.base64Decode(
    'CgtQcm9qZWN0SW5mbxIOCgJpZBgBIAEoCVICaWQSEgoEbmFtZRgCIAEoCVIEbmFtZRISCgRwYX'
    'RoGAMgASgJUgRwYXRoEhYKBmJyYW5jaBgEIAEoCVIGYnJhbmNoEisKBGljb24YBSABKAsyFy5i'
    'YW9jb2RlLnYzLlByb2plY3RJY29uUgRpY29uEhYKBnBpbm5lZBgGIAEoCFIGcGlubmVkEiEKDG'
    'xvY2F0aW9uX3VyaRgHIAEoCVILbG9jYXRpb25VcmkSEAoDcmV2GAggASgEUgNyZXY=');

@$core.Deprecated('Use sessionSummaryDescriptor instead')
const SessionSummary$json = {
  '1': 'SessionSummary',
  '2': [
    {'1': 'id', '3': 1, '4': 1, '5': 9, '10': 'id'},
    {'1': 'alias', '3': 2, '4': 1, '5': 9, '10': 'alias'},
    {'1': 'project_id', '3': 3, '4': 1, '5': 9, '10': 'projectId'},
    {'1': 'title', '3': 4, '4': 1, '5': 9, '10': 'title'},
    {'1': 'updated_at_ms', '3': 5, '4': 1, '5': 3, '10': 'updatedAtMs'},
    {
      '1': 'status',
      '3': 6,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.SessionStatus',
      '10': 'status'
    },
    {'1': 'unread', '3': 7, '4': 1, '5': 8, '10': 'unread'},
    {'1': 'pinned', '3': 8, '4': 1, '5': 8, '10': 'pinned'},
    {'1': 'model_id', '3': 9, '4': 1, '5': 9, '10': 'modelId'},
    {'1': 'mode_id', '3': 10, '4': 1, '5': 9, '10': 'modeId'},
    {'1': 'permission_mode', '3': 11, '4': 1, '5': 9, '10': 'permissionMode'},
    {'1': 'read_watermark', '3': 12, '4': 1, '5': 4, '10': 'readWatermark'},
    {'1': 'head_seq', '3': 13, '4': 1, '5': 4, '10': 'headSeq'},
    {'1': 'rev', '3': 14, '4': 1, '5': 4, '10': 'rev'},
    {'1': 'last_preview', '3': 15, '4': 1, '5': 9, '10': 'lastPreview'},
    {
      '1': 'active_writer_device_id',
      '3': 16,
      '4': 1,
      '5': 12,
      '10': 'activeWriterDeviceId'
    },
    {'1': 'bot_id', '3': 17, '4': 1, '5': 9, '10': 'botId'},
  ],
};

/// Descriptor for `SessionSummary`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List sessionSummaryDescriptor = $convert.base64Decode(
    'Cg5TZXNzaW9uU3VtbWFyeRIOCgJpZBgBIAEoCVICaWQSFAoFYWxpYXMYAiABKAlSBWFsaWFzEh'
    '0KCnByb2plY3RfaWQYAyABKAlSCXByb2plY3RJZBIUCgV0aXRsZRgEIAEoCVIFdGl0bGUSIgoN'
    'dXBkYXRlZF9hdF9tcxgFIAEoA1ILdXBkYXRlZEF0TXMSMQoGc3RhdHVzGAYgASgOMhkuYmFvY2'
    '9kZS52My5TZXNzaW9uU3RhdHVzUgZzdGF0dXMSFgoGdW5yZWFkGAcgASgIUgZ1bnJlYWQSFgoG'
    'cGlubmVkGAggASgIUgZwaW5uZWQSGQoIbW9kZWxfaWQYCSABKAlSB21vZGVsSWQSFwoHbW9kZV'
    '9pZBgKIAEoCVIGbW9kZUlkEicKD3Blcm1pc3Npb25fbW9kZRgLIAEoCVIOcGVybWlzc2lvbk1v'
    'ZGUSJQoOcmVhZF93YXRlcm1hcmsYDCABKARSDXJlYWRXYXRlcm1hcmsSGQoIaGVhZF9zZXEYDS'
    'ABKARSB2hlYWRTZXESEAoDcmV2GA4gASgEUgNyZXYSIQoMbGFzdF9wcmV2aWV3GA8gASgJUgts'
    'YXN0UHJldmlldxI1ChdhY3RpdmVfd3JpdGVyX2RldmljZV9pZBgQIAEoDFIUYWN0aXZlV3JpdG'
    'VyRGV2aWNlSWQSFQoGYm90X2lkGBEgASgJUgVib3RJZA==');

@$core.Deprecated('Use botProactiveConfigDescriptor instead')
const BotProactiveConfig$json = {
  '1': 'BotProactiveConfig',
  '2': [
    {'1': 'per_day', '3': 1, '4': 1, '5': 13, '10': 'perDay'},
    {
      '1': 'quiet_from_minute',
      '3': 2,
      '4': 1,
      '5': 13,
      '10': 'quietFromMinute'
    },
    {'1': 'quiet_to_minute', '3': 3, '4': 1, '5': 13, '10': 'quietToMinute'},
  ],
};

/// Descriptor for `BotProactiveConfig`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List botProactiveConfigDescriptor = $convert.base64Decode(
    'ChJCb3RQcm9hY3RpdmVDb25maWcSFwoHcGVyX2RheRgBIAEoDVIGcGVyRGF5EioKEXF1aWV0X2'
    'Zyb21fbWludXRlGAIgASgNUg9xdWlldEZyb21NaW51dGUSJgoPcXVpZXRfdG9fbWludXRlGAMg'
    'ASgNUg1xdWlldFRvTWludXRl');

@$core.Deprecated('Use botNoticeDescriptor instead')
const BotNotice$json = {
  '1': 'BotNotice',
  '2': [
    {'1': 'id', '3': 1, '4': 1, '5': 4, '10': 'id'},
    {'1': 'kind', '3': 2, '4': 1, '5': 9, '10': 'kind'},
    {'1': 'session_id', '3': 3, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'title', '3': 4, '4': 1, '5': 9, '10': 'title'},
    {'1': 'project_name', '3': 5, '4': 1, '5': 9, '10': 'projectName'},
    {'1': 'detail', '3': 6, '4': 1, '5': 9, '10': 'detail'},
    {'1': 'ts_ms', '3': 7, '4': 1, '5': 3, '10': 'tsMs'},
  ],
};

/// Descriptor for `BotNotice`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List botNoticeDescriptor = $convert.base64Decode(
    'CglCb3ROb3RpY2USDgoCaWQYASABKARSAmlkEhIKBGtpbmQYAiABKAlSBGtpbmQSHQoKc2Vzc2'
    'lvbl9pZBgDIAEoCVIJc2Vzc2lvbklkEhQKBXRpdGxlGAQgASgJUgV0aXRsZRIhCgxwcm9qZWN0'
    'X25hbWUYBSABKAlSC3Byb2plY3ROYW1lEhYKBmRldGFpbBgGIAEoCVIGZGV0YWlsEhMKBXRzX2'
    '1zGAcgASgDUgR0c01z');

@$core.Deprecated('Use botSummaryDescriptor instead')
const BotSummary$json = {
  '1': 'BotSummary',
  '2': [
    {'1': 'id', '3': 1, '4': 1, '5': 9, '10': 'id'},
    {'1': 'name', '3': 2, '4': 1, '5': 9, '10': 'name'},
    {'1': 'avatar_emoji', '3': 3, '4': 1, '5': 9, '10': 'avatarEmoji'},
    {
      '1': 'avatar_blob',
      '3': 4,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'avatarBlob'
    },
    {
      '1': 'abilities',
      '3': 5,
      '4': 3,
      '5': 14,
      '6': '.baocode.v3.BotAbility',
      '10': 'abilities'
    },
    {
      '1': 'proactive',
      '3': 6,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BotProactiveConfig',
      '10': 'proactive'
    },
    {'1': 'model_id', '3': 7, '4': 1, '5': 9, '10': 'modelId'},
    {'1': 'assistant', '3': 8, '4': 1, '5': 8, '10': 'assistant'},
    {'1': 'chat_only', '3': 9, '4': 1, '5': 8, '10': 'chatOnly'},
    {'1': 'writes_first', '3': 10, '4': 1, '5': 8, '10': 'writesFirst'},
    {'1': 'session_id', '3': 11, '4': 1, '5': 9, '10': 'sessionId'},
    {
      '1': 'status',
      '3': 12,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.BotStatus',
      '10': 'status'
    },
    {'1': 'unread', '3': 13, '4': 1, '5': 13, '10': 'unread'},
    {'1': 'last_line', '3': 14, '4': 1, '5': 9, '10': 'lastLine'},
    {'1': 'updated_at_ms', '3': 15, '4': 1, '5': 3, '10': 'updatedAtMs'},
    {
      '1': 'notices',
      '3': 16,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.BotNotice',
      '10': 'notices'
    },
    {'1': 'persona_etag', '3': 17, '4': 1, '5': 9, '10': 'personaEtag'},
    {'1': 'rev', '3': 18, '4': 1, '5': 4, '10': 'rev'},
  ],
};

/// Descriptor for `BotSummary`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List botSummaryDescriptor = $convert.base64Decode(
    'CgpCb3RTdW1tYXJ5Eg4KAmlkGAEgASgJUgJpZBISCgRuYW1lGAIgASgJUgRuYW1lEiEKDGF2YX'
    'Rhcl9lbW9qaRgDIAEoCVILYXZhdGFyRW1vamkSNAoLYXZhdGFyX2Jsb2IYBCABKAsyEy5iYW9j'
    'b2RlLnYzLkJsb2JSZWZSCmF2YXRhckJsb2ISNAoJYWJpbGl0aWVzGAUgAygOMhYuYmFvY29kZS'
    '52My5Cb3RBYmlsaXR5UglhYmlsaXRpZXMSPAoJcHJvYWN0aXZlGAYgASgLMh4uYmFvY29kZS52'
    'My5Cb3RQcm9hY3RpdmVDb25maWdSCXByb2FjdGl2ZRIZCghtb2RlbF9pZBgHIAEoCVIHbW9kZW'
    'xJZBIcCglhc3Npc3RhbnQYCCABKAhSCWFzc2lzdGFudBIbCgljaGF0X29ubHkYCSABKAhSCGNo'
    'YXRPbmx5EiEKDHdyaXRlc19maXJzdBgKIAEoCFILd3JpdGVzRmlyc3QSHQoKc2Vzc2lvbl9pZB'
    'gLIAEoCVIJc2Vzc2lvbklkEi0KBnN0YXR1cxgMIAEoDjIVLmJhb2NvZGUudjMuQm90U3RhdHVz'
    'UgZzdGF0dXMSFgoGdW5yZWFkGA0gASgNUgZ1bnJlYWQSGwoJbGFzdF9saW5lGA4gASgJUghsYX'
    'N0TGluZRIiCg11cGRhdGVkX2F0X21zGA8gASgDUgt1cGRhdGVkQXRNcxIvCgdub3RpY2VzGBAg'
    'AygLMhUuYmFvY29kZS52My5Cb3ROb3RpY2VSB25vdGljZXMSIQoMcGVyc29uYV9ldGFnGBEgAS'
    'gJUgtwZXJzb25hRXRhZxIQCgNyZXYYEiABKARSA3Jldg==');

@$core.Deprecated('Use botPersonaDescriptor instead')
const BotPersona$json = {
  '1': 'BotPersona',
  '2': [
    {'1': 'bot_id', '3': 1, '4': 1, '5': 9, '10': 'botId'},
    {'1': 'gender', '3': 2, '4': 1, '5': 9, '10': 'gender'},
    {'1': 'signature', '3': 3, '4': 1, '5': 9, '10': 'signature'},
    {'1': 'identity', '3': 4, '4': 1, '5': 9, '10': 'identity'},
    {'1': 'style', '3': 5, '4': 1, '5': 9, '10': 'style'},
    {'1': 'etag', '3': 6, '4': 1, '5': 9, '10': 'etag'},
  ],
};

/// Descriptor for `BotPersona`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List botPersonaDescriptor = $convert.base64Decode(
    'CgpCb3RQZXJzb25hEhUKBmJvdF9pZBgBIAEoCVIFYm90SWQSFgoGZ2VuZGVyGAIgASgJUgZnZW'
    '5kZXISHAoJc2lnbmF0dXJlGAMgASgJUglzaWduYXR1cmUSGgoIaWRlbnRpdHkYBCABKAlSCGlk'
    'ZW50aXR5EhQKBXN0eWxlGAUgASgJUgVzdHlsZRISCgRldGFnGAYgASgJUgRldGFn');

@$core.Deprecated('Use groupMessageDescriptor instead')
const GroupMessage$json = {
  '1': 'GroupMessage',
  '2': [
    {'1': 'seq', '3': 1, '4': 1, '5': 4, '10': 'seq'},
    {'1': 'at_ms', '3': 2, '4': 1, '5': 3, '10': 'atMs'},
    {'1': 'from', '3': 3, '4': 1, '5': 9, '10': 'from'},
    {'1': 'text', '3': 4, '4': 1, '5': 9, '10': 'text'},
    {
      '1': 'images',
      '3': 5,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'images'
    },
    {'1': 'ref_seq', '3': 6, '4': 1, '5': 4, '10': 'refSeq'},
    {'1': 'client_op_id', '3': 7, '4': 1, '5': 12, '10': 'clientOpId'},
  ],
};

/// Descriptor for `GroupMessage`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List groupMessageDescriptor = $convert.base64Decode(
    'CgxHcm91cE1lc3NhZ2USEAoDc2VxGAEgASgEUgNzZXESEwoFYXRfbXMYAiABKANSBGF0TXMSEg'
    'oEZnJvbRgDIAEoCVIEZnJvbRISCgR0ZXh0GAQgASgJUgR0ZXh0EisKBmltYWdlcxgFIAMoCzIT'
    'LmJhb2NvZGUudjMuQmxvYlJlZlIGaW1hZ2VzEhcKB3JlZl9zZXEYBiABKARSBnJlZlNlcRIgCg'
    'xjbGllbnRfb3BfaWQYByABKAxSCmNsaWVudE9wSWQ=');

@$core.Deprecated('Use groupSummaryDescriptor instead')
const GroupSummary$json = {
  '1': 'GroupSummary',
  '2': [
    {'1': 'id', '3': 1, '4': 1, '5': 9, '10': 'id'},
    {'1': 'name', '3': 2, '4': 1, '5': 9, '10': 'name'},
    {'1': 'member_bot_ids', '3': 3, '4': 3, '5': 9, '10': 'memberBotIds'},
    {'1': 'typing_bot_ids', '3': 4, '4': 3, '5': 9, '10': 'typingBotIds'},
    {'1': 'unread', '3': 5, '4': 1, '5': 13, '10': 'unread'},
    {
      '1': 'last_message',
      '3': 6,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.GroupMessage',
      '10': 'lastMessage'
    },
    {'1': 'updated_at_ms', '3': 7, '4': 1, '5': 3, '10': 'updatedAtMs'},
    {'1': 'holder_bot_id', '3': 8, '4': 1, '5': 9, '10': 'holderBotId'},
    {'1': 'passes_left', '3': 9, '4': 1, '5': 13, '10': 'passesLeft'},
    {'1': 'max_passes', '3': 10, '4': 1, '5': 13, '10': 'maxPasses'},
    {'1': 'gap_seconds', '3': 11, '4': 1, '5': 13, '10': 'gapSeconds'},
    {'1': 'read_watermark', '3': 12, '4': 1, '5': 4, '10': 'readWatermark'},
    {'1': 'head_seq', '3': 13, '4': 1, '5': 4, '10': 'headSeq'},
    {'1': 'rules_etag', '3': 14, '4': 1, '5': 9, '10': 'rulesEtag'},
    {'1': 'rev', '3': 15, '4': 1, '5': 4, '10': 'rev'},
  ],
};

/// Descriptor for `GroupSummary`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List groupSummaryDescriptor = $convert.base64Decode(
    'CgxHcm91cFN1bW1hcnkSDgoCaWQYASABKAlSAmlkEhIKBG5hbWUYAiABKAlSBG5hbWUSJAoObW'
    'VtYmVyX2JvdF9pZHMYAyADKAlSDG1lbWJlckJvdElkcxIkCg50eXBpbmdfYm90X2lkcxgEIAMo'
    'CVIMdHlwaW5nQm90SWRzEhYKBnVucmVhZBgFIAEoDVIGdW5yZWFkEjsKDGxhc3RfbWVzc2FnZR'
    'gGIAEoCzIYLmJhb2NvZGUudjMuR3JvdXBNZXNzYWdlUgtsYXN0TWVzc2FnZRIiCg11cGRhdGVk'
    'X2F0X21zGAcgASgDUgt1cGRhdGVkQXRNcxIiCg1ob2xkZXJfYm90X2lkGAggASgJUgtob2xkZX'
    'JCb3RJZBIfCgtwYXNzZXNfbGVmdBgJIAEoDVIKcGFzc2VzTGVmdBIdCgptYXhfcGFzc2VzGAog'
    'ASgNUgltYXhQYXNzZXMSHwoLZ2FwX3NlY29uZHMYCyABKA1SCmdhcFNlY29uZHMSJQoOcmVhZF'
    '93YXRlcm1hcmsYDCABKARSDXJlYWRXYXRlcm1hcmsSGQoIaGVhZF9zZXEYDSABKARSB2hlYWRT'
    'ZXESHQoKcnVsZXNfZXRhZxgOIAEoCVIJcnVsZXNFdGFnEhAKA3JldhgPIAEoBFIDcmV2');

@$core.Deprecated('Use groupRulesDescriptor instead')
const GroupRules$json = {
  '1': 'GroupRules',
  '2': [
    {'1': 'group_id', '3': 1, '4': 1, '5': 9, '10': 'groupId'},
    {'1': 'rules', '3': 2, '4': 1, '5': 9, '10': 'rules'},
    {'1': 'etag', '3': 3, '4': 1, '5': 9, '10': 'etag'},
  ],
};

/// Descriptor for `GroupRules`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List groupRulesDescriptor = $convert.base64Decode(
    'CgpHcm91cFJ1bGVzEhkKCGdyb3VwX2lkGAEgASgJUgdncm91cElkEhQKBXJ1bGVzGAIgASgJUg'
    'VydWxlcxISCgRldGFnGAMgASgJUgRldGFn');

@$core.Deprecated('Use screenCapabilityDescriptor instead')
const ScreenCapability$json = {
  '1': 'ScreenCapability',
  '2': [
    {'1': 'enabled', '3': 1, '4': 1, '5': 8, '10': 'enabled'},
    {'1': 'can_control', '3': 2, '4': 1, '5': 8, '10': 'canControl'},
    {
      '1': 'permission_screen',
      '3': 3,
      '4': 1,
      '5': 8,
      '10': 'permissionScreen'
    },
    {'1': 'permission_input', '3': 4, '4': 1, '5': 8, '10': 'permissionInput'},
    {'1': 'viewing', '3': 5, '4': 1, '5': 8, '10': 'viewing'},
  ],
};

/// Descriptor for `ScreenCapability`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List screenCapabilityDescriptor = $convert.base64Decode(
    'ChBTY3JlZW5DYXBhYmlsaXR5EhgKB2VuYWJsZWQYASABKAhSB2VuYWJsZWQSHwoLY2FuX2Nvbn'
    'Ryb2wYAiABKAhSCmNhbkNvbnRyb2wSKwoRcGVybWlzc2lvbl9zY3JlZW4YAyABKAhSEHBlcm1p'
    'c3Npb25TY3JlZW4SKQoQcGVybWlzc2lvbl9pbnB1dBgEIAEoCFIPcGVybWlzc2lvbklucHV0Eh'
    'gKB3ZpZXdpbmcYBSABKAhSB3ZpZXdpbmc=');

@$core.Deprecated('Use modelChoiceDescriptor instead')
const ModelChoice$json = {
  '1': 'ModelChoice',
  '2': [
    {'1': 'id', '3': 1, '4': 1, '5': 9, '10': 'id'},
    {'1': 'label', '3': 2, '4': 1, '5': 9, '10': 'label'},
    {'1': 'description', '3': 3, '4': 1, '5': 9, '10': 'description'},
    {'1': 'group', '3': 4, '4': 1, '5': 9, '10': 'group'},
    {'1': 'default_option', '3': 5, '4': 1, '5': 8, '10': 'defaultOption'},
    {'1': 'tags', '3': 6, '4': 3, '5': 9, '10': 'tags'},
  ],
};

/// Descriptor for `ModelChoice`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List modelChoiceDescriptor = $convert.base64Decode(
    'CgtNb2RlbENob2ljZRIOCgJpZBgBIAEoCVICaWQSFAoFbGFiZWwYAiABKAlSBWxhYmVsEiAKC2'
    'Rlc2NyaXB0aW9uGAMgASgJUgtkZXNjcmlwdGlvbhIUCgVncm91cBgEIAEoCVIFZ3JvdXASJQoO'
    'ZGVmYXVsdF9vcHRpb24YBSABKAhSDWRlZmF1bHRPcHRpb24SEgoEdGFncxgGIAMoCVIEdGFncw'
    '==');

@$core.Deprecated('Use agentChoicesDescriptor instead')
const AgentChoices$json = {
  '1': 'AgentChoices',
  '2': [
    {'1': 'agent_id', '3': 1, '4': 1, '5': 9, '10': 'agentId'},
    {
      '1': 'models',
      '3': 2,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.ModelChoice',
      '10': 'models'
    },
    {
      '1': 'modes',
      '3': 3,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.ModelChoice',
      '10': 'modes'
    },
    {
      '1': 'permissions',
      '3': 4,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.ModelChoice',
      '10': 'permissions'
    },
    {
      '1': 'efforts',
      '3': 5,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.ModelChoice',
      '10': 'efforts'
    },
  ],
};

/// Descriptor for `AgentChoices`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List agentChoicesDescriptor = $convert.base64Decode(
    'CgxBZ2VudENob2ljZXMSGQoIYWdlbnRfaWQYASABKAlSB2FnZW50SWQSLwoGbW9kZWxzGAIgAy'
    'gLMhcuYmFvY29kZS52My5Nb2RlbENob2ljZVIGbW9kZWxzEi0KBW1vZGVzGAMgAygLMhcuYmFv'
    'Y29kZS52My5Nb2RlbENob2ljZVIFbW9kZXMSOQoLcGVybWlzc2lvbnMYBCADKAsyFy5iYW9jb2'
    'RlLnYzLk1vZGVsQ2hvaWNlUgtwZXJtaXNzaW9ucxIxCgdlZmZvcnRzGAUgAygLMhcuYmFvY29k'
    'ZS52My5Nb2RlbENob2ljZVIHZWZmb3J0cw==');

@$core.Deprecated('Use modelChoiceCatalogDescriptor instead')
const ModelChoiceCatalog$json = {
  '1': 'ModelChoiceCatalog',
  '2': [
    {'1': 'etag', '3': 1, '4': 1, '5': 9, '10': 'etag'},
    {
      '1': 'agents',
      '3': 2,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.AgentChoices',
      '10': 'agents'
    },
    {'1': 'updated_at_ms', '3': 3, '4': 1, '5': 3, '10': 'updatedAtMs'},
  ],
};

/// Descriptor for `ModelChoiceCatalog`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List modelChoiceCatalogDescriptor = $convert.base64Decode(
    'ChJNb2RlbENob2ljZUNhdGFsb2cSEgoEZXRhZxgBIAEoCVIEZXRhZxIwCgZhZ2VudHMYAiADKA'
    'syGC5iYW9jb2RlLnYzLkFnZW50Q2hvaWNlc1IGYWdlbnRzEiIKDXVwZGF0ZWRfYXRfbXMYAyAB'
    'KANSC3VwZGF0ZWRBdE1z');

@$core.Deprecated('Use botPersonaCatalogDescriptor instead')
const BotPersonaCatalog$json = {
  '1': 'BotPersonaCatalog',
  '2': [
    {'1': 'etag', '3': 1, '4': 1, '5': 9, '10': 'etag'},
    {
      '1': 'personas',
      '3': 2,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.BotPersona',
      '10': 'personas'
    },
  ],
};

/// Descriptor for `BotPersonaCatalog`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List botPersonaCatalogDescriptor = $convert.base64Decode(
    'ChFCb3RQZXJzb25hQ2F0YWxvZxISCgRldGFnGAEgASgJUgRldGFnEjIKCHBlcnNvbmFzGAIgAy'
    'gLMhYuYmFvY29kZS52My5Cb3RQZXJzb25hUghwZXJzb25hcw==');

@$core.Deprecated('Use groupRulesCatalogDescriptor instead')
const GroupRulesCatalog$json = {
  '1': 'GroupRulesCatalog',
  '2': [
    {'1': 'etag', '3': 1, '4': 1, '5': 9, '10': 'etag'},
    {
      '1': 'rules',
      '3': 2,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.GroupRules',
      '10': 'rules'
    },
  ],
};

/// Descriptor for `GroupRulesCatalog`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List groupRulesCatalogDescriptor = $convert.base64Decode(
    'ChFHcm91cFJ1bGVzQ2F0YWxvZxISCgRldGFnGAEgASgJUgRldGFnEiwKBXJ1bGVzGAIgAygLMh'
    'YuYmFvY29kZS52My5Hcm91cFJ1bGVzUgVydWxlcw==');

@$core.Deprecated('Use projectIconCatalogDescriptor instead')
const ProjectIconCatalog$json = {
  '1': 'ProjectIconCatalog',
  '2': [
    {'1': 'etag', '3': 1, '4': 1, '5': 9, '10': 'etag'},
    {
      '1': 'icons',
      '3': 2,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.ProjectIconCatalog.IconsEntry',
      '10': 'icons'
    },
  ],
  '3': [ProjectIconCatalog_IconsEntry$json],
};

@$core.Deprecated('Use projectIconCatalogDescriptor instead')
const ProjectIconCatalog_IconsEntry$json = {
  '1': 'IconsEntry',
  '2': [
    {'1': 'key', '3': 1, '4': 1, '5': 9, '10': 'key'},
    {
      '1': 'value',
      '3': 2,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ProjectIcon',
      '10': 'value'
    },
  ],
  '7': {'7': true},
};

/// Descriptor for `ProjectIconCatalog`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List projectIconCatalogDescriptor = $convert.base64Decode(
    'ChJQcm9qZWN0SWNvbkNhdGFsb2cSEgoEZXRhZxgBIAEoCVIEZXRhZxI/CgVpY29ucxgCIAMoCz'
    'IpLmJhb2NvZGUudjMuUHJvamVjdEljb25DYXRhbG9nLkljb25zRW50cnlSBWljb25zGlEKCklj'
    'b25zRW50cnkSEAoDa2V5GAEgASgJUgNrZXkSLQoFdmFsdWUYAiABKAsyFy5iYW9jb2RlLnYzLl'
    'Byb2plY3RJY29uUgV2YWx1ZToCOAE=');

@$core.Deprecated('Use extensionInfoDescriptor instead')
const ExtensionInfo$json = {
  '1': 'ExtensionInfo',
  '2': [
    {'1': 'id', '3': 1, '4': 1, '5': 9, '10': 'id'},
    {'1': 'name', '3': 2, '4': 1, '5': 9, '10': 'name'},
    {'1': 'version', '3': 3, '4': 1, '5': 9, '10': 'version'},
    {'1': 'enabled', '3': 4, '4': 1, '5': 8, '10': 'enabled'},
    {'1': 'kind', '3': 5, '4': 1, '5': 9, '10': 'kind'},
    {
      '1': 'icon_blob',
      '3': 6,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'iconBlob'
    },
  ],
};

/// Descriptor for `ExtensionInfo`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List extensionInfoDescriptor = $convert.base64Decode(
    'Cg1FeHRlbnNpb25JbmZvEg4KAmlkGAEgASgJUgJpZBISCgRuYW1lGAIgASgJUgRuYW1lEhgKB3'
    'ZlcnNpb24YAyABKAlSB3ZlcnNpb24SGAoHZW5hYmxlZBgEIAEoCFIHZW5hYmxlZBISCgRraW5k'
    'GAUgASgJUgRraW5kEjAKCWljb25fYmxvYhgGIAEoCzITLmJhb2NvZGUudjMuQmxvYlJlZlIIaW'
    'NvbkJsb2I=');

@$core.Deprecated('Use extensionCatalogDescriptor instead')
const ExtensionCatalog$json = {
  '1': 'ExtensionCatalog',
  '2': [
    {'1': 'etag', '3': 1, '4': 1, '5': 9, '10': 'etag'},
    {
      '1': 'extensions',
      '3': 2,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.ExtensionInfo',
      '10': 'extensions'
    },
  ],
};

/// Descriptor for `ExtensionCatalog`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List extensionCatalogDescriptor = $convert.base64Decode(
    'ChBFeHRlbnNpb25DYXRhbG9nEhIKBGV0YWcYASABKAlSBGV0YWcSOQoKZXh0ZW5zaW9ucxgCIA'
    'MoCzIZLmJhb2NvZGUudjMuRXh0ZW5zaW9uSW5mb1IKZXh0ZW5zaW9ucw==');

@$core.Deprecated('Use readWatermarkUpdateDescriptor instead')
const ReadWatermarkUpdate$json = {
  '1': 'ReadWatermarkUpdate',
  '2': [
    {
      '1': 'scope',
      '3': 1,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.SyncStreamScope',
      '10': 'scope'
    },
    {'1': 'stream_id', '3': 2, '4': 1, '5': 9, '10': 'streamId'},
    {'1': 'watermark_seq', '3': 3, '4': 1, '5': 4, '10': 'watermarkSeq'},
  ],
};

/// Descriptor for `ReadWatermarkUpdate`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List readWatermarkUpdateDescriptor = $convert.base64Decode(
    'ChNSZWFkV2F0ZXJtYXJrVXBkYXRlEjEKBXNjb3BlGAEgASgOMhsuYmFvY29kZS52My5TeW5jU3'
    'RyZWFtU2NvcGVSBXNjb3BlEhsKCXN0cmVhbV9pZBgCIAEoCVIIc3RyZWFtSWQSIwoNd2F0ZXJt'
    'YXJrX3NlcRgDIAEoBFIMd2F0ZXJtYXJrU2Vx');

@$core.Deprecated('Use catalogOpDescriptor instead')
const CatalogOp$json = {
  '1': 'CatalogOp',
  '2': [
    {'1': 'catalog_seq', '3': 1, '4': 1, '5': 4, '10': 'catalogSeq'},
    {'1': 'ts_ms', '3': 2, '4': 1, '5': 3, '10': 'tsMs'},
    {
      '1': 'project_upsert',
      '3': 10,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ProjectInfo',
      '9': 0,
      '10': 'projectUpsert'
    },
    {
      '1': 'project_remove_id',
      '3': 11,
      '4': 1,
      '5': 9,
      '9': 0,
      '10': 'projectRemoveId'
    },
    {
      '1': 'session_upsert',
      '3': 12,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.SessionSummary',
      '9': 0,
      '10': 'sessionUpsert'
    },
    {
      '1': 'session_remove_id',
      '3': 13,
      '4': 1,
      '5': 9,
      '9': 0,
      '10': 'sessionRemoveId'
    },
    {
      '1': 'bot_upsert',
      '3': 14,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BotSummary',
      '9': 0,
      '10': 'botUpsert'
    },
    {
      '1': 'bot_remove_id',
      '3': 15,
      '4': 1,
      '5': 9,
      '9': 0,
      '10': 'botRemoveId'
    },
    {
      '1': 'group_upsert',
      '3': 16,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.GroupSummary',
      '9': 0,
      '10': 'groupUpsert'
    },
    {
      '1': 'group_remove_id',
      '3': 17,
      '4': 1,
      '5': 9,
      '9': 0,
      '10': 'groupRemoveId'
    },
    {
      '1': 'screen_capability',
      '3': 18,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ScreenCapability',
      '9': 0,
      '10': 'screenCapability'
    },
    {
      '1': 'read_watermark',
      '3': 19,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ReadWatermarkUpdate',
      '9': 0,
      '10': 'readWatermark'
    },
    {
      '1': 'etag_invalidated',
      '3': 20,
      '4': 1,
      '5': 9,
      '9': 0,
      '10': 'etagInvalidated'
    },
    {
      '1': 'board_upsert_key',
      '3': 21,
      '4': 1,
      '5': 9,
      '9': 0,
      '10': 'boardUpsertKey'
    },
    {
      '1': 'board_remove_key',
      '3': 22,
      '4': 1,
      '5': 9,
      '9': 0,
      '10': 'boardRemoveKey'
    },
  ],
  '8': [
    {'1': 'op'},
  ],
};

/// Descriptor for `CatalogOp`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List catalogOpDescriptor = $convert.base64Decode(
    'CglDYXRhbG9nT3ASHwoLY2F0YWxvZ19zZXEYASABKARSCmNhdGFsb2dTZXESEwoFdHNfbXMYAi'
    'ABKANSBHRzTXMSQAoOcHJvamVjdF91cHNlcnQYCiABKAsyFy5iYW9jb2RlLnYzLlByb2plY3RJ'
    'bmZvSABSDXByb2plY3RVcHNlcnQSLAoRcHJvamVjdF9yZW1vdmVfaWQYCyABKAlIAFIPcHJvam'
    'VjdFJlbW92ZUlkEkMKDnNlc3Npb25fdXBzZXJ0GAwgASgLMhouYmFvY29kZS52My5TZXNzaW9u'
    'U3VtbWFyeUgAUg1zZXNzaW9uVXBzZXJ0EiwKEXNlc3Npb25fcmVtb3ZlX2lkGA0gASgJSABSD3'
    'Nlc3Npb25SZW1vdmVJZBI3Cgpib3RfdXBzZXJ0GA4gASgLMhYuYmFvY29kZS52My5Cb3RTdW1t'
    'YXJ5SABSCWJvdFVwc2VydBIkCg1ib3RfcmVtb3ZlX2lkGA8gASgJSABSC2JvdFJlbW92ZUlkEj'
    '0KDGdyb3VwX3Vwc2VydBgQIAEoCzIYLmJhb2NvZGUudjMuR3JvdXBTdW1tYXJ5SABSC2dyb3Vw'
    'VXBzZXJ0EigKD2dyb3VwX3JlbW92ZV9pZBgRIAEoCUgAUg1ncm91cFJlbW92ZUlkEksKEXNjcm'
    'Vlbl9jYXBhYmlsaXR5GBIgASgLMhwuYmFvY29kZS52My5TY3JlZW5DYXBhYmlsaXR5SABSEHNj'
    'cmVlbkNhcGFiaWxpdHkSSAoOcmVhZF93YXRlcm1hcmsYEyABKAsyHy5iYW9jb2RlLnYzLlJlYW'
    'RXYXRlcm1hcmtVcGRhdGVIAFINcmVhZFdhdGVybWFyaxIrChBldGFnX2ludmFsaWRhdGVkGBQg'
    'ASgJSABSD2V0YWdJbnZhbGlkYXRlZBIqChBib2FyZF91cHNlcnRfa2V5GBUgASgJSABSDmJvYX'
    'JkVXBzZXJ0S2V5EioKEGJvYXJkX3JlbW92ZV9rZXkYFiABKAlIAFIOYm9hcmRSZW1vdmVLZXlC'
    'BAoCb3A=');

@$core.Deprecated('Use catalogDeltaDescriptor instead')
const CatalogDelta$json = {
  '1': 'CatalogDelta',
  '2': [
    {'1': 'epoch', '3': 1, '4': 1, '5': 4, '10': 'epoch'},
    {'1': 'from_seq', '3': 2, '4': 1, '5': 4, '10': 'fromSeq'},
    {'1': 'to_seq', '3': 3, '4': 1, '5': 4, '10': 'toSeq'},
    {
      '1': 'ops',
      '3': 4,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.CatalogOp',
      '10': 'ops'
    },
    {'1': 'has_more', '3': 5, '4': 1, '5': 8, '10': 'hasMore'},
  ],
};

/// Descriptor for `CatalogDelta`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List catalogDeltaDescriptor = $convert.base64Decode(
    'CgxDYXRhbG9nRGVsdGESFAoFZXBvY2gYASABKARSBWVwb2NoEhkKCGZyb21fc2VxGAIgASgEUg'
    'dmcm9tU2VxEhUKBnRvX3NlcRgDIAEoBFIFdG9TZXESJwoDb3BzGAQgAygLMhUuYmFvY29kZS52'
    'My5DYXRhbG9nT3BSA29wcxIZCghoYXNfbW9yZRgFIAEoCFIHaGFzTW9yZQ==');

@$core.Deprecated('Use viewportRangeDescriptor instead')
const ViewportRange$json = {
  '1': 'ViewportRange',
  '2': [
    {'1': 'start_index', '3': 1, '4': 1, '5': 13, '10': 'startIndex'},
    {'1': 'end_index', '3': 2, '4': 1, '5': 13, '10': 'endIndex'},
  ],
};

/// Descriptor for `ViewportRange`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List viewportRangeDescriptor = $convert.base64Decode(
    'Cg1WaWV3cG9ydFJhbmdlEh8KC3N0YXJ0X2luZGV4GAEgASgNUgpzdGFydEluZGV4EhsKCWVuZF'
    '9pbmRleBgCIAEoDVIIZW5kSW5kZXg=');

@$core.Deprecated('Use slidingSyncRequestDescriptor instead')
const SlidingSyncRequest$json = {
  '1': 'SlidingSyncRequest',
  '2': [
    {'1': 'known_epoch', '3': 1, '4': 1, '5': 4, '10': 'knownEpoch'},
    {
      '1': 'ranges',
      '3': 2,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.ViewportRange',
      '10': 'ranges'
    },
    {'1': 'project_id_filter', '3': 3, '4': 1, '5': 9, '10': 'projectIdFilter'},
    {
      '1': 'status_filter',
      '3': 4,
      '4': 3,
      '5': 14,
      '6': '.baocode.v3.SessionStatus',
      '10': 'statusFilter'
    },
    {'1': 'include_projects', '3': 5, '4': 1, '5': 8, '10': 'includeProjects'},
    {'1': 'include_bots', '3': 6, '4': 1, '5': 8, '10': 'includeBots'},
    {'1': 'include_groups', '3': 7, '4': 1, '5': 8, '10': 'includeGroups'},
    {
      '1': 'include_screen_capability',
      '3': 8,
      '4': 1,
      '5': 8,
      '10': 'includeScreenCapability'
    },
    {
      '1': 'include_static_if_stale',
      '3': 9,
      '4': 1,
      '5': 8,
      '10': 'includeStaticIfStale'
    },
  ],
};

/// Descriptor for `SlidingSyncRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List slidingSyncRequestDescriptor = $convert.base64Decode(
    'ChJTbGlkaW5nU3luY1JlcXVlc3QSHwoLa25vd25fZXBvY2gYASABKARSCmtub3duRXBvY2gSMQ'
    'oGcmFuZ2VzGAIgAygLMhkuYmFvY29kZS52My5WaWV3cG9ydFJhbmdlUgZyYW5nZXMSKgoRcHJv'
    'amVjdF9pZF9maWx0ZXIYAyABKAlSD3Byb2plY3RJZEZpbHRlchI+Cg1zdGF0dXNfZmlsdGVyGA'
    'QgAygOMhkuYmFvY29kZS52My5TZXNzaW9uU3RhdHVzUgxzdGF0dXNGaWx0ZXISKQoQaW5jbHVk'
    'ZV9wcm9qZWN0cxgFIAEoCFIPaW5jbHVkZVByb2plY3RzEiEKDGluY2x1ZGVfYm90cxgGIAEoCF'
    'ILaW5jbHVkZUJvdHMSJQoOaW5jbHVkZV9ncm91cHMYByABKAhSDWluY2x1ZGVHcm91cHMSOgoZ'
    'aW5jbHVkZV9zY3JlZW5fY2FwYWJpbGl0eRgIIAEoCFIXaW5jbHVkZVNjcmVlbkNhcGFiaWxpdH'
    'kSNQoXaW5jbHVkZV9zdGF0aWNfaWZfc3RhbGUYCSABKAhSFGluY2x1ZGVTdGF0aWNJZlN0YWxl');

@$core.Deprecated('Use slidingSyncWindowDescriptor instead')
const SlidingSyncWindow$json = {
  '1': 'SlidingSyncWindow',
  '2': [
    {'1': 'epoch', '3': 1, '4': 1, '5': 4, '10': 'epoch'},
    {'1': 'catalog_seq', '3': 2, '4': 1, '5': 4, '10': 'catalogSeq'},
    {'1': 'total_sessions', '3': 3, '4': 1, '5': 13, '10': 'totalSessions'},
    {'1': 'unread_sessions', '3': 4, '4': 1, '5': 13, '10': 'unreadSessions'},
    {'1': 'running_sessions', '3': 5, '4': 1, '5': 13, '10': 'runningSessions'},
    {
      '1': 'sessions',
      '3': 6,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.SessionSummary',
      '10': 'sessions'
    },
    {
      '1': 'projects',
      '3': 7,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.ProjectInfo',
      '10': 'projects'
    },
    {
      '1': 'bots',
      '3': 8,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.BotSummary',
      '10': 'bots'
    },
    {
      '1': 'groups',
      '3': 9,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.GroupSummary',
      '10': 'groups'
    },
    {
      '1': 'screen_capability',
      '3': 10,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ScreenCapability',
      '10': 'screenCapability'
    },
    {'1': 'models_etag', '3': 11, '4': 1, '5': 9, '10': 'modelsEtag'},
    {
      '1': 'bots_persona_etag',
      '3': 12,
      '4': 1,
      '5': 9,
      '10': 'botsPersonaEtag'
    },
    {
      '1': 'groups_rules_etag',
      '3': 13,
      '4': 1,
      '5': 9,
      '10': 'groupsRulesEtag'
    },
    {
      '1': 'project_icons_etag',
      '3': 14,
      '4': 1,
      '5': 9,
      '10': 'projectIconsEtag'
    },
    {'1': 'extensions_etag', '3': 15, '4': 1, '5': 9, '10': 'extensionsEtag'},
  ],
};

/// Descriptor for `SlidingSyncWindow`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List slidingSyncWindowDescriptor = $convert.base64Decode(
    'ChFTbGlkaW5nU3luY1dpbmRvdxIUCgVlcG9jaBgBIAEoBFIFZXBvY2gSHwoLY2F0YWxvZ19zZX'
    'EYAiABKARSCmNhdGFsb2dTZXESJQoOdG90YWxfc2Vzc2lvbnMYAyABKA1SDXRvdGFsU2Vzc2lv'
    'bnMSJwoPdW5yZWFkX3Nlc3Npb25zGAQgASgNUg51bnJlYWRTZXNzaW9ucxIpChBydW5uaW5nX3'
    'Nlc3Npb25zGAUgASgNUg9ydW5uaW5nU2Vzc2lvbnMSNgoIc2Vzc2lvbnMYBiADKAsyGi5iYW9j'
    'b2RlLnYzLlNlc3Npb25TdW1tYXJ5UghzZXNzaW9ucxIzCghwcm9qZWN0cxgHIAMoCzIXLmJhb2'
    'NvZGUudjMuUHJvamVjdEluZm9SCHByb2plY3RzEioKBGJvdHMYCCADKAsyFi5iYW9jb2RlLnYz'
    'LkJvdFN1bW1hcnlSBGJvdHMSMAoGZ3JvdXBzGAkgAygLMhguYmFvY29kZS52My5Hcm91cFN1bW'
    '1hcnlSBmdyb3VwcxJJChFzY3JlZW5fY2FwYWJpbGl0eRgKIAEoCzIcLmJhb2NvZGUudjMuU2Ny'
    'ZWVuQ2FwYWJpbGl0eVIQc2NyZWVuQ2FwYWJpbGl0eRIfCgttb2RlbHNfZXRhZxgLIAEoCVIKbW'
    '9kZWxzRXRhZxIqChFib3RzX3BlcnNvbmFfZXRhZxgMIAEoCVIPYm90c1BlcnNvbmFFdGFnEioK'
    'EWdyb3Vwc19ydWxlc19ldGFnGA0gASgJUg9ncm91cHNSdWxlc0V0YWcSLAoScHJvamVjdF9pY2'
    '9uc19ldGFnGA4gASgJUhBwcm9qZWN0SWNvbnNFdGFnEicKD2V4dGVuc2lvbnNfZXRhZxgPIAEo'
    'CVIOZXh0ZW5zaW9uc0V0YWc=');

@$core.Deprecated('Use groupOpenRequestDescriptor instead')
const GroupOpenRequest$json = {
  '1': 'GroupOpenRequest',
  '2': [
    {'1': 'group_id', '3': 1, '4': 1, '5': 9, '10': 'groupId'},
    {'1': 'since_seq', '3': 2, '4': 1, '5': 4, '10': 'sinceSeq'},
    {'1': 'limit', '3': 3, '4': 1, '5': 13, '10': 'limit'},
    {'1': 'before_seq', '3': 4, '4': 1, '5': 4, '10': 'beforeSeq'},
  ],
};

/// Descriptor for `GroupOpenRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List groupOpenRequestDescriptor = $convert.base64Decode(
    'ChBHcm91cE9wZW5SZXF1ZXN0EhkKCGdyb3VwX2lkGAEgASgJUgdncm91cElkEhsKCXNpbmNlX3'
    'NlcRgCIAEoBFIIc2luY2VTZXESFAoFbGltaXQYAyABKA1SBWxpbWl0Eh0KCmJlZm9yZV9zZXEY'
    'BCABKARSCWJlZm9yZVNlcQ==');

@$core.Deprecated('Use groupOpenResponseDescriptor instead')
const GroupOpenResponse$json = {
  '1': 'GroupOpenResponse',
  '2': [
    {'1': 'group_id', '3': 1, '4': 1, '5': 9, '10': 'groupId'},
    {'1': 'head_seq', '3': 2, '4': 1, '5': 4, '10': 'headSeq'},
    {
      '1': 'messages',
      '3': 3,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.GroupMessage',
      '10': 'messages'
    },
    {'1': 'has_more_before', '3': 4, '4': 1, '5': 8, '10': 'hasMoreBefore'},
    {
      '1': 'summary',
      '3': 5,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.GroupSummary',
      '10': 'summary'
    },
  ],
};

/// Descriptor for `GroupOpenResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List groupOpenResponseDescriptor = $convert.base64Decode(
    'ChFHcm91cE9wZW5SZXNwb25zZRIZCghncm91cF9pZBgBIAEoCVIHZ3JvdXBJZBIZCghoZWFkX3'
    'NlcRgCIAEoBFIHaGVhZFNlcRI0CghtZXNzYWdlcxgDIAMoCzIYLmJhb2NvZGUudjMuR3JvdXBN'
    'ZXNzYWdlUghtZXNzYWdlcxImCg9oYXNfbW9yZV9iZWZvcmUYBCABKAhSDWhhc01vcmVCZWZvcm'
    'USMgoHc3VtbWFyeRgFIAEoCzIYLmJhb2NvZGUudjMuR3JvdXBTdW1tYXJ5UgdzdW1tYXJ5');
