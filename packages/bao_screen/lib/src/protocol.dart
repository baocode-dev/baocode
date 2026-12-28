import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'models.dart';

/// Leading packet type byte for binary `LinkChannel` messages.
abstract final class ScreenPacketType {
  static const int videoFrame = 0x01;
  static const int statusJson = 0x02;
  static const int audioFrame = 0x03; // Reserved for future audio support.
  static const int inputEvent = 0x10;
  static const int streamConfigJson = 0x11;
  static const int frameAck = 0x12;
}

/// Kind byte for `0x10 InputEvent` payloads (and native `injectInput`).
abstract final class ScreenInputKind {
  static const int pointerMoveAbs = 1;
  static const int pointerMoveRel = 2;
  static const int pointerButton = 3;
  static const int pointerScroll = 4;
  static const int keyCode = 5;
  static const int unicodeText = 6;
  static const int shortcut = 7;
}

/// Mouse button codes for [PointerButtonEvent].
enum ScreenPointerButton {
  left(0),
  right(1),
  middle(2);

  const ScreenPointerButton(this.code);

  final int code;

  static ScreenPointerButton fromCode(int code) {
    return switch (code) {
      0 => ScreenPointerButton.left,
      1 => ScreenPointerButton.right,
      2 => ScreenPointerButton.middle,
      _ => throw FormatException('Unknown ScreenPointerButton code: $code'),
    };
  }
}

/// Platform-normalized semantic shortcut identifiers for [ShortcutEvent].
enum ScreenShortcut {
  copy(1),
  paste(2),
  cut(3),
  undo(4),
  redo(5),
  selectAll(6),
  escape(7),
  tab(8),
  enter(9),
  backspace(10),
  delete(11),
  arrowUp(12),
  arrowDown(13),
  arrowLeft(14),
  arrowRight(15);

  const ScreenShortcut(this.id);

  final int id;

  static ScreenShortcut fromId(int id) {
    for (final value in values) {
      if (value.id == id) return value;
    }
    throw FormatException('Unknown ScreenShortcut id: $id');
  }
}

/// Base type for remote input events sent inside `0x10 InputEvent` packets and
/// passed directly (without the `0x10` prefix) to native `injectInput`.
@immutable
sealed class ScreenInputEvent {
  const ScreenInputEvent();

  int get kind;

  /// Encodes this event as `[kind:u8][payload...]` in little-endian order for
  /// direct delivery to native `injectInput`.
  Uint8List toNativePayload();

  /// Encodes this event as a complete `0x10 InputEvent` wire packet.
  Uint8List toWirePacket() {
    final native = toNativePayload();
    final out = Uint8List(1 + native.length);
    out[0] = ScreenPacketType.inputEvent;
    out.setRange(1, out.length, native);
    return out;
  }

