// This is a generated file - do not edit.
//
// Generated from baocode/v3/remote_broker.proto.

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

@$core.Deprecated('Use serverCacheTierDescriptor instead')
const ServerCacheTier$json = {
  '1': 'ServerCacheTier',
  '2': [
    {'1': 'SERVER_CACHE_TIER_UNSPECIFIED', '2': 0},
    {'1': 'SERVER_CACHE_TIER_CACHE_HIT', '2': 1},
    {'1': 'SERVER_CACHE_TIER_LOCAL_HARDLINK', '2': 2},
    {'1': 'SERVER_CACHE_TIER_NEED_UPLOAD', '2': 3},
  ],
};

/// Descriptor for `ServerCacheTier`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List serverCacheTierDescriptor = $convert.base64Decode(
    'Cg9TZXJ2ZXJDYWNoZVRpZXISIQodU0VSVkVSX0NBQ0hFX1RJRVJfVU5TUEVDSUZJRUQQABIfCh'
    'tTRVJWRVJfQ0FDSEVfVElFUl9DQUNIRV9ISVQQARIkCiBTRVJWRVJfQ0FDSEVfVElFUl9MT0NB'
    'TF9IQVJETElOSxACEiEKHVNFUlZFUl9DQUNIRV9USUVSX05FRURfVVBMT0FEEAM=');

@$core.Deprecated('Use procFdTagDescriptor instead')
const ProcFdTag$json = {
  '1': 'ProcFdTag',
  '2': [
    {'1': 'PROC_FD_TAG_UNSPECIFIED', '2': 0},
    {'1': 'PROC_FD_TAG_STDOUT', '2': 1},
    {'1': 'PROC_FD_TAG_STDERR', '2': 2},
    {'1': 'PROC_FD_TAG_STDIN', '2': 3},
    {'1': 'PROC_FD_TAG_EXIT', '2': 4},
  ],
};

/// Descriptor for `ProcFdTag`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List procFdTagDescriptor = $convert.base64Decode(
    'CglQcm9jRmRUYWcSGwoXUFJPQ19GRF9UQUdfVU5TUEVDSUZJRUQQABIWChJQUk9DX0ZEX1RBR1'
    '9TVERPVVQQARIWChJQUk9DX0ZEX1RBR19TVERFUlIQAhIVChFQUk9DX0ZEX1RBR19TVERJThAD'
    'EhQKEFBST0NfRkRfVEFHX0VYSVQQBA==');

@$core.Deprecated('Use ptyFrameTagDescriptor instead')
const PtyFrameTag$json = {
  '1': 'PtyFrameTag',
  '2': [
    {'1': 'PTY_FRAME_TAG_UNSPECIFIED', '2': 0},
    {'1': 'PTY_FRAME_TAG_DATA', '2': 1},
    {'1': 'PTY_FRAME_TAG_RESIZE', '2': 2},
    {'1': 'PTY_FRAME_TAG_SIGNAL', '2': 3},
    {'1': 'PTY_FRAME_TAG_EXIT', '2': 4},
  ],
};

/// Descriptor for `PtyFrameTag`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List ptyFrameTagDescriptor = $convert.base64Decode(
    'CgtQdHlGcmFtZVRhZxIdChlQVFlfRlJBTUVfVEFHX1VOU1BFQ0lGSUVEEAASFgoSUFRZX0ZSQU'
    '1FX1RBR19EQVRBEAESGAoUUFRZX0ZSQU1FX1RBR19SRVNJWkUQAhIYChRQVFlfRlJBTUVfVEFH'
    'X1NJR05BTBADEhYKElBUWV9GUkFNRV9UQUdfRVhJVBAE');

@$core.Deprecated('Use remoteOpenSessionRequestDescriptor instead')
const RemoteOpenSessionRequest$json = {
  '1': 'RemoteOpenSessionRequest',
  '2': [
    {'1': 'server_version', '3': 1, '4': 1, '5': 9, '10': 'serverVersion'},
    {'1': 'platform', '3': 2, '4': 1, '5': 9, '10': 'platform'},
    {'1': 'expected_sha256', '3': 3, '4': 1, '5': 12, '10': 'expectedSha256'},
    {'1': 'session_id', '3': 4, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'resume', '3': 5, '4': 1, '5': 8, '10': 'resume'},
    {'1': 'prefer_raw_mux', '3': 6, '4': 1, '5': 8, '10': 'preferRawMux'},
    {'1': 'offline_mode', '3': 7, '4': 1, '5': 8, '10': 'offlineMode'},
    {'1': 'project_root', '3': 8, '4': 1, '5': 9, '10': 'projectRoot'},
  ],
  '9': [
    {'1': 9, '2': 10},
  ],
  '10': ['client_op_id'],
};

