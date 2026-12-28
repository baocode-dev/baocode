// This is a generated file - do not edit.
//
// Generated from baocode/v3/envelope.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;

import 'package:protobuf/protobuf.dart' as $pb;

/// StreamKind identifies the role of a QUIC stream immediately after it is
/// opened. The initiator writes a single byte matching the enum value before
/// sending any frame or raw payload bytes.
///
/// Values match the 1-byte wire prefix directly (0x01..0x06).
class StreamKind extends $pb.ProtobufEnum {
  static const StreamKind STREAM_KIND_UNSPECIFIED =
      StreamKind._(0, _omitEnumNames ? '' : 'STREAM_KIND_UNSPECIFIED');

  /// Control stream (bidi, persistent, logical CRITICAL -> transport +100).
  /// Carries strictly bounded <= 4 KiB control signals only: SyncHello,
  /// SyncHelloAck, 9-byte micro Ping/Pong, Cancel, Ack, Stop, approval
  /// responses, and policy/revocation signals.
  static const StreamKind STREAM_KIND_CONTROL =
      StreamKind._(1, _omitEnumNames ? '' : 'STREAM_KIND_CONTROL');

  /// Push stream (uni or bidi per subscription/session, HIGH -> +50).
  /// Delivers server-to-client streaming item deltas, catalog deltas,
  /// orchestrator board events, and ephemeral presence updates.
  static const StreamKind STREAM_KIND_PUSH =
      StreamKind._(2, _omitEnumNames ? '' : 'STREAM_KIND_PUSH');

  /// RPC stream (short-lived bidi, one logical RPC per stream, HIGH +50 or
  /// NORMAL 0). Isolates open/earlier/state_delta/files/read/git calls so slow
  /// responses never block control signals or other concurrent RPCs.
  static const StreamKind STREAM_KIND_RPC =
      StreamKind._(3, _omitEnumNames ? '' : 'STREAM_KIND_RPC');

  /// Blob stream (bidi, LOW -> -50).
  /// Starts with a framed BlobStreamOpen header (from blob.proto). Chunk frames
  /// that follow MUST use flags.codec = COMPRESSION_CODEC_RAW and
  /// FRAME_FLAG_RAW_PAYLOAD = 1; any compression or zstd_patch is declared
  /// exclusively by the opening header.
  static const StreamKind STREAM_KIND_BLOB =
      StreamKind._(4, _omitEnumNames ? '' : 'STREAM_KIND_BLOB');

  /// Raw tunnel stream (bidi, HIGH +50 for PTY, NORMAL 0 for LSP/Proc/TCP).
  /// Starts with a single framed RawTunnelOpen header (from remote_broker.proto)
  /// and RawTunnelAck, then switches to raw/minimal-tagged byte streaming
  /// (bypassing FrameEnvelope and compression).
  static const StreamKind STREAM_KIND_RAW_TUNNEL =
      StreamKind._(5, _omitEnumNames ? '' : 'STREAM_KIND_RAW_TUNNEL');

  /// Media stream (uni/bidi or QUIC datagram companion, LOW -50 video,
  /// CRITICAL +100 separate input control). Carries remote screen frames with
  /// end-to-end FrameAck congestion feedback.
  static const StreamKind STREAM_KIND_MEDIA =
      StreamKind._(6, _omitEnumNames ? '' : 'STREAM_KIND_MEDIA');

  static const $core.List<StreamKind> values = <StreamKind>[
    STREAM_KIND_UNSPECIFIED,
    STREAM_KIND_CONTROL,
    STREAM_KIND_PUSH,
    STREAM_KIND_RPC,
    STREAM_KIND_BLOB,
    STREAM_KIND_RAW_TUNNEL,
    STREAM_KIND_MEDIA,
  ];

  static final $core.List<StreamKind?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 6);
  static StreamKind? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const StreamKind._(super.value, super.name);
}

/// QuicPriority defines non-negative logical priority tiers (avoiding negative
/// proto3 varint wire encoding).
///
/// Transport mapping passed to QUIC SendStream::set_priority(i32):
///   QUIC_PRIORITY_LOW      (1) ->  -50 (P3)
///   QUIC_PRIORITY_NORMAL   (2) ->    0 (P2)
///   QUIC_PRIORITY_HIGH     (3) ->  +50 (P1)
///   QUIC_PRIORITY_CRITICAL (4) -> +100 (P0)
class QuicPriority extends $pb.ProtobufEnum {
  static const QuicPriority QUIC_PRIORITY_UNSPECIFIED =
      QuicPriority._(0, _omitEnumNames ? '' : 'QUIC_PRIORITY_UNSPECIFIED');

