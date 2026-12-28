// This is a generated file - do not edit.
//
// Generated from baocode/v3/mesh.proto.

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

@$core.Deprecated('Use governanceRoleDescriptor instead')
const GovernanceRole$json = {
  '1': 'GovernanceRole',
  '2': [
    {'1': 'GOVERNANCE_ROLE_UNSPECIFIED', '2': 0},
    {'1': 'GOVERNANCE_ROLE_ADMIN', '2': 1},
    {'1': 'GOVERNANCE_ROLE_MEMBER', '2': 2},
  ],
};

/// Descriptor for `GovernanceRole`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List governanceRoleDescriptor = $convert.base64Decode(
    'Cg5Hb3Zlcm5hbmNlUm9sZRIfChtHT1ZFUk5BTkNFX1JPTEVfVU5TUEVDSUZJRUQQABIZChVHT1'
    'ZFUk5BTkNFX1JPTEVfQURNSU4QARIaChZHT1ZFUk5BTkNFX1JPTEVfTUVNQkVSEAI=');

@$core.Deprecated('Use rosterOpTypeDescriptor instead')
const RosterOpType$json = {
  '1': 'RosterOpType',
  '2': [
    {'1': 'ROSTER_OP_TYPE_UNSPECIFIED', '2': 0},
    {'1': 'ROSTER_OP_TYPE_GROUP_CREATE', '2': 1},
    {'1': 'ROSTER_OP_TYPE_MEMBER_ADD', '2': 2},
    {'1': 'ROSTER_OP_TYPE_MEMBER_REVOKE', '2': 3},
    {'1': 'ROSTER_OP_TYPE_MEMBER_UPDATE_ROUTES', '2': 4},
  ],
};

/// Descriptor for `RosterOpType`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List rosterOpTypeDescriptor = $convert.base64Decode(
    'CgxSb3N0ZXJPcFR5cGUSHgoaUk9TVEVSX09QX1RZUEVfVU5TUEVDSUZJRUQQABIfChtST1NURV'
    'JfT1BfVFlQRV9HUk9VUF9DUkVBVEUQARIdChlST1NURVJfT1BfVFlQRV9NRU1CRVJfQUREEAIS'
    'IAocUk9TVEVSX09QX1RZUEVfTUVNQkVSX1JFVk9LRRADEicKI1JPU1RFUl9PUF9UWVBFX01FTU'
    'JFUl9VUERBVEVfUk9VVEVTEAQ=');

@$core.Deprecated('Use offlineReasonDescriptor instead')
const OfflineReason$json = {
  '1': 'OfflineReason',
  '2': [
    {'1': 'OFFLINE_REASON_UNSPECIFIED', '2': 0},
    {'1': 'OFFLINE_REASON_SLEEP', '2': 1},
    {'1': 'OFFLINE_REASON_QUIT', '2': 2},
    {'1': 'OFFLINE_REASON_RESTARTING', '2': 3},
    {'1': 'OFFLINE_REASON_NETWORK_LOST', '2': 4},
  ],
};

/// Descriptor for `OfflineReason`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List offlineReasonDescriptor = $convert.base64Decode(
    'Cg1PZmZsaW5lUmVhc29uEh4KGk9GRkxJTkVfUkVBU09OX1VOU1BFQ0lGSUVEEAASGAoUT0ZGTE'
    'lORV9SRUFTT05fU0xFRVAQARIXChNPRkZMSU5FX1JFQVNPTl9RVUlUEAISHQoZT0ZGTElORV9S'
    'RUFTT05fUkVTVEFSVElORxADEh8KG09GRkxJTkVfUkVBU09OX05FVFdPUktfTE9TVBAE');

@$core.Deprecated('Use capabilityGrantDurationDescriptor instead')
const CapabilityGrantDuration$json = {
  '1': 'CapabilityGrantDuration',
  '2': [
    {'1': 'CAPABILITY_GRANT_DURATION_UNSPECIFIED', '2': 0},
    {'1': 'CAPABILITY_GRANT_DURATION_ONCE', '2': 1},
    {'1': 'CAPABILITY_GRANT_DURATION_SESSION', '2': 2},
    {'1': 'CAPABILITY_GRANT_DURATION_PERMANENT', '2': 3},
  ],
};

/// Descriptor for `CapabilityGrantDuration`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List capabilityGrantDurationDescriptor = $convert.base64Decode(
    'ChdDYXBhYmlsaXR5R3JhbnREdXJhdGlvbhIpCiVDQVBBQklMSVRZX0dSQU5UX0RVUkFUSU9OX1'
    'VOU1BFQ0lGSUVEEAASIgoeQ0FQQUJJTElUWV9HUkFOVF9EVVJBVElPTl9PTkNFEAESJQohQ0FQ'
    'QUJJTElUWV9HUkFOVF9EVVJBVElPTl9TRVNTSU9OEAISJwojQ0FQQUJJTElUWV9HUkFOVF9EVV'
    'JBVElPTl9QRVJNQU5FTlQQAw==');

@$core.Deprecated('Use rendezvousKdfDescriptor instead')
const RendezvousKdf$json = {
  '1': 'RendezvousKdf',
  '2': [
    {'1': 'RENDEZVOUS_KDF_UNSPECIFIED', '2': 0},
    {'1': 'RENDEZVOUS_KDF_PAKE_CPACE', '2': 1},
    {'1': 'RENDEZVOUS_KDF_PAKE_SPAKE2', '2': 2},
    {'1': 'RENDEZVOUS_KDF_ARGON2ID', '2': 3},
  ],
};

