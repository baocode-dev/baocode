// This is a generated file - do not edit.
//
// Generated from baocode/v3/handshake.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;

import 'package:protobuf/protobuf.dart' as $pb;

/// AlpnProtocol identifies supported application-layer protocol versions
/// negotiated during the QUIC/TLS 1.3 handshake.
///
/// A v3-capable host MUST listen on ["baocode/v3", "baocode/link/2"]
/// simultaneously so legacy v2 peers remain connected with zero forced upgrade.
class AlpnProtocol extends $pb.ProtobufEnum {
  static const AlpnProtocol ALPN_PROTOCOL_UNSPECIFIED =
      AlpnProtocol._(0, _omitEnumNames ? '' : 'ALPN_PROTOCOL_UNSPECIFIED');
  static const AlpnProtocol ALPN_PROTOCOL_LINK_V2 =
      AlpnProtocol._(1, _omitEnumNames ? '' : 'ALPN_PROTOCOL_LINK_V2');
  static const AlpnProtocol ALPN_PROTOCOL_V3 =
      AlpnProtocol._(2, _omitEnumNames ? '' : 'ALPN_PROTOCOL_V3');

  static const $core.List<AlpnProtocol> values = <AlpnProtocol>[
    ALPN_PROTOCOL_UNSPECIFIED,
    ALPN_PROTOCOL_LINK_V2,
    ALPN_PROTOCOL_V3,
  ];

  static final $core.List<AlpnProtocol?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 2);
  static AlpnProtocol? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const AlpnProtocol._(super.value, super.name);
}

/// AlpnDowngradeState tracks the peer-facing negotiation state machine across
/// dual-ALPN endpoints.
class AlpnDowngradeState extends $pb.ProtobufEnum {
  static const AlpnDowngradeState ALPN_DOWNGRADE_STATE_UNSPECIFIED =
      AlpnDowngradeState._(
          0, _omitEnumNames ? '' : 'ALPN_DOWNGRADE_STATE_UNSPECIFIED');
  static const AlpnDowngradeState ALPN_DOWNGRADE_STATE_NEGOTIATING =
      AlpnDowngradeState._(
          1, _omitEnumNames ? '' : 'ALPN_DOWNGRADE_STATE_NEGOTIATING');
  static const AlpnDowngradeState ALPN_DOWNGRADE_STATE_ACTIVE_V3 =
      AlpnDowngradeState._(
          2, _omitEnumNames ? '' : 'ALPN_DOWNGRADE_STATE_ACTIVE_V3');
  static const AlpnDowngradeState ALPN_DOWNGRADE_STATE_FALLBACK_V2 =
      AlpnDowngradeState._(
          3, _omitEnumNames ? '' : 'ALPN_DOWNGRADE_STATE_FALLBACK_V2');
  static const AlpnDowngradeState ALPN_DOWNGRADE_STATE_INCOMPATIBLE =
      AlpnDowngradeState._(
          4, _omitEnumNames ? '' : 'ALPN_DOWNGRADE_STATE_INCOMPATIBLE');

  static const $core.List<AlpnDowngradeState> values = <AlpnDowngradeState>[
    ALPN_DOWNGRADE_STATE_UNSPECIFIED,
    ALPN_DOWNGRADE_STATE_NEGOTIATING,
    ALPN_DOWNGRADE_STATE_ACTIVE_V3,
    ALPN_DOWNGRADE_STATE_FALLBACK_V2,
    ALPN_DOWNGRADE_STATE_INCOMPATIBLE,
  ];

  static final $core.List<AlpnDowngradeState?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static AlpnDowngradeState? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const AlpnDowngradeState._(super.value, super.name);
}

/// ClientProfile declares the runtime form factor of the connecting peer.
class ClientProfile extends $pb.ProtobufEnum {
  static const ClientProfile CLIENT_PROFILE_UNSPECIFIED =
      ClientProfile._(0, _omitEnumNames ? '' : 'CLIENT_PROFILE_UNSPECIFIED');
  static const ClientProfile CLIENT_PROFILE_MOBILE =
      ClientProfile._(1, _omitEnumNames ? '' : 'CLIENT_PROFILE_MOBILE');
  static const ClientProfile CLIENT_PROFILE_DESKTOP =
      ClientProfile._(2, _omitEnumNames ? '' : 'CLIENT_PROFILE_DESKTOP');
  static const ClientProfile CLIENT_PROFILE_HEADLESS_DAEMON = ClientProfile._(
      3, _omitEnumNames ? '' : 'CLIENT_PROFILE_HEADLESS_DAEMON');

  static const $core.List<ClientProfile> values = <ClientProfile>[
    CLIENT_PROFILE_UNSPECIFIED,
    CLIENT_PROFILE_MOBILE,
    CLIENT_PROFILE_DESKTOP,
    CLIENT_PROFILE_HEADLESS_DAEMON,
  ];

