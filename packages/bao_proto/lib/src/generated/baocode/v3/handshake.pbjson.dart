// This is a generated file - do not edit.
//
// Generated from baocode/v3/handshake.proto.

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

@$core.Deprecated('Use alpnProtocolDescriptor instead')
const AlpnProtocol$json = {
  '1': 'AlpnProtocol',
  '2': [
    {'1': 'ALPN_PROTOCOL_UNSPECIFIED', '2': 0},
    {'1': 'ALPN_PROTOCOL_LINK_V2', '2': 1},
    {'1': 'ALPN_PROTOCOL_V3', '2': 2},
  ],
};

/// Descriptor for `AlpnProtocol`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List alpnProtocolDescriptor = $convert.base64Decode(
    'CgxBbHBuUHJvdG9jb2wSHQoZQUxQTl9QUk9UT0NPTF9VTlNQRUNJRklFRBAAEhkKFUFMUE5fUF'
    'JPVE9DT0xfTElOS19WMhABEhQKEEFMUE5fUFJPVE9DT0xfVjMQAg==');

@$core.Deprecated('Use alpnDowngradeStateDescriptor instead')
const AlpnDowngradeState$json = {
  '1': 'AlpnDowngradeState',
  '2': [
    {'1': 'ALPN_DOWNGRADE_STATE_UNSPECIFIED', '2': 0},
    {'1': 'ALPN_DOWNGRADE_STATE_NEGOTIATING', '2': 1},
    {'1': 'ALPN_DOWNGRADE_STATE_ACTIVE_V3', '2': 2},
    {'1': 'ALPN_DOWNGRADE_STATE_FALLBACK_V2', '2': 3},
    {'1': 'ALPN_DOWNGRADE_STATE_INCOMPATIBLE', '2': 4},
  ],
};

/// Descriptor for `AlpnDowngradeState`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List alpnDowngradeStateDescriptor = $convert.base64Decode(
    'ChJBbHBuRG93bmdyYWRlU3RhdGUSJAogQUxQTl9ET1dOR1JBREVfU1RBVEVfVU5TUEVDSUZJRU'
    'QQABIkCiBBTFBOX0RPV05HUkFERV9TVEFURV9ORUdPVElBVElORxABEiIKHkFMUE5fRE9XTkdS'
    'QURFX1NUQVRFX0FDVElWRV9WMxACEiQKIEFMUE5fRE9XTkdSQURFX1NUQVRFX0ZBTExCQUNLX1'
    'YyEAMSJQohQUxQTl9ET1dOR1JBREVfU1RBVEVfSU5DT01QQVRJQkxFEAQ=');

@$core.Deprecated('Use clientProfileDescriptor instead')
const ClientProfile$json = {
  '1': 'ClientProfile',
  '2': [
    {'1': 'CLIENT_PROFILE_UNSPECIFIED', '2': 0},
    {'1': 'CLIENT_PROFILE_MOBILE', '2': 1},
    {'1': 'CLIENT_PROFILE_DESKTOP', '2': 2},
    {'1': 'CLIENT_PROFILE_HEADLESS_DAEMON', '2': 3},
  ],
};

/// Descriptor for `ClientProfile`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List clientProfileDescriptor = $convert.base64Decode(
    'Cg1DbGllbnRQcm9maWxlEh4KGkNMSUVOVF9QUk9GSUxFX1VOU1BFQ0lGSUVEEAASGQoVQ0xJRU'
    '5UX1BST0ZJTEVfTU9CSUxFEAESGgoWQ0xJRU5UX1BST0ZJTEVfREVTS1RPUBACEiIKHkNMSUVO'
    'VF9QUk9GSUxFX0hFQURMRVNTX0RBRU1PThAD');

