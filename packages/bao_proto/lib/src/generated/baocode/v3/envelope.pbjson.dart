// This is a generated file - do not edit.
//
// Generated from baocode/v3/envelope.proto.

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

@$core.Deprecated('Use streamKindDescriptor instead')
const StreamKind$json = {
  '1': 'StreamKind',
  '2': [
    {'1': 'STREAM_KIND_UNSPECIFIED', '2': 0},
    {'1': 'STREAM_KIND_CONTROL', '2': 1},
    {'1': 'STREAM_KIND_PUSH', '2': 2},
    {'1': 'STREAM_KIND_RPC', '2': 3},
    {'1': 'STREAM_KIND_BLOB', '2': 4},
    {'1': 'STREAM_KIND_RAW_TUNNEL', '2': 5},
    {'1': 'STREAM_KIND_MEDIA', '2': 6},
  ],
};

/// Descriptor for `StreamKind`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List streamKindDescriptor = $convert.base64Decode(
    'CgpTdHJlYW1LaW5kEhsKF1NUUkVBTV9LSU5EX1VOU1BFQ0lGSUVEEAASFwoTU1RSRUFNX0tJTk'
    'RfQ09OVFJPTBABEhQKEFNUUkVBTV9LSU5EX1BVU0gQAhITCg9TVFJFQU1fS0lORF9SUEMQAxIU'
    'ChBTVFJFQU1fS0lORF9CTE9CEAQSGgoWU1RSRUFNX0tJTkRfUkFXX1RVTk5FTBAFEhUKEVNUUk'
    'VBTV9LSU5EX01FRElBEAY=');

@$core.Deprecated('Use quicPriorityDescriptor instead')
const QuicPriority$json = {
  '1': 'QuicPriority',
  '2': [
    {'1': 'QUIC_PRIORITY_UNSPECIFIED', '2': 0},
    {'1': 'QUIC_PRIORITY_LOW', '2': 1},
    {'1': 'QUIC_PRIORITY_NORMAL', '2': 2},
    {'1': 'QUIC_PRIORITY_HIGH', '2': 3},
    {'1': 'QUIC_PRIORITY_CRITICAL', '2': 4},
  ],
};

/// Descriptor for `QuicPriority`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List quicPriorityDescriptor = $convert.base64Decode(
    'CgxRdWljUHJpb3JpdHkSHQoZUVVJQ19QUklPUklUWV9VTlNQRUNJRklFRBAAEhUKEVFVSUNfUF'
    'JJT1JJVFlfTE9XEAESGAoUUVVJQ19QUklPUklUWV9OT1JNQUwQAhIWChJRVUlDX1BSSU9SSVRZ'
    'X0hJR0gQAxIaChZRVUlDX1BSSU9SSVRZX0NSSVRJQ0FMEAQ=');

@$core.Deprecated('Use compressionCodecDescriptor instead')
const CompressionCodec$json = {
  '1': 'CompressionCodec',
  '2': [
    {'1': 'COMPRESSION_CODEC_RAW', '2': 0},
    {'1': 'COMPRESSION_CODEC_ZSTD', '2': 1},
    {'1': 'COMPRESSION_CODEC_ZSTD_DICT', '2': 2},
    {'1': 'COMPRESSION_CODEC_RESERVED', '2': 3},
  ],
};

/// Descriptor for `CompressionCodec`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List compressionCodecDescriptor = $convert.base64Decode(
    'ChBDb21wcmVzc2lvbkNvZGVjEhkKFUNPTVBSRVNTSU9OX0NPREVDX1JBVxAAEhoKFkNPTVBSRV'
    'NTSU9OX0NPREVDX1pTVEQQARIfChtDT01QUkVTU0lPTl9DT0RFQ19aU1REX0RJQ1QQAhIeChpD'
    'T01QUkVTU0lPTl9DT0RFQ19SRVNFUlZFRBAD');