  static final $core.List<ClientProfile?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 3);
  static ClientProfile? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const ClientProfile._(super.value, super.name);
}

/// HostRunState describes the availability mode of a remote host peer for UI
/// presentation and approval routing (covers both phase 1 tray keep-alive and
/// phase 2 standalone headless daemon).
class HostRunState extends $pb.ProtobufEnum {
  static const HostRunState HOST_RUN_STATE_UNSPECIFIED =
      HostRunState._(0, _omitEnumNames ? '' : 'HOST_RUN_STATE_UNSPECIFIED');
  static const HostRunState HOST_RUN_STATE_ONLINE_INTERACTIVE = HostRunState._(
      1, _omitEnumNames ? '' : 'HOST_RUN_STATE_ONLINE_INTERACTIVE');
  static const HostRunState HOST_RUN_STATE_ONLINE_HEADLESS =
      HostRunState._(2, _omitEnumNames ? '' : 'HOST_RUN_STATE_ONLINE_HEADLESS');
  static const HostRunState HOST_RUN_STATE_SLEEPING =
      HostRunState._(3, _omitEnumNames ? '' : 'HOST_RUN_STATE_SLEEPING');
  static const HostRunState HOST_RUN_STATE_OFFLINE =
      HostRunState._(4, _omitEnumNames ? '' : 'HOST_RUN_STATE_OFFLINE');

  static const $core.List<HostRunState> values = <HostRunState>[
    HOST_RUN_STATE_UNSPECIFIED,
    HOST_RUN_STATE_ONLINE_INTERACTIVE,
    HOST_RUN_STATE_ONLINE_HEADLESS,
    HOST_RUN_STATE_SLEEPING,
    HOST_RUN_STATE_OFFLINE,
  ];

  static final $core.List<HostRunState?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static HostRunState? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const HostRunState._(super.value, super.name);
}

/// CapabilityBit defines wire-level protocol feature BIT INDICES (1..63).
/// Compute the uint64 bitmask exchanged in SyncHello/SyncHelloAck as:
///   uint64 mask |= (1ULL << bit_index);
/// Bit 0 is reserved as CAPABILITY_BIT_UNSPECIFIED (never set in a bitmask).
class CapabilityBit extends $pb.ProtobufEnum {
  static const CapabilityBit CAPABILITY_BIT_UNSPECIFIED =
      CapabilityBit._(0, _omitEnumNames ? '' : 'CAPABILITY_BIT_UNSPECIFIED');
  static const CapabilityBit CAPABILITY_BIT_PROTOBUF_V3 =
      CapabilityBit._(1, _omitEnumNames ? '' : 'CAPABILITY_BIT_PROTOBUF_V3');
  static const CapabilityBit CAPABILITY_BIT_ZSTD =
      CapabilityBit._(2, _omitEnumNames ? '' : 'CAPABILITY_BIT_ZSTD');
  static const CapabilityBit CAPABILITY_BIT_ZSTD_DICT_V1 =
      CapabilityBit._(3, _omitEnumNames ? '' : 'CAPABILITY_BIT_ZSTD_DICT_V1');
  static const CapabilityBit CAPABILITY_BIT_CANCEL =
      CapabilityBit._(4, _omitEnumNames ? '' : 'CAPABILITY_BIT_CANCEL');
  static const CapabilityBit CAPABILITY_BIT_UNI_PUSH =
      CapabilityBit._(5, _omitEnumNames ? '' : 'CAPABILITY_BIT_UNI_PUSH');
  static const CapabilityBit CAPABILITY_BIT_BLOB_CAS =
      CapabilityBit._(6, _omitEnumNames ? '' : 'CAPABILITY_BIT_BLOB_CAS');
  static const CapabilityBit CAPABILITY_BIT_STREAM_PRIORITY = CapabilityBit._(
      7, _omitEnumNames ? '' : 'CAPABILITY_BIT_STREAM_PRIORITY');
  static const CapabilityBit CAPABILITY_BIT_QUIC_0RTT =
      CapabilityBit._(8, _omitEnumNames ? '' : 'CAPABILITY_BIT_QUIC_0RTT');
  static const CapabilityBit CAPABILITY_BIT_RAW_TUNNEL =
      CapabilityBit._(9, _omitEnumNames ? '' : 'CAPABILITY_BIT_RAW_TUNNEL');
  static const CapabilityBit CAPABILITY_BIT_REMOTE_HOST =
      CapabilityBit._(10, _omitEnumNames ? '' : 'CAPABILITY_BIT_REMOTE_HOST');
  static const CapabilityBit CAPABILITY_BIT_MESH_ROSTER =
      CapabilityBit._(11, _omitEnumNames ? '' : 'CAPABILITY_BIT_MESH_ROSTER');
  static const CapabilityBit CAPABILITY_BIT_ORCHESTRATOR_V3 = CapabilityBit._(
      12, _omitEnumNames ? '' : 'CAPABILITY_BIT_ORCHESTRATOR_V3');
  static const CapabilityBit CAPABILITY_BIT_MULTI_CLIENT =
      CapabilityBit._(13, _omitEnumNames ? '' : 'CAPABILITY_BIT_MULTI_CLIENT');
  static const CapabilityBit CAPABILITY_BIT_MEDIA_CLOSED_LOOP = CapabilityBit._(
      14, _omitEnumNames ? '' : 'CAPABILITY_BIT_MEDIA_CLOSED_LOOP');
  static const CapabilityBit CAPABILITY_BIT_UDP_RELAY =
      CapabilityBit._(15, _omitEnumNames ? '' : 'CAPABILITY_BIT_UDP_RELAY');
  static const CapabilityBit CAPABILITY_BIT_ZSTD_PATCH =
      CapabilityBit._(16, _omitEnumNames ? '' : 'CAPABILITY_BIT_ZSTD_PATCH');