  /// Decodes a native `injectInput` payload (`[kind:u8][payload...]`).
  static ScreenInputEvent fromNativePayload(Uint8List bytes) {
    if (bytes.isEmpty) {
      throw const FormatException('Empty InputEvent payload');
    }
    final data = ByteData.sublistView(bytes);
    final kind = data.getUint8(0);
    switch (kind) {
      case ScreenInputKind.pointerMoveAbs:
        _requireLength(bytes, 11, 'PointerMoveAbs');
        return PointerMoveAbsEvent(
          displayId: data.getUint16(1, Endian.little),
          x: data.getFloat32(3, Endian.little),
          y: data.getFloat32(7, Endian.little),
        );
      case ScreenInputKind.pointerMoveRel:
        _requireLength(bytes, 11, 'PointerMoveRel');
        return PointerMoveRelEvent(
          displayId: data.getUint16(1, Endian.little),
          dx: data.getFloat32(3, Endian.little),
          dy: data.getFloat32(7, Endian.little),
        );
      case ScreenInputKind.pointerButton:
        _requireLength(bytes, 13, 'PointerButton');
        return PointerButtonEvent(
          displayId: data.getUint16(1, Endian.little),
          button: ScreenPointerButton.fromCode(data.getUint8(3)),
          down: data.getUint8(4) != 0,
          x: data.getFloat32(5, Endian.little),
          y: data.getFloat32(9, Endian.little),
        );
      case ScreenInputKind.pointerScroll:
        _requireLength(bytes, 11, 'PointerScroll');
        return PointerScrollEvent(
          displayId: data.getUint16(1, Endian.little),
          dx: data.getFloat32(3, Endian.little),
          dy: data.getFloat32(7, Endian.little),
        );
      case ScreenInputKind.keyCode:
        _requireLength(bytes, 7, 'KeyCode');
        return KeyCodeEvent(
          hidUsage: data.getUint32(1, Endian.little),
          down: data.getUint8(5) != 0,
          modifiers: data.getUint8(6),
        );
      case ScreenInputKind.unicodeText:
        _requireMinLength(bytes, 3, 'UnicodeText');
        final utf8Len = data.getUint16(1, Endian.little);
        if (bytes.length < 3 + utf8Len) {
          throw FormatException(
            'Truncated UnicodeText payload: expected ${3 + utf8Len} bytes, '
            'got ${bytes.length}',
          );
        }
        final text = utf8.decode(Uint8List.sublistView(bytes, 3, 3 + utf8Len));
        return UnicodeTextEvent(text: text);
      case ScreenInputKind.shortcut:
        _requireLength(bytes, 2, 'Shortcut');
        return ShortcutEvent(shortcut: ScreenShortcut.fromId(data.getUint8(1)));
      default:
        throw FormatException('Unknown InputEvent kind: $kind');
    }
  }
}

/// Absolute normalized pointer movement (`x`, `y` in `0.0..1.0`).
final class PointerMoveAbsEvent extends ScreenInputEvent {
  const PointerMoveAbsEvent({
    required this.displayId,
    required this.x,
    required this.y,
  });

  final int displayId;
  final double x;
  final double y;

  @override
  int get kind => ScreenInputKind.pointerMoveAbs;

  @override
  Uint8List toNativePayload() {
    final out = Uint8List(11);
    final data = ByteData.sublistView(out);
    data.setUint8(0, kind);
    data.setUint16(1, displayId, Endian.little);
    data.setFloat32(3, x, Endian.little);
    data.setFloat32(7, y, Endian.little);
    return out;
  }

  @override
  bool operator ==(Object other) =>
      other is PointerMoveAbsEvent &&
      other.displayId == displayId &&
      other.x == x &&
      other.y == y;

  @override
  int get hashCode => Object.hash(kind, displayId, x, y);

  @override
  String toString() => 'PointerMoveAbs(display: $displayId, x: $x, y: $y)';
}

/// Relative pointer delta (normalized to display dimensions).
final class PointerMoveRelEvent extends ScreenInputEvent {
  const PointerMoveRelEvent({
    required this.displayId,
    required this.dx,
    required this.dy,
  });

  final int displayId;
  final double dx;
  final double dy;

  @override
  int get kind => ScreenInputKind.pointerMoveRel;

  @override
  Uint8List toNativePayload() {
    final out = Uint8List(11);
    final data = ByteData.sublistView(out);
    data.setUint8(0, kind);
    data.setUint16(1, displayId, Endian.little);
    data.setFloat32(3, dx, Endian.little);
    data.setFloat32(7, dy, Endian.little);
    return out;
  }

  @override
  bool operator ==(Object other) =>
      other is PointerMoveRelEvent &&
      other.displayId == displayId &&
      other.dx == dx &&
      other.dy == dy;

  @override
  int get hashCode => Object.hash(kind, displayId, dx, dy);

  @override
  String toString() => 'PointerMoveRel(display: $displayId, dx: $dx, dy: $dy)';
}

/// Pointer button press or release. Negative `x`/`y` means "use current cursor
/// position" on the native host.
final class PointerButtonEvent extends ScreenInputEvent {
  const PointerButtonEvent({
    required this.displayId,
    required this.button,
    required this.down,
    required this.x,
    required this.y,
  });