/// Descriptor for `RemoteOpenSessionRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List remoteOpenSessionRequestDescriptor = $convert.base64Decode(
    'ChhSZW1vdGVPcGVuU2Vzc2lvblJlcXVlc3QSJQoOc2VydmVyX3ZlcnNpb24YASABKAlSDXNlcn'
    'ZlclZlcnNpb24SGgoIcGxhdGZvcm0YAiABKAlSCHBsYXRmb3JtEicKD2V4cGVjdGVkX3NoYTI1'
    'NhgDIAEoDFIOZXhwZWN0ZWRTaGEyNTYSHQoKc2Vzc2lvbl9pZBgEIAEoCVIJc2Vzc2lvbklkEh'
    'YKBnJlc3VtZRgFIAEoCFIGcmVzdW1lEiQKDnByZWZlcl9yYXdfbXV4GAYgASgIUgxwcmVmZXJS'
    'YXdNdXgSIQoMb2ZmbGluZV9tb2RlGAcgASgIUgtvZmZsaW5lTW9kZRIhCgxwcm9qZWN0X3Jvb3'
    'QYCCABKAlSC3Byb2plY3RSb290SgQICRAKUgxjbGllbnRfb3BfaWQ=');

@$core.Deprecated('Use remoteHelloDescriptor instead')
const RemoteHello$json = {
  '1': 'RemoteHello',
  '2': [
    {'1': 'server_version', '3': 1, '4': 1, '5': 9, '10': 'serverVersion'},
    {
      '1': 'rpc_protocol_version',
      '3': 2,
      '4': 1,
      '5': 13,
      '10': 'rpcProtocolVersion'
    },
    {'1': 'platform', '3': 3, '4': 1, '5': 9, '10': 'platform'},
    {'1': 'home_dir', '3': 4, '4': 1, '5': 9, '10': 'homeDir'},
    {'1': 'os_version', '3': 5, '4': 1, '5': 9, '10': 'osVersion'},
    {'1': 'session_id', '3': 6, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'resumed', '3': 7, '4': 1, '5': 8, '10': 'resumed'},
    {'1': 'caps', '3': 8, '4': 3, '5': 9, '10': 'caps'},
    {'1': 'raw_mux_active', '3': 9, '4': 1, '5': 8, '10': 'rawMuxActive'},
  ],
};

/// Descriptor for `RemoteHello`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List remoteHelloDescriptor = $convert.base64Decode(
    'CgtSZW1vdGVIZWxsbxIlCg5zZXJ2ZXJfdmVyc2lvbhgBIAEoCVINc2VydmVyVmVyc2lvbhIwCh'
    'RycGNfcHJvdG9jb2xfdmVyc2lvbhgCIAEoDVIScnBjUHJvdG9jb2xWZXJzaW9uEhoKCHBsYXRm'
    'b3JtGAMgASgJUghwbGF0Zm9ybRIZCghob21lX2RpchgEIAEoCVIHaG9tZURpchIdCgpvc192ZX'
    'JzaW9uGAUgASgJUglvc1ZlcnNpb24SHQoKc2Vzc2lvbl9pZBgGIAEoCVIJc2Vzc2lvbklkEhgK'
    'B3Jlc3VtZWQYByABKAhSB3Jlc3VtZWQSEgoEY2FwcxgIIAMoCVIEY2FwcxIkCg5yYXdfbXV4X2'
    'FjdGl2ZRgJIAEoCFIMcmF3TXV4QWN0aXZl');

