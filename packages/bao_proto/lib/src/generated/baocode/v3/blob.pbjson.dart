// This is a generated file - do not edit.
//
// Generated from baocode/v3/blob.proto.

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

@$core.Deprecated('Use blobVariantDescriptor instead')
const BlobVariant$json = {
  '1': 'BlobVariant',
  '2': [
    {'1': 'BLOB_VARIANT_UNSPECIFIED', '2': 0},
    {'1': 'BLOB_VARIANT_THUMB', '2': 1},
    {'1': 'BLOB_VARIANT_PREVIEW', '2': 2},
    {'1': 'BLOB_VARIANT_ORIG', '2': 3},
  ],
};

/// Descriptor for `BlobVariant`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List blobVariantDescriptor = $convert.base64Decode(
    'CgtCbG9iVmFyaWFudBIcChhCTE9CX1ZBUklBTlRfVU5TUEVDSUZJRUQQABIWChJCTE9CX1ZBUk'
    'lBTlRfVEhVTUIQARIYChRCTE9CX1ZBUklBTlRfUFJFVklFVxACEhUKEUJMT0JfVkFSSUFOVF9P'
    'UklHEAM=');

@$core.Deprecated('Use blobPoolDescriptor instead')
const BlobPool$json = {
  '1': 'BlobPool',
  '2': [
    {'1': 'BLOB_POOL_UNSPECIFIED', '2': 0},
    {'1': 'BLOB_POOL_THUMB_AND_ICON', '2': 1},
    {'1': 'BLOB_POOL_MEDIA_AND_OUTPUT', '2': 2},
    {'1': 'BLOB_POOL_DOWNLOAD', '2': 3},
    {'1': 'BLOB_POOL_SERVER_BINARY', '2': 4},
  ],
};

/// Descriptor for `BlobPool`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List blobPoolDescriptor = $convert.base64Decode(
    'CghCbG9iUG9vbBIZChVCTE9CX1BPT0xfVU5TUEVDSUZJRUQQABIcChhCTE9CX1BPT0xfVEhVTU'
    'JfQU5EX0lDT04QARIeChpCTE9CX1BPT0xfTUVESUFfQU5EX09VVFBVVBACEhYKEkJMT0JfUE9P'
    'TF9ET1dOTE9BRBADEhsKF0JMT0JfUE9PTF9TRVJWRVJfQklOQVJZEAQ=');

@$core.Deprecated('Use blobCompressionDescriptor instead')
const BlobCompression$json = {
  '1': 'BlobCompression',
  '2': [
    {'1': 'BLOB_COMPRESSION_UNSPECIFIED', '2': 0},
    {'1': 'BLOB_COMPRESSION_RAW', '2': 1},
    {'1': 'BLOB_COMPRESSION_ZSTD', '2': 2},
    {'1': 'BLOB_COMPRESSION_ZSTD_PATCH', '2': 3},
  ],
};

/// Descriptor for `BlobCompression`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List blobCompressionDescriptor = $convert.base64Decode(
    'Cg9CbG9iQ29tcHJlc3Npb24SIAocQkxPQl9DT01QUkVTU0lPTl9VTlNQRUNJRklFRBAAEhgKFE'
    'JMT0JfQ09NUFJFU1NJT05fUkFXEAESGQoVQkxPQl9DT01QUkVTU0lPTl9aU1REEAISHwobQkxP'
    'Ql9DT01QUkVTU0lPTl9aU1REX1BBVENIEAM=');

@$core.Deprecated('Use remoteServerCodecDescriptor instead')
const RemoteServerCodec$json = {
  '1': 'RemoteServerCodec',
  '2': [
    {'1': 'REMOTE_SERVER_CODEC_UNSPECIFIED', '2': 0},
    {'1': 'REMOTE_SERVER_CODEC_ZST', '2': 1},
    {'1': 'REMOTE_SERVER_CODEC_GZ', '2': 2},
    {'1': 'REMOTE_SERVER_CODEC_ZST_PATCH', '2': 3},
  ],
};

