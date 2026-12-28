// This is a generated file - do not edit.
//
// Generated from baocode/v3/orchestrator.proto.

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

@$core.Deprecated('Use orchestratorEventTypeDescriptor instead')
const OrchestratorEventType$json = {
  '1': 'OrchestratorEventType',
  '2': [
    {'1': 'ORCHESTRATOR_EVENT_TYPE_UNSPECIFIED', '2': 0},
    {'1': 'ORCHESTRATOR_EVENT_TYPE_TITLE', '2': 1},
    {'1': 'ORCHESTRATOR_EVENT_TYPE_SPAWN', '2': 2},
    {'1': 'ORCHESTRATOR_EVENT_TYPE_POST', '2': 3},
    {'1': 'ORCHESTRATOR_EVENT_TYPE_MODEL', '2': 4},
    {'1': 'ORCHESTRATOR_EVENT_TYPE_PAUSE', '2': 5},
    {'1': 'ORCHESTRATOR_EVENT_TYPE_RESUME', '2': 6},
    {'1': 'ORCHESTRATOR_EVENT_TYPE_MERGE', '2': 7},
    {'1': 'ORCHESTRATOR_EVENT_TYPE_KILL', '2': 8},
    {'1': 'ORCHESTRATOR_EVENT_TYPE_CLOSE', '2': 9},
  ],
};

/// Descriptor for `OrchestratorEventType`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List orchestratorEventTypeDescriptor = $convert.base64Decode(
    'ChVPcmNoZXN0cmF0b3JFdmVudFR5cGUSJwojT1JDSEVTVFJBVE9SX0VWRU5UX1RZUEVfVU5TUE'
    'VDSUZJRUQQABIhCh1PUkNIRVNUUkFUT1JfRVZFTlRfVFlQRV9USVRMRRABEiEKHU9SQ0hFU1RS'
    'QVRPUl9FVkVOVF9UWVBFX1NQQVdOEAISIAocT1JDSEVTVFJBVE9SX0VWRU5UX1RZUEVfUE9TVB'
    'ADEiEKHU9SQ0hFU1RSQVRPUl9FVkVOVF9UWVBFX01PREVMEAQSIQodT1JDSEVTVFJBVE9SX0VW'
    'RU5UX1RZUEVfUEFVU0UQBRIiCh5PUkNIRVNUUkFUT1JfRVZFTlRfVFlQRV9SRVNVTUUQBhIhCh'
    '1PUkNIRVNUUkFUT1JfRVZFTlRfVFlQRV9NRVJHRRAHEiAKHE9SQ0hFU1RSQVRPUl9FVkVOVF9U'
    'WVBFX0tJTEwQCBIhCh1PUkNIRVNUUkFUT1JfRVZFTlRfVFlQRV9DTE9TRRAJ');

@$core.Deprecated('Use orchestratorLiveStatusDescriptor instead')
const OrchestratorLiveStatus$json = {
  '1': 'OrchestratorLiveStatus',
  '2': [
    {'1': 'ORCHESTRATOR_LIVE_STATUS_UNSPECIFIED', '2': 0},
    {'1': 'ORCHESTRATOR_LIVE_STATUS_WORKING', '2': 1},
    {'1': 'ORCHESTRATOR_LIVE_STATUS_WAITING', '2': 2},
    {'1': 'ORCHESTRATOR_LIVE_STATUS_STOPPED', '2': 3},
    {'1': 'ORCHESTRATOR_LIVE_STATUS_KILLED', '2': 4},
  ],
};

/// Descriptor for `OrchestratorLiveStatus`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List orchestratorLiveStatusDescriptor = $convert.base64Decode(
    'ChZPcmNoZXN0cmF0b3JMaXZlU3RhdHVzEigKJE9SQ0hFU1RSQVRPUl9MSVZFX1NUQVRVU19VTl'
    'NQRUNJRklFRBAAEiQKIE9SQ0hFU1RSQVRPUl9MSVZFX1NUQVRVU19XT1JLSU5HEAESJAogT1JD'
    'SEVTVFJBVE9SX0xJVkVfU1RBVFVTX1dBSVRJTkcQAhIkCiBPUkNIRVNUUkFUT1JfTElWRV9TVE'
    'FUVVNfU1RPUFBFRBADEiMKH09SQ0hFU1RSQVRPUl9MSVZFX1NUQVRVU19LSUxMRUQQBA==');

