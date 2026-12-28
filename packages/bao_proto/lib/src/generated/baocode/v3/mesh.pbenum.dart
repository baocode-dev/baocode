// This is a generated file - do not edit.
//
// Generated from baocode/v3/mesh.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;

import 'package:protobuf/protobuf.dart' as $pb;

/// GovernanceRole separates privileged administrators from non-admin nodes inside
/// a decentralized Mesh group (#1130).
///
/// Invariant: headless development machines default to GOVERNANCE_ROLE_MEMBER
/// and MUST NOT approve new members or revoke administrators.
class GovernanceRole extends $pb.ProtobufEnum {
  static const GovernanceRole GOVERNANCE_ROLE_UNSPECIFIED =
      GovernanceRole._(0, _omitEnumNames ? '' : 'GOVERNANCE_ROLE_UNSPECIFIED');
  static const GovernanceRole GOVERNANCE_ROLE_ADMIN =
      GovernanceRole._(1, _omitEnumNames ? '' : 'GOVERNANCE_ROLE_ADMIN');
  static const GovernanceRole GOVERNANCE_ROLE_MEMBER =
      GovernanceRole._(2, _omitEnumNames ? '' : 'GOVERNANCE_ROLE_MEMBER');

  static const $core.List<GovernanceRole> values = <GovernanceRole>[
    GOVERNANCE_ROLE_UNSPECIFIED,
    GOVERNANCE_ROLE_ADMIN,
    GOVERNANCE_ROLE_MEMBER,
  ];

  static final $core.List<GovernanceRole?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 2);
  static GovernanceRole? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const GovernanceRole._(super.value, super.name);
}

/// RosterOpType enumerates operations recorded in the Ed25519-signed causal
/// Mesh group roster log.
class RosterOpType extends $pb.ProtobufEnum {
  static const RosterOpType ROSTER_OP_TYPE_UNSPECIFIED =
      RosterOpType._(0, _omitEnumNames ? '' : 'ROSTER_OP_TYPE_UNSPECIFIED');
  static const RosterOpType ROSTER_OP_TYPE_GROUP_CREATE =
      RosterOpType._(1, _omitEnumNames ? '' : 'ROSTER_OP_TYPE_GROUP_CREATE');
  static const RosterOpType ROSTER_OP_TYPE_MEMBER_ADD =
      RosterOpType._(2, _omitEnumNames ? '' : 'ROSTER_OP_TYPE_MEMBER_ADD');
  static const RosterOpType ROSTER_OP_TYPE_MEMBER_REVOKE =
      RosterOpType._(3, _omitEnumNames ? '' : 'ROSTER_OP_TYPE_MEMBER_REVOKE');
  static const RosterOpType ROSTER_OP_TYPE_MEMBER_UPDATE_ROUTES =
      RosterOpType._(
          4, _omitEnumNames ? '' : 'ROSTER_OP_TYPE_MEMBER_UPDATE_ROUTES');

  static const $core.List<RosterOpType> values = <RosterOpType>[
    ROSTER_OP_TYPE_UNSPECIFIED,
    ROSTER_OP_TYPE_GROUP_CREATE,
    ROSTER_OP_TYPE_MEMBER_ADD,
    ROSTER_OP_TYPE_MEMBER_REVOKE,
    ROSTER_OP_TYPE_MEMBER_UPDATE_ROUTES,
  ];

  static final $core.List<RosterOpType?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static RosterOpType? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const RosterOpType._(super.value, super.name);
}

/// OfflineReason explains why a peer emitted a graceful GoingOfflineNotice.
class OfflineReason extends $pb.ProtobufEnum {
  static const OfflineReason OFFLINE_REASON_UNSPECIFIED =
      OfflineReason._(0, _omitEnumNames ? '' : 'OFFLINE_REASON_UNSPECIFIED');
  static const OfflineReason OFFLINE_REASON_SLEEP =
      OfflineReason._(1, _omitEnumNames ? '' : 'OFFLINE_REASON_SLEEP');
  static const OfflineReason OFFLINE_REASON_QUIT =
      OfflineReason._(2, _omitEnumNames ? '' : 'OFFLINE_REASON_QUIT');
  static const OfflineReason OFFLINE_REASON_RESTARTING =
      OfflineReason._(3, _omitEnumNames ? '' : 'OFFLINE_REASON_RESTARTING');
  static const OfflineReason OFFLINE_REASON_NETWORK_LOST =
      OfflineReason._(4, _omitEnumNames ? '' : 'OFFLINE_REASON_NETWORK_LOST');

  static const $core.List<OfflineReason> values = <OfflineReason>[
    OFFLINE_REASON_UNSPECIFIED,
    OFFLINE_REASON_SLEEP,
    OFFLINE_REASON_QUIT,
    OFFLINE_REASON_RESTARTING,
    OFFLINE_REASON_NETWORK_LOST,
  ];