/// Descriptor for `RendezvousKdf`. Decode as a `google.protobuf.EnumDescriptorProto`.
final $typed_data.Uint8List rendezvousKdfDescriptor = $convert.base64Decode(
    'Cg1SZW5kZXp2b3VzS2RmEh4KGlJFTkRFWlZPVVNfS0RGX1VOU1BFQ0lGSUVEEAASHQoZUkVORE'
    'VaVk9VU19LREZfUEFLRV9DUEFDRRABEh4KGlJFTkRFWlZPVVNfS0RGX1BBS0VfU1BBS0UyEAIS'
    'GwoXUkVOREVaVk9VU19LREZfQVJHT04ySUQQAw==');

@$core.Deprecated('Use signedEnvelopeDescriptor instead')
const SignedEnvelope$json = {
  '1': 'SignedEnvelope',
  '2': [
    {'1': 'domain', '3': 1, '4': 1, '5': 9, '10': 'domain'},
    {'1': 'signer_id', '3': 2, '4': 1, '5': 12, '10': 'signerId'},
    {'1': 'body', '3': 3, '4': 1, '5': 12, '10': 'body'},
    {'1': 'sig', '3': 4, '4': 1, '5': 12, '10': 'sig'},
  ],
};

/// Descriptor for `SignedEnvelope`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List signedEnvelopeDescriptor = $convert.base64Decode(
    'Cg5TaWduZWRFbnZlbG9wZRIWCgZkb21haW4YASABKAlSBmRvbWFpbhIbCglzaWduZXJfaWQYAi'
    'ABKAxSCHNpZ25lcklkEhIKBGJvZHkYAyABKAxSBGJvZHkSEAoDc2lnGAQgASgMUgNzaWc=');

@$core.Deprecated('Use deviceRecordDescriptor instead')
const DeviceRecord$json = {
  '1': 'DeviceRecord',
  '2': [
    {'1': 'device_id', '3': 1, '4': 1, '5': 12, '10': 'deviceId'},
    {
      '1': 'profile',
      '3': 2,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.ClientProfile',
      '10': 'profile'
    },
    {
      '1': 'governance',
      '3': 3,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.GovernanceRole',
      '10': 'governance'
    },
    {'1': 'os_kind', '3': 4, '4': 1, '5': 9, '10': 'osKind'},
    {'1': 'os_version', '3': 5, '4': 1, '5': 9, '10': 'osVersion'},
    {'1': 'name', '3': 6, '4': 1, '5': 9, '10': 'name'},
    {'1': 'app_version', '3': 7, '4': 1, '5': 9, '10': 'appVersion'},
    {'1': 'proto_version', '3': 8, '4': 1, '5': 13, '10': 'protoVersion'},
    {
      '1': 'routes',
      '3': 9,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.RelayHint',
      '10': 'routes'
    },
    {
      '1': 'capabilities_offered',
      '3': 10,
      '4': 3,
      '5': 9,
      '10': 'capabilitiesOffered'
    },
    {
      '1': 'run_state',
      '3': 11,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.HostRunState',
      '10': 'runState'
    },
    {'1': 'last_seen_at_ms', '3': 12, '4': 1, '5': 3, '10': 'lastSeenAtMs'},
    {
      '1': 'routes_updated_at_ms',
      '3': 13,
      '4': 1,
      '5': 3,
      '10': 'routesUpdatedAtMs'
    },
  ],
};

/// Descriptor for `DeviceRecord`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List deviceRecordDescriptor = $convert.base64Decode(
    'CgxEZXZpY2VSZWNvcmQSGwoJZGV2aWNlX2lkGAEgASgMUghkZXZpY2VJZBIzCgdwcm9maWxlGA'
    'IgASgOMhkuYmFvY29kZS52My5DbGllbnRQcm9maWxlUgdwcm9maWxlEjoKCmdvdmVybmFuY2UY'
    'AyABKA4yGi5iYW9jb2RlLnYzLkdvdmVybmFuY2VSb2xlUgpnb3Zlcm5hbmNlEhcKB29zX2tpbm'
    'QYBCABKAlSBm9zS2luZBIdCgpvc192ZXJzaW9uGAUgASgJUglvc1ZlcnNpb24SEgoEbmFtZRgG'
    'IAEoCVIEbmFtZRIfCgthcHBfdmVyc2lvbhgHIAEoCVIKYXBwVmVyc2lvbhIjCg1wcm90b192ZX'
    'JzaW9uGAggASgNUgxwcm90b1ZlcnNpb24SLQoGcm91dGVzGAkgASgLMhUuYmFvY29kZS52My5S'
    'ZWxheUhpbnRSBnJvdXRlcxIxChRjYXBhYmlsaXRpZXNfb2ZmZXJlZBgKIAMoCVITY2FwYWJpbG'
    'l0aWVzT2ZmZXJlZBI1CglydW5fc3RhdGUYCyABKA4yGC5iYW9jb2RlLnYzLkhvc3RSdW5TdGF0'
    'ZVIIcnVuU3RhdGUSJQoPbGFzdF9zZWVuX2F0X21zGAwgASgDUgxsYXN0U2VlbkF0TXMSLwoUcm'
    '91dGVzX3VwZGF0ZWRfYXRfbXMYDSABKANSEXJvdXRlc1VwZGF0ZWRBdE1z');