/// Descriptor for `RemoteServerCodec`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List remoteServerCodecDescriptor = $convert.base64Decode(
    'ChFSZW1vdGVTZXJ2ZXJDb2RlYxIjCh9SRU1PVEVfU0VSVkVSX0NPREVDX1VOU1BFQ0lGSUVEEA'
    'ASGwoXUkVNT1RFX1NFUlZFUl9DT0RFQ19aU1QQARIaChZSRU1PVEVfU0VSVkVSX0NPREVDX0da'
    'EAISIQodUkVNT1RFX1NFUlZFUl9DT0RFQ19aU1RfUEFUQ0gQAw==');

@$core.Deprecated('Use blobRefDescriptor instead')
const BlobRef$json = {
  '1': 'BlobRef',
  '2': [
    {'1': 'sha256', '3': 1, '4': 1, '5': 12, '10': 'sha256'},
    {'1': 'size', '3': 2, '4': 1, '5': 4, '10': 'size'},
    {'1': 'mime', '3': 3, '4': 1, '5': 9, '10': 'mime'},
    {'1': 'width', '3': 4, '4': 1, '5': 13, '10': 'width'},
    {'1': 'height', '3': 5, '4': 1, '5': 13, '10': 'height'},
    {'1': 'thumb', '3': 6, '4': 1, '5': 12, '10': 'thumb'},
    {'1': 'preview', '3': 7, '4': 1, '5': 9, '10': 'preview'},
    {'1': 'filename', '3': 8, '4': 1, '5': 9, '10': 'filename'},
    {
      '1': 'pool',
      '3': 9,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.BlobPool',
      '10': 'pool'
    },
    {'1': 'line_count', '3': 10, '4': 1, '5': 13, '10': 'lineCount'},
    {'1': 'posix_mode', '3': 11, '4': 1, '5': 13, '10': 'posixMode'},
    {'1': 'truncated', '3': 12, '4': 1, '5': 8, '10': 'truncated'},
  ],
};

/// Descriptor for `BlobRef`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List blobRefDescriptor = $convert.base64Decode(
    'CgdCbG9iUmVmEhYKBnNoYTI1NhgBIAEoDFIGc2hhMjU2EhIKBHNpemUYAiABKARSBHNpemUSEg'
    'oEbWltZRgDIAEoCVIEbWltZRIUCgV3aWR0aBgEIAEoDVIFd2lkdGgSFgoGaGVpZ2h0GAUgASgN'
    'UgZoZWlnaHQSFAoFdGh1bWIYBiABKAxSBXRodW1iEhgKB3ByZXZpZXcYByABKAlSB3ByZXZpZX'
    'cSGgoIZmlsZW5hbWUYCCABKAlSCGZpbGVuYW1lEigKBHBvb2wYCSABKA4yFC5iYW9jb2RlLnYz'
    'LkJsb2JQb29sUgRwb29sEh0KCmxpbmVfY291bnQYCiABKA1SCWxpbmVDb3VudBIdCgpwb3NpeF'
    '9tb2RlGAsgASgNUglwb3NpeE1vZGUSHAoJdHJ1bmNhdGVkGAwgASgIUgl0cnVuY2F0ZWQ=');

@$core.Deprecated('Use blobStatRequestDescriptor instead')
const BlobStatRequest$json = {
  '1': 'BlobStatRequest',
  '2': [
    {'1': 'sha256_list', '3': 1, '4': 3, '5': 12, '10': 'sha256List'},
  ],
};

/// Descriptor for `BlobStatRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List blobStatRequestDescriptor = $convert.base64Decode(
    'Cg9CbG9iU3RhdFJlcXVlc3QSHwoLc2hhMjU2X2xpc3QYASADKAxSCnNoYTI1Nkxpc3Q=');