@$core.Deprecated('Use remoteOpenSessionResponseDescriptor instead')
const RemoteOpenSessionResponse$json = {
  '1': 'RemoteOpenSessionResponse',
  '2': [
    {'1': 'ready', '3': 1, '4': 1, '5': 8, '10': 'ready'},
    {
      '1': 'cache_tier',
      '3': 2,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.ServerCacheTier',
      '10': 'cacheTier'
    },
    {
      '1': 'hello',
      '3': 3,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.RemoteHello',
      '10': 'hello'
    },
    {'1': 'host_platform', '3': 4, '4': 1, '5': 9, '10': 'hostPlatform'},
    {'1': 'partial_offset', '3': 5, '4': 1, '5': 4, '10': 'partialOffset'},
    {
      '1': 'existing_versions',
      '3': 6,
      '4': 3,
      '5': 9,
      '10': 'existingVersions'
    },
    {
      '1': 'existing_version_sha256',
      '3': 7,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.RemoteOpenSessionResponse.ExistingVersionSha256Entry',
      '10': 'existingVersionSha256'
    },
    {
      '1': 'error',
      '3': 8,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ProtocolError',
      '10': 'error'
    },
    {'1': 'broker_open_us', '3': 9, '4': 1, '5': 13, '10': 'brokerOpenUs'},
  ],
  '3': [RemoteOpenSessionResponse_ExistingVersionSha256Entry$json],
};

@$core.Deprecated('Use remoteOpenSessionResponseDescriptor instead')
const RemoteOpenSessionResponse_ExistingVersionSha256Entry$json = {
  '1': 'ExistingVersionSha256Entry',
  '2': [
    {'1': 'key', '3': 1, '4': 1, '5': 9, '10': 'key'},
    {'1': 'value', '3': 2, '4': 1, '5': 12, '10': 'value'},
  ],
  '7': {'7': true},
};

/// Descriptor for `RemoteOpenSessionResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List remoteOpenSessionResponseDescriptor = $convert.base64Decode(
    'ChlSZW1vdGVPcGVuU2Vzc2lvblJlc3BvbnNlEhQKBXJlYWR5GAEgASgIUgVyZWFkeRI6CgpjYW'
    'NoZV90aWVyGAIgASgOMhsuYmFvY29kZS52My5TZXJ2ZXJDYWNoZVRpZXJSCWNhY2hlVGllchIt'
    'CgVoZWxsbxgDIAEoCzIXLmJhb2NvZGUudjMuUmVtb3RlSGVsbG9SBWhlbGxvEiMKDWhvc3RfcG'
    'xhdGZvcm0YBCABKAlSDGhvc3RQbGF0Zm9ybRIlCg5wYXJ0aWFsX29mZnNldBgFIAEoBFINcGFy'
    'dGlhbE9mZnNldBIrChFleGlzdGluZ192ZXJzaW9ucxgGIAMoCVIQZXhpc3RpbmdWZXJzaW9ucx'
    'J4ChdleGlzdGluZ192ZXJzaW9uX3NoYTI1NhgHIAMoCzJALmJhb2NvZGUudjMuUmVtb3RlT3Bl'
    'blNlc3Npb25SZXNwb25zZS5FeGlzdGluZ1ZlcnNpb25TaGEyNTZFbnRyeVIVZXhpc3RpbmdWZX'
    'JzaW9uU2hhMjU2Ei8KBWVycm9yGAggASgLMhkuYmFvY29kZS52My5Qcm90b2NvbEVycm9yUgVl'
    'cnJvchIkCg5icm9rZXJfb3Blbl91cxgJIAEoDVIMYnJva2VyT3BlblVzGkgKGkV4aXN0aW5nVm'
    'Vyc2lvblNoYTI1NkVudHJ5EhAKA2tleRgBIAEoCVIDa2V5EhQKBXZhbHVlGAIgASgMUgV2YWx1'
    'ZToCOAE=');

@$core.Deprecated('Use offlineBundleEntryDescriptor instead')
const OfflineBundleEntry$json = {
  '1': 'OfflineBundleEntry',
  '2': [
    {'1': 'platform', '3': 1, '4': 1, '5': 9, '10': 'platform'},
    {'1': 'filename', '3': 2, '4': 1, '5': 9, '10': 'filename'},
    {'1': 'sha256', '3': 3, '4': 1, '5': 12, '10': 'sha256'},
    {
      '1': 'uncompressed_size',
      '3': 4,
      '4': 1,
      '5': 4,
      '10': 'uncompressedSize'
    },
    {'1': 'archive_size', '3': 5, '4': 1, '5': 4, '10': 'archiveSize'},
    {
      '1': 'codec',
      '3': 6,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.RemoteServerCodec',
      '10': 'codec'
    },
  ],
};