  final int displayId;
  final ScreenPointerButton button;
  final bool down;
  final double x;
  final double y;

  @override
  int get kind => ScreenInputKind.pointerButton;

  @override
  Uint8List toNativePayload() {
    final out = Uint8List(13);
    final data = ByteData.sublistView(out);
    data.setUint8(0, kind);
    data.setUint16(1, displayId, Endian.little);
    data.setUint8(3, button.code);
    data.setUint8(4, down ? 1 : 0);
    data.setFloat32(5, x, Endian.little);
    data.setFloat32(9, y, Endian.little);
    return out;
  }

  @override
  bool operator ==(Object other) =>
      other is PointerButtonEvent &&
      other.displayId == displayId &&
      other.button == button &&
      other.down == down &&
      other.x == x &&
      other.y == y;

  @override
  int get hashCode => Object.hash(kind, displayId, button, down, x, y);

  @override
  String toString() =>
      'PointerButton(display: $displayId, ${button.name}, '
      '${down ? 'down' : 'up'}, x: $x, y: $y)';
}

/// Smooth scroll event.
final class PointerScrollEvent extends ScreenInputEvent {
  const PointerScrollEvent({
    required this.displayId,
    required this.dx,
    required this.dy,
  });

  final int displayId;
  final double dx;
  final double dy;

  @override
  int get kind => ScreenInputKind.pointerScroll;

  @override
  Uint8List toNativePayload() {
    final out = Uint8List(11);
    final data = ByteData.sublistView(out);
    data.setUint8(0, kind);
    data.setUint16(1, displayId, Endian.little);
    data.setFloat32(3, dx, Endian.little);
    data.setFloat32(7, dy, Endian.little);
    return out;
  }

  @override
  bool operator ==(Object other) =>
      other is PointerScrollEvent &&
      other.displayId == displayId &&
      other.dx == dx &&
      other.dy == dy;

  @override
  int get hashCode => Object.hash(kind, displayId, dx, dy);

  @override
  String toString() => 'PointerScroll(display: $displayId, dx: $dx, dy: $dy)';
}

/// Physical/HID key press or release with modifier bitmask.
final class KeyCodeEvent extends ScreenInputEvent {
  const KeyCodeEvent({
    required this.hidUsage,
    required this.down,
    this.modifiers = 0,
  });

  final int hidUsage;
  final bool down;
  final int modifiers;

  @override
  int get kind => ScreenInputKind.keyCode;

  @override
  Uint8List toNativePayload() {
    final out = Uint8List(7);
    final data = ByteData.sublistView(out);
    data.setUint8(0, kind);
    data.setUint32(1, hidUsage, Endian.little);
    data.setUint8(5, down ? 1 : 0);
    data.setUint8(6, modifiers & 0xFF);
    return out;
  }

  @override
  bool operator ==(Object other) =>
      other is KeyCodeEvent &&
      other.hidUsage == hidUsage &&
      other.down == down &&
      other.modifiers == modifiers;

  @override
  int get hashCode => Object.hash(kind, hidUsage, down, modifiers);

  @override
  String toString() =>
      'KeyCode(hid: 0x${hidUsage.toRadixString(16)}, '
      '${down ? 'down' : 'up'}, mods: 0x${modifiers.toRadixString(16)})';
}

/// Direct UTF-8 Unicode text injection (e.g. CJK IME committed text).
final class UnicodeTextEvent extends ScreenInputEvent {
  const UnicodeTextEvent({required this.text});

  final String text;

  @override
  int get kind => ScreenInputKind.unicodeText;

  @override
  Uint8List toNativePayload() {
    final utf8Bytes = utf8.encode(text);
    if (utf8Bytes.length > 0xFFFF) {
      throw RangeError.range(
        utf8Bytes.length,
        0,
        0xFFFF,
        'text',
        'UTF-8 encoded UnicodeText exceeds 65535 bytes',
      );
    }
    final out = Uint8List(3 + utf8Bytes.length);
    final data = ByteData.sublistView(out);
    data.setUint8(0, kind);
    data.setUint16(1, utf8Bytes.length, Endian.little);
    out.setRange(3, out.length, utf8Bytes);
    return out;
  }