@$core.Deprecated('Use blobPartialInfoDescriptor instead')
const BlobPartialInfo$json = {
  '1': 'BlobPartialInfo',
  '2': [
    {'1': 'sha256', '3': 1, '4': 1, '5': 12, '10': 'sha256'},
    {'1': 'received_offset', '3': 2, '4': 1, '5': 4, '10': 'receivedOffset'},
    {'1': 'expected_size', '3': 3, '4': 1, '5': 4, '10': 'expectedSize'},
  ],
};

/// Descriptor for `BlobPartialInfo`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List blobPartialInfoDescriptor = $convert.base64Decode(
    'Cg9CbG9iUGFydGlhbEluZm8SFgoGc2hhMjU2GAEgASgMUgZzaGEyNTYSJwoPcmVjZWl2ZWRfb2'
    'Zmc2V0GAIgASgEUg5yZWNlaXZlZE9mZnNldBIjCg1leHBlY3RlZF9zaXplGAMgASgEUgxleHBl'
    'Y3RlZFNpemU=');

@$core.Deprecated('Use blobStatResponseDescriptor instead')
const BlobStatResponse$json = {
  '1': 'BlobStatResponse',
  '2': [
    {'1': 'have', '3': 1, '4': 3, '5': 12, '10': 'have'},
    {
      '1': 'partial',
      '3': 2,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.BlobPartialInfo',
      '10': 'partial'
    },
    {'1': 'missing', '3': 3, '4': 3, '5': 12, '10': 'missing'},
  ],
};

/// Descriptor for `BlobStatResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List blobStatResponseDescriptor = $convert.base64Decode(
    'ChBCbG9iU3RhdFJlc3BvbnNlEhIKBGhhdmUYASADKAxSBGhhdmUSNQoHcGFydGlhbBgCIAMoCz'
    'IbLmJhb2NvZGUudjMuQmxvYlBhcnRpYWxJbmZvUgdwYXJ0aWFsEhgKB21pc3NpbmcYAyADKAxS'
    'B21pc3Npbmc=');

@$core.Deprecated('Use blobGetRequestDescriptor instead')
const BlobGetRequest$json = {
  '1': 'BlobGetRequest',
  '2': [
    {'1': 'sha256', '3': 1, '4': 1, '5': 12, '10': 'sha256'},
    {
      '1': 'variant',
      '3': 2,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.BlobVariant',
      '10': 'variant'
    },
    {'1': 'offset', '3': 3, '4': 1, '5': 4, '10': 'offset'},
    {'1': 'length', '3': 4, '4': 1, '5': 4, '10': 'length'},
    {
      '1': 'preferred_compression',
      '3': 5,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.BlobCompression',
      '10': 'preferredCompression'
    },
    {'1': 'base_sha256', '3': 6, '4': 1, '5': 12, '10': 'baseSha256'},
  ],
};

/// Descriptor for `BlobGetRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List blobGetRequestDescriptor = $convert.base64Decode(
    'Cg5CbG9iR2V0UmVxdWVzdBIWCgZzaGEyNTYYASABKAxSBnNoYTI1NhIxCgd2YXJpYW50GAIgAS'
    'gOMhcuYmFvY29kZS52My5CbG9iVmFyaWFudFIHdmFyaWFudBIWCgZvZmZzZXQYAyABKARSBm9m'
    'ZnNldBIWCgZsZW5ndGgYBCABKARSBmxlbmd0aBJQChVwcmVmZXJyZWRfY29tcHJlc3Npb24YBS'
    'ABKA4yGy5iYW9jb2RlLnYzLkJsb2JDb21wcmVzc2lvblIUcHJlZmVycmVkQ29tcHJlc3Npb24S'
    'HwoLYmFzZV9zaGEyNTYYBiABKAxSCmJhc2VTaGEyNTY=');