  /// P3 (transport -50): Background CAS blob transfers, server binary uploads,
  /// and remote screen video frames.
  static const QuicPriority QUIC_PRIORITY_LOW =
      QuicPriority._(1, _omitEnumNames ? '' : 'QUIC_PRIORITY_LOW');

  /// P2 (transport 0): Standard RPCs (files/read/git), raw LSP/Proc streams,
  /// and raw TCP port-forwarding tunnels.
  static const QuicPriority QUIC_PRIORITY_NORMAL =
      QuicPriority._(2, _omitEnumNames ? '' : 'QUIC_PRIORITY_NORMAL');

  /// P1 (transport +50): Active session push deltas, catalog deltas,
  /// open/earlier/state RPC streams, and interactive raw PTY streams.
  static const QuicPriority QUIC_PRIORITY_HIGH =
      QuicPriority._(3, _omitEnumNames ? '' : 'QUIC_PRIORITY_HIGH');

  /// P0 (transport +100): Control stream (Ping/Pong, Cancel, Ack, Stop,
  /// approval decisions, policy revocations) and dedicated screen input stream.
  static const QuicPriority QUIC_PRIORITY_CRITICAL =
      QuicPriority._(4, _omitEnumNames ? '' : 'QUIC_PRIORITY_CRITICAL');

  static const $core.List<QuicPriority> values = <QuicPriority>[
    QUIC_PRIORITY_UNSPECIFIED,
    QUIC_PRIORITY_LOW,
    QUIC_PRIORITY_NORMAL,
    QUIC_PRIORITY_HIGH,
    QUIC_PRIORITY_CRITICAL,
  ];

  static final $core.List<QuicPriority?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static QuicPriority? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const QuicPriority._(super.value, super.name);
}

/// CompressionCodec specifies the payload compression applied inside a framed
/// envelope. Values occupy bits 0..1 of the 1-byte frame header flags field.
///
/// Wire bit-field exemption: value 0 maps directly to wire bits 0b00 (RAW).
class CompressionCodec extends $pb.ProtobufEnum {
  /// 0b00: Uncompressed raw protobuf (or already-compressed binary payload).
  /// Always used for media, images, archives, blob chunk frames, and payloads
  /// below threshold (default < 256 bytes).
  static const CompressionCodec COMPRESSION_CODEC_RAW =
      CompressionCodec._(0, _omitEnumNames ? '' : 'COMPRESSION_CODEC_RAW');

  /// 0b01: Standard stateless Zstd compression (level 1-3, no dictionary).
  /// Typically used for large text/diff/file-walk frames (> 16 KiB).
  static const CompressionCodec COMPRESSION_CODEC_ZSTD =
      CompressionCodec._(1, _omitEnumNames ? '' : 'COMPRESSION_CODEC_ZSTD');

  /// 0b10: Zstd compression with a negotiated pre-trained dictionary identified
  /// by the frame header dict_id byte (e.g. dict_v1 = 1).
  /// Targets 256 B - 16 KiB structured payloads.
  static const CompressionCodec COMPRESSION_CODEC_ZSTD_DICT =
      CompressionCodec._(
          2, _omitEnumNames ? '' : 'COMPRESSION_CODEC_ZSTD_DICT');

  /// 0b11: Reserved for future codec negotiation; decoders MUST reject with
  /// ERROR_CODE_UNSUPPORTED_CODEC.
  static const CompressionCodec COMPRESSION_CODEC_RESERVED =
      CompressionCodec._(3, _omitEnumNames ? '' : 'COMPRESSION_CODEC_RESERVED');

  static const $core.List<CompressionCodec> values = <CompressionCodec>[
    COMPRESSION_CODEC_RAW,
    COMPRESSION_CODEC_ZSTD,
    COMPRESSION_CODEC_ZSTD_DICT,
    COMPRESSION_CODEC_RESERVED,
  ];

  static final $core.List<CompressionCodec?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 3);
  static CompressionCodec? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const CompressionCodec._(super.value, super.name);
}