  @override
  bool operator ==(Object other) =>
      other is UnicodeTextEvent && other.text == text;

  @override
  int get hashCode => Object.hash(kind, text);

  @override
  String toString() => 'UnicodeText(length: ${text.length})';
}

/// High-level semantic shortcut resolved by the target OS (e.g. Cmd+C on macOS,
/// Ctrl+C on Windows/Linux).
final class ShortcutEvent extends ScreenInputEvent {
  const ShortcutEvent({required this.shortcut});

  final ScreenShortcut shortcut;

  @override
  int get kind => ScreenInputKind.shortcut;

  @override
  Uint8List toNativePayload() {
    final out = Uint8List(2);
    out[0] = kind;
    out[1] = shortcut.id;
    return out;
  }

  @override
  bool operator ==(Object other) =>
      other is ShortcutEvent && other.shortcut == shortcut;

  @override
  int get hashCode => Object.hash(kind, shortcut);

  @override
  String toString() => 'Shortcut(${shortcut.name})';
}

/// Base type for packets exchanged over the bidirectional binary `LinkChannel`.
@immutable
sealed class ScreenPacket {
  const ScreenPacket();

  int get type;
}

/// `0x01 VideoFrame`:
/// `[0x01][seq:u32][tsMs:u32][flags:u8][width:u16][height:u16][displayId:u16][nalBytes...]`
final class VideoFramePacket extends ScreenPacket {
  const VideoFramePacket({
    required this.seq,
    required this.tsMs,
    required this.flags,
    required this.width,
    required this.height,
    required this.displayId,
    required this.nalBytes,
  });

  factory VideoFramePacket.fromEncodedFrame({
    required int seq,
    required int displayId,
    required EncodedVideoFrame frame,
    int extraFlags = 0,
  }) {
    return VideoFramePacket(
      seq: seq,
      tsMs: frame.tsMs,
      flags: (frame.flags | extraFlags) & 0xFF,
      width: frame.width,
      height: frame.height,
      displayId: displayId,
      nalBytes: frame.nalBytes,
    );
  }

  static const int headerSize = 16;

  final int seq;
  final int tsMs;
  final int flags;
  final int width;
  final int height;
  final int displayId;
  final Uint8List nalBytes;

  @override
  int get type => ScreenPacketType.videoFrame;

  bool get isIdr => (flags & EncodedVideoFrame.flagIdr) != 0;
  bool get hasSpsPps => (flags & EncodedVideoFrame.flagHasSpsPps) != 0;
  bool get isControlMode => (flags & EncodedVideoFrame.flagControlMode) != 0;

  EncodedVideoFrame toEncodedFrame() => EncodedVideoFrame(
    flags: flags,
    width: width,
    height: height,
    tsMs: tsMs,
    nalBytes: nalBytes,
  );

  @override
  bool operator ==(Object other) =>
      other is VideoFramePacket &&
      other.seq == seq &&
      other.tsMs == tsMs &&
      other.flags == flags &&
      other.width == width &&
      other.height == height &&
      other.displayId == displayId &&
      _bytesEqual(other.nalBytes, nalBytes);

  @override
  int get hashCode => Object.hash(
    seq,
    tsMs,
    flags,
    width,
    height,
    displayId,
    Object.hashAll(nalBytes),
  );
}

/// `0x02 StatusJson`: `[0x02][utf8Json...]`
final class StatusJsonPacket extends ScreenPacket {
  const StatusJsonPacket({required this.status});

  final ScreenHostStatus status;

  @override
  int get type => ScreenPacketType.statusJson;

  @override
  bool operator ==(Object other) =>
      other is StatusJsonPacket && other.status == status;

  @override
  int get hashCode => Object.hash(type, status);
}