@$core.Deprecated('Use hostRunStateDescriptor instead')
const HostRunState$json = {
  '1': 'HostRunState',
  '2': [
    {'1': 'HOST_RUN_STATE_UNSPECIFIED', '2': 0},
    {'1': 'HOST_RUN_STATE_ONLINE_INTERACTIVE', '2': 1},
    {'1': 'HOST_RUN_STATE_ONLINE_HEADLESS', '2': 2},
    {'1': 'HOST_RUN_STATE_SLEEPING', '2': 3},
    {'1': 'HOST_RUN_STATE_OFFLINE', '2': 4},
  ],
};

/// Descriptor for `HostRunState`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List hostRunStateDescriptor = $convert.base64Decode(
    'CgxIb3N0UnVuU3RhdGUSHgoaSE9TVF9SVU5fU1RBVEVfVU5TUEVDSUZJRUQQABIlCiFIT1NUX1'
    'JVTl9TVEFURV9PTkxJTkVfSU5URVJBQ1RJVkUQARIiCh5IT1NUX1JVTl9TVEFURV9PTkxJTkVf'
    'SEVBRExFU1MQAhIbChdIT1NUX1JVTl9TVEFURV9TTEVFUElORxADEhoKFkhPU1RfUlVOX1NUQV'
    'RFX09GRkxJTkUQBA==');

@$core.Deprecated('Use capabilityBitDescriptor instead')
const CapabilityBit$json = {
  '1': 'CapabilityBit',
  '2': [
    {'1': 'CAPABILITY_BIT_UNSPECIFIED', '2': 0},
    {'1': 'CAPABILITY_BIT_PROTOBUF_V3', '2': 1},
    {'1': 'CAPABILITY_BIT_ZSTD', '2': 2},
    {'1': 'CAPABILITY_BIT_ZSTD_DICT_V1', '2': 3},
    {'1': 'CAPABILITY_BIT_CANCEL', '2': 4},
    {'1': 'CAPABILITY_BIT_UNI_PUSH', '2': 5},
    {'1': 'CAPABILITY_BIT_BLOB_CAS', '2': 6},
    {'1': 'CAPABILITY_BIT_STREAM_PRIORITY', '2': 7},
    {'1': 'CAPABILITY_BIT_QUIC_0RTT', '2': 8},
    {'1': 'CAPABILITY_BIT_RAW_TUNNEL', '2': 9},
    {'1': 'CAPABILITY_BIT_REMOTE_HOST', '2': 10},
    {'1': 'CAPABILITY_BIT_MESH_ROSTER', '2': 11},
    {'1': 'CAPABILITY_BIT_ORCHESTRATOR_V3', '2': 12},
    {'1': 'CAPABILITY_BIT_MULTI_CLIENT', '2': 13},
    {'1': 'CAPABILITY_BIT_MEDIA_CLOSED_LOOP', '2': 14},
    {'1': 'CAPABILITY_BIT_UDP_RELAY', '2': 15},
    {'1': 'CAPABILITY_BIT_ZSTD_PATCH', '2': 16},
  ],
};

/// Descriptor for `CapabilityBit`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List capabilityBitDescriptor = $convert.base64Decode(
    'Cg1DYXBhYmlsaXR5Qml0Eh4KGkNBUEFCSUxJVFlfQklUX1VOU1BFQ0lGSUVEEAASHgoaQ0FQQU'
    'JJTElUWV9CSVRfUFJPVE9CVUZfVjMQARIXChNDQVBBQklMSVRZX0JJVF9aU1REEAISHwobQ0FQ'
    'QUJJTElUWV9CSVRfWlNURF9ESUNUX1YxEAMSGQoVQ0FQQUJJTElUWV9CSVRfQ0FOQ0VMEAQSGw'
    'oXQ0FQQUJJTElUWV9CSVRfVU5JX1BVU0gQBRIbChdDQVBBQklMSVRZX0JJVF9CTE9CX0NBUxAG'
    'EiIKHkNBUEFCSUxJVFlfQklUX1NUUkVBTV9QUklPUklUWRAHEhwKGENBUEFCSUxJVFlfQklUX1'
    'FVSUNfMFJUVBAIEh0KGUNBUEFCSUxJVFlfQklUX1JBV19UVU5ORUwQCRIeChpDQVBBQklMSVRZ'
    'X0JJVF9SRU1PVEVfSE9TVBAKEh4KGkNBUEFCSUxJVFlfQklUX01FU0hfUk9TVEVSEAsSIgoeQ0'
    'FQQUJJTElUWV9CSVRfT1JDSEVTVFJBVE9SX1YzEAwSHwobQ0FQQUJJTElUWV9CSVRfTVVMVElf'
    'Q0xJRU5UEA0SJAogQ0FQQUJJTElUWV9CSVRfTUVESUFfQ0xPU0VEX0xPT1AQDhIcChhDQVBBQk'
    'lMSVRZX0JJVF9VRFBfUkVMQVkQDxIdChlDQVBBQklMSVRZX0JJVF9aU1REX1BBVENIEBA=');