@$core.Deprecated('Use approvalBodyDescriptor instead')
const ApprovalBody$json = {
  '1': 'ApprovalBody',
  '2': [
    {
      '1': 'approver_device_id',
      '3': 1,
      '4': 1,
      '5': 12,
      '10': 'approverDeviceId'
    },
    {'1': 'target_device_id', '3': 2, '4': 1, '5': 12, '10': 'targetDeviceId'},
    {'1': 'group_id', '3': 3, '4': 1, '5': 12, '10': 'groupId'},
    {'1': 'ticket_id', '3': 4, '4': 1, '5': 12, '10': 'ticketId'},
    {'1': 'sas_code', '3': 5, '4': 1, '5': 9, '10': 'sasCode'},
    {'1': 'approved_at_ms', '3': 6, '4': 1, '5': 3, '10': 'approvedAtMs'},
  ],
};

/// Descriptor for `ApprovalBody`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List approvalBodyDescriptor = $convert.base64Decode(
    'CgxBcHByb3ZhbEJvZHkSLAoSYXBwcm92ZXJfZGV2aWNlX2lkGAEgASgMUhBhcHByb3ZlckRldm'
    'ljZUlkEigKEHRhcmdldF9kZXZpY2VfaWQYAiABKAxSDnRhcmdldERldmljZUlkEhkKCGdyb3Vw'
    'X2lkGAMgASgMUgdncm91cElkEhsKCXRpY2tldF9pZBgEIAEoDFIIdGlja2V0SWQSGQoIc2FzX2'
    'NvZGUYBSABKAlSB3Nhc0NvZGUSJAoOYXBwcm92ZWRfYXRfbXMYBiABKANSDGFwcHJvdmVkQXRN'
    'cw==');

@$core.Deprecated('Use approvalSignatureDescriptor instead')
const ApprovalSignature$json = {
  '1': 'ApprovalSignature',
  '2': [
    {
      '1': 'envelope',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.SignedEnvelope',
      '10': 'envelope'
    },
  ],
};

/// Descriptor for `ApprovalSignature`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List approvalSignatureDescriptor = $convert.base64Decode(
    'ChFBcHByb3ZhbFNpZ25hdHVyZRI2CghlbnZlbG9wZRgBIAEoCzIaLmJhb2NvZGUudjMuU2lnbm'
    'VkRW52ZWxvcGVSCGVudmVsb3Bl');

@$core.Deprecated('Use rosterEventBodyDescriptor instead')
const RosterEventBody$json = {
  '1': 'RosterEventBody',
  '2': [
    {'1': 'group_id', '3': 1, '4': 1, '5': 12, '10': 'groupId'},
    {'1': 'seq', '3': 2, '4': 1, '5': 4, '10': 'seq'},
    {'1': 'prev_event_ids', '3': 3, '4': 3, '5': 12, '10': 'prevEventIds'},
    {'1': 'ts_ms', '3': 4, '4': 1, '5': 3, '10': 'tsMs'},
    {'1': 'actor_id', '3': 5, '4': 1, '5': 12, '10': 'actorId'},
    {
      '1': 'op_type',
      '3': 6,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.RosterOpType',
      '10': 'opType'
    },
    {
      '1': 'group_create',
      '3': 10,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.GroupCreateOp',
      '9': 0,
      '10': 'groupCreate'
    },
    {
      '1': 'member_add',
      '3': 11,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.MemberAddOp',
      '9': 0,
      '10': 'memberAdd'
    },
    {
      '1': 'member_revoke',
      '3': 12,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.MemberRevokeOp',
      '9': 0,
      '10': 'memberRevoke'
    },
    {
      '1': 'update_routes',
      '3': 13,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.MemberUpdateRoutesOp',
      '9': 0,
      '10': 'updateRoutes'
    },
  ],
  '8': [
    {'1': 'op_payload'},
  ],
};

/// Descriptor for `RosterEventBody`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List rosterEventBodyDescriptor = $convert.base64Decode(
    'Cg9Sb3N0ZXJFdmVudEJvZHkSGQoIZ3JvdXBfaWQYASABKAxSB2dyb3VwSWQSEAoDc2VxGAIgAS'
    'gEUgNzZXESJAoOcHJldl9ldmVudF9pZHMYAyADKAxSDHByZXZFdmVudElkcxITCgV0c19tcxgE'
    'IAEoA1IEdHNNcxIZCghhY3Rvcl9pZBgFIAEoDFIHYWN0b3JJZBIxCgdvcF90eXBlGAYgASgOMh'
    'guYmFvY29kZS52My5Sb3N0ZXJPcFR5cGVSBm9wVHlwZRI+Cgxncm91cF9jcmVhdGUYCiABKAsy'
    'GS5iYW9jb2RlLnYzLkdyb3VwQ3JlYXRlT3BIAFILZ3JvdXBDcmVhdGUSOAoKbWVtYmVyX2FkZB'
    'gLIAEoCzIXLmJhb2NvZGUudjMuTWVtYmVyQWRkT3BIAFIJbWVtYmVyQWRkEkEKDW1lbWJlcl9y'
    'ZXZva2UYDCABKAsyGi5iYW9jb2RlLnYzLk1lbWJlclJldm9rZU9wSABSDG1lbWJlclJldm9rZR'
    'JHCg11cGRhdGVfcm91dGVzGA0gASgLMiAuYmFvY29kZS52My5NZW1iZXJVcGRhdGVSb3V0ZXNP'
    'cEgAUgx1cGRhdGVSb3V0ZXNCDAoKb3BfcGF5bG9hZA==');