/// `0x10 InputEvent`: `[0x10][kind:u8][payload...]`
final class InputEventPacket extends ScreenPacket {
  const InputEventPacket({required this.event});

  final ScreenInputEvent event;

  @override
  int get type => ScreenPacketType.inputEvent;

  @override
  bool operator ==(Object other) =>
      other is InputEventPacket && other.event == event;

  @override
  int get hashCode => Object.hash(type, event);
}

/// `0x11 StreamConfigJson`: `[0x11][utf8Json...]`
final class StreamConfigPacket extends ScreenPacket {
  const StreamConfigPacket({required this.config});

  final ScreenStreamConfig config;

  @override
  int get type => ScreenPacketType.streamConfigJson;

  @override
  bool operator ==(Object other) =>
      other is StreamConfigPacket && other.config == config;

  @override
  int get hashCode => Object.hash(type, config);
}

/// `0x12 FrameAck`:
/// - Legacy 9-byte layout: `[0x12][lastDecodedSeq:u32][clientTsMs:u32]`
/// - Extended 10-byte layout: `[0x12][lastDecodedSeq:u32][clientTsMs:u32][flags:u8]`
final class FrameAckPacket extends ScreenPacket {
  const FrameAckPacket({
    required this.lastDecodedSeq,
    required this.clientTsMs,
    this.flags = 0,
  });

  static const int packetSize = 9;
  static const int extendedPacketSize = 10;

  /// Client requests a recovery IDR keyframe (decoder reference chain broken).
  static const int flagNeedIdr = 0x01;

  final int lastDecodedSeq;
  final int clientTsMs;
  final int flags;

  /// Whether the client explicitly requested a recovery IDR keyframe.
  bool get needIdr => (flags & flagNeedIdr) != 0;

  @override
  int get type => ScreenPacketType.frameAck;

  @override
  bool operator ==(Object other) =>
      other is FrameAckPacket &&
      other.lastDecodedSeq == lastDecodedSeq &&
      other.clientTsMs == clientTsMs &&
      other.flags == flags;

  @override
  int get hashCode => Object.hash(type, lastDecodedSeq, clientTsMs, flags);
}

/// Little-endian binary codec for both the `LinkChannel` wire protocol and the
/// native `BinaryCodec` platform channels.
abstract final class ScreenProtocol {
  /// Header length for `dev.baocode.bao_screen/encoded_frames`:
  /// `[flags:u8][width:u16][height:u16][tsMs:u32]`.
  static const int nativeEncodedFrameHeaderSize = 9;

  /// Header length for `dev.baocode.bao_screen/decode_frame`:
  /// `[viewerId:u32][flags:u8][width:u16][height:u16][tsMs:u32]`.
  static const int nativeDecodeFrameHeaderSize = 13;

  /// Encodes a [ScreenPacket] into bytes for transmission over `LinkChannel`.
  static Uint8List encode(ScreenPacket packet) {
    switch (packet) {
      case VideoFramePacket():
        final out = Uint8List(
          VideoFramePacket.headerSize + packet.nalBytes.length,
        );
        final data = ByteData.sublistView(out);
        data.setUint8(0, ScreenPacketType.videoFrame);
        data.setUint32(1, packet.seq, Endian.little);
        data.setUint32(5, packet.tsMs, Endian.little);
        data.setUint8(9, packet.flags & 0xFF);
        data.setUint16(10, packet.width, Endian.little);
        data.setUint16(12, packet.height, Endian.little);
        data.setUint16(14, packet.displayId, Endian.little);
        out.setRange(VideoFramePacket.headerSize, out.length, packet.nalBytes);
        return out;

      case StatusJsonPacket():
        final jsonBytes = utf8.encode(jsonEncode(packet.status.toJson()));
        final out = Uint8List(1 + jsonBytes.length);
        out[0] = ScreenPacketType.statusJson;
        out.setRange(1, out.length, jsonBytes);
        return out;

      case InputEventPacket():
        return packet.event.toWirePacket();

      case StreamConfigPacket():
        final jsonBytes = utf8.encode(jsonEncode(packet.config.toJson()));
        final out = Uint8List(1 + jsonBytes.length);
        out[0] = ScreenPacketType.streamConfigJson;
        out.setRange(1, out.length, jsonBytes);
        return out;

      case FrameAckPacket():
        final hasFlags = packet.flags != 0;
        final out = Uint8List(
          hasFlags
              ? FrameAckPacket.extendedPacketSize
              : FrameAckPacket.packetSize,
        );
        final data = ByteData.sublistView(out);
        data.setUint8(0, ScreenPacketType.frameAck);
        data.setUint32(1, packet.lastDecodedSeq, Endian.little);
        data.setUint32(5, packet.clientTsMs, Endian.little);
        if (hasFlags) {
          data.setUint8(9, packet.flags & 0xFF);
        }
        return out;
    }
  }