@$core.Deprecated('Use boardControlActionDescriptor instead')
const BoardControlAction$json = {
  '1': 'BoardControlAction',
  '2': [
    {'1': 'BOARD_CONTROL_ACTION_UNSPECIFIED', '2': 0},
    {'1': 'BOARD_CONTROL_ACTION_PAUSE', '2': 1},
    {'1': 'BOARD_CONTROL_ACTION_RESUME', '2': 2},
    {'1': 'BOARD_CONTROL_ACTION_MODEL', '2': 3},
    {'1': 'BOARD_CONTROL_ACTION_KILL', '2': 4},
    {'1': 'BOARD_CONTROL_ACTION_CLOSE', '2': 5},
    {'1': 'BOARD_CONTROL_ACTION_MERGE', '2': 6},
    {'1': 'BOARD_CONTROL_ACTION_TITLE', '2': 7},
  ],
};

/// Descriptor for `BoardControlAction`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List boardControlActionDescriptor = $convert.base64Decode(
    'ChJCb2FyZENvbnRyb2xBY3Rpb24SJAogQk9BUkRfQ09OVFJPTF9BQ1RJT05fVU5TUEVDSUZJRU'
    'QQABIeChpCT0FSRF9DT05UUk9MX0FDVElPTl9QQVVTRRABEh8KG0JPQVJEX0NPTlRST0xfQUNU'
    'SU9OX1JFU1VNRRACEh4KGkJPQVJEX0NPTlRST0xfQUNUSU9OX01PREVMEAMSHQoZQk9BUkRfQ0'
    '9OVFJPTF9BQ1RJT05fS0lMTBAEEh4KGkJPQVJEX0NPTlRST0xfQUNUSU9OX0NMT1NFEAUSHgoa'
    'Qk9BUkRfQ09OVFJPTF9BQ1RJT05fTUVSR0UQBhIeChpCT0FSRF9DT05UUk9MX0FDVElPTl9USV'
    'RMRRAH');

@$core.Deprecated('Use boardTitlePayloadDescriptor instead')
const BoardTitlePayload$json = {
  '1': 'BoardTitlePayload',
  '2': [
    {'1': 'title', '3': 1, '4': 1, '5': 9, '10': 'title'},
  ],
};

/// Descriptor for `BoardTitlePayload`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardTitlePayloadDescriptor = $convert
    .base64Decode('ChFCb2FyZFRpdGxlUGF5bG9hZBIUCgV0aXRsZRgBIAEoCVIFdGl0bGU=');

@$core.Deprecated('Use boardSpawnPayloadDescriptor instead')
const BoardSpawnPayload$json = {
  '1': 'BoardSpawnPayload',
  '2': [
    {'1': 'name', '3': 1, '4': 1, '5': 9, '10': 'name'},
    {'1': 'session_id', '3': 2, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'agent', '3': 3, '4': 1, '5': 9, '10': 'agent'},
    {'1': 'model', '3': 4, '4': 1, '5': 9, '10': 'model'},
    {'1': 'effort', '3': 5, '4': 1, '5': 9, '10': 'effort'},
    {'1': 'worktree_branch', '3': 6, '4': 1, '5': 9, '10': 'worktreeBranch'},
    {'1': 'worktree_path', '3': 7, '4': 1, '5': 9, '10': 'worktreePath'},
    {'1': 'files_owned', '3': 8, '4': 3, '5': 9, '10': 'filesOwned'},
    {'1': 'brief', '3': 9, '4': 1, '5': 9, '10': 'brief'},
  ],
};

/// Descriptor for `BoardSpawnPayload`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardSpawnPayloadDescriptor = $convert.base64Decode(
    'ChFCb2FyZFNwYXduUGF5bG9hZBISCgRuYW1lGAEgASgJUgRuYW1lEh0KCnNlc3Npb25faWQYAi'
    'ABKAlSCXNlc3Npb25JZBIUCgVhZ2VudBgDIAEoCVIFYWdlbnQSFAoFbW9kZWwYBCABKAlSBW1v'
    'ZGVsEhYKBmVmZm9ydBgFIAEoCVIGZWZmb3J0EicKD3dvcmt0cmVlX2JyYW5jaBgGIAEoCVIOd2'
    '9ya3RyZWVCcmFuY2gSIwoNd29ya3RyZWVfcGF0aBgHIAEoCVIMd29ya3RyZWVQYXRoEh8KC2Zp'
    'bGVzX293bmVkGAggAygJUgpmaWxlc093bmVkEhQKBWJyaWVmGAkgASgJUgVicmllZg==');