@$core.Deprecated('Use frameFlagBitsDescriptor instead')
const FrameFlagBits$json = {
  '1': 'FrameFlagBits',
  '2': [
    {'1': 'FRAME_FLAG_NONE', '2': 0},
    {'1': 'FRAME_FLAG_CODEC_MASK', '2': 3},
    {'1': 'FRAME_FLAG_RAW_PAYLOAD', '2': 4},
    {'1': 'FRAME_FLAG_IDEMPOTENT', '2': 8},
    {'1': 'FRAME_FLAG_END_OF_STREAM', '2': 16},
    {'1': 'FRAME_FLAG_MICRO_CONTROL', '2': 32},
  ],
};

/// Descriptor for `FrameFlagBits`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List frameFlagBitsDescriptor = $convert.base64Decode(
    'Cg1GcmFtZUZsYWdCaXRzEhMKD0ZSQU1FX0ZMQUdfTk9ORRAAEhkKFUZSQU1FX0ZMQUdfQ09ERU'
    'NfTUFTSxADEhoKFkZSQU1FX0ZMQUdfUkFXX1BBWUxPQUQQBBIZChVGUkFNRV9GTEFHX0lERU1Q'
    'T1RFTlQQCBIcChhGUkFNRV9GTEFHX0VORF9PRl9TVFJFQU0QEBIcChhGUkFNRV9GTEFHX01JQ1'
    'JPX0NPTlRST0wQIA==');

@$core.Deprecated('Use dictionaryIdDescriptor instead')
const DictionaryId$json = {
  '1': 'DictionaryId',
  '2': [
    {'1': 'DICTIONARY_ID_NONE', '2': 0},
    {'1': 'DICTIONARY_ID_V1', '2': 1},
  ],
};

/// Descriptor for `DictionaryId`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List dictionaryIdDescriptor = $convert.base64Decode(
    'CgxEaWN0aW9uYXJ5SWQSFgoSRElDVElPTkFSWV9JRF9OT05FEAASFAoQRElDVElPTkFSWV9JRF'
    '9WMRAB');

@$core.Deprecated('Use syncStreamScopeDescriptor instead')
const SyncStreamScope$json = {
  '1': 'SyncStreamScope',
  '2': [
    {'1': 'SYNC_STREAM_SCOPE_UNSPECIFIED', '2': 0},
    {'1': 'SYNC_STREAM_SCOPE_SESSION', '2': 1},
    {'1': 'SYNC_STREAM_SCOPE_GROUP', '2': 2},
    {'1': 'SYNC_STREAM_SCOPE_BOARD', '2': 3},
  ],
};

/// Descriptor for `SyncStreamScope`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List syncStreamScopeDescriptor = $convert.base64Decode(
    'Cg9TeW5jU3RyZWFtU2NvcGUSIQodU1lOQ19TVFJFQU1fU0NPUEVfVU5TUEVDSUZJRUQQABIdCh'
    'lTWU5DX1NUUkVBTV9TQ09QRV9TRVNTSU9OEAESGwoXU1lOQ19TVFJFQU1fU0NPUEVfR1JPVVAQ'
    'AhIbChdTWU5DX1NUUkVBTV9TQ09QRV9CT0FSRBAD');