/// Descriptor for `OfflineBundleEntry`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List offlineBundleEntryDescriptor = $convert.base64Decode(
    'ChJPZmZsaW5lQnVuZGxlRW50cnkSGgoIcGxhdGZvcm0YASABKAlSCHBsYXRmb3JtEhoKCGZpbG'
    'VuYW1lGAIgASgJUghmaWxlbmFtZRIWCgZzaGEyNTYYAyABKAxSBnNoYTI1NhIrChF1bmNvbXBy'
    'ZXNzZWRfc2l6ZRgEIAEoBFIQdW5jb21wcmVzc2VkU2l6ZRIhCgxhcmNoaXZlX3NpemUYBSABKA'
    'RSC2FyY2hpdmVTaXplEjMKBWNvZGVjGAYgASgOMh0uYmFvY29kZS52My5SZW1vdGVTZXJ2ZXJD'
    'b2RlY1IFY29kZWM=');

@$core.Deprecated('Use offlineBundleManifestDescriptor instead')
const OfflineBundleManifest$json = {
  '1': 'OfflineBundleManifest',
  '2': [
    {'1': 'version', '3': 1, '4': 1, '5': 9, '10': 'version'},
    {'1': 'built_at_ms', '3': 2, '4': 1, '5': 3, '10': 'builtAtMs'},
    {
      '1': 'entries',
      '3': 3,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.OfflineBundleEntry',
      '10': 'entries'
    },
  ],
};

/// Descriptor for `OfflineBundleManifest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List offlineBundleManifestDescriptor = $convert.base64Decode(
    'ChVPZmZsaW5lQnVuZGxlTWFuaWZlc3QSGAoHdmVyc2lvbhgBIAEoCVIHdmVyc2lvbhIeCgtidW'
    'lsdF9hdF9tcxgCIAEoA1IJYnVpbHRBdE1zEjgKB2VudHJpZXMYAyADKAsyHi5iYW9jb2RlLnYz'
    'Lk9mZmxpbmVCdW5kbGVFbnRyeVIHZW50cmllcw==');

@$core.Deprecated('Use rawPtyHeaderDescriptor instead')
const RawPtyHeader$json = {
  '1': 'RawPtyHeader',
  '2': [
    {'1': 'session_id', '3': 1, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'pty_id', '3': 2, '4': 1, '5': 9, '10': 'ptyId'},
    {'1': 'command', '3': 3, '4': 1, '5': 9, '10': 'command'},
    {'1': 'args', '3': 4, '4': 3, '5': 9, '10': 'args'},
    {'1': 'cwd', '3': 5, '4': 1, '5': 9, '10': 'cwd'},
    {
      '1': 'env',
      '3': 6,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.RawPtyHeader.EnvEntry',
      '10': 'env'
    },
    {'1': 'cols', '3': 7, '4': 1, '5': 13, '10': 'cols'},
    {'1': 'rows', '3': 8, '4': 1, '5': 13, '10': 'rows'},
    {'1': 'attach_existing', '3': 9, '4': 1, '5': 8, '10': 'attachExisting'},
  ],
  '3': [RawPtyHeader_EnvEntry$json],
};

@$core.Deprecated('Use rawPtyHeaderDescriptor instead')
const RawPtyHeader_EnvEntry$json = {
  '1': 'EnvEntry',
  '2': [
    {'1': 'key', '3': 1, '4': 1, '5': 9, '10': 'key'},
    {'1': 'value', '3': 2, '4': 1, '5': 9, '10': 'value'},
  ],
  '7': {'7': true},
};

/// Descriptor for `RawPtyHeader`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List rawPtyHeaderDescriptor = $convert.base64Decode(
    'CgxSYXdQdHlIZWFkZXISHQoKc2Vzc2lvbl9pZBgBIAEoCVIJc2Vzc2lvbklkEhUKBnB0eV9pZB'
    'gCIAEoCVIFcHR5SWQSGAoHY29tbWFuZBgDIAEoCVIHY29tbWFuZBISCgRhcmdzGAQgAygJUgRh'
    'cmdzEhAKA2N3ZBgFIAEoCVIDY3dkEjMKA2VudhgGIAMoCzIhLmJhb2NvZGUudjMuUmF3UHR5SG'
    'VhZGVyLkVudkVudHJ5UgNlbnYSEgoEY29scxgHIAEoDVIEY29scxISCgRyb3dzGAggASgNUgRy'
    'b3dzEicKD2F0dGFjaF9leGlzdGluZxgJIAEoCFIOYXR0YWNoRXhpc3RpbmcaNgoIRW52RW50cn'
    'kSEAoDa2V5GAEgASgJUgNrZXkSFAoFdmFsdWUYAiABKAlSBXZhbHVlOgI4AQ==');