@$core.Deprecated('Use syncHelloStatusDescriptor instead')
const SyncHelloStatus$json = {
  '1': 'SyncHelloStatus',
  '2': [
    {'1': 'SYNC_HELLO_STATUS_UNSPECIFIED', '2': 0},
    {'1': 'SYNC_HELLO_STATUS_OK', '2': 1},
    {'1': 'SYNC_HELLO_STATUS_PAIRING_PENDING', '2': 2},
    {'1': 'SYNC_HELLO_STATUS_RETRY_1RTT', '2': 3},
    {'1': 'SYNC_HELLO_STATUS_GLARE_CLOSED', '2': 4},
    {'1': 'SYNC_HELLO_STATUS_ERROR', '2': 5},
  ],
};

/// Descriptor for `SyncHelloStatus`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List syncHelloStatusDescriptor = $convert.base64Decode(
    'Cg9TeW5jSGVsbG9TdGF0dXMSIQodU1lOQ19IRUxMT19TVEFUVVNfVU5TUEVDSUZJRUQQABIYCh'
    'RTWU5DX0hFTExPX1NUQVRVU19PSxABEiUKIVNZTkNfSEVMTE9fU1RBVFVTX1BBSVJJTkdfUEVO'
    'RElORxACEiAKHFNZTkNfSEVMTE9fU1RBVFVTX1JFVFJZXzFSVFQQAxIiCh5TWU5DX0hFTExPX1'
    'NUQVRVU19HTEFSRV9DTE9TRUQQBBIbChdTWU5DX0hFTExPX1NUQVRVU19FUlJPUhAF');

@$core.Deprecated('Use relayHintDescriptor instead')
const RelayHint$json = {
  '1': 'RelayHint',
  '2': [
    {'1': 'relays', '3': 1, '4': 3, '5': 9, '10': 'relays'},
    {'1': 'addrs', '3': 2, '4': 3, '5': 9, '10': 'addrs'},
    {'1': 'direct_only', '3': 3, '4': 1, '5': 8, '10': 'directOnly'},
    {'1': 'relay_dir_version', '3': 4, '4': 1, '5': 4, '10': 'relayDirVersion'},
    {'1': 'public_hosts', '3': 5, '4': 3, '5': 9, '10': 'publicHosts'},
  ],
};

/// Descriptor for `RelayHint`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List relayHintDescriptor = $convert.base64Decode(
    'CglSZWxheUhpbnQSFgoGcmVsYXlzGAEgAygJUgZyZWxheXMSFAoFYWRkcnMYAiADKAlSBWFkZH'
    'JzEh8KC2RpcmVjdF9vbmx5GAMgASgIUgpkaXJlY3RPbmx5EioKEXJlbGF5X2Rpcl92ZXJzaW9u'
    'GAQgASgEUg9yZWxheURpclZlcnNpb24SIQoMcHVibGljX2hvc3RzGAUgAygJUgtwdWJsaWNIb3'
    'N0cw==');