@$core.Deprecated('Use blobGetHeaderDescriptor instead')
const BlobGetHeader$json = {
  '1': 'BlobGetHeader',
  '2': [
    {'1': 'sha256', '3': 1, '4': 1, '5': 12, '10': 'sha256'},
    {
      '1': 'variant',
      '3': 2,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.BlobVariant',
      '10': 'variant'
    },
    {'1': 'total_size', '3': 3, '4': 1, '5': 4, '10': 'totalSize'},
    {'1': 'offset', '3': 4, '4': 1, '5': 4, '10': 'offset'},
    {'1': 'mime', '3': 5, '4': 1, '5': 9, '10': 'mime'},
    {
      '1': 'compression',
      '3': 6,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.BlobCompression',
      '10': 'compression'
    },
    {'1': 'base_sha256', '3': 7, '4': 1, '5': 12, '10': 'baseSha256'},
    {'1': 'chunk_size', '3': 8, '4': 1, '5': 13, '10': 'chunkSize'},
    {'1': 'expected_sha256', '3': 9, '4': 1, '5': 12, '10': 'expectedSha256'},
  ],
};

/// Descriptor for `BlobGetHeader`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List blobGetHeaderDescriptor = $convert.base64Decode(
    'Cg1CbG9iR2V0SGVhZGVyEhYKBnNoYTI1NhgBIAEoDFIGc2hhMjU2EjEKB3ZhcmlhbnQYAiABKA'
    '4yFy5iYW9jb2RlLnYzLkJsb2JWYXJpYW50Ugd2YXJpYW50Eh0KCnRvdGFsX3NpemUYAyABKARS'
    'CXRvdGFsU2l6ZRIWCgZvZmZzZXQYBCABKARSBm9mZnNldBISCgRtaW1lGAUgASgJUgRtaW1lEj'
    '0KC2NvbXByZXNzaW9uGAYgASgOMhsuYmFvY29kZS52My5CbG9iQ29tcHJlc3Npb25SC2NvbXBy'
    'ZXNzaW9uEh8KC2Jhc2Vfc2hhMjU2GAcgASgMUgpiYXNlU2hhMjU2Eh0KCmNodW5rX3NpemUYCC'
    'ABKA1SCWNodW5rU2l6ZRInCg9leHBlY3RlZF9zaGEyNTYYCSABKAxSDmV4cGVjdGVkU2hhMjU2');

@$core.Deprecated('Use blobPutHeaderDescriptor instead')
const BlobPutHeader$json = {
  '1': 'BlobPutHeader',
  '2': [
    {'1': 'sha256', '3': 1, '4': 1, '5': 12, '10': 'sha256'},
    {'1': 'total_size', '3': 2, '4': 1, '5': 4, '10': 'totalSize'},
    {'1': 'offset', '3': 3, '4': 1, '5': 4, '10': 'offset'},
    {'1': 'mime', '3': 4, '4': 1, '5': 9, '10': 'mime'},
    {
      '1': 'compression',
      '3': 5,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.BlobCompression',
      '10': 'compression'
    },
    {'1': 'base_sha256', '3': 6, '4': 1, '5': 12, '10': 'baseSha256'},
    {
      '1': 'pool',
      '3': 7,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.BlobPool',
      '10': 'pool'
    },
    {'1': 'posix_mode', '3': 8, '4': 1, '5': 13, '10': 'posixMode'},
    {'1': 'filename', '3': 9, '4': 1, '5': 9, '10': 'filename'},
    {'1': 'chunk_size', '3': 11, '4': 1, '5': 13, '10': 'chunkSize'},
  ],
  '9': [
    {'1': 10, '2': 11},
  ],
  '10': ['client_op_id'],
};

/// Descriptor for `BlobPutHeader`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List blobPutHeaderDescriptor = $convert.base64Decode(
    'Cg1CbG9iUHV0SGVhZGVyEhYKBnNoYTI1NhgBIAEoDFIGc2hhMjU2Eh0KCnRvdGFsX3NpemUYAi'
    'ABKARSCXRvdGFsU2l6ZRIWCgZvZmZzZXQYAyABKARSBm9mZnNldBISCgRtaW1lGAQgASgJUgRt'
    'aW1lEj0KC2NvbXByZXNzaW9uGAUgASgOMhsuYmFvY29kZS52My5CbG9iQ29tcHJlc3Npb25SC2'
    'NvbXByZXNzaW9uEh8KC2Jhc2Vfc2hhMjU2GAYgASgMUgpiYXNlU2hhMjU2EigKBHBvb2wYByAB'
    'KA4yFC5iYW9jb2RlLnYzLkJsb2JQb29sUgRwb29sEh0KCnBvc2l4X21vZGUYCCABKA1SCXBvc2'
    'l4TW9kZRIaCghmaWxlbmFtZRgJIAEoCVIIZmlsZW5hbWUSHQoKY2h1bmtfc2l6ZRgLIAEoDVIJ'
    'Y2h1bmtTaXplSgQIChALUgxjbGllbnRfb3BfaWQ=');

