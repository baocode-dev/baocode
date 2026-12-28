import 'dart:typed_data';

import 'package:fixnum/fixnum.dart';

import 'generated/baocode/v3/envelope.pbenum.dart';
import 'generated/baocode/v3/handshake.pbenum.dart';

/// Protocol v3 version identifier carried in `SyncHello.proto_version`.
const int protocolV3Version = 3;

/// ALPN wire string for Protocol v3.
const String alpnV3 = 'baocode/v3';

/// Legacy ALPN wire string for Protocol v2 coexistence.
const String alpnLinkV2 = 'baocode/link/2';

/// Size in bytes of the standard Protocol v3 framed header:
/// `[u32_be body_len][u8 flags][u8 dict_id]`.
const int wireHeaderBytes = 6;

/// Fixed body length for micro-control `PING` / `PONG` frames:
/// `[u8 msg_type][u64_be monotonic_us]`.
const int microControlBodyBytes = 9;

/// Total wire length of a micro-control `PING` / `PONG` frame (6B header + 9B body).
const int microControlFrameBytes = wireHeaderBytes + microControlBodyBytes;

/// Hard maximum encoded frame body length on `STREAM_KIND_CONTROL` (4 KiB).
const int controlMaxFrameBytes = 4096;

/// Protocol ceiling for framed non-control streams (32 MiB).
const int defaultMaxFrameBytes = 32 * 1024 * 1024;

/// Micro-control `msg_type` tag for `PING`.
const int microPingType = 0x01;

/// Micro-control `msg_type` tag for `PONG`.
const int microPongType = 0x02;

/// `flags` bitmask for `CompressionCodec` (bits 0..1).
const int frameFlagCodecMask = 0x03;

/// `flags` bit 2: raw binary payload (mandatory on `STREAM_KIND_BLOB` chunks).
const int frameFlagRawPayload = 0x04;

/// `flags` bit 3: advisory idempotency hint (hosts MUST NOT trust for 0-RTT).
const int frameFlagIdempotent = 0x08;

/// `flags` bit 4: logical end-of-stream marker on reused streams.
const int frameFlagEndOfStream = 0x10;

/// `flags` bit 5: 9-byte micro-control `PING`/`PONG` bypass on control stream.
const int frameFlagMicroControl = 0x20;

/// `flags` bits 6..7: reserved, MUST be zero on send and reject non-zero on receive.
const int frameFlagReservedMask = 0xC0;

/// Raw PTY stream frame tag constants (matches `PtyFrameTag`).
const int ptyTagData = 0x01;
const int ptyTagResize = 0x02;
const int ptyTagSignal = 0x03;
const int ptyTagExit = 0x04;

/// Raw process stream FD tag constants (matches `ProcFdTag`).
const int procFdStdout = 0x01;
const int procFdStderr = 0x02;
const int procFdStdin = 0x03;
const int procFdExit = 0x04;

/// Parsed representation of the 6-byte Protocol v3 frame header.
final class WireFrameHeader {
  const WireFrameHeader({
    required this.bodyLength,
    this.codec = CompressionCodec.COMPRESSION_CODEC_RAW,
    this.rawPayload = false,
    this.idempotent = false,
    this.endOfStream = false,
    this.microControl = false,
    this.dictId = 0,
  });

  /// Encoded wire payload length in bytes (`u32` big-endian).
  final int bodyLength;

  /// Payload compression codec (bits 0..1 of `flags`).
  final CompressionCodec codec;

  /// Whether the payload is raw binary bytes rather than a `FrameEnvelope`.
  final bool rawPayload;

  /// Advisory client hint only; hosts MUST NOT trust this for 0-RTT admission.
  final bool idempotent;

  /// Logical end-of-stream marker for multi-frame exchanges on a reused stream.
  final bool endOfStream;

  /// Whether this frame uses the 9-byte micro-control `PING`/`PONG` fast path.
  final bool microControl;

  /// Pre-trained Zstd dictionary ID (`0` when `codec != COMPRESSION_CODEC_ZSTD_DICT`).
  final int dictId;