@$core.Deprecated('Use deviceSummaryDescriptor instead')
const DeviceSummary$json = {
  '1': 'DeviceSummary',
  '2': [
    {'1': 'device_id', '3': 1, '4': 1, '5': 12, '10': 'deviceId'},
    {'1': 'name', '3': 2, '4': 1, '5': 9, '10': 'name'},
    {'1': 'os_kind', '3': 3, '4': 1, '5': 9, '10': 'osKind'},
    {'1': 'os_version', '3': 4, '4': 1, '5': 9, '10': 'osVersion'},
    {'1': 'app_version', '3': 5, '4': 1, '5': 9, '10': 'appVersion'},
    {
      '1': 'profile',
      '3': 6,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.ClientProfile',
      '10': 'profile'
    },
    {
      '1': 'run_state',
      '3': 7,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.HostRunState',
      '10': 'runState'
    },
    {'1': 'portable', '3': 8, '4': 1, '5': 8, '10': 'portable'},
    {
      '1': 'routes',
      '3': 9,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.RelayHint',
      '10': 'routes'
    },
  ],
};

/// Descriptor for `DeviceSummary`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List deviceSummaryDescriptor = $convert.base64Decode(
    'Cg1EZXZpY2VTdW1tYXJ5EhsKCWRldmljZV9pZBgBIAEoDFIIZGV2aWNlSWQSEgoEbmFtZRgCIA'
    'EoCVIEbmFtZRIXCgdvc19raW5kGAMgASgJUgZvc0tpbmQSHQoKb3NfdmVyc2lvbhgEIAEoCVIJ'
    'b3NWZXJzaW9uEh8KC2FwcF92ZXJzaW9uGAUgASgJUgphcHBWZXJzaW9uEjMKB3Byb2ZpbGUYBi'
    'ABKA4yGS5iYW9jb2RlLnYzLkNsaWVudFByb2ZpbGVSB3Byb2ZpbGUSNQoJcnVuX3N0YXRlGAcg'
    'ASgOMhguYmFvY29kZS52My5Ib3N0UnVuU3RhdGVSCHJ1blN0YXRlEhoKCHBvcnRhYmxlGAggAS'
    'gIUghwb3J0YWJsZRItCgZyb3V0ZXMYCSABKAsyFS5iYW9jb2RlLnYzLlJlbGF5SGludFIGcm91'
    'dGVz');

@$core.Deprecated('Use etagCursorDescriptor instead')
const EtagCursor$json = {
  '1': 'EtagCursor',
  '2': [
    {'1': 'models_etag', '3': 1, '4': 1, '5': 9, '10': 'modelsEtag'},
    {'1': 'bots_persona_etag', '3': 2, '4': 1, '5': 9, '10': 'botsPersonaEtag'},
    {'1': 'groups_rules_etag', '3': 3, '4': 1, '5': 9, '10': 'groupsRulesEtag'},
    {
      '1': 'project_icons_etag',
      '3': 4,
      '4': 1,
      '5': 9,
      '10': 'projectIconsEtag'
    },
    {'1': 'extensions_etag', '3': 5, '4': 1, '5': 9, '10': 'extensionsEtag'},
    {'1': 'relay_dir_etag', '3': 6, '4': 1, '5': 9, '10': 'relayDirEtag'},
  ],
};

/// Descriptor for `EtagCursor`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List etagCursorDescriptor = $convert.base64Decode(
    'CgpFdGFnQ3Vyc29yEh8KC21vZGVsc19ldGFnGAEgASgJUgptb2RlbHNFdGFnEioKEWJvdHNfcG'
    'Vyc29uYV9ldGFnGAIgASgJUg9ib3RzUGVyc29uYUV0YWcSKgoRZ3JvdXBzX3J1bGVzX2V0YWcY'
    'AyABKAlSD2dyb3Vwc1J1bGVzRXRhZxIsChJwcm9qZWN0X2ljb25zX2V0YWcYBCABKAlSEHByb2'
    'plY3RJY29uc0V0YWcSJwoPZXh0ZW5zaW9uc19ldGFnGAUgASgJUg5leHRlbnNpb25zRXRhZxIk'
    'Cg5yZWxheV9kaXJfZXRhZxgGIAEoCVIMcmVsYXlEaXJFdGFn');