@$core.Deprecated('Use ptyControlFrameDescriptor instead')
const PtyControlFrame$json = {
  '1': 'PtyControlFrame',
  '2': [
    {
      '1': 'tag',
      '3': 1,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.PtyFrameTag',
      '10': 'tag'
    },
    {'1': 'cols', '3': 2, '4': 1, '5': 13, '10': 'cols'},
    {'1': 'rows', '3': 3, '4': 1, '5': 13, '10': 'rows'},
    {'1': 'signal', '3': 4, '4': 1, '5': 5, '10': 'signal'},
    {'1': 'exit_code', '3': 5, '4': 1, '5': 5, '10': 'exitCode'},
  ],
};

/// Descriptor for `PtyControlFrame`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List ptyControlFrameDescriptor = $convert.base64Decode(
    'Cg9QdHlDb250cm9sRnJhbWUSKQoDdGFnGAEgASgOMhcuYmFvY29kZS52My5QdHlGcmFtZVRhZ1'
    'IDdGFnEhIKBGNvbHMYAiABKA1SBGNvbHMSEgoEcm93cxgDIAEoDVIEcm93cxIWCgZzaWduYWwY'
    'BCABKAVSBnNpZ25hbBIbCglleGl0X2NvZGUYBSABKAVSCGV4aXRDb2Rl');

@$core.Deprecated('Use rawProcHeaderDescriptor instead')
const RawProcHeader$json = {
  '1': 'RawProcHeader',
  '2': [
    {'1': 'session_id', '3': 1, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'proc_id', '3': 2, '4': 1, '5': 9, '10': 'procId'},
    {'1': 'kind', '3': 3, '4': 1, '5': 9, '10': 'kind'},
    {'1': 'command', '3': 4, '4': 1, '5': 9, '10': 'command'},
    {'1': 'args', '3': 5, '4': 3, '5': 9, '10': 'args'},
    {'1': 'cwd', '3': 6, '4': 1, '5': 9, '10': 'cwd'},
    {
      '1': 'env',
      '3': 7,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.RawProcHeader.EnvEntry',
      '10': 'env'
    },
    {'1': 'attach_existing', '3': 8, '4': 1, '5': 8, '10': 'attachExisting'},
  ],
  '3': [RawProcHeader_EnvEntry$json],
};

@$core.Deprecated('Use rawProcHeaderDescriptor instead')
const RawProcHeader_EnvEntry$json = {
  '1': 'EnvEntry',
  '2': [
    {'1': 'key', '3': 1, '4': 1, '5': 9, '10': 'key'},
    {'1': 'value', '3': 2, '4': 1, '5': 9, '10': 'value'},
  ],
  '7': {'7': true},
};

/// Descriptor for `RawProcHeader`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List rawProcHeaderDescriptor = $convert.base64Decode(
    'Cg1SYXdQcm9jSGVhZGVyEh0KCnNlc3Npb25faWQYASABKAlSCXNlc3Npb25JZBIXCgdwcm9jX2'
    'lkGAIgASgJUgZwcm9jSWQSEgoEa2luZBgDIAEoCVIEa2luZBIYCgdjb21tYW5kGAQgASgJUgdj'
    'b21tYW5kEhIKBGFyZ3MYBSADKAlSBGFyZ3MSEAoDY3dkGAYgASgJUgNjd2QSNAoDZW52GAcgAy'
    'gLMiIuYmFvY29kZS52My5SYXdQcm9jSGVhZGVyLkVudkVudHJ5UgNlbnYSJwoPYXR0YWNoX2V4'
    'aXN0aW5nGAggASgIUg5hdHRhY2hFeGlzdGluZxo2CghFbnZFbnRyeRIQCgNrZXkYASABKAlSA2'
    'tleRIUCgV2YWx1ZRgCIAEoCVIFdmFsdWU6AjgB');