  static final $core.List<OfflineReason?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static OfflineReason? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const OfflineReason._(super.value, super.name);
}

/// CapabilityGrantDuration controls how long an approved capability expansion
/// remains effective.
class CapabilityGrantDuration extends $pb.ProtobufEnum {
  static const CapabilityGrantDuration CAPABILITY_GRANT_DURATION_UNSPECIFIED =
      CapabilityGrantDuration._(
          0, _omitEnumNames ? '' : 'CAPABILITY_GRANT_DURATION_UNSPECIFIED');
  static const CapabilityGrantDuration CAPABILITY_GRANT_DURATION_ONCE =
      CapabilityGrantDuration._(
          1, _omitEnumNames ? '' : 'CAPABILITY_GRANT_DURATION_ONCE');
  static const CapabilityGrantDuration CAPABILITY_GRANT_DURATION_SESSION =
      CapabilityGrantDuration._(
          2, _omitEnumNames ? '' : 'CAPABILITY_GRANT_DURATION_SESSION');
  static const CapabilityGrantDuration CAPABILITY_GRANT_DURATION_PERMANENT =
      CapabilityGrantDuration._(
          3, _omitEnumNames ? '' : 'CAPABILITY_GRANT_DURATION_PERMANENT');

  static const $core.List<CapabilityGrantDuration> values =
      <CapabilityGrantDuration>[
    CAPABILITY_GRANT_DURATION_UNSPECIFIED,
    CAPABILITY_GRANT_DURATION_ONCE,
    CAPABILITY_GRANT_DURATION_SESSION,
    CAPABILITY_GRANT_DURATION_PERMANENT,
  ];

  static final $core.List<CapabilityGrantDuration?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 3);
  static CapabilityGrantDuration? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const CapabilityGrantDuration._(super.value, super.name);
}

/// RendezvousKdf identifies the key-derivation / PAKE mode used for ephemeral
/// /v1/rendezvous pairing bootstrap (#1130).
class RendezvousKdf extends $pb.ProtobufEnum {
  static const RendezvousKdf RENDEZVOUS_KDF_UNSPECIFIED =
      RendezvousKdf._(0, _omitEnumNames ? '' : 'RENDEZVOUS_KDF_UNSPECIFIED');

  /// Password-Authenticated Key Exchange (CPace / SPAKE2) — preferred M3 wire
  /// mechanism. PAKE prevents a passive or active relay from recovering the
  /// negotiated session key or forging an exchange without participating online.
  /// NOTE: Because lookup slots are derived from the short code with fixed
  /// domain-separated salts via Argon2id, any captured slot still acts as a
  /// ~40-bit offline oracle against a malicious relay. True MITM resistance
  /// always relies on mandatory dual-end 6-digit SAS verification + explicit
  /// human approval.
  static const RendezvousKdf RENDEZVOUS_KDF_PAKE_CPACE =
      RendezvousKdf._(1, _omitEnumNames ? '' : 'RENDEZVOUS_KDF_PAKE_CPACE');
  static const RendezvousKdf RENDEZVOUS_KDF_PAKE_SPAKE2 =
      RendezvousKdf._(2, _omitEnumNames ? '' : 'RENDEZVOUS_KDF_PAKE_SPAKE2');

  /// Memory-hard Argon2id bootstrap fallback (lookup slot derived with a fixed
  /// domain-separated salt via Argon2id v=0x13, m=65536 KiB, t=3, p=1, out=16;
  /// envelope AEAD key derived with the per-envelope random 16-byte `salt` in
  /// RendezvousEnvelope.salt to prevent cross-pairing precomputation).
  /// NOTE: The lookup slot remains a ~40-bit offline oracle if captured by an
  /// active/malicious relay. Mandatory dual-end 6-digit SAS verification +
  /// explicit human approval are required to resist MITM.
  static const RendezvousKdf RENDEZVOUS_KDF_ARGON2ID =
      RendezvousKdf._(3, _omitEnumNames ? '' : 'RENDEZVOUS_KDF_ARGON2ID');

  static const $core.List<RendezvousKdf> values = <RendezvousKdf>[
    RENDEZVOUS_KDF_UNSPECIFIED,
    RENDEZVOUS_KDF_PAKE_CPACE,
    RENDEZVOUS_KDF_PAKE_SPAKE2,
    RENDEZVOUS_KDF_ARGON2ID,
  ];

  static final $core.List<RendezvousKdf?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 3);
  static RendezvousKdf? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const RendezvousKdf._(super.value, super.name);
}

const $core.bool _omitEnumNames =
    $core.bool.fromEnvironment('protobuf.omit_enum_names');