@$core.Deprecated('Use errorCodeDescriptor instead')
const ErrorCode$json = {
  '1': 'ErrorCode',
  '2': [
    {'1': 'ERROR_CODE_UNSPECIFIED', '2': 0},
    {'1': 'ERROR_CODE_UNPAIRED', '2': 1},
    {'1': 'ERROR_CODE_BAD_TOKEN', '2': 2},
    {'1': 'ERROR_CODE_NOT_PAIRING', '2': 3},
    {'1': 'ERROR_CODE_BUSY', '2': 4},
    {'1': 'ERROR_CODE_REJECTED', '2': 5},
    {'1': 'ERROR_CODE_PERMISSION_REQUIRED', '2': 6},
    {'1': 'ERROR_CODE_REVOKED', '2': 7},
    {'1': 'ERROR_CODE_AUTH_TIMEOUT', '2': 8},
    {'1': 'ERROR_CODE_CONFLICT_HOLD', '2': 9},
    {'1': 'ERROR_CODE_UNKNOWN_METHOD', '2': 20},
    {'1': 'ERROR_CODE_UNSUPPORTED', '2': 21},
    {'1': 'ERROR_CODE_INVALID_ARGUMENT', '2': 22},
    {'1': 'ERROR_CODE_NOT_FOUND', '2': 23},
    {'1': 'ERROR_CODE_ALREADY_EXISTS', '2': 24},
    {'1': 'ERROR_CODE_CANCELLED', '2': 25},
    {'1': 'ERROR_CODE_DEADLINE_EXCEEDED', '2': 26},
    {'1': 'ERROR_CODE_FRAME_TOO_LARGE', '2': 27},
    {'1': 'ERROR_CODE_UNSUPPORTED_CODEC', '2': 28},
    {'1': 'ERROR_CODE_UNKNOWN_DICT_ID', '2': 29},
    {'1': 'ERROR_CODE_BACKPRESSURE', '2': 30},
    {'1': 'ERROR_CODE_RATE_LIMITED', '2': 31},
    {'1': 'ERROR_CODE_INTERNAL', '2': 32},
    {'1': 'ERROR_CODE_EPOCH_MISMATCH', '2': 50},
    {'1': 'ERROR_CODE_CURSOR_EXPIRED', '2': 51},
    {'1': 'ERROR_CODE_CHUNK_HASH_MISMATCH', '2': 52},
    {'1': 'ERROR_CODE_ALREADY_RESOLVED', '2': 53},
    {'1': 'ERROR_CODE_REVISION_CONFLICT', '2': 54},
    {'1': 'ERROR_CODE_IDEMPOTENCY_CONFLICT', '2': 55},
    {'1': 'ERROR_CODE_BLOB_NOT_FOUND', '2': 70},
    {'1': 'ERROR_CODE_BLOB_HASH_MISMATCH', '2': 71},
    {'1': 'ERROR_CODE_BLOB_OFFSET_MISMATCH', '2': 72},
    {'1': 'ERROR_CODE_BLOB_TOO_LARGE', '2': 73},
    {'1': 'ERROR_CODE_BLOB_QUOTA_EXCEEDED', '2': 74},
    {'1': 'ERROR_CODE_PATCH_FAILED', '2': 75},
    {'1': 'ERROR_CODE_UNREACHABLE', '2': 90},
    {'1': 'ERROR_CODE_SERVER_VERSION_MISMATCH', '2': 91},
    {'1': 'ERROR_CODE_SERVER_START_FAILED', '2': 92},
    {'1': 'ERROR_CODE_OFFLINE_BUNDLE_MISSING', '2': 93},
    {'1': 'ERROR_CODE_HOP_LIMIT_EXCEEDED', '2': 94},
    {'1': 'ERROR_CODE_HOST_SLEEPING', '2': 95},
    {'1': 'ERROR_CODE_SESSION_GONE', '2': 96},
  ],
};