/// FrameFlagBits documents the bit layout of the 1-byte flags field in the
/// standard 6-byte v3 frame header:
///   [u32_be body_len][u8 flags][u8 dict_id][body...]
///
/// Wire 8-bit bitmask exemption: value 0 means no flags set. Bits 0..1 hold
/// CompressionCodec (mask 0x03).
class FrameFlagBits extends $pb.ProtobufEnum {
  static const FrameFlagBits FRAME_FLAG_NONE =
      FrameFlagBits._(0, _omitEnumNames ? '' : 'FRAME_FLAG_NONE');

  /// Bits 0..1 mask for CompressionCodec.
  static const FrameFlagBits FRAME_FLAG_CODEC_MASK =
      FrameFlagBits._(3, _omitEnumNames ? '' : 'FRAME_FLAG_CODEC_MASK');

  /// Bit 2: Payload is raw binary bytes rather than a serialized Protobuf
  /// FrameEnvelope (mandatory on STREAM_KIND_BLOB chunk frames and media
  /// fast-path frames).
  static const FrameFlagBits FRAME_FLAG_RAW_PAYLOAD =
      FrameFlagBits._(4, _omitEnumNames ? '' : 'FRAME_FLAG_RAW_PAYLOAD');

  /// Bit 3: Advisory client hint that a request is safe to replay.
  /// SECURITY: Hosts MUST NOT trust this bit to admit QUIC 0-RTT early data.
  /// 0-RTT admission is determined solely by TLS stack early-data status and
  /// a strict server-side read-only method allowlist.
  static const FrameFlagBits FRAME_FLAG_IDEMPOTENT =
      FrameFlagBits._(8, _omitEnumNames ? '' : 'FRAME_FLAG_IDEMPOTENT');

  /// Bit 4: Logical end-of-stream marker for multi-frame RPC/push exchanges on
  /// a reused stream (does not replace QUIC FIN on short-lived streams).
  static const FrameFlagBits FRAME_FLAG_END_OF_STREAM =
      FrameFlagBits._(16, _omitEnumNames ? '' : 'FRAME_FLAG_END_OF_STREAM');

  /// Bit 5: Micro control frame bypass on STREAM_KIND_CONTROL.
  /// Body is ALWAYS exactly 9 bytes: [u8 msg_type][u64_be monotonic_us] where
  /// msg_type is 0x01 for PING and 0x02 for PONG (total 15 bytes with the
  /// 6-byte frame header).
  static const FrameFlagBits FRAME_FLAG_MICRO_CONTROL =
      FrameFlagBits._(32, _omitEnumNames ? '' : 'FRAME_FLAG_MICRO_CONTROL');

  static const $core.List<FrameFlagBits> values = <FrameFlagBits>[
    FRAME_FLAG_NONE,
    FRAME_FLAG_CODEC_MASK,
    FRAME_FLAG_RAW_PAYLOAD,
    FRAME_FLAG_IDEMPOTENT,
    FRAME_FLAG_END_OF_STREAM,
    FRAME_FLAG_MICRO_CONTROL,
  ];

  static final $core.Map<$core.int, FrameFlagBits> _byValue =
      $pb.ProtobufEnum.initByValue(values);
  static FrameFlagBits? valueOf($core.int value) => _byValue[value];

  const FrameFlagBits._(super.value, super.name);
}

/// DictionaryId identifies well-known pre-trained Zstd dictionaries carried
/// in the dict_id byte of the 6-byte v3 frame header when codec is
/// COMPRESSION_CODEC_ZSTD_DICT.
///
/// Wire byte exemption: value 0 means no dictionary. IDs 1..239 are
/// release-versioned static dictionaries; IDs 240..255 are reserved for
/// session-scoped tests.
class DictionaryId extends $pb.ProtobufEnum {
  static const DictionaryId DICTIONARY_ID_NONE =
      DictionaryId._(0, _omitEnumNames ? '' : 'DICTIONARY_ID_NONE');
  static const DictionaryId DICTIONARY_ID_V1 =
      DictionaryId._(1, _omitEnumNames ? '' : 'DICTIONARY_ID_V1');

  static const $core.List<DictionaryId> values = <DictionaryId>[
    DICTIONARY_ID_NONE,
    DICTIONARY_ID_V1,
  ];

  static final $core.List<DictionaryId?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 1);
  static DictionaryId? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const DictionaryId._(super.value, super.name);
}