  /// Decodes a `LinkChannel` packet. Throws [FormatException] if malformed.
  static ScreenPacket decode(Uint8List bytes) {
    if (bytes.isEmpty) {
      throw const FormatException('Empty ScreenPacket');
    }
    final data = ByteData.sublistView(bytes);
    final type = data.getUint8(0);
    switch (type) {
      case ScreenPacketType.videoFrame:
        _requireMinLength(bytes, VideoFramePacket.headerSize, 'VideoFrame');
        final nalBytes = Uint8List.fromList(
          Uint8List.sublistView(bytes, VideoFramePacket.headerSize),
        );
        return VideoFramePacket(
          seq: data.getUint32(1, Endian.little),
          tsMs: data.getUint32(5, Endian.little),
          flags: data.getUint8(9),
          width: data.getUint16(10, Endian.little),
          height: data.getUint16(12, Endian.little),
          displayId: data.getUint16(14, Endian.little),
          nalBytes: nalBytes,
        );

      case ScreenPacketType.statusJson:
        final decoded = _decodeJsonMap(bytes, 1, 'StatusJson');
        return StatusJsonPacket(status: ScreenHostStatus.fromJson(decoded));

      case ScreenPacketType.inputEvent:
        _requireMinLength(bytes, 2, 'InputEvent');
        return InputEventPacket(
          event: ScreenInputEvent.fromNativePayload(
            Uint8List.sublistView(bytes, 1),
          ),
        );

      case ScreenPacketType.streamConfigJson:
        final decoded = _decodeJsonMap(bytes, 1, 'StreamConfigJson');
        return StreamConfigPacket(config: ScreenStreamConfig.fromJson(decoded));

      case ScreenPacketType.frameAck:
        if (bytes.length != FrameAckPacket.packetSize &&
            bytes.length != FrameAckPacket.extendedPacketSize) {
          throw FormatException(
            'Invalid FrameAck length: expected ${FrameAckPacket.packetSize} '
            'or ${FrameAckPacket.extendedPacketSize} bytes, got ${bytes.length}',
          );
        }
        return FrameAckPacket(
          lastDecodedSeq: data.getUint32(1, Endian.little),
          clientTsMs: data.getUint32(5, Endian.little),
          flags: bytes.length == FrameAckPacket.extendedPacketSize
              ? data.getUint8(9)
              : 0,
        );

      default:
        throw FormatException(
          'Unknown ScreenPacket type: 0x${type.toRadixString(16)}',
        );
    }
  }

  /// Encodes an [EncodedVideoFrame] into the native `encoded_frames` channel
  /// layout: `[flags:u8][width:u16][height:u16][tsMs:u32][annexBH264Bytes...]`.
  static ByteData encodeNativeEncodedFrame(EncodedVideoFrame frame) {
    final out = Uint8List(nativeEncodedFrameHeaderSize + frame.nalBytes.length);
    final data = ByteData.sublistView(out);
    data.setUint8(0, frame.flags & 0xFF);
    data.setUint16(1, frame.width, Endian.little);
    data.setUint16(3, frame.height, Endian.little);
    data.setUint32(5, frame.tsMs, Endian.little);
    out.setRange(nativeEncodedFrameHeaderSize, out.length, frame.nalBytes);
    return data;
  }