@$core.Deprecated('Use rosterEventDescriptor instead')
const RosterEvent$json = {
  '1': 'RosterEvent',
  '2': [
    {'1': 'event_id', '3': 1, '4': 1, '5': 12, '10': 'eventId'},
    {
      '1': 'envelope',
      '3': 2,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.SignedEnvelope',
      '10': 'envelope'
    },
  ],
};

/// Descriptor for `RosterEvent`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List rosterEventDescriptor = $convert.base64Decode(
    'CgtSb3N0ZXJFdmVudBIZCghldmVudF9pZBgBIAEoDFIHZXZlbnRJZBI2CghlbnZlbG9wZRgCIA'
    'EoCzIaLmJhb2NvZGUudjMuU2lnbmVkRW52ZWxvcGVSCGVudmVsb3Bl');

@$core.Deprecated('Use groupCreateOpDescriptor instead')
const GroupCreateOp$json = {
  '1': 'GroupCreateOp',
  '2': [
    {'1': 'group_name', '3': 1, '4': 1, '5': 9, '10': 'groupName'},
    {
      '1': 'creator',
      '3': 2,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.DeviceRecord',
      '10': 'creator'
    },
  ],
};

/// Descriptor for `GroupCreateOp`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List groupCreateOpDescriptor = $convert.base64Decode(
    'Cg1Hcm91cENyZWF0ZU9wEh0KCmdyb3VwX25hbWUYASABKAlSCWdyb3VwTmFtZRIyCgdjcmVhdG'
    '9yGAIgASgLMhguYmFvY29kZS52My5EZXZpY2VSZWNvcmRSB2NyZWF0b3I=');

@$core.Deprecated('Use memberAddOpDescriptor instead')
const MemberAddOp$json = {
  '1': 'MemberAddOp',
  '2': [
    {
      '1': 'member',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.DeviceRecord',
      '10': 'member'
    },
    {
      '1': 'governance',
      '3': 2,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.GovernanceRole',
      '10': 'governance'
    },
    {
      '1': 'approval_proof',
      '3': 3,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ApprovalSignature',
      '10': 'approvalProof'
    },
  ],
};

/// Descriptor for `MemberAddOp`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List memberAddOpDescriptor = $convert.base64Decode(
    'CgtNZW1iZXJBZGRPcBIwCgZtZW1iZXIYASABKAsyGC5iYW9jb2RlLnYzLkRldmljZVJlY29yZF'
    'IGbWVtYmVyEjoKCmdvdmVybmFuY2UYAiABKA4yGi5iYW9jb2RlLnYzLkdvdmVybmFuY2VSb2xl'
    'Ugpnb3Zlcm5hbmNlEkQKDmFwcHJvdmFsX3Byb29mGAMgASgLMh0uYmFvY29kZS52My5BcHByb3'
    'ZhbFNpZ25hdHVyZVINYXBwcm92YWxQcm9vZg==');

@$core.Deprecated('Use memberRevokeOpDescriptor instead')
const MemberRevokeOp$json = {
  '1': 'MemberRevokeOp',
  '2': [
    {'1': 'target_device_id', '3': 1, '4': 1, '5': 12, '10': 'targetDeviceId'},
    {'1': 'reason', '3': 2, '4': 1, '5': 9, '10': 'reason'},
  ],
};

/// Descriptor for `MemberRevokeOp`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List memberRevokeOpDescriptor = $convert.base64Decode(
    'Cg5NZW1iZXJSZXZva2VPcBIoChB0YXJnZXRfZGV2aWNlX2lkGAEgASgMUg50YXJnZXREZXZpY2'
    'VJZBIWCgZyZWFzb24YAiABKAlSBnJlYXNvbg==');

@$core.Deprecated('Use memberUpdateRoutesOpDescriptor instead')
const MemberUpdateRoutesOp$json = {
  '1': 'MemberUpdateRoutesOp',
  '2': [
    {'1': 'device_id', '3': 1, '4': 1, '5': 12, '10': 'deviceId'},
    {
      '1': 'routes',
      '3': 2,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.RelayHint',
      '10': 'routes'
    },
  ],
};

/// Descriptor for `MemberUpdateRoutesOp`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List memberUpdateRoutesOpDescriptor = $convert.base64Decode(
    'ChRNZW1iZXJVcGRhdGVSb3V0ZXNPcBIbCglkZXZpY2VfaWQYASABKAxSCGRldmljZUlkEi0KBn'
    'JvdXRlcxgCIAEoCzIVLmJhb2NvZGUudjMuUmVsYXlIaW50UgZyb3V0ZXM=');

@$core.Deprecated('Use rosterSyncRequestDescriptor instead')
const RosterSyncRequest$json = {
  '1': 'RosterSyncRequest',
  '2': [
    {'1': 'group_id', '3': 1, '4': 1, '5': 12, '10': 'groupId'},
    {'1': 'head_event_ids', '3': 2, '4': 3, '5': 12, '10': 'headEventIds'},
  ],
};

/// Descriptor for `RosterSyncRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List rosterSyncRequestDescriptor = $convert.base64Decode(
    'ChFSb3N0ZXJTeW5jUmVxdWVzdBIZCghncm91cF9pZBgBIAEoDFIHZ3JvdXBJZBIkCg5oZWFkX2'
    'V2ZW50X2lkcxgCIAMoDFIMaGVhZEV2ZW50SWRz');