@$core.Deprecated('Use activeChunkCursorDescriptor instead')
const ActiveChunkCursor$json = {
  '1': 'ActiveChunkCursor',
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
    {'1': 'epoch', '3': 3, '4': 1, '5': 4, '10': 'epoch'},
    {'1': 'tail_seq', '3': 4, '4': 1, '5': 4, '10': 'tailSeq'},
    {
      '1': 'known_chunk_hashes',
      '3': 5,
      '4': 3,
      '5': 12,
      '10': 'knownChunkHashes'
    },
    {'1': 'viewport_items', '3': 6, '4': 1, '5': 13, '10': 'viewportItems'},
    {'1': 'read_only', '3': 7, '4': 1, '5': 8, '10': 'readOnly'},
  ],
};

/// Descriptor for `ActiveChunkCursor`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List activeChunkCursorDescriptor = $convert.base64Decode(
    'ChFBY3RpdmVDaHVua0N1cnNvchIxCgVzY29wZRgBIAEoDjIbLmJhb2NvZGUudjMuU3luY1N0cm'
    'VhbVNjb3BlUgVzY29wZRIbCglzdHJlYW1faWQYAiABKAlSCHN0cmVhbUlkEhQKBWVwb2NoGAMg'
    'ASgEUgVlcG9jaBIZCgh0YWlsX3NlcRgEIAEoBFIHdGFpbFNlcRIsChJrbm93bl9jaHVua19oYX'
    'NoZXMYBSADKAxSEGtub3duQ2h1bmtIYXNoZXMSJQoOdmlld3BvcnRfaXRlbXMYBiABKA1SDXZp'
    'ZXdwb3J0SXRlbXMSGwoJcmVhZF9vbmx5GAcgASgIUghyZWFkT25seQ==');

@$core.Deprecated('Use syncHelloDescriptor instead')
const SyncHello$json = {
  '1': 'SyncHello',
  '2': [
    {'1': 'proto_version', '3': 1, '4': 1, '5': 13, '10': 'protoVersion'},
    {'1': 'capabilities', '3': 2, '4': 1, '5': 4, '10': 'capabilities'},
    {
      '1': 'supported_dicts',
      '3': 3,
      '4': 3,
      '5': 14,
      '6': '.baocode.v3.DictionaryId',
      '10': 'supportedDicts'
    },
    {
      '1': 'active_dict_sha256',
      '3': 4,
      '4': 1,
      '5': 12,
      '10': 'activeDictSha256'
    },
    {
      '1': 'device',
      '3': 5,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.DeviceSummary',
      '10': 'device'
    },
    {'1': 'catalog_epoch', '3': 6, '4': 1, '5': 4, '10': 'catalogEpoch'},
    {'1': 'catalog_seq', '3': 7, '4': 1, '5': 4, '10': 'catalogSeq'},
    {
      '1': 'etags',
      '3': 8,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.EtagCursor',
      '10': 'etags'
    },
    {
      '1': 'subscriptions',
      '3': 9,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.ActiveChunkCursor',
      '10': 'subscriptions'
    },
    {'1': 'push_hash', '3': 10, '4': 1, '5': 12, '10': 'pushHash'},
    {'1': 'me_hash', '3': 11, '4': 1, '5': 12, '10': 'meHash'},
    {'1': 'pairing_nonce', '3': 12, '4': 1, '5': 12, '10': 'pairingNonce'},
    {'1': 'pairing_token', '3': 13, '4': 1, '5': 12, '10': 'pairingToken'},
    {'1': 'pairing_request', '3': 14, '4': 1, '5': 8, '10': 'pairingRequest'},
    {'1': 'roster_head_ids', '3': 15, '4': 3, '5': 12, '10': 'rosterHeadIds'},
    {
      '1': 'known_policy_revision',
      '3': 16,
      '4': 1,
      '5': 4,
      '10': 'knownPolicyRevision'
    },
    {'1': 'away', '3': 17, '4': 1, '5': 8, '10': 'away'},
    {'1': 'attempt_id', '3': 19, '4': 1, '5': 9, '10': 'attemptId'},
    {
      '1': 'initial_catalog_limit',
      '3': 20,
      '4': 1,
      '5': 13,
      '10': 'initialCatalogLimit'
    },
    {'1': 'last_acked_op_id', '3': 21, '4': 1, '5': 12, '10': 'lastAckedOpId'},
  ],
  '9': [
    {'1': 18, '2': 19},
  ],
  '10': ['is_early_data'],
};