@$core.Deprecated('Use boardPostPayloadDescriptor instead')
const BoardPostPayload$json = {
  '1': 'BoardPostPayload',
  '2': [
    {'1': 'from', '3': 1, '4': 1, '5': 9, '10': 'from'},
    {'1': 'text', '3': 2, '4': 1, '5': 9, '10': 'text'},
    {'1': 'mentions', '3': 3, '4': 3, '5': 9, '10': 'mentions'},
    {'1': 'is_all', '3': 4, '4': 1, '5': 8, '10': 'isAll'},
    {'1': 'is_done', '3': 5, '4': 1, '5': 8, '10': 'isDone'},
    {
      '1': 'has_broadcast_targets',
      '3': 6,
      '4': 1,
      '5': 8,
      '10': 'hasBroadcastTargets'
    },
    {
      '1': 'broadcast_targets',
      '3': 7,
      '4': 3,
      '5': 9,
      '10': 'broadcastTargets'
    },
  ],
};

/// Descriptor for `BoardPostPayload`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardPostPayloadDescriptor = $convert.base64Decode(
    'ChBCb2FyZFBvc3RQYXlsb2FkEhIKBGZyb20YASABKAlSBGZyb20SEgoEdGV4dBgCIAEoCVIEdG'
    'V4dBIaCghtZW50aW9ucxgDIAMoCVIIbWVudGlvbnMSFQoGaXNfYWxsGAQgASgIUgVpc0FsbBIX'
    'Cgdpc19kb25lGAUgASgIUgZpc0RvbmUSMgoVaGFzX2Jyb2FkY2FzdF90YXJnZXRzGAYgASgIUh'
    'NoYXNCcm9hZGNhc3RUYXJnZXRzEisKEWJyb2FkY2FzdF90YXJnZXRzGAcgAygJUhBicm9hZGNh'
    'c3RUYXJnZXRz');

@$core.Deprecated('Use boardModelPayloadDescriptor instead')
const BoardModelPayload$json = {
  '1': 'BoardModelPayload',
  '2': [
    {'1': 'name', '3': 1, '4': 1, '5': 9, '10': 'name'},
    {'1': 'model', '3': 2, '4': 1, '5': 9, '10': 'model'},
    {'1': 'effort', '3': 3, '4': 1, '5': 9, '10': 'effort'},
    {'1': 'reason', '3': 4, '4': 1, '5': 9, '10': 'reason'},
  ],
};

/// Descriptor for `BoardModelPayload`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardModelPayloadDescriptor = $convert.base64Decode(
    'ChFCb2FyZE1vZGVsUGF5bG9hZBISCgRuYW1lGAEgASgJUgRuYW1lEhQKBW1vZGVsGAIgASgJUg'
    'Vtb2RlbBIWCgZlZmZvcnQYAyABKAlSBmVmZm9ydBIWCgZyZWFzb24YBCABKAlSBnJlYXNvbg==');

@$core.Deprecated('Use boardPausePayloadDescriptor instead')
const BoardPausePayload$json = {
  '1': 'BoardPausePayload',
  '2': [
    {'1': 'name', '3': 1, '4': 1, '5': 9, '10': 'name'},
    {'1': 'reason', '3': 2, '4': 1, '5': 9, '10': 'reason'},
  ],
};

/// Descriptor for `BoardPausePayload`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardPausePayloadDescriptor = $convert.base64Decode(
    'ChFCb2FyZFBhdXNlUGF5bG9hZBISCgRuYW1lGAEgASgJUgRuYW1lEhYKBnJlYXNvbhgCIAEoCV'
    'IGcmVhc29u');

@$core.Deprecated('Use boardResumePayloadDescriptor instead')
const BoardResumePayload$json = {
  '1': 'BoardResumePayload',
  '2': [
    {'1': 'name', '3': 1, '4': 1, '5': 9, '10': 'name'},
    {'1': 'reason', '3': 2, '4': 1, '5': 9, '10': 'reason'},
  ],
};