  /// Decodes a native `encoded_frames` BinaryCodec payload.
  static EncodedVideoFrame decodeNativeEncodedFrame(ByteData data) {
    if (data.lengthInBytes < nativeEncodedFrameHeaderSize) {
      throw FormatException(
        'Truncated native encoded frame: expected >= '
        '$nativeEncodedFrameHeaderSize bytes, got ${data.lengthInBytes}',
      );
    }
    final flags = data.getUint8(0);
    final width = data.getUint16(1, Endian.little);
    final height = data.getUint16(3, Endian.little);
    final tsMs = data.getUint32(5, Endian.little);
    final nalBytes = Uint8List.fromList(
      data.buffer.asUint8List(
        data.offsetInBytes + nativeEncodedFrameHeaderSize,
        data.lengthInBytes - nativeEncodedFrameHeaderSize,
      ),
    );
    return EncodedVideoFrame(
      flags: flags,
      width: width,
      height: height,
      tsMs: tsMs,
      nalBytes: nalBytes,
    );
  }

  /// Encodes a viewer decode request for `dev.baocode.bao_screen/decode_frame`:
  /// `[viewerId:u32][flags:u8][width:u16][height:u16][tsMs:u32][annexBH264Bytes...]`.
  static ByteData encodeNativeDecodeFrame(
    int viewerId,
    EncodedVideoFrame frame,
  ) {
    final out = Uint8List(nativeDecodeFrameHeaderSize + frame.nalBytes.length);
    final data = ByteData.sublistView(out);
    data.setUint32(0, viewerId, Endian.little);
    data.setUint8(4, frame.flags & 0xFF);
    data.setUint16(5, frame.width, Endian.little);
    data.setUint16(7, frame.height, Endian.little);
    data.setUint32(9, frame.tsMs, Endian.little);
    out.setRange(nativeDecodeFrameHeaderSize, out.length, frame.nalBytes);
    return data;
  }

  /// Decodes a `dev.baocode.bao_screen/decode_frame` payload (useful in tests).
  static ({int viewerId, EncodedVideoFrame frame}) decodeNativeDecodeFrame(
    ByteData data,
  ) {
    if (data.lengthInBytes < nativeDecodeFrameHeaderSize) {
      throw FormatException(
        'Truncated native decode frame: expected >= '
        '$nativeDecodeFrameHeaderSize bytes, got ${data.lengthInBytes}',
      );
    }
    final viewerId = data.getUint32(0, Endian.little);
    final flags = data.getUint8(4);
    final width = data.getUint16(5, Endian.little);
    final height = data.getUint16(7, Endian.little);
    final tsMs = data.getUint32(9, Endian.little);
    final nalBytes = Uint8List.fromList(
      data.buffer.asUint8List(
        data.offsetInBytes + nativeDecodeFrameHeaderSize,
        data.lengthInBytes - nativeDecodeFrameHeaderSize,
      ),
    );
    return (
      viewerId: viewerId,
      frame: EncodedVideoFrame(
        flags: flags,
        width: width,
        height: height,
        tsMs: tsMs,
        nalBytes: nalBytes,
      ),
    );
  }
}

Map<Object?, Object?> _decodeJsonMap(
  Uint8List bytes,
  int offset,
  String label,
) {
  final jsonText = utf8.decode(Uint8List.sublistView(bytes, offset));
  final decoded = jsonDecode(jsonText);
  if (decoded is! Map) {
    throw FormatException('$label payload must be a JSON object');
  }
  return decoded;
}

void _requireLength(Uint8List bytes, int expected, String label) {
  if (bytes.length < expected) {
    throw FormatException(
      'Truncated $label payload: expected $expected bytes, got ${bytes.length}',
    );
  }
}

void _requireMinLength(Uint8List bytes, int min, String label) {
  if (bytes.length < min) {
    throw FormatException(
      'Truncated $label payload: expected at least $min bytes, '
      'got ${bytes.length}',
    );
  }
}

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