/// Descriptor for `SyncHello`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List syncHelloDescriptor = $convert.base64Decode(
    'CglTeW5jSGVsbG8SIwoNcHJvdG9fdmVyc2lvbhgBIAEoDVIMcHJvdG9WZXJzaW9uEiIKDGNhcG'
    'FiaWxpdGllcxgCIAEoBFIMY2FwYWJpbGl0aWVzEkEKD3N1cHBvcnRlZF9kaWN0cxgDIAMoDjIY'
    'LmJhb2NvZGUudjMuRGljdGlvbmFyeUlkUg5zdXBwb3J0ZWREaWN0cxIsChJhY3RpdmVfZGljdF'
    '9zaGEyNTYYBCABKAxSEGFjdGl2ZURpY3RTaGEyNTYSMQoGZGV2aWNlGAUgASgLMhkuYmFvY29k'
    'ZS52My5EZXZpY2VTdW1tYXJ5UgZkZXZpY2USIwoNY2F0YWxvZ19lcG9jaBgGIAEoBFIMY2F0YW'
    'xvZ0Vwb2NoEh8KC2NhdGFsb2dfc2VxGAcgASgEUgpjYXRhbG9nU2VxEiwKBWV0YWdzGAggASgL'
    'MhYuYmFvY29kZS52My5FdGFnQ3Vyc29yUgVldGFncxJDCg1zdWJzY3JpcHRpb25zGAkgAygLMh'
    '0uYmFvY29kZS52My5BY3RpdmVDaHVua0N1cnNvclINc3Vic2NyaXB0aW9ucxIbCglwdXNoX2hh'
    'c2gYCiABKAxSCHB1c2hIYXNoEhcKB21lX2hhc2gYCyABKAxSBm1lSGFzaBIjCg1wYWlyaW5nX2'
    '5vbmNlGAwgASgMUgxwYWlyaW5nTm9uY2USIwoNcGFpcmluZ190b2tlbhgNIAEoDFIMcGFpcmlu'
    'Z1Rva2VuEicKD3BhaXJpbmdfcmVxdWVzdBgOIAEoCFIOcGFpcmluZ1JlcXVlc3QSJgoPcm9zdG'
    'VyX2hlYWRfaWRzGA8gAygMUg1yb3N0ZXJIZWFkSWRzEjIKFWtub3duX3BvbGljeV9yZXZpc2lv'
    'bhgQIAEoBFITa25vd25Qb2xpY3lSZXZpc2lvbhISCgRhd2F5GBEgASgIUgRhd2F5Eh0KCmF0dG'
    'VtcHRfaWQYEyABKAlSCWF0dGVtcHRJZBIyChVpbml0aWFsX2NhdGFsb2dfbGltaXQYFCABKA1S'
    'E2luaXRpYWxDYXRhbG9nTGltaXQSJwoQbGFzdF9hY2tlZF9vcF9pZBgVIAEoDFINbGFzdEFja2'
    'VkT3BJZEoECBIQE1INaXNfZWFybHlfZGF0YQ==');