/// Descriptor for `BoardResumePayload`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardResumePayloadDescriptor = $convert.base64Decode(
    'ChJCb2FyZFJlc3VtZVBheWxvYWQSEgoEbmFtZRgBIAEoCVIEbmFtZRIWCgZyZWFzb24YAiABKA'
    'lSBnJlYXNvbg==');

@$core.Deprecated('Use boardMergePayloadDescriptor instead')
const BoardMergePayload$json = {
  '1': 'BoardMergePayload',
  '2': [
    {'1': 'name', '3': 1, '4': 1, '5': 9, '10': 'name'},
    {'1': 'worktree_branch', '3': 2, '4': 1, '5': 9, '10': 'worktreeBranch'},
    {'1': 'summary', '3': 3, '4': 1, '5': 9, '10': 'summary'},
  ],
};

/// Descriptor for `BoardMergePayload`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardMergePayloadDescriptor = $convert.base64Decode(
    'ChFCb2FyZE1lcmdlUGF5bG9hZBISCgRuYW1lGAEgASgJUgRuYW1lEicKD3dvcmt0cmVlX2JyYW'
    '5jaBgCIAEoCVIOd29ya3RyZWVCcmFuY2gSGAoHc3VtbWFyeRgDIAEoCVIHc3VtbWFyeQ==');

@$core.Deprecated('Use boardKillPayloadDescriptor instead')
const BoardKillPayload$json = {
  '1': 'BoardKillPayload',
  '2': [
    {'1': 'name', '3': 1, '4': 1, '5': 9, '10': 'name'},
    {'1': 'reason', '3': 2, '4': 1, '5': 9, '10': 'reason'},
  ],
};

/// Descriptor for `BoardKillPayload`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardKillPayloadDescriptor = $convert.base64Decode(
    'ChBCb2FyZEtpbGxQYXlsb2FkEhIKBG5hbWUYASABKAlSBG5hbWUSFgoGcmVhc29uGAIgASgJUg'
    'ZyZWFzb24=');

@$core.Deprecated('Use boardClosePayloadDescriptor instead')
const BoardClosePayload$json = {
  '1': 'BoardClosePayload',
  '2': [
    {'1': 'summary', '3': 1, '4': 1, '5': 9, '10': 'summary'},
    {'1': 'reason', '3': 2, '4': 1, '5': 9, '10': 'reason'},
  ],
};

/// Descriptor for `BoardClosePayload`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardClosePayloadDescriptor = $convert.base64Decode(
    'ChFCb2FyZENsb3NlUGF5bG9hZBIYCgdzdW1tYXJ5GAEgASgJUgdzdW1tYXJ5EhYKBnJlYXNvbh'
    'gCIAEoCVIGcmVhc29u');

@$core.Deprecated('Use orchestratorEventDescriptor instead')
const OrchestratorEvent$json = {
  '1': 'OrchestratorEvent',
  '2': [
    {'1': 'seq', '3': 1, '4': 1, '5': 4, '10': 'seq'},
    {'1': 'ts_ms', '3': 2, '4': 1, '5': 3, '10': 'tsMs'},
    {
      '1': 'type',
      '3': 3,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.OrchestratorEventType',
      '10': 'type'
    },
    {'1': 'client_op_id', '3': 4, '4': 1, '5': 12, '10': 'clientOpId'},
    {
      '1': 'title',
      '3': 10,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BoardTitlePayload',
      '9': 0,
      '10': 'title'
    },
    {
      '1': 'spawn',
      '3': 11,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BoardSpawnPayload',
      '9': 0,
      '10': 'spawn'
    },
    {
      '1': 'post',
      '3': 12,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BoardPostPayload',
      '9': 0,
      '10': 'post'
    },
    {
      '1': 'model',
      '3': 13,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BoardModelPayload',
      '9': 0,
      '10': 'model'
    },
    {
      '1': 'pause',
      '3': 14,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BoardPausePayload',
      '9': 0,
      '10': 'pause'
    },
    {
      '1': 'resume',
      '3': 15,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BoardResumePayload',
      '9': 0,
      '10': 'resume'
    },
    {
      '1': 'merge',
      '3': 16,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BoardMergePayload',
      '9': 0,
      '10': 'merge'
    },
    {
      '1': 'kill',
      '3': 17,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BoardKillPayload',
      '9': 0,
      '10': 'kill'
    },
    {
      '1': 'close',
      '3': 18,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BoardClosePayload',
      '9': 0,
      '10': 'close'
    },
  ],
  '8': [
    {'1': 'payload'},
  ],
};