/// SyncStreamScope identifies the logical entity family addressed by sync
/// cursors and read watermarks (distinct from transport-level StreamKind).
class SyncStreamScope extends $pb.ProtobufEnum {
  static const SyncStreamScope SYNC_STREAM_SCOPE_UNSPECIFIED =
      SyncStreamScope._(
          0, _omitEnumNames ? '' : 'SYNC_STREAM_SCOPE_UNSPECIFIED');
  static const SyncStreamScope SYNC_STREAM_SCOPE_SESSION =
      SyncStreamScope._(1, _omitEnumNames ? '' : 'SYNC_STREAM_SCOPE_SESSION');
  static const SyncStreamScope SYNC_STREAM_SCOPE_GROUP =
      SyncStreamScope._(2, _omitEnumNames ? '' : 'SYNC_STREAM_SCOPE_GROUP');
  static const SyncStreamScope SYNC_STREAM_SCOPE_BOARD =
      SyncStreamScope._(3, _omitEnumNames ? '' : 'SYNC_STREAM_SCOPE_BOARD');

  static const $core.List<SyncStreamScope> values = <SyncStreamScope>[
    SYNC_STREAM_SCOPE_UNSPECIFIED,
    SYNC_STREAM_SCOPE_SESSION,
    SYNC_STREAM_SCOPE_GROUP,
    SYNC_STREAM_SCOPE_BOARD,
  ];

  static final $core.List<SyncStreamScope?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 3);
  static SyncStreamScope? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const SyncStreamScope._(super.value, super.name);
}

/// ErrorCode is the canonical v3 protocol error code space shared across
/// control, RPC, sync, blob, mesh, and remote host broker services.
class ErrorCode extends $pb.ProtobufEnum {
  static const ErrorCode ERROR_CODE_UNSPECIFIED =
      ErrorCode._(0, _omitEnumNames ? '' : 'ERROR_CODE_UNSPECIFIED');

  /// Authentication, pairing, and governance errors (1..19).
  static const ErrorCode ERROR_CODE_UNPAIRED =
      ErrorCode._(1, _omitEnumNames ? '' : 'ERROR_CODE_UNPAIRED');
  static const ErrorCode ERROR_CODE_BAD_TOKEN =
      ErrorCode._(2, _omitEnumNames ? '' : 'ERROR_CODE_BAD_TOKEN');
  static const ErrorCode ERROR_CODE_NOT_PAIRING =
      ErrorCode._(3, _omitEnumNames ? '' : 'ERROR_CODE_NOT_PAIRING');
  static const ErrorCode ERROR_CODE_BUSY =
      ErrorCode._(4, _omitEnumNames ? '' : 'ERROR_CODE_BUSY');
  static const ErrorCode ERROR_CODE_REJECTED =
      ErrorCode._(5, _omitEnumNames ? '' : 'ERROR_CODE_REJECTED');
  static const ErrorCode ERROR_CODE_PERMISSION_REQUIRED =
      ErrorCode._(6, _omitEnumNames ? '' : 'ERROR_CODE_PERMISSION_REQUIRED');
  static const ErrorCode ERROR_CODE_REVOKED =
      ErrorCode._(7, _omitEnumNames ? '' : 'ERROR_CODE_REVOKED');
  static const ErrorCode ERROR_CODE_AUTH_TIMEOUT =
      ErrorCode._(8, _omitEnumNames ? '' : 'ERROR_CODE_AUTH_TIMEOUT');
  static const ErrorCode ERROR_CODE_CONFLICT_HOLD =
      ErrorCode._(9, _omitEnumNames ? '' : 'ERROR_CODE_CONFLICT_HOLD');

