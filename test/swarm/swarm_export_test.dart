import 'dart:typed_data';

import 'package:baocode/swarm/swarm_export.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

void main() {
  test(
    'samples real sequences with both endpoints and a bounded frame count',
    () {
      final sequences = List.generate(10000, (i) => 100 + i * 7);
      final sampled = sampleSwarmFrames(sequences, maxFrames: 32);
      expect(sampled, hasLength(32));
      expect(sampled.first, sequences.first);
      expect(sampled.last, sequences.last);
      expect(sampled.toSet(), hasLength(32));
      expect(sampled.every(sequences.contains), isTrue);
      expect(sampleSwarmFrames([100, 105, 900]), [100, 105, 900]);
    },
  );

  test('encodes multiple actual frames as a readable animated GIF', () {
    Uint8List png(int red, int green) {
      final frame = image.Image(width: 24, height: 16, numChannels: 3);
      image.fill(frame, color: image.ColorRgb8(red, green, 20));
      return image.encodePng(frame);
    }

    final gif = encodeSwarmGif((
      frames: [png(200, 20), png(20, 200)],
      durationMs: 500,
    ));
    expect(String.fromCharCodes(gif.take(6)), 'GIF89a');
    final decoded = image.decodeGif(gif)!;
    expect(decoded.numFrames, 2);
    expect(decoded.width, 24);
    expect(decoded.height, 16);
    expect(decoded.frames.first.frameDuration, 500);
    expect(
      decoded.frames.first.getPixel(1, 1).r,
      greaterThan(decoded.frames.first.getPixel(1, 1).g),
    );
    expect(
      decoded.frames.last.getPixel(1, 1).g,
      greaterThan(decoded.frames.last.getPixel(1, 1).r),
    );
  });

  test('rejects empty and corrupted captured frames', () {
    expect(
      () => encodeSwarmGif((frames: [], durationMs: 500)),
      throwsStateError,
    );
    expect(
      () => encodeSwarmGif((frames: [Uint8List(5)], durationMs: 500)),
      throwsFormatException,
    );
  });
}