/// Descriptor for `OrchestratorEvent`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List orchestratorEventDescriptor = $convert.base64Decode(
    'ChFPcmNoZXN0cmF0b3JFdmVudBIQCgNzZXEYASABKARSA3NlcRITCgV0c19tcxgCIAEoA1IEdH'
    'NNcxI1CgR0eXBlGAMgASgOMiEuYmFvY29kZS52My5PcmNoZXN0cmF0b3JFdmVudFR5cGVSBHR5'
    'cGUSIAoMY2xpZW50X29wX2lkGAQgASgMUgpjbGllbnRPcElkEjUKBXRpdGxlGAogASgLMh0uYm'
    'FvY29kZS52My5Cb2FyZFRpdGxlUGF5bG9hZEgAUgV0aXRsZRI1CgVzcGF3bhgLIAEoCzIdLmJh'
    'b2NvZGUudjMuQm9hcmRTcGF3blBheWxvYWRIAFIFc3Bhd24SMgoEcG9zdBgMIAEoCzIcLmJhb2'
    'NvZGUudjMuQm9hcmRQb3N0UGF5bG9hZEgAUgRwb3N0EjUKBW1vZGVsGA0gASgLMh0uYmFvY29k'
    'ZS52My5Cb2FyZE1vZGVsUGF5bG9hZEgAUgVtb2RlbBI1CgVwYXVzZRgOIAEoCzIdLmJhb2NvZG'
    'UudjMuQm9hcmRQYXVzZVBheWxvYWRIAFIFcGF1c2USOAoGcmVzdW1lGA8gASgLMh4uYmFvY29k'
    'ZS52My5Cb2FyZFJlc3VtZVBheWxvYWRIAFIGcmVzdW1lEjUKBW1lcmdlGBAgASgLMh0uYmFvY2'
    '9kZS52My5Cb2FyZE1lcmdlUGF5bG9hZEgAUgVtZXJnZRIyCgRraWxsGBEgASgLMhwuYmFvY29k'
    'ZS52My5Cb2FyZEtpbGxQYXlsb2FkSABSBGtpbGwSNQoFY2xvc2UYEiABKAsyHS5iYW9jb2RlLn'
    'YzLkJvYXJkQ2xvc2VQYXlsb2FkSABSBWNsb3NlQgkKB3BheWxvYWQ=');

@$core.Deprecated('Use memberPresenceDescriptor instead')
const MemberPresence$json = {
  '1': 'MemberPresence',
  '2': [
    {'1': 'board_key', '3': 1, '4': 1, '5': 9, '10': 'boardKey'},
    {'1': 'member_name', '3': 2, '4': 1, '5': 9, '10': 'memberName'},
    {'1': 'session_id', '3': 3, '4': 1, '5': 9, '10': 'sessionId'},
    {
      '1': 'status',
      '3': 4,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.OrchestratorLiveStatus',
      '10': 'status'
    },
    {'1': 'active_tool', '3': 5, '4': 1, '5': 9, '10': 'activeTool'},
    {'1': 'updated_at_ms', '3': 6, '4': 1, '5': 3, '10': 'updatedAtMs'},
  ],
};

/// Descriptor for `MemberPresence`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List memberPresenceDescriptor = $convert.base64Decode(
    'Cg5NZW1iZXJQcmVzZW5jZRIbCglib2FyZF9rZXkYASABKAlSCGJvYXJkS2V5Eh8KC21lbWJlcl'
    '9uYW1lGAIgASgJUgptZW1iZXJOYW1lEh0KCnNlc3Npb25faWQYAyABKAlSCXNlc3Npb25JZBI6'
    'CgZzdGF0dXMYBCABKA4yIi5iYW9jb2RlLnYzLk9yY2hlc3RyYXRvckxpdmVTdGF0dXNSBnN0YX'
    'R1cxIfCgthY3RpdmVfdG9vbBgFIAEoCVIKYWN0aXZlVG9vbBIiCg11cGRhdGVkX2F0X21zGAYg'
    'ASgDUgt1cGRhdGVkQXRNcw==');