@$core.Deprecated('Use syncHelloAckDescriptor instead')
const SyncHelloAck$json = {
  '1': 'SyncHelloAck',
  '2': [
    {
      '1': 'status',
      '3': 1,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.SyncHelloStatus',
      '10': 'status'
    },
    {'1': 'proto_version', '3': 2, '4': 1, '5': 13, '10': 'protoVersion'},
    {
      '1': 'negotiated_capabilities',
      '3': 3,
      '4': 1,
      '5': 4,
      '10': 'negotiatedCapabilities'
    },
    {
      '1': 'active_dict_id',
      '3': 4,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.DictionaryId',
      '10': 'activeDictId'
    },
    {
      '1': 'active_dict_sha256',
      '3': 5,
      '4': 1,
      '5': 12,
      '10': 'activeDictSha256'
    },
    {
      '1': 'host',
      '3': 6,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.DeviceSummary',
      '10': 'host'
    },
    {'1': 'catalog_epoch', '3': 7, '4': 1, '5': 4, '10': 'catalogEpoch'},
    {'1': 'catalog_seq', '3': 8, '4': 1, '5': 4, '10': 'catalogSeq'},
    {
      '1': 'catalog_delta_available',
      '3': 9,
      '4': 1,
      '5': 8,
      '10': 'catalogDeltaAvailable'
    },
    {
      '1': 'current_etags',
      '3': 10,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.EtagCursor',
      '10': 'currentEtags'
    },
    {'1': 'need_push_update', '3': 11, '4': 1, '5': 8, '10': 'needPushUpdate'},
    {'1': 'need_me_update', '3': 12, '4': 1, '5': 8, '10': 'needMeUpdate'},
    {
      '1': 'granted_capabilities',
      '3': 13,
      '4': 3,
      '5': 9,
      '10': 'grantedCapabilities'
    },
    {
      '1': 'requestable_capabilities',
      '3': 14,
      '4': 3,
      '5': 9,
      '10': 'requestableCapabilities'
    },
    {'1': 'policy_revision', '3': 15, '4': 1, '5': 4, '10': 'policyRevision'},
    {'1': 'roster_head_ids', '3': 16, '4': 3, '5': 12, '10': 'rosterHeadIds'},
    {'1': 'pairing_nonce', '3': 17, '4': 1, '5': 12, '10': 'pairingNonce'},
    {
      '1': 'suggested_batch_ms',
      '3': 18,
      '4': 1,
      '5': 13,
      '10': 'suggestedBatchMs'
    },
    {
      '1': 'error',
      '3': 19,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ProtocolError',
      '10': 'error'
    },
    {
      '1': 'early_data_accepted',
      '3': 20,
      '4': 1,
      '5': 8,
      '10': 'earlyDataAccepted'
    },
    {'1': 'server_hello_us', '3': 21, '4': 1, '5': 13, '10': 'serverHelloUs'},
    {
      '1': 'control_max_frame_bytes',
      '3': 22,
      '4': 1,
      '5': 13,
      '10': 'controlMaxFrameBytes'
    },
    {
      '1': 'max_concurrent_bidi_streams',
      '3': 23,
      '4': 1,
      '5': 13,
      '10': 'maxConcurrentBidiStreams'
    },
  ],
};