@$core.Deprecated('Use serverUploadHeaderDescriptor instead')
const ServerUploadHeader$json = {
  '1': 'ServerUploadHeader',
  '2': [
    {'1': 'server_version', '3': 1, '4': 1, '5': 9, '10': 'serverVersion'},
    {'1': 'platform', '3': 2, '4': 1, '5': 9, '10': 'platform'},
    {'1': 'target_sha256', '3': 3, '4': 1, '5': 12, '10': 'targetSha256'},
    {'1': 'total_size', '3': 4, '4': 1, '5': 4, '10': 'totalSize'},
    {'1': 'offset', '3': 5, '4': 1, '5': 4, '10': 'offset'},
    {
      '1': 'codec',
      '3': 6,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.RemoteServerCodec',
      '10': 'codec'
    },
    {'1': 'base_version', '3': 7, '4': 1, '5': 9, '10': 'baseVersion'},
    {'1': 'base_sha256', '3': 8, '4': 1, '5': 12, '10': 'baseSha256'},
    {'1': 'posix_mode', '3': 9, '4': 1, '5': 13, '10': 'posixMode'},
  ],
};

/// Descriptor for `ServerUploadHeader`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List serverUploadHeaderDescriptor = $convert.base64Decode(
    'ChJTZXJ2ZXJVcGxvYWRIZWFkZXISJQoOc2VydmVyX3ZlcnNpb24YASABKAlSDXNlcnZlclZlcn'
    'Npb24SGgoIcGxhdGZvcm0YAiABKAlSCHBsYXRmb3JtEiMKDXRhcmdldF9zaGEyNTYYAyABKAxS'
    'DHRhcmdldFNoYTI1NhIdCgp0b3RhbF9zaXplGAQgASgEUgl0b3RhbFNpemUSFgoGb2Zmc2V0GA'
    'UgASgEUgZvZmZzZXQSMwoFY29kZWMYBiABKA4yHS5iYW9jb2RlLnYzLlJlbW90ZVNlcnZlckNv'
    'ZGVjUgVjb2RlYxIhCgxiYXNlX3ZlcnNpb24YByABKAlSC2Jhc2VWZXJzaW9uEh8KC2Jhc2Vfc2'
    'hhMjU2GAggASgMUgpiYXNlU2hhMjU2Eh0KCnBvc2l4X21vZGUYCSABKA1SCXBvc2l4TW9kZQ==');

@$core.Deprecated('Use remoteBlobHeaderDescriptor instead')
const RemoteBlobHeader$json = {
  '1': 'RemoteBlobHeader',
  '2': [
    {'1': 'session_id', '3': 1, '4': 1, '5': 9, '10': 'sessionId'},
    {'1': 'remote_path', '3': 2, '4': 1, '5': 9, '10': 'remotePath'},
    {'1': 'is_upload', '3': 3, '4': 1, '5': 8, '10': 'isUpload'},
    {
      '1': 'blob',
      '3': 4,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobRef',
      '10': 'blob'
    },
    {'1': 'offset', '3': 5, '4': 1, '5': 4, '10': 'offset'},
  ],
};