  static const $core.List<CapabilityBit> values = <CapabilityBit>[
    CAPABILITY_BIT_UNSPECIFIED,
    CAPABILITY_BIT_PROTOBUF_V3,
    CAPABILITY_BIT_ZSTD,
    CAPABILITY_BIT_ZSTD_DICT_V1,
    CAPABILITY_BIT_CANCEL,
    CAPABILITY_BIT_UNI_PUSH,
    CAPABILITY_BIT_BLOB_CAS,
    CAPABILITY_BIT_STREAM_PRIORITY,
    CAPABILITY_BIT_QUIC_0RTT,
    CAPABILITY_BIT_RAW_TUNNEL,
    CAPABILITY_BIT_REMOTE_HOST,
    CAPABILITY_BIT_MESH_ROSTER,
    CAPABILITY_BIT_ORCHESTRATOR_V3,
    CAPABILITY_BIT_MULTI_CLIENT,
    CAPABILITY_BIT_MEDIA_CLOSED_LOOP,
    CAPABILITY_BIT_UDP_RELAY,
    CAPABILITY_BIT_ZSTD_PATCH,
  ];

  static final $core.List<CapabilityBit?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 16);
  static CapabilityBit? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const CapabilityBit._(super.value, super.name);
}

/// SyncHelloStatus reports the authentication and negotiation outcome in
/// SyncHelloAck.
class SyncHelloStatus extends $pb.ProtobufEnum {
  static const SyncHelloStatus SYNC_HELLO_STATUS_UNSPECIFIED =
      SyncHelloStatus._(
          0, _omitEnumNames ? '' : 'SYNC_HELLO_STATUS_UNSPECIFIED');
  static const SyncHelloStatus SYNC_HELLO_STATUS_OK =
      SyncHelloStatus._(1, _omitEnumNames ? '' : 'SYNC_HELLO_STATUS_OK');
  static const SyncHelloStatus SYNC_HELLO_STATUS_PAIRING_PENDING =
      SyncHelloStatus._(
          2, _omitEnumNames ? '' : 'SYNC_HELLO_STATUS_PAIRING_PENDING');
  static const SyncHelloStatus SYNC_HELLO_STATUS_RETRY_1RTT = SyncHelloStatus._(
      3, _omitEnumNames ? '' : 'SYNC_HELLO_STATUS_RETRY_1RTT');
  static const SyncHelloStatus SYNC_HELLO_STATUS_GLARE_CLOSED =
      SyncHelloStatus._(
          4, _omitEnumNames ? '' : 'SYNC_HELLO_STATUS_GLARE_CLOSED');
  static const SyncHelloStatus SYNC_HELLO_STATUS_ERROR =
      SyncHelloStatus._(5, _omitEnumNames ? '' : 'SYNC_HELLO_STATUS_ERROR');

  static const $core.List<SyncHelloStatus> values = <SyncHelloStatus>[
    SYNC_HELLO_STATUS_UNSPECIFIED,
    SYNC_HELLO_STATUS_OK,
    SYNC_HELLO_STATUS_PAIRING_PENDING,
    SYNC_HELLO_STATUS_RETRY_1RTT,
    SYNC_HELLO_STATUS_GLARE_CLOSED,
    SYNC_HELLO_STATUS_ERROR,
  ];

  static final $core.List<SyncHelloStatus?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 5);
  static SyncHelloStatus? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const SyncHelloStatus._(super.value, super.name);
}

const $core.bool _omitEnumNames =
    $core.bool.fromEnvironment('protobuf.omit_enum_names');
