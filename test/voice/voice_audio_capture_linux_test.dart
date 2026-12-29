import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/voice/voice_audio_capture.dart';
import 'package:baocode/voice/voice_audio_capture_linux.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeProcess implements Process {
  _FakeProcess({this.immediateExitCode});

  final int? immediateExitCode;
  final StreamController<List<int>> stdoutCtrl = StreamController<List<int>>();
  final StreamController<List<int>> stderrCtrl = StreamController<List<int>>();
  final Completer<int> exitCompleter = Completer<int>();

  @override
  int get pid => 424242;

  @override
  Future<int> get exitCode => immediateExitCode != null
      ? Future.value(immediateExitCode)
      : exitCompleter.future;

  @override
  Stream<List<int>> get stdout => stdoutCtrl.stream;

  @override
  Stream<List<int>> get stderr => stderrCtrl.stream;

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!exitCompleter.isCompleted) exitCompleter.complete(0);
    return true;
  }

  void finish([int code = 0]) {
    if (!exitCompleter.isCompleted) exitCompleter.complete(code);
    unawaited(stdoutCtrl.close());
    unawaited(stderrCtrl.close());
  }
}

void main() {
  test('prefers pw-record, decodes unaligned f32le 640-sample chunks, and kills tree on stop', () async {
    final launched = <String>[];
    final proc = _FakeProcess();
    var killedPid = -1;

    final capture = LinuxVoiceAudioCapture(
      findBinary: (name) async => '/usr/bin/$name',
      startProcess: (exe, args) async {
        launched.add('$exe ${args.join(' ')}');
        return proc;
      },
      killTree: (p) async {
        killedPid = p.pid;
        proc.finish(0);
      },
    );

    final chunks = <VoiceAudioChunk>[];
    await capture.start(
      onChunk: chunks.add,
      onError: (err) => fail('Unexpected error: $err'),
    );

    expect(launched, hasLength(1));
    expect(launched.single, contains('/usr/bin/pw-record'));
    expect(launched.single, contains('--rate=16000'));

    // Build 640 float32 samples of value 0.5 -> 2560 bytes, split awkwardly across 3 writes.
    final raw = ByteData(640 * 4);
    for (var i = 0; i < 640; i++) {
      raw.setFloat32(i * 4, 0.5, Endian.little);
    }
    final bytes = raw.buffer.asUint8List();
    proc.stdoutCtrl.add(bytes.sublist(0, 777));
    proc.stdoutCtrl.add(bytes.sublist(777, 2001));
    proc.stdoutCtrl.add(bytes.sublist(2001));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(chunks, hasLength(1));
    expect(chunks.single.pcm, hasLength(640));
    expect(chunks.single.pcm.first, closeTo(0.5, 1e-5));
    expect(chunks.single.rms, closeTo(0.5, 1e-5));

    await capture.stop();
    expect(killedPid, 424242);
  });

  test(
    'falls back from arecord FLOAT_LE to S16_LE when FLOAT_LE exits early',
    () async {
      final launchedArgs = <List<String>>[];
      final s16Proc = _FakeProcess();

      final capture = LinuxVoiceAudioCapture(
        findBinary: (name) async =>
            name == 'arecord' ? '/usr/bin/arecord' : null,
        startProcess: (exe, args) async {
          launchedArgs.add(args);
          if (args.contains('FLOAT_LE')) {
            return _FakeProcess(immediateExitCode: 1);
          }
          return s16Proc;
        },
        killTree: (p) async => s16Proc.finish(0),
      );

      final chunks = <VoiceAudioChunk>[];
      await capture.start(
        onChunk: chunks.add,
        onError: (err) => fail('Unexpected error: $err'),
      );

      expect(launchedArgs, hasLength(2));
      expect(launchedArgs[0], contains('FLOAT_LE'));
      expect(launchedArgs[1], contains('S16_LE'));

      // Feed 640 int16 samples at half amplitude (16384 -> 0.5f).
      final raw = ByteData(640 * 2);
      for (var i = 0; i < 640; i++) {
        raw.setInt16(i * 2, 16384, Endian.little);
      }
      s16Proc.stdoutCtrl.add(raw.buffer.asUint8List());
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(chunks, hasLength(1));
      expect(chunks.single.pcm.first, closeTo(0.5, 1e-4));
      expect(chunks.single.rms, closeTo(0.5, 1e-4));

      await capture.stop();
    },
  );

  test(
    'returns actionable noAudioBackend error when no Linux tool is installed',
    () async {
      final capture = LinuxVoiceAudioCapture(findBinary: (_) async => null);

      await expectLater(
        capture.start(onChunk: (_) {}, onError: (_) {}),
        throwsA(
          isA<VoiceCaptureException>().having(
            (e) => e.code,
            'code',
            VoiceCaptureErrorCode.noAudioBackend,
          ),
        ),
      );
    },
  );
}
