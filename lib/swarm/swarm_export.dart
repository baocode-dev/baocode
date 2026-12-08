import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:image/image.dart' as image;

export 'swarm_export_stub.dart'
    if (dart.library.io) 'swarm_export_io.dart'
    show exportSwarmBytes;

class SwarmExportCancelled implements Exception {
  const SwarmExportCancelled();
}

/// Evenly samples a bounded number of real board frames, including both ends.
/// No empty frames are generated for gaps in board sequence numbers.
List<int> sampleSwarmFrames(List<int> sequences, {int maxFrames = 48}) {
  if (maxFrames < 2) throw ArgumentError.value(maxFrames, 'maxFrames');
  if (sequences.length <= maxFrames) return List.of(sequences);
  return [
    for (var i = 0; i < maxFrames; i++)
      sequences[(i * (sequences.length - 1) / (maxFrames - 1)).round()],
  ];
}

/// Captures the actual graph widget. Image quantization and GIF compression run
/// on a worker isolate; the UI only captures bounded PNG frames between paints.
/// The caller pauses playback and restores its original frame in a finally.
Future<Uint8List> captureSwarmGif({
  required GlobalKey boundaryKey,
  required List<int> sequences,
  required Future<void> Function(int seq) showFrame,
  required bool Function() isCancelled,
  void Function(int done, int total)? onProgress,
  int maxFrames = 48,
  int maxWidth = 960,
  int frameDurationMs = 500,
}) async {
  final sampled = sampleSwarmFrames(sequences, maxFrames: maxFrames);
  if (sampled.isEmpty) throw StateError('No board frames to export');
  final frames = <Uint8List>[];
  for (final (i, seq) in sampled.indexed) {
    if (isCancelled()) throw const SwarmExportCancelled();
    await showFrame(seq);
    WidgetsBinding.instance.scheduleFrame();
    await WidgetsBinding.instance.endOfFrame;
    if (isCancelled()) throw const SwarmExportCancelled();
    final render = boundaryKey.currentContext?.findRenderObject();
    if (render is! RenderRepaintBoundary ||
        !render.hasSize ||
        render.size.isEmpty) {
      throw StateError('The graph is no longer visible');
    }
    final ratio = math.min(
      1.0,
      math.min(maxWidth / render.size.width, 720 / render.size.height),
    );
    final frame = await render.toImage(pixelRatio: ratio);
    try {
      final png = await frame.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) throw StateError('Could not capture the graph');
      frames.add(png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes));
    } finally {
      frame.dispose();
    }
    onProgress?.call(i + 1, sampled.length);
  }
  if (isCancelled()) throw const SwarmExportCancelled();
  final bytes = await compute(encodeSwarmGif, (
    frames: frames,
    durationMs: frameDurationMs,
  ));
  if (isCancelled()) throw const SwarmExportCancelled();
  return bytes;
}

/// Pure encoder entry point, also used by export regression tests.
Uint8List encodeSwarmGif(({List<Uint8List> frames, int durationMs}) request) {
  final encoder = image.GifEncoder(
    repeat: 0,
    quantizerType: image.QuantizerType.octree,
    dither: image.DitherKernel.none,
  );
  int? width;
  int? height;
  for (final png in request.frames) {
    final decoded = image.decodePng(png);
    if (decoded == null) throw FormatException('Invalid captured PNG frame');
    width ??= decoded.width;
    height ??= decoded.height;
    // A live count may change a legend's height while exporting. Normalize
    // to the first captured canvas so the animation always has one size.
    final frame = decoded.width == width && decoded.height == height
        ? decoded
        : image.copyResize(decoded, width: width, height: height);
    encoder.addFrame(
      frame,
      duration: (request.durationMs / 10).round().clamp(1, 65535),
    );
  }
  final bytes = encoder.finish();
  if (bytes == null) throw StateError('No frames were encoded');
  return bytes;
}