@$core.Deprecated('Use boardPresenceBatchDescriptor instead')
const BoardPresenceBatch$json = {
  '1': 'BoardPresenceBatch',
  '2': [
    {'1': 'board_key', '3': 1, '4': 1, '5': 9, '10': 'boardKey'},
    {
      '1': 'members',
      '3': 2,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.MemberPresence',
      '10': 'members'
    },
  ],
};

/// Descriptor for `BoardPresenceBatch`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardPresenceBatchDescriptor = $convert.base64Decode(
    'ChJCb2FyZFByZXNlbmNlQmF0Y2gSGwoJYm9hcmRfa2V5GAEgASgJUghib2FyZEtleRI0CgdtZW'
    '1iZXJzGAIgAygLMhouYmFvY29kZS52My5NZW1iZXJQcmVzZW5jZVIHbWVtYmVycw==');

@$core.Deprecated('Use boardSubscribeRequestDescriptor instead')
const BoardSubscribeRequest$json = {
  '1': 'BoardSubscribeRequest',
  '2': [
    {'1': 'board_key', '3': 1, '4': 1, '5': 9, '10': 'boardKey'},
    {'1': 'known_epoch', '3': 2, '4': 1, '5': 4, '10': 'knownEpoch'},
    {'1': 'since_seq', '3': 3, '4': 1, '5': 4, '10': 'sinceSeq'},
    {'1': 'include_presence', '3': 4, '4': 1, '5': 8, '10': 'includePresence'},
  ],
};

/// Descriptor for `BoardSubscribeRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardSubscribeRequestDescriptor = $convert.base64Decode(
    'ChVCb2FyZFN1YnNjcmliZVJlcXVlc3QSGwoJYm9hcmRfa2V5GAEgASgJUghib2FyZEtleRIfCg'
    'trbm93bl9lcG9jaBgCIAEoBFIKa25vd25FcG9jaBIbCglzaW5jZV9zZXEYAyABKARSCHNpbmNl'
    'U2VxEikKEGluY2x1ZGVfcHJlc2VuY2UYBCABKAhSD2luY2x1ZGVQcmVzZW5jZQ==');

@$core.Deprecated('Use boardDeltaDescriptor instead')
const BoardDelta$json = {
  '1': 'BoardDelta',
  '2': [
    {'1': 'board_key', '3': 1, '4': 1, '5': 9, '10': 'boardKey'},
    {'1': 'epoch', '3': 2, '4': 1, '5': 4, '10': 'epoch'},
    {'1': 'from_seq', '3': 3, '4': 1, '5': 4, '10': 'fromSeq'},
    {'1': 'to_seq', '3': 4, '4': 1, '5': 4, '10': 'toSeq'},
    {
      '1': 'events',
      '3': 5,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.OrchestratorEvent',
      '10': 'events'
    },
    {
      '1': 'presence',
      '3': 6,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.MemberPresence',
      '10': 'presence'
    },
    {'1': 'has_more', '3': 7, '4': 1, '5': 8, '10': 'hasMore'},
  ],
};

/// Descriptor for `BoardDelta`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardDeltaDescriptor = $convert.base64Decode(
    'CgpCb2FyZERlbHRhEhsKCWJvYXJkX2tleRgBIAEoCVIIYm9hcmRLZXkSFAoFZXBvY2gYAiABKA'
    'RSBWVwb2NoEhkKCGZyb21fc2VxGAMgASgEUgdmcm9tU2VxEhUKBnRvX3NlcRgEIAEoBFIFdG9T'
    'ZXESNQoGZXZlbnRzGAUgAygLMh0uYmFvY29kZS52My5PcmNoZXN0cmF0b3JFdmVudFIGZXZlbn'
    'RzEjYKCHByZXNlbmNlGAYgAygLMhouYmFvY29kZS52My5NZW1iZXJQcmVzZW5jZVIIcHJlc2Vu'
    'Y2USGQoIaGFzX21vcmUYByABKAhSB2hhc01vcmU=');