@$core.Deprecated('Use rawTunnelHeaderDescriptor instead')
const RawTunnelHeader$json = {
  '1': 'RawTunnelHeader',
  '2': [
    {'1': 'session_id', '3': 1, '4': 1, '5': 9, '10': 'sessionId'},
    {
      '1': 'mode',
      '3': 2,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.RawTunnelHeader.Mode',
      '10': 'mode'
    },
    {'1': 'listener_id', '3': 3, '4': 1, '5': 9, '10': 'listenerId'},
    {'1': 'target_host', '3': 4, '4': 1, '5': 9, '10': 'targetHost'},
    {'1': 'target_port', '3': 5, '4': 1, '5': 13, '10': 'targetPort'},
    {'1': 'label', '3': 6, '4': 1, '5': 9, '10': 'label'},
  ],
  '4': [RawTunnelHeader_Mode$json],
};

@$core.Deprecated('Use rawTunnelHeaderDescriptor instead')
const RawTunnelHeader_Mode$json = {
  '1': 'Mode',
  '2': [
    {'1': 'MODE_UNSPECIFIED', '2': 0},
    {'1': 'MODE_CONNECT', '2': 1},
    {'1': 'MODE_ACCEPT_LISTENER', '2': 2},
  ],
};

/// Descriptor for `RawTunnelHeader`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List rawTunnelHeaderDescriptor = $convert.base64Decode(
    'Cg9SYXdUdW5uZWxIZWFkZXISHQoKc2Vzc2lvbl9pZBgBIAEoCVIJc2Vzc2lvbklkEjQKBG1vZG'
    'UYAiABKA4yIC5iYW9jb2RlLnYzLlJhd1R1bm5lbEhlYWRlci5Nb2RlUgRtb2RlEh8KC2xpc3Rl'
    'bmVyX2lkGAMgASgJUgpsaXN0ZW5lcklkEh8KC3RhcmdldF9ob3N0GAQgASgJUgp0YXJnZXRIb3'
    'N0Eh8KC3RhcmdldF9wb3J0GAUgASgNUgp0YXJnZXRQb3J0EhQKBWxhYmVsGAYgASgJUgVsYWJl'
    'bCJICgRNb2RlEhQKEE1PREVfVU5TUEVDSUZJRUQQABIQCgxNT0RFX0NPTk5FQ1QQARIYChRNT0'
    'RFX0FDQ0VQVF9MSVNURU5FUhAC');

@$core.Deprecated('Use rawTunnelOpenDescriptor instead')
const RawTunnelOpen$json = {
  '1': 'RawTunnelOpen',
  '2': [
    {
      '1': 'pty',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.RawPtyHeader',
      '9': 0,
      '10': 'pty'
    },
    {
      '1': 'proc',
      '3': 2,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.RawProcHeader',
      '9': 0,
      '10': 'proc'
    },
    {
      '1': 'tunnel',
      '3': 3,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.RawTunnelHeader',
      '9': 0,
      '10': 'tunnel'
    },
  ],
  '8': [
    {'1': 'open'},
  ],
};

/// Descriptor for `RawTunnelOpen`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List rawTunnelOpenDescriptor = $convert.base64Decode(
    'Cg1SYXdUdW5uZWxPcGVuEiwKA3B0eRgBIAEoCzIYLmJhb2NvZGUudjMuUmF3UHR5SGVhZGVySA'
    'BSA3B0eRIvCgRwcm9jGAIgASgLMhkuYmFvY29kZS52My5SYXdQcm9jSGVhZGVySABSBHByb2MS'
    'NQoGdHVubmVsGAMgASgLMhsuYmFvY29kZS52My5SYXdUdW5uZWxIZWFkZXJIAFIGdHVubmVsQg'
    'YKBG9wZW4=');

@$core.Deprecated('Use rawTunnelAckDescriptor instead')
const RawTunnelAck$json = {
  '1': 'RawTunnelAck',
  '2': [
    {'1': 'ok', '3': 1, '4': 1, '5': 8, '10': 'ok'},
    {'1': 'bound_addr', '3': 2, '4': 1, '5': 9, '10': 'boundAddr'},
    {
      '1': 'error',
      '3': 3,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ProtocolError',
      '10': 'error'
    },
  ],
};