  /// Packed 1-byte `flags` bitfield.
  int get flags {
    var value = codec.value & frameFlagCodecMask;
    if (rawPayload) value |= frameFlagRawPayload;
    if (idempotent) value |= frameFlagIdempotent;
    if (endOfStream) value |= frameFlagEndOfStream;
    if (microControl) value |= frameFlagMicroControl;
    return value;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WireFrameHeader &&
          other.bodyLength == bodyLength &&
          other.codec == codec &&
          other.rawPayload == rawPayload &&
          other.idempotent == idempotent &&
          other.endOfStream == endOfStream &&
          other.microControl == microControl &&
          other.dictId == dictId;

  @override
  int get hashCode => Object.hash(
    bodyLength,
    codec,
    rawPayload,
    idempotent,
    endOfStream,
    microControl,
    dictId,
  );

  @override
  String toString() =>
      'WireFrameHeader(bodyLength: $bodyLength, codec: ${codec.name}, '
      'rawPayload: $rawPayload, idempotent: $idempotent, '
      'endOfStream: $endOfStream, microControl: $microControl, '
      'dictId: $dictId)';
}

/// Encodes a 6-byte Protocol v3 frame header:
/// `[u32_be body_len][u8 flags][u8 dict_id]`.
Uint8List encodeWireHeader(WireFrameHeader header) {
  if (header.bodyLength < 0 || header.bodyLength > 0xFFFFFFFF) {
    throw RangeError.range(
      header.bodyLength,
      0,
      0xFFFFFFFF,
      'bodyLength',
      'Frame body length must fit in uint32',
    );
  }
  if (header.dictId < 0 || header.dictId > 0xFF) {
    throw RangeError.range(
      header.dictId,
      0,
      0xFF,
      'dictId',
      'Dictionary ID must fit in uint8',
    );
  }
  if (header.codec == CompressionCodec.COMPRESSION_CODEC_RESERVED) {
    throw ArgumentError.value(
      header.codec,
      'codec',
      'COMPRESSION_CODEC_RESERVED (0b11) cannot be encoded',
    );
  }
  if (header.codec != CompressionCodec.COMPRESSION_CODEC_ZSTD_DICT &&
      header.dictId != 0) {
    throw ArgumentError.value(
      header.dictId,
      'dictId',
      'dictId must be 0 when codec is ${header.codec.name}',
    );
  }
  if (header.codec == CompressionCodec.COMPRESSION_CODEC_ZSTD_DICT &&
      header.dictId == 0) {
    throw ArgumentError.value(
      header.dictId,
      'dictId',
      'dictId must be non-zero when codec is COMPRESSION_CODEC_ZSTD_DICT',
    );
  }

  final out = Uint8List(wireHeaderBytes);
  final view = ByteData.sublistView(out);
  view.setUint32(0, header.bodyLength, Endian.big);
  view.setUint8(4, header.flags);
  view.setUint8(5, header.dictId);
  return out;
}

/// Decodes a 6-byte Protocol v3 frame header starting at [offset].
WireFrameHeader decodeWireHeader(Uint8List bytes, {int offset = 0}) {
  if (offset < 0 || offset > bytes.length) {
    throw RangeError.range(offset, 0, bytes.length, 'offset');
  }
  if (bytes.length - offset < wireHeaderBytes) {
    throw FormatException(
      'Expected at least $wireHeaderBytes bytes for v3 frame header, '
      'got ${bytes.length - offset}',
    );
  }

  final view = ByteData.sublistView(bytes, offset, offset + wireHeaderBytes);
  final bodyLength = view.getUint32(0, Endian.big);
  final flags = view.getUint8(4);
  final dictId = view.getUint8(5);

  if ((flags & frameFlagReservedMask) != 0) {
    throw FormatException(
      'Reserved frame header flag bits set: 0x${flags.toRadixString(16)}',
    );
  }

  final codecBits = flags & frameFlagCodecMask;
  final codec = switch (codecBits) {
    0 => CompressionCodec.COMPRESSION_CODEC_RAW,
    1 => CompressionCodec.COMPRESSION_CODEC_ZSTD,
    2 => CompressionCodec.COMPRESSION_CODEC_ZSTD_DICT,
    _ => throw FormatException(
      'Unsupported compression codec bits: $codecBits',
    ),
  };

  if (codec != CompressionCodec.COMPRESSION_CODEC_ZSTD_DICT && dictId != 0) {
    throw FormatException(
      'Expected dictId 0 for codec ${codec.name}, got $dictId',
    );
  }
  if (codec == CompressionCodec.COMPRESSION_CODEC_ZSTD_DICT && dictId == 0) {
    throw const FormatException(
      'Expected non-zero dictId for codec COMPRESSION_CODEC_ZSTD_DICT',
    );
  }

  return WireFrameHeader(
    bodyLength: bodyLength,
    codec: codec,
    rawPayload: (flags & frameFlagRawPayload) != 0,
    idempotent: (flags & frameFlagIdempotent) != 0,
    endOfStream: (flags & frameFlagEndOfStream) != 0,
    microControl: (flags & frameFlagMicroControl) != 0,
    dictId: dictId,
  );
}

/// Discriminator for the 9-byte micro-control fast-path frame.
enum MicroControlType {
  ping(microPingType),
  pong(microPongType);

  const MicroControlType(this.wireTag);

  /// 1-byte `msg_type` wire value (`0x01` = PING, `0x02` = PONG).
  final int wireTag;
}

/// Decoded 15-byte micro-control `PING` / `PONG` frame (6B header + 9B body).
final class MicroControlFrame {
  const MicroControlFrame({required this.type, required this.monotonicUs});

  final MicroControlType type;

  /// Raw 64-bit monotonic timestamp in microseconds (matches `u64` big-endian
  /// wire representation bit-for-bit on 64-bit Dart VM).
  final int monotonicUs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MicroControlFrame &&
          other.type == type &&
          other.monotonicUs == monotonicUs;

  @override
  int get hashCode => Object.hash(type, monotonicUs);

