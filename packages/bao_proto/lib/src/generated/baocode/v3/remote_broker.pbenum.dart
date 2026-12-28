// This is a generated file - do not edit.
//
// Generated from baocode/v3/remote_broker.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;

import 'package:protobuf/protobuf.dart' as $pb;

/// ServerCacheTier identifies which of the 3 short-circuit tiers resolved the
/// matching remote server binary during RemoteOpenSession (#1130 + #1732).
class ServerCacheTier extends $pb.ProtobufEnum {
  static const ServerCacheTier SERVER_CACHE_TIER_UNSPECIFIED =
      ServerCacheTier._(
          0, _omitEnumNames ? '' : 'SERVER_CACHE_TIER_UNSPECIFIED');
  static const ServerCacheTier SERVER_CACHE_TIER_CACHE_HIT =
      ServerCacheTier._(1, _omitEnumNames ? '' : 'SERVER_CACHE_TIER_CACHE_HIT');
  static const ServerCacheTier SERVER_CACHE_TIER_LOCAL_HARDLINK =
      ServerCacheTier._(
          2, _omitEnumNames ? '' : 'SERVER_CACHE_TIER_LOCAL_HARDLINK');
  static const ServerCacheTier SERVER_CACHE_TIER_NEED_UPLOAD =
      ServerCacheTier._(
          3, _omitEnumNames ? '' : 'SERVER_CACHE_TIER_NEED_UPLOAD');

  static const $core.List<ServerCacheTier> values = <ServerCacheTier>[
    SERVER_CACHE_TIER_UNSPECIFIED,
    SERVER_CACHE_TIER_CACHE_HIT,
    SERVER_CACHE_TIER_LOCAL_HARDLINK,
    SERVER_CACHE_TIER_NEED_UPLOAD,
  ];

  static final $core.List<ServerCacheTier?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 3);
  static ServerCacheTier? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const ServerCacheTier._(super.value, super.name);
}

/// ProcFdTag prefixes bytes on a raw process stream (LSP, remote agent, plugin)
/// to distinguish stdout from stderr without base64 or JSON wrapping.
class ProcFdTag extends $pb.ProtobufEnum {
  static const ProcFdTag PROC_FD_TAG_UNSPECIFIED =
      ProcFdTag._(0, _omitEnumNames ? '' : 'PROC_FD_TAG_UNSPECIFIED');
  static const ProcFdTag PROC_FD_TAG_STDOUT =
      ProcFdTag._(1, _omitEnumNames ? '' : 'PROC_FD_TAG_STDOUT');
  static const ProcFdTag PROC_FD_TAG_STDERR =
      ProcFdTag._(2, _omitEnumNames ? '' : 'PROC_FD_TAG_STDERR');
  static const ProcFdTag PROC_FD_TAG_STDIN =
      ProcFdTag._(3, _omitEnumNames ? '' : 'PROC_FD_TAG_STDIN');
  static const ProcFdTag PROC_FD_TAG_EXIT =
      ProcFdTag._(4, _omitEnumNames ? '' : 'PROC_FD_TAG_EXIT');

  static const $core.List<ProcFdTag> values = <ProcFdTag>[
    PROC_FD_TAG_UNSPECIFIED,
    PROC_FD_TAG_STDOUT,
    PROC_FD_TAG_STDERR,
    PROC_FD_TAG_STDIN,
    PROC_FD_TAG_EXIT,
  ];

  static final $core.List<ProcFdTag?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static ProcFdTag? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const ProcFdTag._(super.value, super.name);
}

/// PtyFrameTag prefixes frames on a raw PTY stream to multiplex terminal I/O
/// and in-band control signals cleanly on a single dedicated QUIC stream.
class PtyFrameTag extends $pb.ProtobufEnum {
  static const PtyFrameTag PTY_FRAME_TAG_UNSPECIFIED =
      PtyFrameTag._(0, _omitEnumNames ? '' : 'PTY_FRAME_TAG_UNSPECIFIED');
  static const PtyFrameTag PTY_FRAME_TAG_DATA =
      PtyFrameTag._(1, _omitEnumNames ? '' : 'PTY_FRAME_TAG_DATA');
  static const PtyFrameTag PTY_FRAME_TAG_RESIZE =
      PtyFrameTag._(2, _omitEnumNames ? '' : 'PTY_FRAME_TAG_RESIZE');
  static const PtyFrameTag PTY_FRAME_TAG_SIGNAL =
      PtyFrameTag._(3, _omitEnumNames ? '' : 'PTY_FRAME_TAG_SIGNAL');
  static const PtyFrameTag PTY_FRAME_TAG_EXIT =
      PtyFrameTag._(4, _omitEnumNames ? '' : 'PTY_FRAME_TAG_EXIT');

  static const $core.List<PtyFrameTag> values = <PtyFrameTag>[
    PTY_FRAME_TAG_UNSPECIFIED,
    PTY_FRAME_TAG_DATA,
    PTY_FRAME_TAG_RESIZE,
    PTY_FRAME_TAG_SIGNAL,
    PTY_FRAME_TAG_EXIT,
  ];

  static final $core.List<PtyFrameTag?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static PtyFrameTag? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const PtyFrameTag._(super.value, super.name);
}

class RawTunnelHeader_Mode extends $pb.ProtobufEnum {
  static const RawTunnelHeader_Mode MODE_UNSPECIFIED =
      RawTunnelHeader_Mode._(0, _omitEnumNames ? '' : 'MODE_UNSPECIFIED');
  static const RawTunnelHeader_Mode MODE_CONNECT =
      RawTunnelHeader_Mode._(1, _omitEnumNames ? '' : 'MODE_CONNECT');
  static const RawTunnelHeader_Mode MODE_ACCEPT_LISTENER =
      RawTunnelHeader_Mode._(2, _omitEnumNames ? '' : 'MODE_ACCEPT_LISTENER');

  static const $core.List<RawTunnelHeader_Mode> values = <RawTunnelHeader_Mode>[
    MODE_UNSPECIFIED,
    MODE_CONNECT,
    MODE_ACCEPT_LISTENER,
  ];

  static final $core.List<RawTunnelHeader_Mode?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 2);
  static RawTunnelHeader_Mode? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const RawTunnelHeader_Mode._(super.value, super.name);
}

const $core.bool _omitEnumNames =
    $core.bool.fromEnvironment('protobuf.omit_enum_names');