/// Descriptor for `RawTunnelAck`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List rawTunnelAckDescriptor = $convert.base64Decode(
    'CgxSYXdUdW5uZWxBY2sSDgoCb2sYASABKAhSAm9rEh0KCmJvdW5kX2FkZHIYAiABKAlSCWJvdW'
    '5kQWRkchIvCgVlcnJvchgDIAEoCzIZLmJhb2NvZGUudjMuUHJvdG9jb2xFcnJvclIFZXJyb3I=');

@$core.Deprecated('Use remoteSessionLockDescriptor instead')
const RemoteSessionLock$json = {
  '1': 'RemoteSessionLock',
  '2': [
    {'1': 'session_id', '3': 1, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'writer_device_id', '3': 2, '4': 1, '5': 12, '10': 'writerDeviceId'},
    {'1': 'writer_name', '3': 3, '4': 1, '5': 9, '10': 'writerName'},
    {
      '1': 'read_only_spectator',
      '3': 4,
      '4': 1,
      '5': 8,
      '10': 'readOnlySpectator'
    },
    {'1': 'acquired_at_ms', '3': 5, '4': 1, '5': 3, '10': 'acquiredAtMs'},
  ],
};

/// Descriptor for `RemoteSessionLock`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List remoteSessionLockDescriptor = $convert.base64Decode(
    'ChFSZW1vdGVTZXNzaW9uTG9jaxIdCgpzZXNzaW9uX2lkGAEgASgJUglzZXNzaW9uSWQSKAoQd3'
    'JpdGVyX2RldmljZV9pZBgCIAEoDFIOd3JpdGVyRGV2aWNlSWQSHwoLd3JpdGVyX25hbWUYAyAB'
    'KAlSCndyaXRlck5hbWUSLgoTcmVhZF9vbmx5X3NwZWN0YXRvchgEIAEoCFIRcmVhZE9ubHlTcG'
    'VjdGF0b3ISJAoOYWNxdWlyZWRfYXRfbXMYBSABKANSDGFjcXVpcmVkQXRNcw==');

@$core.Deprecated('Use sshJumpRequestDescriptor instead')
const SshJumpRequest$json = {
  '1': 'SshJumpRequest',
  '2': [
    {'1': 'target_alias', '3': 1, '4': 1, '5': 9, '10': 'targetAlias'},
    {'1': 'target_host', '3': 2, '4': 1, '5': 9, '10': 'targetHost'},
    {'1': 'target_port', '3': 3, '4': 1, '5': 13, '10': 'targetPort'},
  ],
  '9': [
    {'1': 4, '2': 5},
  ],
  '10': ['hop_count'],
};

/// Descriptor for `SshJumpRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List sshJumpRequestDescriptor = $convert.base64Decode(
    'Cg5Tc2hKdW1wUmVxdWVzdBIhCgx0YXJnZXRfYWxpYXMYASABKAlSC3RhcmdldEFsaWFzEh8KC3'
    'RhcmdldF9ob3N0GAIgASgJUgp0YXJnZXRIb3N0Eh8KC3RhcmdldF9wb3J0GAMgASgNUgp0YXJn'
    'ZXRQb3J0SgQIBBAFUglob3BfY291bnQ=');

@$core.Deprecated('Use sshJumpResponseDescriptor instead')
const SshJumpResponse$json = {
  '1': 'SshJumpResponse',
  '2': [
    {'1': 'ok', '3': 1, '4': 1, '5': 8, '10': 'ok'},
    {'1': 'tunnel_id', '3': 2, '4': 1, '5': 9, '10': 'tunnelId'},
    {
      '1': 'error',
      '3': 3,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ProtocolError',
      '10': 'error'
    },
  ],
};

/// Descriptor for `SshJumpResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List sshJumpResponseDescriptor = $convert.base64Decode(
    'Cg9Tc2hKdW1wUmVzcG9uc2USDgoCb2sYASABKAhSAm9rEhsKCXR1bm5lbF9pZBgCIAEoCVIIdH'
    'VubmVsSWQSLwoFZXJyb3IYAyABKAsyGS5iYW9jb2RlLnYzLlByb3RvY29sRXJyb3JSBWVycm9y');