/// Descriptor for `ErrorCode`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List errorCodeDescriptor = $convert.base64Decode(
    'CglFcnJvckNvZGUSGgoWRVJST1JfQ09ERV9VTlNQRUNJRklFRBAAEhcKE0VSUk9SX0NPREVfVU'
    '5QQUlSRUQQARIYChRFUlJPUl9DT0RFX0JBRF9UT0tFThACEhoKFkVSUk9SX0NPREVfTk9UX1BB'
    'SVJJTkcQAxITCg9FUlJPUl9DT0RFX0JVU1kQBBIXChNFUlJPUl9DT0RFX1JFSkVDVEVEEAUSIg'
    'oeRVJST1JfQ09ERV9QRVJNSVNTSU9OX1JFUVVJUkVEEAYSFgoSRVJST1JfQ09ERV9SRVZPS0VE'
    'EAcSGwoXRVJST1JfQ09ERV9BVVRIX1RJTUVPVVQQCBIcChhFUlJPUl9DT0RFX0NPTkZMSUNUX0'
    'hPTEQQCRIdChlFUlJPUl9DT0RFX1VOS05PV05fTUVUSE9EEBQSGgoWRVJST1JfQ09ERV9VTlNV'
    'UFBPUlRFRBAVEh8KG0VSUk9SX0NPREVfSU5WQUxJRF9BUkdVTUVOVBAWEhgKFEVSUk9SX0NPRE'
    'VfTk9UX0ZPVU5EEBcSHQoZRVJST1JfQ09ERV9BTFJFQURZX0VYSVNUUxAYEhgKFEVSUk9SX0NP'
    'REVfQ0FOQ0VMTEVEEBkSIAocRVJST1JfQ09ERV9ERUFETElORV9FWENFRURFRBAaEh4KGkVSUk'
    '9SX0NPREVfRlJBTUVfVE9PX0xBUkdFEBsSIAocRVJST1JfQ09ERV9VTlNVUFBPUlRFRF9DT0RF'
    'QxAcEh4KGkVSUk9SX0NPREVfVU5LTk9XTl9ESUNUX0lEEB0SGwoXRVJST1JfQ09ERV9CQUNLUF'
    'JFU1NVUkUQHhIbChdFUlJPUl9DT0RFX1JBVEVfTElNSVRFRBAfEhcKE0VSUk9SX0NPREVfSU5U'
    'RVJOQUwQIBIdChlFUlJPUl9DT0RFX0VQT0NIX01JU01BVENIEDISHQoZRVJST1JfQ09ERV9DVV'
    'JTT1JfRVhQSVJFRBAzEiIKHkVSUk9SX0NPREVfQ0hVTktfSEFTSF9NSVNNQVRDSBA0Eh8KG0VS'
    'Uk9SX0NPREVfQUxSRUFEWV9SRVNPTFZFRBA1EiAKHEVSUk9SX0NPREVfUkVWSVNJT05fQ09ORk'
    'xJQ1QQNhIjCh9FUlJPUl9DT0RFX0lERU1QT1RFTkNZX0NPTkZMSUNUEDcSHQoZRVJST1JfQ09E'
    'RV9CTE9CX05PVF9GT1VORBBGEiEKHUVSUk9SX0NPREVfQkxPQl9IQVNIX01JU01BVENIEEcSIw'
    'ofRVJST1JfQ09ERV9CTE9CX09GRlNFVF9NSVNNQVRDSBBIEh0KGUVSUk9SX0NPREVfQkxPQl9U'
    'T09fTEFSR0UQSRIiCh5FUlJPUl9DT0RFX0JMT0JfUVVPVEFfRVhDRUVERUQQShIbChdFUlJPUl'
    '9DT0RFX1BBVENIX0ZBSUxFRBBLEhoKFkVSUk9SX0NPREVfVU5SRUFDSEFCTEUQWhImCiJFUlJP'
    'Ul9DT0RFX1NFUlZFUl9WRVJTSU9OX01JU01BVENIEFsSIgoeRVJST1JfQ09ERV9TRVJWRVJfU1'
    'RBUlRfRkFJTEVEEFwSJQohRVJST1JfQ09ERV9PRkZMSU5FX0JVTkRMRV9NSVNTSU5HEF0SIQod'
    'RVJST1JfQ09ERV9IT1BfTElNSVRfRVhDRUVERUQQXhIcChhFUlJPUl9DT0RFX0hPU1RfU0xFRV'
    'BJTkcQXxIbChdFUlJPUl9DT0RFX1NFU1NJT05fR09ORRBg');

@$core.Deprecated('Use protocolErrorDescriptor instead')
const ProtocolError$json = {
  '1': 'ProtocolError',
  '2': [
    {
      '1': 'code',
      '3': 1,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.ErrorCode',
      '10': 'code'
    },
    {'1': 'message', '3': 2, '4': 1, '5': 9, '10': 'message'},
    {
      '1': 'details',
      '3': 3,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.ProtocolError.DetailsEntry',
      '10': 'details'
    },
    {'1': 'retryable', '3': 4, '4': 1, '5': 8, '10': 'retryable'},
    {'1': 'retry_after_ms', '3': 5, '4': 1, '5': 13, '10': 'retryAfterMs'},
    {
      '1': 'required_capability',
      '3': 6,
      '4': 1,
      '5': 9,
      '10': 'requiredCapability'
    },
  ],
  '3': [ProtocolError_DetailsEntry$json],
};