@$core.Deprecated('Use rosterSyncResponseDescriptor instead')
const RosterSyncResponse$json = {
  '1': 'RosterSyncResponse',
  '2': [
    {'1': 'group_id', '3': 1, '4': 1, '5': 12, '10': 'groupId'},
    {'1': 'head_event_ids', '3': 2, '4': 3, '5': 12, '10': 'headEventIds'},
    {
      '1': 'missing_events',
      '3': 3,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.RosterEvent',
      '10': 'missingEvents'
    },
    {'1': 'conflict_hold', '3': 4, '4': 1, '5': 8, '10': 'conflictHold'},
    {'1': 'conflict_detail', '3': 5, '4': 1, '5': 9, '10': 'conflictDetail'},
  ],
};

/// Descriptor for `RosterSyncResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List rosterSyncResponseDescriptor = $convert.base64Decode(
    'ChJSb3N0ZXJTeW5jUmVzcG9uc2USGQoIZ3JvdXBfaWQYASABKAxSB2dyb3VwSWQSJAoOaGVhZF'
    '9ldmVudF9pZHMYAiADKAxSDGhlYWRFdmVudElkcxI+Cg5taXNzaW5nX2V2ZW50cxgDIAMoCzIX'
    'LmJhb2NvZGUudjMuUm9zdGVyRXZlbnRSDW1pc3NpbmdFdmVudHMSIwoNY29uZmxpY3RfaG9sZB'
    'gEIAEoCFIMY29uZmxpY3RIb2xkEicKD2NvbmZsaWN0X2RldGFpbBgFIAEoCVIOY29uZmxpY3RE'
    'ZXRhaWw=');

@$core.Deprecated('Use sasChallengeDescriptor instead')
const SasChallenge$json = {
  '1': 'SasChallenge',
  '2': [
    {'1': 'local_nonce', '3': 1, '4': 1, '5': 12, '10': 'localNonce'},
    {'1': 'remote_nonce', '3': 2, '4': 1, '5': 12, '10': 'remoteNonce'},
    {'1': 'sas_code', '3': 3, '4': 1, '5': 9, '10': 'sasCode'},
    {'1': 'expires_at_ms', '3': 4, '4': 1, '5': 3, '10': 'expiresAtMs'},
  ],
};

/// Descriptor for `SasChallenge`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List sasChallengeDescriptor = $convert.base64Decode(
    'CgxTYXNDaGFsbGVuZ2USHwoLbG9jYWxfbm9uY2UYASABKAxSCmxvY2FsTm9uY2USIQoMcmVtb3'
    'RlX25vbmNlGAIgASgMUgtyZW1vdGVOb25jZRIZCghzYXNfY29kZRgDIAEoCVIHc2FzQ29kZRIi'
    'Cg1leHBpcmVzX2F0X21zGAQgASgDUgtleHBpcmVzQXRNcw==');

@$core.Deprecated('Use rendezvousOfferDescriptor instead')
const RendezvousOffer$json = {
  '1': 'RendezvousOffer',
  '2': [
    {'1': 'pubkey', '3': 1, '4': 1, '5': 12, '10': 'pubkey'},
    {'1': 'device_name', '3': 2, '4': 1, '5': 9, '10': 'deviceName'},
    {
      '1': 'profile',
      '3': 3,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.ClientProfile',
      '10': 'profile'
    },
    {
      '1': 'routes',
      '3': 4,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.RelayHint',
      '10': 'routes'
    },
    {'1': 'pair_token', '3': 5, '4': 1, '5': 12, '10': 'pairToken'},
    {'1': 'group_id', '3': 6, '4': 1, '5': 12, '10': 'groupId'},
    {'1': 'ephemeral_nonce', '3': 7, '4': 1, '5': 12, '10': 'ephemeralNonce'},
    {'1': 'expires_at_ms', '3': 8, '4': 1, '5': 3, '10': 'expiresAtMs'},
  ],
};

/// Descriptor for `RendezvousOffer`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List rendezvousOfferDescriptor = $convert.base64Decode(
    'Cg9SZW5kZXp2b3VzT2ZmZXISFgoGcHVia2V5GAEgASgMUgZwdWJrZXkSHwoLZGV2aWNlX25hbW'
    'UYAiABKAlSCmRldmljZU5hbWUSMwoHcHJvZmlsZRgDIAEoDjIZLmJhb2NvZGUudjMuQ2xpZW50'
    'UHJvZmlsZVIHcHJvZmlsZRItCgZyb3V0ZXMYBCABKAsyFS5iYW9jb2RlLnYzLlJlbGF5SGludF'
    'IGcm91dGVzEh0KCnBhaXJfdG9rZW4YBSABKAxSCXBhaXJUb2tlbhIZCghncm91cF9pZBgGIAEo'
    'DFIHZ3JvdXBJZBInCg9lcGhlbWVyYWxfbm9uY2UYByABKAxSDmVwaGVtZXJhbE5vbmNlEiIKDW'
    'V4cGlyZXNfYXRfbXMYCCABKANSC2V4cGlyZXNBdE1z');

@$core.Deprecated('Use rendezvousEnvelopeDescriptor instead')
const RendezvousEnvelope$json = {
  '1': 'RendezvousEnvelope',
  '2': [
    {'1': 'slot', '3': 9, '4': 1, '5': 9, '10': 'slot'},
    {
      '1': 'kdf',
      '3': 3,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.RendezvousKdf',
      '10': 'kdf'
    },
    {'1': 'salt', '3': 4, '4': 1, '5': 12, '10': 'salt'},
    {'1': 'pake_msg', '3': 5, '4': 1, '5': 12, '10': 'pakeMsg'},
    {'1': 'nonce', '3': 6, '4': 1, '5': 12, '10': 'nonce'},
    {'1': 'ciphertext', '3': 7, '4': 1, '5': 12, '10': 'ciphertext'},
    {'1': 'ttl_seconds', '3': 8, '4': 1, '5': 13, '10': 'ttlSeconds'},
  ],
  '9': [
    {'1': 1, '2': 2},
    {'1': 2, '2': 3},
  ],
  '10': ['mailbox_id'],
};