  @override
  String toString() =>
      'MicroControlFrame(type: ${type.name}, monotonicUs: $monotonicUs)';
}

Uint8List _encodeMicroControl(MicroControlType type, int monotonicUs) {
  final out = Uint8List(microControlFrameBytes);
  final view = ByteData.sublistView(out);
  view.setUint32(0, microControlBodyBytes, Endian.big);
  view.setUint8(4, frameFlagMicroControl);
  view.setUint8(5, 0);
  view.setUint8(6, type.wireTag);
  view.setUint64(7, monotonicUs, Endian.big);
  return out;
}

/// Encodes a 15-byte micro-control `PING` frame (6B header + 9B body).
Uint8List encodeMicroPing(int monotonicUs) =>
    _encodeMicroControl(MicroControlType.ping, monotonicUs);

/// Encodes a 15-byte micro-control `PONG` frame (6B header + 9B body).
Uint8List encodeMicroPong(int monotonicUs) =>
    _encodeMicroControl(MicroControlType.pong, monotonicUs);

/// Decodes a 15-byte micro-control `PING` or `PONG` frame starting at [offset].
MicroControlFrame decodeMicroControl(Uint8List bytes, {int offset = 0}) {
  if (offset < 0 || offset > bytes.length) {
    throw RangeError.range(offset, 0, bytes.length, 'offset');
  }
  if (bytes.length - offset < microControlFrameBytes) {
    throw FormatException(
      'Expected at least $microControlFrameBytes bytes for micro-control frame, '
      'got ${bytes.length - offset}',
    );
  }

  final header = decodeWireHeader(bytes, offset: offset);
  if (!header.microControl) {
    throw const FormatException(
      'Missing FRAME_FLAG_MICRO_CONTROL (0x20) on micro-control frame',
    );
  }
  if (header.codec != CompressionCodec.COMPRESSION_CODEC_RAW ||
      header.rawPayload ||
      header.idempotent ||
      header.endOfStream ||
      header.dictId != 0) {
    throw FormatException(
      'Unexpected flags or dictId on micro-control frame: $header',
    );
  }
  if (header.bodyLength != microControlBodyBytes) {
    throw FormatException(
      'Expected micro-control bodyLength $microControlBodyBytes, '
      'got ${header.bodyLength}',
    );
  }

  final view = ByteData.sublistView(
    bytes,
    offset + wireHeaderBytes,
    offset + microControlFrameBytes,
  );
  final msgType = view.getUint8(0);
  final type = switch (msgType) {
    microPingType => MicroControlType.ping,
    microPongType => MicroControlType.pong,
    _ => throw FormatException(
      'Unknown micro-control msg_type: 0x${msgType.toRadixString(16)}',
    ),
  };
  final monotonicUs = view.getUint64(1, Endian.big);
  return MicroControlFrame(type: type, monotonicUs: monotonicUs);
}

/// Decodes a 15-byte micro-control `PING` frame, rejecting non-`PING` types.
MicroControlFrame decodeMicroPing(Uint8List bytes, {int offset = 0}) {
  final frame = decodeMicroControl(bytes, offset: offset);
  if (frame.type != MicroControlType.ping) {
    throw FormatException('Expected micro PING (0x01), got ${frame.type.name}');
  }
  return frame;
}

/// Decodes a 15-byte micro-control `PONG` frame, rejecting non-`PONG` types.
MicroControlFrame decodeMicroPong(Uint8List bytes, {int offset = 0}) {
  final frame = decodeMicroControl(bytes, offset: offset);
  if (frame.type != MicroControlType.pong) {
    throw FormatException('Expected micro PONG (0x02), got ${frame.type.name}');
  }
  return frame;
}

/// Maps logical non-negative [QuicPriority] enum values to signed QUIC
/// `SendStream::set_priority(i32)` transport values.
int quicPriorityToTransport(QuicPriority priority) => switch (priority) {
  QuicPriority.QUIC_PRIORITY_LOW => -50,
  QuicPriority.QUIC_PRIORITY_NORMAL => 0,
  QuicPriority.QUIC_PRIORITY_HIGH => 50,
  QuicPriority.QUIC_PRIORITY_CRITICAL => 100,
  _ => throw ArgumentError.value(
    priority,
    'priority',
    'QuicPriority must be LOW, NORMAL, HIGH, or CRITICAL',
  ),
};

/// Packs [CapabilityBit] indices (`1..63`) into a `uint64` bitmask.
Int64 capabilityMask(Iterable<CapabilityBit> bits) {
  var mask = Int64.ZERO;
  for (final bit in bits) {
    if (bit == CapabilityBit.CAPABILITY_BIT_UNSPECIFIED ||
        bit.value < 1 ||
        bit.value > 63) {
      throw ArgumentError.value(
        bit,
        'bits',
        'CapabilityBit index must be in range 1..63',
      );
    }
    mask |= Int64.ONE << bit.value;
  }
  return mask;
}

/// Returns whether [bit] is set in the `uint64` capability [mask].
bool hasCapability(Int64 mask, CapabilityBit bit) {
  if (bit == CapabilityBit.CAPABILITY_BIT_UNSPECIFIED ||
      bit.value < 1 ||
      bit.value > 63) {
    return false;
  }
  return (mask & (Int64.ONE << bit.value)) != Int64.ZERO;
}