  /// Generic protocol and request errors (20..49).
  static const ErrorCode ERROR_CODE_UNKNOWN_METHOD =
      ErrorCode._(20, _omitEnumNames ? '' : 'ERROR_CODE_UNKNOWN_METHOD');
  static const ErrorCode ERROR_CODE_UNSUPPORTED =
      ErrorCode._(21, _omitEnumNames ? '' : 'ERROR_CODE_UNSUPPORTED');
  static const ErrorCode ERROR_CODE_INVALID_ARGUMENT =
      ErrorCode._(22, _omitEnumNames ? '' : 'ERROR_CODE_INVALID_ARGUMENT');
  static const ErrorCode ERROR_CODE_NOT_FOUND =
      ErrorCode._(23, _omitEnumNames ? '' : 'ERROR_CODE_NOT_FOUND');
  static const ErrorCode ERROR_CODE_ALREADY_EXISTS =
      ErrorCode._(24, _omitEnumNames ? '' : 'ERROR_CODE_ALREADY_EXISTS');
  static const ErrorCode ERROR_CODE_CANCELLED =
      ErrorCode._(25, _omitEnumNames ? '' : 'ERROR_CODE_CANCELLED');
  static const ErrorCode ERROR_CODE_DEADLINE_EXCEEDED =
      ErrorCode._(26, _omitEnumNames ? '' : 'ERROR_CODE_DEADLINE_EXCEEDED');
  static const ErrorCode ERROR_CODE_FRAME_TOO_LARGE =
      ErrorCode._(27, _omitEnumNames ? '' : 'ERROR_CODE_FRAME_TOO_LARGE');
  static const ErrorCode ERROR_CODE_UNSUPPORTED_CODEC =
      ErrorCode._(28, _omitEnumNames ? '' : 'ERROR_CODE_UNSUPPORTED_CODEC');
  static const ErrorCode ERROR_CODE_UNKNOWN_DICT_ID =
      ErrorCode._(29, _omitEnumNames ? '' : 'ERROR_CODE_UNKNOWN_DICT_ID');
  static const ErrorCode ERROR_CODE_BACKPRESSURE =
      ErrorCode._(30, _omitEnumNames ? '' : 'ERROR_CODE_BACKPRESSURE');
  static const ErrorCode ERROR_CODE_RATE_LIMITED =
      ErrorCode._(31, _omitEnumNames ? '' : 'ERROR_CODE_RATE_LIMITED');
  static const ErrorCode ERROR_CODE_INTERNAL =
      ErrorCode._(32, _omitEnumNames ? '' : 'ERROR_CODE_INTERNAL');

  /// Sync, idempotency, and concurrency errors (50..69).
  static const ErrorCode ERROR_CODE_EPOCH_MISMATCH =
      ErrorCode._(50, _omitEnumNames ? '' : 'ERROR_CODE_EPOCH_MISMATCH');
  static const ErrorCode ERROR_CODE_CURSOR_EXPIRED =
      ErrorCode._(51, _omitEnumNames ? '' : 'ERROR_CODE_CURSOR_EXPIRED');
  static const ErrorCode ERROR_CODE_CHUNK_HASH_MISMATCH =
      ErrorCode._(52, _omitEnumNames ? '' : 'ERROR_CODE_CHUNK_HASH_MISMATCH');
  static const ErrorCode ERROR_CODE_ALREADY_RESOLVED =
      ErrorCode._(53, _omitEnumNames ? '' : 'ERROR_CODE_ALREADY_RESOLVED');
  static const ErrorCode ERROR_CODE_REVISION_CONFLICT =
      ErrorCode._(54, _omitEnumNames ? '' : 'ERROR_CODE_REVISION_CONFLICT');
  static const ErrorCode ERROR_CODE_IDEMPOTENCY_CONFLICT =
      ErrorCode._(55, _omitEnumNames ? '' : 'ERROR_CODE_IDEMPOTENCY_CONFLICT');

  /// Blob transfer errors (70..89).
  static const ErrorCode ERROR_CODE_BLOB_NOT_FOUND =
      ErrorCode._(70, _omitEnumNames ? '' : 'ERROR_CODE_BLOB_NOT_FOUND');
  static const ErrorCode ERROR_CODE_BLOB_HASH_MISMATCH =
      ErrorCode._(71, _omitEnumNames ? '' : 'ERROR_CODE_BLOB_HASH_MISMATCH');
  static const ErrorCode ERROR_CODE_BLOB_OFFSET_MISMATCH =
      ErrorCode._(72, _omitEnumNames ? '' : 'ERROR_CODE_BLOB_OFFSET_MISMATCH');
  static const ErrorCode ERROR_CODE_BLOB_TOO_LARGE =
      ErrorCode._(73, _omitEnumNames ? '' : 'ERROR_CODE_BLOB_TOO_LARGE');
  static const ErrorCode ERROR_CODE_BLOB_QUOTA_EXCEEDED =
      ErrorCode._(74, _omitEnumNames ? '' : 'ERROR_CODE_BLOB_QUOTA_EXCEEDED');
  static const ErrorCode ERROR_CODE_PATCH_FAILED =
      ErrorCode._(75, _omitEnumNames ? '' : 'ERROR_CODE_PATCH_FAILED');