/// Descriptor for `RendezvousEnvelope`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List rendezvousEnvelopeDescriptor = $convert.base64Decode(
    'ChJSZW5kZXp2b3VzRW52ZWxvcGUSEgoEc2xvdBgJIAEoCVIEc2xvdBIrCgNrZGYYAyABKA4yGS'
    '5iYW9jb2RlLnYzLlJlbmRlenZvdXNLZGZSA2tkZhISCgRzYWx0GAQgASgMUgRzYWx0EhkKCHBh'
    'a2VfbXNnGAUgASgMUgdwYWtlTXNnEhQKBW5vbmNlGAYgASgMUgVub25jZRIeCgpjaXBoZXJ0ZX'
    'h0GAcgASgMUgpjaXBoZXJ0ZXh0Eh8KC3R0bF9zZWNvbmRzGAggASgNUgp0dGxTZWNvbmRzSgQI'
    'ARACSgQIAhADUgptYWlsYm94X2lk');

@$core.Deprecated('Use approvalTicketDescriptor instead')
const ApprovalTicket$json = {
  '1': 'ApprovalTicket',
  '2': [
    {'1': 'ticket_id', '3': 1, '4': 1, '5': 12, '10': 'ticketId'},
    {
      '1': 'requester',
      '3': 2,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.DeviceRecord',
      '10': 'requester'
    },
    {'1': 'target_host_id', '3': 3, '4': 1, '5': 12, '10': 'targetHostId'},
    {'1': 'group_id', '3': 4, '4': 1, '5': 12, '10': 'groupId'},
    {'1': 'sas_code', '3': 5, '4': 1, '5': 9, '10': 'sasCode'},
    {
      '1': 'requested_capabilities',
      '3': 6,
      '4': 3,
      '5': 9,
      '10': 'requestedCapabilities'
    },
    {'1': 'created_at_ms', '3': 7, '4': 1, '5': 3, '10': 'createdAtMs'},
    {'1': 'expires_at_ms', '3': 8, '4': 1, '5': 3, '10': 'expiresAtMs'},
  ],
};

/// Descriptor for `ApprovalTicket`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List approvalTicketDescriptor = $convert.base64Decode(
    'Cg5BcHByb3ZhbFRpY2tldBIbCgl0aWNrZXRfaWQYASABKAxSCHRpY2tldElkEjYKCXJlcXVlc3'
    'RlchgCIAEoCzIYLmJhb2NvZGUudjMuRGV2aWNlUmVjb3JkUglyZXF1ZXN0ZXISJAoOdGFyZ2V0'
    'X2hvc3RfaWQYAyABKAxSDHRhcmdldEhvc3RJZBIZCghncm91cF9pZBgEIAEoDFIHZ3JvdXBJZB'
    'IZCghzYXNfY29kZRgFIAEoCVIHc2FzQ29kZRI1ChZyZXF1ZXN0ZWRfY2FwYWJpbGl0aWVzGAYg'
    'AygJUhVyZXF1ZXN0ZWRDYXBhYmlsaXRpZXMSIgoNY3JlYXRlZF9hdF9tcxgHIAEoA1ILY3JlYX'
    'RlZEF0TXMSIgoNZXhwaXJlc19hdF9tcxgIIAEoA1ILZXhwaXJlc0F0TXM=');

@$core.Deprecated('Use presenceBeaconBodyDescriptor instead')
const PresenceBeaconBody$json = {
  '1': 'PresenceBeaconBody',
  '2': [
    {'1': 'device_id', '3': 1, '4': 1, '5': 12, '10': 'deviceId'},
    {'1': 'group_id', '3': 2, '4': 1, '5': 12, '10': 'groupId'},
    {
      '1': 'run_state',
      '3': 3,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.HostRunState',
      '10': 'runState'
    },
    {'1': 'seq', '3': 4, '4': 1, '5': 4, '10': 'seq'},
    {'1': 'ttl_seconds', '3': 5, '4': 1, '5': 13, '10': 'ttlSeconds'},
    {
      '1': 'routes',
      '3': 6,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.RelayHint',
      '10': 'routes'
    },
    {'1': 'ts_ms', '3': 7, '4': 1, '5': 3, '10': 'tsMs'},
  ],
};

/// Descriptor for `PresenceBeaconBody`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List presenceBeaconBodyDescriptor = $convert.base64Decode(
    'ChJQcmVzZW5jZUJlYWNvbkJvZHkSGwoJZGV2aWNlX2lkGAEgASgMUghkZXZpY2VJZBIZCghncm'
    '91cF9pZBgCIAEoDFIHZ3JvdXBJZBI1CglydW5fc3RhdGUYAyABKA4yGC5iYW9jb2RlLnYzLkhv'
    'c3RSdW5TdGF0ZVIIcnVuU3RhdGUSEAoDc2VxGAQgASgEUgNzZXESHwoLdHRsX3NlY29uZHMYBS'
    'ABKA1SCnR0bFNlY29uZHMSLQoGcm91dGVzGAYgASgLMhUuYmFvY29kZS52My5SZWxheUhpbnRS'
    'BnJvdXRlcxITCgV0c19tcxgHIAEoA1IEdHNNcw==');