@$core.Deprecated('Use protocolErrorDescriptor instead')
const ProtocolError_DetailsEntry$json = {
  '1': 'DetailsEntry',
  '2': [
    {'1': 'key', '3': 1, '4': 1, '5': 9, '10': 'key'},
    {'1': 'value', '3': 2, '4': 1, '5': 9, '10': 'value'},
  ],
  '7': {'7': true},
};

/// Descriptor for `ProtocolError`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List protocolErrorDescriptor = $convert.base64Decode(
    'Cg1Qcm90b2NvbEVycm9yEikKBGNvZGUYASABKA4yFS5iYW9jb2RlLnYzLkVycm9yQ29kZVIEY2'
    '9kZRIYCgdtZXNzYWdlGAIgASgJUgdtZXNzYWdlEkAKB2RldGFpbHMYAyADKAsyJi5iYW9jb2Rl'
    'LnYzLlByb3RvY29sRXJyb3IuRGV0YWlsc0VudHJ5UgdkZXRhaWxzEhwKCXJldHJ5YWJsZRgEIA'
    'EoCFIJcmV0cnlhYmxlEiQKDnJldHJ5X2FmdGVyX21zGAUgASgNUgxyZXRyeUFmdGVyTXMSLwoT'
    'cmVxdWlyZWRfY2FwYWJpbGl0eRgGIAEoCVIScmVxdWlyZWRDYXBhYmlsaXR5GjoKDERldGFpbH'
    'NFbnRyeRIQCgNrZXkYASABKAlSA2tleRIUCgV2YWx1ZRgCIAEoCVIFdmFsdWU6AjgB');

@$core.Deprecated('Use pingDescriptor instead')
const Ping$json = {
  '1': 'Ping',
  '2': [
    {'1': 'monotonic_us', '3': 1, '4': 1, '5': 4, '10': 'monotonicUs'},
    {'1': 'seq', '3': 2, '4': 1, '5': 13, '10': 'seq'},
  ],
};

/// Descriptor for `Ping`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List pingDescriptor = $convert.base64Decode(
    'CgRQaW5nEiEKDG1vbm90b25pY191cxgBIAEoBFILbW9ub3RvbmljVXMSEAoDc2VxGAIgASgNUg'
    'NzZXE=');

@$core.Deprecated('Use pongDescriptor instead')
const Pong$json = {
  '1': 'Pong',
  '2': [
    {'1': 'echo_monotonic_us', '3': 1, '4': 1, '5': 4, '10': 'echoMonotonicUs'},
    {'1': 'seq', '3': 2, '4': 1, '5': 13, '10': 'seq'},
    {'1': 'server_delay_us', '3': 3, '4': 1, '5': 13, '10': 'serverDelayUs'},
  ],
};

/// Descriptor for `Pong`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List pongDescriptor = $convert.base64Decode(
    'CgRQb25nEioKEWVjaG9fbW9ub3RvbmljX3VzGAEgASgEUg9lY2hvTW9ub3RvbmljVXMSEAoDc2'
    'VxGAIgASgNUgNzZXESJgoPc2VydmVyX2RlbGF5X3VzGAMgASgNUg1zZXJ2ZXJEZWxheVVz');

@$core.Deprecated('Use cancelDescriptor instead')
const Cancel$json = {
  '1': 'Cancel',
  '2': [
    {'1': 'target_request_id', '3': 1, '4': 1, '5': 4, '10': 'targetRequestId'},
    {
      '1': 'target_subscription_id',
      '3': 2,
      '4': 1,
      '5': 4,
      '10': 'targetSubscriptionId'
    },
    {'1': 'reason', '3': 3, '4': 1, '5': 9, '10': 'reason'},
  ],
};