  /// Remote host and transport errors (90..119).
  static const ErrorCode ERROR_CODE_UNREACHABLE =
      ErrorCode._(90, _omitEnumNames ? '' : 'ERROR_CODE_UNREACHABLE');
  static const ErrorCode ERROR_CODE_SERVER_VERSION_MISMATCH = ErrorCode._(
      91, _omitEnumNames ? '' : 'ERROR_CODE_SERVER_VERSION_MISMATCH');
  static const ErrorCode ERROR_CODE_SERVER_START_FAILED =
      ErrorCode._(92, _omitEnumNames ? '' : 'ERROR_CODE_SERVER_START_FAILED');
  static const ErrorCode ERROR_CODE_OFFLINE_BUNDLE_MISSING = ErrorCode._(
      93, _omitEnumNames ? '' : 'ERROR_CODE_OFFLINE_BUNDLE_MISSING');
  static const ErrorCode ERROR_CODE_HOP_LIMIT_EXCEEDED =
      ErrorCode._(94, _omitEnumNames ? '' : 'ERROR_CODE_HOP_LIMIT_EXCEEDED');
  static const ErrorCode ERROR_CODE_HOST_SLEEPING =
      ErrorCode._(95, _omitEnumNames ? '' : 'ERROR_CODE_HOST_SLEEPING');
  static const ErrorCode ERROR_CODE_SESSION_GONE =
      ErrorCode._(96, _omitEnumNames ? '' : 'ERROR_CODE_SESSION_GONE');

  static const $core.List<ErrorCode> values = <ErrorCode>[
    ERROR_CODE_UNSPECIFIED,
    ERROR_CODE_UNPAIRED,
    ERROR_CODE_BAD_TOKEN,
    ERROR_CODE_NOT_PAIRING,
    ERROR_CODE_BUSY,
    ERROR_CODE_REJECTED,
    ERROR_CODE_PERMISSION_REQUIRED,
    ERROR_CODE_REVOKED,
    ERROR_CODE_AUTH_TIMEOUT,
    ERROR_CODE_CONFLICT_HOLD,
    ERROR_CODE_UNKNOWN_METHOD,
    ERROR_CODE_UNSUPPORTED,
    ERROR_CODE_INVALID_ARGUMENT,
    ERROR_CODE_NOT_FOUND,
    ERROR_CODE_ALREADY_EXISTS,
    ERROR_CODE_CANCELLED,
    ERROR_CODE_DEADLINE_EXCEEDED,
    ERROR_CODE_FRAME_TOO_LARGE,
    ERROR_CODE_UNSUPPORTED_CODEC,
    ERROR_CODE_UNKNOWN_DICT_ID,
    ERROR_CODE_BACKPRESSURE,
    ERROR_CODE_RATE_LIMITED,
    ERROR_CODE_INTERNAL,
    ERROR_CODE_EPOCH_MISMATCH,
    ERROR_CODE_CURSOR_EXPIRED,
    ERROR_CODE_CHUNK_HASH_MISMATCH,
    ERROR_CODE_ALREADY_RESOLVED,
    ERROR_CODE_REVISION_CONFLICT,
    ERROR_CODE_IDEMPOTENCY_CONFLICT,
    ERROR_CODE_BLOB_NOT_FOUND,
    ERROR_CODE_BLOB_HASH_MISMATCH,
    ERROR_CODE_BLOB_OFFSET_MISMATCH,
    ERROR_CODE_BLOB_TOO_LARGE,
    ERROR_CODE_BLOB_QUOTA_EXCEEDED,
    ERROR_CODE_PATCH_FAILED,
    ERROR_CODE_UNREACHABLE,
    ERROR_CODE_SERVER_VERSION_MISMATCH,
    ERROR_CODE_SERVER_START_FAILED,
    ERROR_CODE_OFFLINE_BUNDLE_MISSING,
    ERROR_CODE_HOP_LIMIT_EXCEEDED,
    ERROR_CODE_HOST_SLEEPING,
    ERROR_CODE_SESSION_GONE,
  ];

  static final $core.Map<$core.int, ErrorCode> _byValue =
      $pb.ProtobufEnum.initByValue(values);
  static ErrorCode? valueOf($core.int value) => _byValue[value];

  const ErrorCode._(super.value, super.name);
}

const $core.bool _omitEnumNames =
    $core.bool.fromEnvironment('protobuf.omit_enum_names');