@$core.Deprecated('Use presenceBeaconDescriptor instead')
const PresenceBeacon$json = {
  '1': 'PresenceBeacon',
  '2': [
    {
      '1': 'envelope',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.SignedEnvelope',
      '10': 'envelope'
    },
  ],
};

/// Descriptor for `PresenceBeacon`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List presenceBeaconDescriptor = $convert.base64Decode(
    'Cg5QcmVzZW5jZUJlYWNvbhI2CghlbnZlbG9wZRgBIAEoCzIaLmJhb2NvZGUudjMuU2lnbmVkRW'
    '52ZWxvcGVSCGVudmVsb3Bl');

@$core.Deprecated('Use goingOfflineBodyDescriptor instead')
const GoingOfflineBody$json = {
  '1': 'GoingOfflineBody',
  '2': [
    {'1': 'device_id', '3': 1, '4': 1, '5': 12, '10': 'deviceId'},
    {'1': 'group_id', '3': 2, '4': 1, '5': 12, '10': 'groupId'},
    {'1': 'nonce', '3': 3, '4': 1, '5': 12, '10': 'nonce'},
    {
      '1': 'reason',
      '3': 4,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.OfflineReason',
      '10': 'reason'
    },
    {'1': 'at_ms', '3': 5, '4': 1, '5': 3, '10': 'atMs'},
  ],
};

/// Descriptor for `GoingOfflineBody`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List goingOfflineBodyDescriptor = $convert.base64Decode(
    'ChBHb2luZ09mZmxpbmVCb2R5EhsKCWRldmljZV9pZBgBIAEoDFIIZGV2aWNlSWQSGQoIZ3JvdX'
    'BfaWQYAiABKAxSB2dyb3VwSWQSFAoFbm9uY2UYAyABKAxSBW5vbmNlEjEKBnJlYXNvbhgEIAEo'
    'DjIZLmJhb2NvZGUudjMuT2ZmbGluZVJlYXNvblIGcmVhc29uEhMKBWF0X21zGAUgASgDUgRhdE'
    '1z');

@$core.Deprecated('Use goingOfflineNoticeDescriptor instead')
const GoingOfflineNotice$json = {
  '1': 'GoingOfflineNotice',
  '2': [
    {
      '1': 'envelope',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.SignedEnvelope',
      '10': 'envelope'
    },
  ],
};

/// Descriptor for `GoingOfflineNotice`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List goingOfflineNoticeDescriptor = $convert.base64Decode(
    'ChJHb2luZ09mZmxpbmVOb3RpY2USNgoIZW52ZWxvcGUYASABKAsyGi5iYW9jb2RlLnYzLlNpZ2'
    '5lZEVudmVsb3BlUghlbnZlbG9wZQ==');

@$core.Deprecated('Use capabilityGrantDescriptor instead')
const CapabilityGrant$json = {
  '1': 'CapabilityGrant',
  '2': [
    {'1': 'scope', '3': 1, '4': 1, '5': 9, '10': 'scope'},
    {'1': 'enabled', '3': 2, '4': 1, '5': 8, '10': 'enabled'},
    {
      '1': 'duration',
      '3': 3,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.CapabilityGrantDuration',
      '10': 'duration'
    },
    {'1': 'allowlist', '3': 4, '4': 3, '5': 9, '10': 'allowlist'},
    {'1': 'max_hops', '3': 5, '4': 1, '5': 13, '10': 'maxHops'},
    {'1': 'max_role', '3': 6, '4': 1, '5': 9, '10': 'maxRole'},
    {'1': 'granted_at_ms', '3': 7, '4': 1, '5': 3, '10': 'grantedAtMs'},
    {'1': 'expires_at_ms', '3': 8, '4': 1, '5': 3, '10': 'expiresAtMs'},
  ],
};

/// Descriptor for `CapabilityGrant`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List capabilityGrantDescriptor = $convert.base64Decode(
    'Cg9DYXBhYmlsaXR5R3JhbnQSFAoFc2NvcGUYASABKAlSBXNjb3BlEhgKB2VuYWJsZWQYAiABKA'
    'hSB2VuYWJsZWQSPwoIZHVyYXRpb24YAyABKA4yIy5iYW9jb2RlLnYzLkNhcGFiaWxpdHlHcmFu'
    'dER1cmF0aW9uUghkdXJhdGlvbhIcCglhbGxvd2xpc3QYBCADKAlSCWFsbG93bGlzdBIZCghtYX'
    'hfaG9wcxgFIAEoDVIHbWF4SG9wcxIZCghtYXhfcm9sZRgGIAEoCVIHbWF4Um9sZRIiCg1ncmFu'
    'dGVkX2F0X21zGAcgASgDUgtncmFudGVkQXRNcxIiCg1leHBpcmVzX2F0X21zGAggASgDUgtleH'
    'BpcmVzQXRNcw==');

@$core.Deprecated('Use capabilityPolicyDescriptor instead')
const CapabilityPolicy$json = {
  '1': 'CapabilityPolicy',
  '2': [
    {'1': 'peer_device_id', '3': 1, '4': 1, '5': 12, '10': 'peerDeviceId'},
    {'1': 'policy_revision', '3': 2, '4': 1, '5': 4, '10': 'policyRevision'},
    {
      '1': 'grants',
      '3': 3,
      '4': 3,
      '5': 11,
      '6': '.baocode.v3.CapabilityGrant',
      '10': 'grants'
    },
  ],
};