/// Descriptor for `RemoteBlobHeader`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List remoteBlobHeaderDescriptor = $convert.base64Decode(
    'ChBSZW1vdGVCbG9iSGVhZGVyEh0KCnNlc3Npb25faWQYASABKAlSCXNlc3Npb25JZBIfCgtyZW'
    '1vdGVfcGF0aBgCIAEoCVIKcmVtb3RlUGF0aBIbCglpc191cGxvYWQYAyABKAhSCGlzVXBsb2Fk'
    'EicKBGJsb2IYBCABKAsyEy5iYW9jb2RlLnYzLkJsb2JSZWZSBGJsb2ISFgoGb2Zmc2V0GAUgAS'
    'gEUgZvZmZzZXQ=');

@$core.Deprecated('Use blobStreamOpenDescriptor instead')
const BlobStreamOpen$json = {
  '1': 'BlobStreamOpen',
  '2': [
    {
      '1': 'get',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobGetRequest',
      '9': 0,
      '10': 'get'
    },
    {
      '1': 'put',
      '3': 2,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.BlobPutHeader',
      '9': 0,
      '10': 'put'
    },
    {
      '1': 'server_upload',
      '3': 3,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ServerUploadHeader',
      '9': 0,
      '10': 'serverUpload'
    },
    {
      '1': 'remote_blob',
      '3': 4,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.RemoteBlobHeader',
      '9': 0,
      '10': 'remoteBlob'
    },
  ],
  '8': [
    {'1': 'open'},
  ],
};

/// Descriptor for `BlobStreamOpen`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List blobStreamOpenDescriptor = $convert.base64Decode(
    'Cg5CbG9iU3RyZWFtT3BlbhIuCgNnZXQYASABKAsyGi5iYW9jb2RlLnYzLkJsb2JHZXRSZXF1ZX'
    'N0SABSA2dldBItCgNwdXQYAiABKAsyGS5iYW9jb2RlLnYzLkJsb2JQdXRIZWFkZXJIAFIDcHV0'
    'EkUKDXNlcnZlcl91cGxvYWQYAyABKAsyHi5iYW9jb2RlLnYzLlNlcnZlclVwbG9hZEhlYWRlck'
    'gAUgxzZXJ2ZXJVcGxvYWQSPwoLcmVtb3RlX2Jsb2IYBCABKAsyHC5iYW9jb2RlLnYzLlJlbW90'
    'ZUJsb2JIZWFkZXJIAFIKcmVtb3RlQmxvYkIGCgRvcGVu');

@$core.Deprecated('Use blobPutAckDescriptor instead')
const BlobPutAck$json = {
  '1': 'BlobPutAck',
  '2': [
    {'1': 'ok', '3': 1, '4': 1, '5': 8, '10': 'ok'},
    {'1': 'sha256', '3': 2, '4': 1, '5': 12, '10': 'sha256'},
    {'1': 'persisted_bytes', '3': 3, '4': 1, '5': 4, '10': 'persistedBytes'},
    {'1': 'already_had', '3': 4, '4': 1, '5': 8, '10': 'alreadyHad'},
    {'1': 'error_message', '3': 5, '4': 1, '5': 9, '10': 'errorMessage'},
    {
      '1': 'fallback_full_upload',
      '3': 6,
      '4': 1,
      '5': 8,
      '10': 'fallbackFullUpload'
    },
  ],
};

/// Descriptor for `BlobPutAck`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List blobPutAckDescriptor = $convert.base64Decode(
    'CgpCbG9iUHV0QWNrEg4KAm9rGAEgASgIUgJvaxIWCgZzaGEyNTYYAiABKAxSBnNoYTI1NhInCg'
    '9wZXJzaXN0ZWRfYnl0ZXMYAyABKARSDnBlcnNpc3RlZEJ5dGVzEh8KC2FscmVhZHlfaGFkGAQg'
    'ASgIUgphbHJlYWR5SGFkEiMKDWVycm9yX21lc3NhZ2UYBSABKAlSDGVycm9yTWVzc2FnZRIwCh'
    'RmYWxsYmFja19mdWxsX3VwbG9hZBgGIAEoCFISZmFsbGJhY2tGdWxsVXBsb2Fk');
