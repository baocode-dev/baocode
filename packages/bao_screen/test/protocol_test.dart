import 'dart:typed_data';

import 'package:bao_screen/bao_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ScreenProtocol wire packets', () {
    test('0x01 VideoFrame round-trip and exact little-endian layout', () {
      final nal = Uint8List.fromList([
        0x00,
        0x00,
        0x00,
        0x01,
        0x67,
        0x42,
        0x00,
        0x1E,
        0x00,
        0x00,
        0x00,
        0x01,
        0x65,
        0x88,
      ]);
      final packet = VideoFramePacket(
        seq: 0x12345678,
        tsMs: 0x9ABCDEF0,
        flags:
            EncodedVideoFrame.flagIdr |
            EncodedVideoFrame.flagHasSpsPps |
            EncodedVideoFrame.flagControlMode,
        width: 1920,
        height: 1080,
        displayId: 2,
        nalBytes: nal,
      );

      final encoded = ScreenProtocol.encode(packet);
      expect(encoded.length, 16 + nal.length);
      expect(encoded[0], 0x01);
      final view = ByteData.sublistView(encoded);
      expect(view.getUint32(1, Endian.little), 0x12345678);
      expect(view.getUint32(5, Endian.little), 0x9ABCDEF0);
      expect(view.getUint8(9), 0x07);
      expect(view.getUint16(10, Endian.little), 1920);
      expect(view.getUint16(12, Endian.little), 1080);
      expect(view.getUint16(14, Endian.little), 2);

      final decoded = ScreenProtocol.decode(encoded);
      expect(decoded, packet);
      final framePacket = decoded as VideoFramePacket;
      expect(framePacket.isIdr, isTrue);
      expect(framePacket.hasSpsPps, isTrue);
      expect(framePacket.isControlMode, isTrue);
    });

    test('0x01 VideoFrame handles empty and large NAL payloads', () {
      final emptyPacket = VideoFramePacket(
        seq: 0,
        tsMs: 0,
        flags: 0,
        width: 640,
        height: 360,
        displayId: 0,
        nalBytes: Uint8List(0),
      );
      expect(
        ScreenProtocol.decode(ScreenProtocol.encode(emptyPacket)),
        emptyPacket,
      );

      final largeNal = Uint8List.fromList(
        List<int>.generate(256 * 1024, (i) => (i * 31) & 0xFF),
      );
      final largePacket = VideoFramePacket(
        seq: 42,
        tsMs: 123456,
        flags: EncodedVideoFrame.flagIdr,
        width: 3840,
        height: 2160,
        displayId: 1,
        nalBytes: largeNal,
      );
      expect(
        ScreenProtocol.decode(ScreenProtocol.encode(largePacket)),
        largePacket,
      );
    });

    test('0x02 StatusJson round-trip', () {
      const status = ScreenHostStatus(
        displays: [
          ScreenDisplay(
            id: 1,
            name: 'Built-in Retina Display',
            width: 1512,
            height: 982,
            scale: 2.0,
            x: 0,
            y: 0,
            primary: true,
            active: true,
          ),
          ScreenDisplay(
            id: 2,
            name: 'Studio Display',
            width: 2560,
            height: 1440,
            scale: 2.0,
            x: 1512,
            y: -200,
            primary: false,
            active: false,
          ),
        ],
        activeDisplay: 1,
        locked: false,
        canControl: true,
        stats: ScreenStreamStats(
          fps: 29.5,
          bitrateKbps: 2800,
          rttMs: 18,
          droppedFrames: 3,
          sentFrames: 420,
          width: 1600,
          height: 1038,
        ),
        cursor: ScreenCursorState(visible: true, x: 0.45, y: 0.62),
        mode: ScreenMode.control,
      );
      const packet = StatusJsonPacket(status: status);
      final encoded = ScreenProtocol.encode(packet);
      expect(encoded[0], 0x02);
      expect(ScreenProtocol.decode(encoded), packet);
    });

    test('0x11 StreamConfigJson round-trip', () {
      const config = ScreenStreamConfig(
        mode: ScreenMode.control,
        displayId: 2,
        maxWidth: 1920,
        maxHeight: 1080,
        fps: 60,
        bitrateKbps: 6000,
        forceIdr: true,
      );
      const packet = StreamConfigPacket(config: config);
      final encoded = ScreenProtocol.encode(packet);
      expect(encoded[0], 0x11);
      expect(ScreenProtocol.decode(encoded), packet);

      const minimal = StreamConfigPacket(
        config: ScreenStreamConfig(mode: ScreenMode.preview),
      );
      expect(ScreenProtocol.decode(ScreenProtocol.encode(minimal)), minimal);

      const recovery = StreamConfigPacket(
        config: ScreenStreamConfig(needIdr: true),
      );
      final encodedRecovery = ScreenProtocol.encode(recovery);
      expect(ScreenProtocol.decode(encodedRecovery), recovery);
      expect(
        (ScreenProtocol.decode(
          encodedRecovery,
        ) as StreamConfigPacket).config.needIdr,
        isTrue,
      );
    });

    test('0x12 FrameAck round-trip and exact 9-byte layout', () {
      const packet = FrameAckPacket(lastDecodedSeq: 987654, clientTsMs: 424242);
      final encoded = ScreenProtocol.encode(packet);
      expect(encoded.length, 9);
      expect(encoded[0], 0x12);
      final view = ByteData.sublistView(encoded);
      expect(view.getUint32(1, Endian.little), 987654);
      expect(view.getUint32(5, Endian.little), 424242);
      expect(packet.needIdr, isFalse);
      expect(ScreenProtocol.decode(encoded), packet);
    });

    test('0x12 FrameAck extended 10-byte layout with needIdr flag', () {
      const packet = FrameAckPacket(
        lastDecodedSeq: 123,
        clientTsMs: 456,
        flags: FrameAckPacket.flagNeedIdr,
      );
      final encoded = ScreenProtocol.encode(packet);
      expect(encoded.length, 10);
      expect(encoded[0], 0x12);
      expect(encoded[9], FrameAckPacket.flagNeedIdr);
      final decoded = ScreenProtocol.decode(encoded) as FrameAckPacket;
      expect(decoded, packet);
      expect(decoded.needIdr, isTrue);
    });
  });

  group('0x10 InputEvent & native payload round-trip', () {
    test('PointerMoveAbs edge coordinates', () {
      for (final coords in [
        (0.0, 0.0),
        (1.0, 1.0),
        (0.5, 0.25),
        (0.12345, 0.98765),
      ]) {
        final event = PointerMoveAbsEvent(
          displayId: 3,
          x: coords.$1,
          y: coords.$2,
        );
        final native = event.toNativePayload();
        expect(native.length, 11);
        expect(native[0], ScreenInputKind.pointerMoveAbs);

        final wire = ScreenProtocol.encode(InputEventPacket(event: event));
        expect(wire[0], ScreenPacketType.inputEvent);
        expect(wire.sublist(1), native);

        final decoded =
            (ScreenProtocol.decode(wire) as InputEventPacket).event
                as PointerMoveAbsEvent;
        expect(decoded.displayId, 3);
        expect(decoded.x, closeTo(coords.$1, 1e-6));
        expect(decoded.y, closeTo(coords.$2, 1e-6));
      }
    });

    test('PointerMoveRel positive and negative deltas', () {
      const event = PointerMoveRelEvent(displayId: 1, dx: -0.025, dy: 0.125);
      final native = event.toNativePayload();
      expect(native.length, 11);
      expect(native[0], ScreenInputKind.pointerMoveRel);

      final decoded =
          ScreenInputEvent.fromNativePayload(native) as PointerMoveRelEvent;
      expect(decoded.displayId, 1);
      expect(decoded.dx, closeTo(-0.025, 1e-6));
      expect(decoded.dy, closeTo(0.125, 1e-6));
    });

    test('PointerButton all buttons, states, and sentinel coords', () {
      for (final button in ScreenPointerButton.values) {
        for (final down in [true, false]) {
          final event = PointerButtonEvent(
            displayId: 2,
            button: button,
            down: down,
            x: -1.0,
            y: -1.0,
          );
          final wire = ScreenProtocol.encode(InputEventPacket(event: event));
          expect(wire.length, 14);
          final decoded =
              (ScreenProtocol.decode(wire) as InputEventPacket).event
                  as PointerButtonEvent;
          expect(decoded.displayId, 2);
          expect(decoded.button, button);
          expect(decoded.down, down);
          expect(decoded.x, closeTo(-1.0, 1e-6));
          expect(decoded.y, closeTo(-1.0, 1e-6));
        }
      }
    });

    test('PointerScroll', () {
      const event = PointerScrollEvent(displayId: 0, dx: -12.5, dy: 48.25);
      final wire = ScreenProtocol.encode(const InputEventPacket(event: event));
      expect(wire.length, 12);
      final decoded =
          (ScreenProtocol.decode(wire) as InputEventPacket).event
              as PointerScrollEvent;
      expect(decoded.displayId, 0);
      expect(decoded.dx, closeTo(-12.5, 1e-6));
      expect(decoded.dy, closeTo(48.25, 1e-6));
    });

    test('KeyCode with modifiers', () {
      const event = KeyCodeEvent(
        hidUsage: HidKeys.c,
        down: true,
        modifiers: KeyModifiers.ctrl | KeyModifiers.shift | KeyModifiers.meta,
      );
      final native = event.toNativePayload();
      expect(native.length, 7);
      expect(native[0], ScreenInputKind.keyCode);
      expect(ScreenInputEvent.fromNativePayload(native), event);

      final wire = ScreenProtocol.encode(const InputEventPacket(event: event));
      expect(ScreenProtocol.decode(wire), const InputEventPacket(event: event));
    });

    test('UnicodeText supports Chinese UTF-8, emoji, and empty text', () {
      for (final text in [
        '',
        'Hello, BaoCode!',
        '你好世界，端到端加密远程控制测试！',
        '代码修改完成 🚀🎉 café 日本語',
      ]) {
        final event = UnicodeTextEvent(text: text);
        final wire = ScreenProtocol.encode(InputEventPacket(event: event));
        final decoded = ScreenProtocol.decode(wire);
        expect(decoded, InputEventPacket(event: event));
      }

      // Exceeding u16 UTF-8 byte length throws RangeError.
      final oversized = UnicodeTextEvent(text: '中' * 22000); // 66,000 bytes
      expect(oversized.toNativePayload, throwsRangeError);
    });

    test('Shortcut round-trip for every ScreenShortcut value (1..15)', () {
      expect(ScreenShortcut.values.length, 15);
      for (final shortcut in ScreenShortcut.values) {
        final event = ShortcutEvent(shortcut: shortcut);
        final native = event.toNativePayload();
        expect(native.length, 2);
        expect(native[0], ScreenInputKind.shortcut);
        expect(native[1], shortcut.id);
        final wire = ScreenProtocol.encode(InputEventPacket(event: event));
        expect(ScreenProtocol.decode(wire), InputEventPacket(event: event));
      }
    });
  });

  group('Native BinaryCodec payloads & error handling', () {
    test('encoded_frames and decode_frame round-trip', () {
      final frame = EncodedVideoFrame(
        flags: EncodedVideoFrame.flagIdr | EncodedVideoFrame.flagHasSpsPps,
        width: 1280,
        height: 720,
        tsMs: 999888,
        nalBytes: Uint8List.fromList([0, 0, 0, 1, 0x65, 0x01, 0x02]),
      );

      final encodedNative = ScreenProtocol.encodeNativeEncodedFrame(frame);
      expect(encodedNative.lengthInBytes, 9 + frame.nalBytes.length);
      expect(ScreenProtocol.decodeNativeEncodedFrame(encodedNative), frame);

      final decodeNative = ScreenProtocol.encodeNativeDecodeFrame(77, frame);
      expect(decodeNative.lengthInBytes, 13 + frame.nalBytes.length);
      final parsed = ScreenProtocol.decodeNativeDecodeFrame(decodeNative);
      expect(parsed.viewerId, 77);
      expect(parsed.frame, frame);
    });

    test('malformed payloads throw FormatException', () {
      expect(() => ScreenProtocol.decode(Uint8List(0)), throwsFormatException);
      expect(
        () => ScreenProtocol.decode(Uint8List.fromList([0xFF])),
        throwsFormatException,
      );
      expect(
        () => ScreenProtocol.decode(Uint8List.fromList([0x01, 1, 2, 3])),
        throwsFormatException,
      );
      expect(
        () => ScreenProtocol.decode(Uint8List.fromList([0x12, 1, 2])),
        throwsFormatException,
      );
      expect(
        () => ScreenInputEvent.fromNativePayload(Uint8List(0)),
        throwsFormatException,
      );
      expect(
        () => ScreenInputEvent.fromNativePayload(Uint8List.fromList([99])),
        throwsFormatException,
      );
      expect(
        () => ScreenInputEvent.fromNativePayload(
          Uint8List.fromList([ScreenInputKind.unicodeText, 10, 0, 65]),
        ),
        throwsFormatException,
      );
      expect(
        () => ScreenProtocol.decodeNativeEncodedFrame(ByteData(4)),
        throwsFormatException,
      );
      expect(
        () => ScreenProtocol.decodeNativeDecodeFrame(ByteData(8)),
        throwsFormatException,
      );
    });
  });

  group('HidKeys helpers', () {
    test('maps Flutter PhysicalKeyboardKey and LogicalKeyboardKey', () {
      expect(HidKeys.fromPhysicalKey(PhysicalKeyboardKey.keyA), HidKeys.a);
      expect(HidKeys.fromPhysicalKey(PhysicalKeyboardKey.enter), HidKeys.enter);
      expect(HidKeys.fromPhysicalKey(PhysicalKeyboardKey.f12), HidKeys.f12);
      expect(
        HidKeys.fromPhysicalKey(PhysicalKeyboardKey.metaLeft),
        HidKeys.metaLeft,
      );

      expect(HidKeys.fromLogicalKey(LogicalKeyboardKey.keyZ), HidKeys.z);
      expect(
        HidKeys.fromLogicalKey(LogicalKeyboardKey.arrowUp),
        HidKeys.arrowUp,
      );
      expect(HidKeys.fromLogicalKey(LogicalKeyboardKey.escape), HidKeys.escape);
    });
  });
}