/// Descriptor for `CapabilityPolicy`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List capabilityPolicyDescriptor = $convert.base64Decode(
    'ChBDYXBhYmlsaXR5UG9saWN5EiQKDnBlZXJfZGV2aWNlX2lkGAEgASgMUgxwZWVyRGV2aWNlSW'
    'QSJwoPcG9saWN5X3JldmlzaW9uGAIgASgEUg5wb2xpY3lSZXZpc2lvbhIzCgZncmFudHMYAyAD'
    'KAsyGy5iYW9jb2RlLnYzLkNhcGFiaWxpdHlHcmFudFIGZ3JhbnRz');

@$core.Deprecated('Use capabilityRequestDescriptor instead')
const CapabilityRequest$json = {
  '1': 'CapabilityRequest',
  '2': [
    {'1': 'scope', '3': 1, '4': 1, '5': 9, '10': 'scope'},
    {'1': 'scope_detail', '3': 2, '4': 1, '5': 9, '10': 'scopeDetail'},
    {
      '1': 'requested_duration',
      '3': 3,
      '4': 1,
      '5': 14,
      '6': '.baocode.v3.CapabilityGrantDuration',
      '10': 'requestedDuration'
    },
    {'1': 'reason', '3': 4, '4': 1, '5': 9, '10': 'reason'},
    {
      '1': 'requested_allowlist',
      '3': 5,
      '4': 3,
      '5': 9,
      '10': 'requestedAllowlist'
    },
  ],
};

/// Descriptor for `CapabilityRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List capabilityRequestDescriptor = $convert.base64Decode(
    'ChFDYXBhYmlsaXR5UmVxdWVzdBIUCgVzY29wZRgBIAEoCVIFc2NvcGUSIQoMc2NvcGVfZGV0YW'
    'lsGAIgASgJUgtzY29wZURldGFpbBJSChJyZXF1ZXN0ZWRfZHVyYXRpb24YAyABKA4yIy5iYW9j'
    'b2RlLnYzLkNhcGFiaWxpdHlHcmFudER1cmF0aW9uUhFyZXF1ZXN0ZWREdXJhdGlvbhIWCgZyZW'
    'Fzb24YBCABKAlSBnJlYXNvbhIvChNyZXF1ZXN0ZWRfYWxsb3dsaXN0GAUgAygJUhJyZXF1ZXN0'
    'ZWRBbGxvd2xpc3Q=');

@$core.Deprecated('Use capabilityDecisionDescriptor instead')
const CapabilityDecision$json = {
  '1': 'CapabilityDecision',
  '2': [
    {'1': 'scope', '3': 1, '4': 1, '5': 9, '10': 'scope'},
    {'1': 'approved', '3': 2, '4': 1, '5': 8, '10': 'approved'},
    {
      '1': 'grant',
      '3': 3,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.CapabilityGrant',
      '10': 'grant'
    },
    {
      '1': 'new_policy_revision',
      '3': 4,
      '4': 1,
      '5': 4,
      '10': 'newPolicyRevision'
    },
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

/// Descriptor for `CapabilityDecision`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List capabilityDecisionDescriptor = $convert.base64Decode(
    'ChJDYXBhYmlsaXR5RGVjaXNpb24SFAoFc2NvcGUYASABKAlSBXNjb3BlEhoKCGFwcHJvdmVkGA'
    'IgASgIUghhcHByb3ZlZBIxCgVncmFudBgDIAEoCzIbLmJhb2NvZGUudjMuQ2FwYWJpbGl0eUdy'
    'YW50UgVncmFudBIuChNuZXdfcG9saWN5X3JldmlzaW9uGAQgASgEUhFuZXdQb2xpY3lSZXZpc2'
    'lvbhIvCgVlcnJvchgFIAEoCzIZLmJhb2NvZGUudjMuUHJvdG9jb2xFcnJvclIFZXJyb3I=');

@$core.Deprecated('Use policyChangedEventDescriptor instead')
const PolicyChangedEvent$json = {
  '1': 'PolicyChangedEvent',
  '2': [
    {'1': 'policy_revision', '3': 1, '4': 1, '5': 4, '10': 'policyRevision'},
    {
      '1': 'granted_capabilities',
      '3': 2,
      '4': 3,
      '5': 9,
      '10': 'grantedCapabilities'
    },
    {
      '1': 'revoked_capabilities',
      '3': 3,
      '4': 3,
      '5': 9,
      '10': 'revokedCapabilities'
    },
    {'1': 'peer_revoked', '3': 4, '4': 1, '5': 8, '10': 'peerRevoked'},
    {
      '1': 'reason',
      '3': 5,
      '4': 1,
      '5': 11,
      '6': '.baocode.v3.ProtocolError',
      '10': 'reason'
    },
  ],
};

/// Descriptor for `PolicyChangedEvent`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List policyChangedEventDescriptor = $convert.base64Decode(
    'ChJQb2xpY3lDaGFuZ2VkRXZlbnQSJwoPcG9saWN5X3JldmlzaW9uGAEgASgEUg5wb2xpY3lSZX'
    'Zpc2lvbhIxChRncmFudGVkX2NhcGFiaWxpdGllcxgCIAMoCVITZ3JhbnRlZENhcGFiaWxpdGll'
    'cxIxChRyZXZva2VkX2NhcGFiaWxpdGllcxgDIAMoCVITcmV2b2tlZENhcGFiaWxpdGllcxIhCg'
    'xwZWVyX3Jldm9rZWQYBCABKAhSC3BlZXJSZXZva2VkEjEKBnJlYXNvbhgFIAEoCzIZLmJhb2Nv'
    'ZGUudjMuUHJvdG9jb2xFcnJvclIGcmVhc29u');