/// Descriptor for `Cancel`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List cancelDescriptor = $convert.base64Decode(
    'CgZDYW5jZWwSKgoRdGFyZ2V0X3JlcXVlc3RfaWQYASABKARSD3RhcmdldFJlcXVlc3RJZBI0Ch'
    'Z0YXJnZXRfc3Vic2NyaXB0aW9uX2lkGAIgASgEUhR0YXJnZXRTdWJzY3JpcHRpb25JZBIWCgZy'
    'ZWFzb24YAyABKAlSBnJlYXNvbg==');

@$core.Deprecated('Use ackDescriptor instead')
const Ack$json = {
  '1': 'Ack',
  '2': [
    {'1': 'subscription_id', '3': 1, '4': 1, '5': 4, '10': 'subscriptionId'},
    {'1': 'acked_seq', '3': 2, '4': 1, '5': 4, '10': 'ackedSeq'},
    {'1': 'credit_frames', '3': 3, '4': 1, '5': 13, '10': 'creditFrames'},
    {'1': 'credit_bytes', '3': 4, '4': 1, '5': 4, '10': 'creditBytes'},
    {'1': 'rtt_ms', '3': 5, '4': 1, '5': 13, '10': 'rttMs'},
  ],
};

/// Descriptor for `Ack`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List ackDescriptor = $convert.base64Decode(
    'CgNBY2sSJwoPc3Vic2NyaXB0aW9uX2lkGAEgASgEUg5zdWJzY3JpcHRpb25JZBIbCglhY2tlZF'
    '9zZXEYAiABKARSCGFja2VkU2VxEiMKDWNyZWRpdF9mcmFtZXMYAyABKA1SDGNyZWRpdEZyYW1l'
    'cxIhCgxjcmVkaXRfYnl0ZXMYBCABKARSC2NyZWRpdEJ5dGVzEhUKBnJ0dF9tcxgFIAEoDVIFcn'
    'R0TXM=');

@$core.Deprecated('Use frameEnvelopeDescriptor instead')
const FrameEnvelope$json = {
  '1': 'FrameEnvelope',
  '2': [
    {'1': 'request_id', '3': 1, '4': 1, '5': 4, '10': 'requestId'},
    {'1': 'reply_to', '3': 2, '4': 1, '5': 4, '10': 'replyTo'},
    {'1': 'subscription_id', '3': 3, '4': 1, '5': 4, '10': 'subscriptionId'},
    {'1': 'method', '3': 4, '4': 1, '5': 9, '10': 'method'},
    {'1': 'idempotent', '3': 5, '4': 1, '5': 8, '10': 'idempotent'},
    {'1': 'client_op_id', '3': 6, '4': 1, '5': 12, '10': 'clientOpId'},
    {'1': 'timestamp_ms', '3': 7, '4': 1, '5': 3, '10': 'timestampMs'},
    {'1': 'end_of_stream', '3': 8, '4': 1, '5': 8, '10': 'endOfStream'},
    {
      '1': 'ping',
      '3': 16,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.Ping',
      '9': 0,
      '10': 'ping'
    },
    {
      '1': 'pong',
      '3': 17,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.Pong',
      '9': 0,
      '10': 'pong'
    },
    {
      '1': 'cancel',
      '3': 18,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.Cancel',
      '9': 0,
      '10': 'cancel'
    },
    {
      '1': 'ack',
      '3': 19,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.Ack',
      '9': 0,
      '10': 'ack'
    },
    {
      '1': 'error',
      '3': 20,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ProtocolError',
      '9': 0,
      '10': 'error'
    },
    {
      '1': 'payload_bytes',
      '3': 21,
      '4': 1,
      '5': 12,
      '9': 0,
      '10': 'payloadBytes'
    },
    {'1': 'trace_id', '3': 30, '4': 1, '5': 9, '10': 'traceId'},
  ],
  '8': [
    {'1': 'body'},
  ],
};