@$core.Deprecated('Use boardPostRequestDescriptor instead')
const BoardPostRequest$json = {
  '1': 'BoardPostRequest',
  '2': [
    {'1': 'board_key', '3': 2, '4': 1, '5': 9, '10': 'boardKey'},
    {'1': 'text', '3': 3, '4': 1, '5': 9, '10': 'text'},
    {'1': 'mentions', '3': 4, '4': 3, '5': 9, '10': 'mentions'},
    {'1': 'is_all', '3': 5, '4': 1, '5': 8, '10': 'isAll'},
  ],
  '9': [
    {'1': 1, '2': 2},
  ],
  '10': ['client_op_id'],
};

/// Descriptor for `BoardPostRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardPostRequestDescriptor = $convert.base64Decode(
    'ChBCb2FyZFBvc3RSZXF1ZXN0EhsKCWJvYXJkX2tleRgCIAEoCVIIYm9hcmRLZXkSEgoEdGV4dB'
    'gDIAEoCVIEdGV4dBIaCghtZW50aW9ucxgEIAMoCVIIbWVudGlvbnMSFQoGaXNfYWxsGAUgASgI'
    'UgVpc0FsbEoECAEQAlIMY2xpZW50X29wX2lk');

@$core.Deprecated('Use boardControlRequestDescriptor instead')
const BoardControlRequest$json = {
  '1': 'BoardControlRequest',
  '2': [
    {'1': 'board_key', '3': 2, '4': 1, '5': 9, '10': 'boardKey'},
    {
      '1': 'action',
      '3': 3,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.BoardControlAction',
      '10': 'action'
    },
    {'1': 'target_member', '3': 4, '4': 1, '5': 9, '10': 'targetMember'},
    {'1': 'model', '3': 5, '4': 1, '5': 9, '10': 'model'},
    {'1': 'effort', '3': 6, '4': 1, '5': 9, '10': 'effort'},
    {'1': 'title', '3': 7, '4': 1, '5': 9, '10': 'title'},
    {'1': 'reason', '3': 8, '4': 1, '5': 9, '10': 'reason'},
  ],
  '9': [
    {'1': 1, '2': 2},
  ],
  '10': ['client_op_id'],
};

/// Descriptor for `BoardControlRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardControlRequestDescriptor = $convert.base64Decode(
    'ChNCb2FyZENvbnRyb2xSZXF1ZXN0EhsKCWJvYXJkX2tleRgCIAEoCVIIYm9hcmRLZXkSNgoGYW'
    'N0aW9uGAMgASgOMh4uYmFvY29kZS52My5Cb2FyZENvbnRyb2xBY3Rpb25SBmFjdGlvbhIjCg10'
    'YXJnZXRfbWVtYmVyGAQgASgJUgx0YXJnZXRNZW1iZXISFAoFbW9kZWwYBSABKAlSBW1vZGVsEh'
    'YKBmVmZm9ydBgGIAEoCVIGZWZmb3J0EhQKBXRpdGxlGAcgASgJUgV0aXRsZRIWCgZyZWFzb24Y'
    'CCABKAlSBnJlYXNvbkoECAEQAlIMY2xpZW50X29wX2lk');

@$core.Deprecated('Use boardControlResponseDescriptor instead')
const BoardControlResponse$json = {
  '1': 'BoardControlResponse',
  '2': [
    {'1': 'client_op_id', '3': 1, '4': 1, '5': 12, '10': 'clientOpId'},
    {'1': 'ok', '3': 2, '4': 1, '5': 8, '10': 'ok'},
    {'1': 'deduplicated', '3': 3, '4': 1, '5': 8, '10': 'deduplicated'},
    {'1': 'appended_seq', '3': 4, '4': 1, '5': 4, '10': 'appendedSeq'},
    {
      '1': 'error',
      '3': 5,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ProtocolError',
      '10': 'error'
    },
  ],
};

/// Descriptor for `BoardControlResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List boardControlResponseDescriptor = $convert.base64Decode(
    'ChRCb2FyZENvbnRyb2xSZXNwb25zZRIgCgxjbGllbnRfb3BfaWQYASABKAxSCmNsaWVudE9wSW'
    'QSDgoCb2sYAiABKAhSAm9rEiIKDGRlZHVwbGljYXRlZBgDIAEoCFIMZGVkdXBsaWNhdGVkEiEK'
    'DGFwcGVuZGVkX3NlcRgEIAEoBFILYXBwZW5kZWRTZXESLwoFZXJyb3IYBSABKAsyGS5iYW9jb2'
    'RlLnYzLlByb3RvY29sRXJyb3JSBWVycm9y');