/// Descriptor for `SyncHelloAck`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List syncHelloAckDescriptor = $convert.base64Decode(
    'CgxTeW5jSGVsbG9BY2sSMwoGc3RhdHVzGAEgASgOMhsuYmFvY29kZS52My5TeW5jSGVsbG9TdG'
    'F0dXNSBnN0YXR1cxIjCg1wcm90b192ZXJzaW9uGAIgASgNUgxwcm90b1ZlcnNpb24SNwoXbmVn'
    'b3RpYXRlZF9jYXBhYmlsaXRpZXMYAyABKARSFm5lZ290aWF0ZWRDYXBhYmlsaXRpZXMSPgoOYW'
    'N0aXZlX2RpY3RfaWQYBCABKA4yGC5iYW9jb2RlLnYzLkRpY3Rpb25hcnlJZFIMYWN0aXZlRGlj'
    'dElkEiwKEmFjdGl2ZV9kaWN0X3NoYTI1NhgFIAEoDFIQYWN0aXZlRGljdFNoYTI1NhItCgRob3'
    'N0GAYgASgLMhkuYmFvY29kZS52My5EZXZpY2VTdW1tYXJ5UgRob3N0EiMKDWNhdGFsb2dfZXBv'
    'Y2gYByABKARSDGNhdGFsb2dFcG9jaBIfCgtjYXRhbG9nX3NlcRgIIAEoBFIKY2F0YWxvZ1NlcR'
    'I2ChdjYXRhbG9nX2RlbHRhX2F2YWlsYWJsZRgJIAEoCFIVY2F0YWxvZ0RlbHRhQXZhaWxhYmxl'
    'EjsKDWN1cnJlbnRfZXRhZ3MYCiABKAsyFi5iYW9jb2RlLnYzLkV0YWdDdXJzb3JSDGN1cnJlbn'
    'RFdGFncxIoChBuZWVkX3B1c2hfdXBkYXRlGAsgASgIUg5uZWVkUHVzaFVwZGF0ZRIkCg5uZWVk'
    'X21lX3VwZGF0ZRgMIAEoCFIMbmVlZE1lVXBkYXRlEjEKFGdyYW50ZWRfY2FwYWJpbGl0aWVzGA'
    '0gAygJUhNncmFudGVkQ2FwYWJpbGl0aWVzEjkKGHJlcXVlc3RhYmxlX2NhcGFiaWxpdGllcxgO'
    'IAMoCVIXcmVxdWVzdGFibGVDYXBhYmlsaXRpZXMSJwoPcG9saWN5X3JldmlzaW9uGA8gASgEUg'
    '5wb2xpY3lSZXZpc2lvbhImCg9yb3N0ZXJfaGVhZF9pZHMYECADKAxSDXJvc3RlckhlYWRJZHMS'
    'IwoNcGFpcmluZ19ub25jZRgRIAEoDFIMcGFpcmluZ05vbmNlEiwKEnN1Z2dlc3RlZF9iYXRjaF'
    '9tcxgSIAEoDVIQc3VnZ2VzdGVkQmF0Y2hNcxIvCgVlcnJvchgTIAEoCzIZLmJhb2NvZGUudjMu'
    'UHJvdG9jb2xFcnJvclIFZXJyb3ISLgoTZWFybHlfZGF0YV9hY2NlcHRlZBgUIAEoCFIRZWFybH'
    'lEYXRhQWNjZXB0ZWQSJgoPc2VydmVyX2hlbGxvX3VzGBUgASgNUg1zZXJ2ZXJIZWxsb1VzEjUK'
    'F2NvbnRyb2xfbWF4X2ZyYW1lX2J5dGVzGBYgASgNUhRjb250cm9sTWF4RnJhbWVCeXRlcxI9Ch'
    'ttYXhfY29uY3VycmVudF9iaWRpX3N0cmVhbXMYFyABKA1SGG1heENvbmN1cnJlbnRCaWRpU3Ry'
    'ZWFtcw==');

@$core.Deprecated('Use awayStateUpdateDescriptor instead')
const AwayStateUpdate$json = {
  '1': 'AwayStateUpdate',
  '2': [
    {'1': 'away', '3': 1, '4': 1, '5': 8, '10': 'away'},
    {
      '1': 'client_catalog_seq',
      '3': 2,
      '4': 1,
      '5': 4,
      '10': 'clientCatalogSeq'
    },
  ],
};

/// Descriptor for `AwayStateUpdate`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List awayStateUpdateDescriptor = $convert.base64Decode(
    'Cg9Bd2F5U3RhdGVVcGRhdGUSEgoEYXdheRgBIAEoCFIEYXdheRIsChJjbGllbnRfY2F0YWxvZ1'
    '9zZXEYAiABKARSEGNsaWVudENhdGFsb2dTZXE=');