/// Descriptor for `FrameEnvelope`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List frameEnvelopeDescriptor = $convert.base64Decode(
    'Cg1GcmFtZUVudmVsb3BlEh0KCnJlcXVlc3RfaWQYASABKARSCXJlcXVlc3RJZBIZCghyZXBseV'
    '90bxgCIAEoBFIHcmVwbHlUbxInCg9zdWJzY3JpcHRpb25faWQYAyABKARSDnN1YnNjcmlwdGlv'
    'bklkEhYKBm1ldGhvZBgEIAEoCVIGbWV0aG9kEh4KCmlkZW1wb3RlbnQYBSABKAhSCmlkZW1wb3'
    'RlbnQSIAoMY2xpZW50X29wX2lkGAYgASgMUgpjbGllbnRPcElkEiEKDHRpbWVzdGFtcF9tcxgH'
    'IAEoA1ILdGltZXN0YW1wTXMSIgoNZW5kX29mX3N0cmVhbRgIIAEoCFILZW5kT2ZTdHJlYW0SJg'
    'oEcGluZxgQIAEoCzIQLmJhb2NvZGUudjMuUGluZ0gAUgRwaW5nEiYKBHBvbmcYESABKAsyEC5i'
    'YW9jb2RlLnYzLlBvbmdIAFIEcG9uZxIsCgZjYW5jZWwYEiABKAsyEi5iYW9jb2RlLnYzLkNhbm'
    'NlbEgAUgZjYW5jZWwSIwoDYWNrGBMgASgLMg8uYmFvY29kZS52My5BY2tIAFIDYWNrEjEKBWVy'
    'cm9yGBQgASgLMhkuYmFvY29kZS52My5Qcm90b2NvbEVycm9ySABSBWVycm9yEiUKDXBheWxvYW'
    'RfYnl0ZXMYFSABKAxIAFIMcGF5bG9hZEJ5dGVzEhkKCHRyYWNlX2lkGB4gASgJUgd0cmFjZUlk'
    'QgYKBGJvZHk=');

@$core.Deprecated('Use frameStatsDescriptor instead')
const FrameStats$json = {
  '1': 'FrameStats',
  '2': [
    {
      '1': 'stream_kind',
      '3': 1,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.StreamKind',
      '10': 'streamKind'
    },
    {
      '1': 'codec',
      '3': 2,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.CompressionCodec',
      '10': 'codec'
    },
    {
      '1': 'dict_id',
      '3': 3,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.DictionaryId',
      '10': 'dictId'
    },
    {
      '1': 'uncompressed_bytes',
      '3': 4,
      '4': 1,
      '5': 4,
      '10': 'uncompressedBytes'
    },
    {'1': 'wire_bytes', '3': 5, '4': 1, '5': 4, '10': 'wireBytes'},
    {'1': 'encode_us', '3': 6, '4': 1, '5': 13, '10': 'encodeUs'},
    {'1': 'decode_us', '3': 7, '4': 1, '5': 13, '10': 'decodeUs'},
  ],
};

/// Descriptor for `FrameStats`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List frameStatsDescriptor = $convert.base64Decode(
    'CgpGcmFtZVN0YXRzEjcKC3N0cmVhbV9raW5kGAEgASgOMhYuYmFvY29kZS52My5TdHJlYW1LaW'
    '5kUgpzdHJlYW1LaW5kEjIKBWNvZGVjGAIgASgOMhwuYmFvY29kZS52My5Db21wcmVzc2lvbkNv'
    'ZGVjUgVjb2RlYxIxCgdkaWN0X2lkGAMgASgOMhguYmFvY29kZS52My5EaWN0aW9uYXJ5SWRSBm'
    'RpY3RJZBItChJ1bmNvbXByZXNzZWRfYnl0ZXMYBCABKARSEXVuY29tcHJlc3NlZEJ5dGVzEh0K'
    'CndpcmVfYnl0ZXMYBSABKARSCXdpcmVCeXRlcxIbCgllbmNvZGVfdXMYBiABKA1SCGVuY29kZV'
    'VzEhsKCWRlY29kZV91cxgHIAEoDVIIZGVjb2RlVXM=');
