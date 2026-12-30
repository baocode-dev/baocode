import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bao_remote/local.dart' show IsolateProcess, stopProcessTree;
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'voice_audio_capture.dart';

VoiceAudioCapture createLinuxVoiceAudioCapture() => LinuxVoiceAudioCapture();

/// Specification of a zero-compile-dependency Linux CLI audio recorder.
class LinuxRecorderSpec {
  const LinuxRecorderSpec({
    required this.executable,
    required this.arguments,
    required this.isInt16,
  });

  final String executable;
  final List<String> arguments;
  final bool isInt16;
}

typedef LinuxProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments,
);

typedef LinuxBinaryLocator = Future<String?> Function(String name);

/// Linux 16 kHz mono Float32 microphone capture with zero compile-time native
/// audio dependencies.
///
/// Probes `pw-record` (PipeWire), `parec` (PulseAudio / pipewire-pulse), and
/// `arecord` (ALSA) in priority order, reads raw 16 kHz mono PCM from stdout
/// in 40 ms (640-sample) chunks, and always terminates the entire child
/// process tree via [stopProcessTree] on stop/error/dispose.
class LinuxVoiceAudioCapture implements VoiceAudioCapture {
  LinuxVoiceAudioCapture({
    LinuxProcessStarter? startProcess,
    LinuxBinaryLocator? findBinary,
    Future<void> Function(Process process)? killTree,
  }) : _startProcess = startProcess ?? IsolateProcess.start,
       _findBinary = findBinary ?? _defaultFindBinary,
       _killTree = killTree ?? _defaultKillTree;

  /// Ordered candidate recorder commands.
  @visibleForTesting
  static const List<LinuxRecorderSpec> candidates = [
    LinuxRecorderSpec(
      executable: 'pw-record',
      arguments: ['--rate=16000', '--channels=1', '--format=f32', '--raw', '-'],
      isInt16: false,
    ),
    LinuxRecorderSpec(
      executable: 'parec',
      arguments: [
        '--rate=16000',
        '--channels=1',
        '--format=float32le',
        '--raw',
        '--latency-msec=40',
      ],
      isInt16: false,
    ),
    LinuxRecorderSpec(
      executable: 'arecord',
      arguments: [
        '-q',
        '-t',
        'raw',
        '-f',
        'FLOAT_LE',
        '-r',
        '16000',
        '-c',
        '1',
        '-',
      ],
      isInt16: false,
    ),
    LinuxRecorderSpec(
      executable: 'arecord',
      arguments: [
        '-q',
        '-t',
        'raw',
        '-f',
        'S16_LE',
        '-r',
        '16000',
        '-c',
        '1',
        '-',
      ],
      isInt16: true,
    ),
  ];

  static const int _chunkSamples = 640; // 40 ms at 16 kHz

  final LinuxProcessStarter _startProcess;
  final LinuxBinaryLocator _findBinary;
  final Future<void> Function(Process process) _killTree;

  Process? _process;
  StreamSubscription<List<int>>? _stdoutSub;
  StreamSubscription<List<int>>? _stderrSub;
  int _generation = 0;
  bool _capturing = false;
  bool _stopping = false;

  static Future<String?> _defaultFindBinary(String name) async {
    final pathEnv = Platform.environment['PATH'] ?? '';
    for (final dir in pathEnv.split(':')) {
      if (dir.isEmpty) continue;
      final candidate = File('$dir/$name');
      if (await candidate.exists()) return candidate.path;
    }
    return null;
  }

  static Future<void> _defaultKillTree(Process process) => stopProcessTree(
    process.pid,
    exited: process.exitCode,
    timeout: const Duration(milliseconds: 500),
  );

  @override
  Future<void> start({
    required void Function(VoiceAudioChunk chunk) onChunk,
    required void Function(VoiceCaptureException error) onError,
  }) async {
    await stop();
    final gen = ++_generation;

    final resolved = <(LinuxRecorderSpec, String)>[];
    final binaryCache = <String, String?>{};
    for (final spec in candidates) {
      final path = binaryCache.containsKey(spec.executable)
          ? binaryCache[spec.executable]
          : binaryCache[spec.executable] = await _findBinary(spec.executable);
      if (path != null) {
        resolved.add((spec, path));
      }
    }

    if (resolved.isEmpty) {
      throw const VoiceCaptureException(
        VoiceCaptureErrorCode.noAudioBackend,
        'No Linux audio capture tool found. Install PipeWire (pw-record), '
        'PulseAudio (parec), or ALSA utilities (arecord).',
      );
    }

    Object? lastError;
    for (final (spec, binaryPath) in resolved) {
      if (_generation != gen) return;
      try {
        final process = await _startProcess(binaryPath, spec.arguments);
        if (_generation != gen) {
          await _killTree(process);
          return;
        }
        final stderrBuf = StringBuffer();
        final stderrSub = process.stderr.listen((bytes) {
          if (stderrBuf.length < 512) {
            stderrBuf.write(String.fromCharCodes(bytes));
          }
        }, onError: (_) {});

        // Give the recorder a brief moment to fail immediately if unsupported
        // (e.g. arecord FLOAT_LE unsupported by hardware -> fall through to S16_LE).
        final earlyExit = await Future.any<int?>([
          process.exitCode.then<int?>((code) => code),
          Future<int?>.delayed(const Duration(milliseconds: 80), () => null),
        ]);
        if (_generation != gen) {
          await stderrSub.cancel();
          await _killTree(process);
          return;
        }
        if (earlyExit != null) {
          await stderrSub.cancel();
          lastError =
              '${spec.executable} exited ($earlyExit): ${stderrBuf.toString().trim()}';
          continue;
        }

        _process = process;
        _stderrSub = stderrSub;
        _stopping = false;
        _capturing = true;

        final bytesPerSample = spec.isInt16 ? 2 : 4;
        final chunkBytes = _chunkSamples * bytesPerSample;
        final residual = BytesBuilder(copy: false);

        _stdoutSub = process.stdout.listen(
          (data) {
            if (!_capturing || _generation != gen) return;
            residual.add(data);
            if (residual.length < chunkBytes) return;
            final all = residual.takeBytes();
            var offset = 0;
            while (offset + chunkBytes <= all.length) {
              final slice = Uint8List.sublistView(
                all,
                offset,
                offset + chunkBytes,
              );
              offset += chunkBytes;
              final pcm = spec.isInt16
                  ? _decodeInt16Le(slice)
                  : _decodeFloat32Le(slice);
              onChunk(VoiceAudioChunk(pcm: pcm, rms: _computeRms(pcm)));
            }
            if (offset < all.length) {
              residual.add(Uint8List.sublistView(all, offset));
            }
          },
          onError: (Object err) {
            if (!_capturing || _stopping || _generation != gen) return;
            _capturing = false;
            onError(
              VoiceCaptureException(
                VoiceCaptureErrorCode.captureFailed,
                'Audio stream error: $err',
              ),
            );
          },
        );

        unawaited(
          process.exitCode.then((code) {
            if (!_capturing || _stopping || _generation != gen) return;
            _capturing = false;
            final detail = stderrBuf.toString().trim();
            onError(
              VoiceCaptureException(
                VoiceCaptureErrorCode.deviceLost,
                detail.isNotEmpty
                    ? '${spec.executable} stopped ($code): $detail'
                    : '${spec.executable} exited unexpectedly ($code).',
              ),
            );
          }),
        );
        return;
      } on Object catch (err) {
        lastError = err;
      }
    }

    throw VoiceCaptureException(
      VoiceCaptureErrorCode.captureFailed,
      'Could not start Linux microphone capture: ${lastError ?? 'unknown error'}',
    );
  }

  static Float32List _decodeFloat32Le(Uint8List bytes) {
    final bd = ByteData.sublistView(bytes);
    final count = bytes.length ~/ 4;
    final out = Float32List(count);
    for (var i = 0; i < count; i++) {
      final v = bd.getFloat32(i * 4, Endian.little);
      out[i] = v.isFinite ? v.clamp(-1.0, 1.0) : 0.0;
    }
    return out;
  }

  static Float32List _decodeInt16Le(Uint8List bytes) {
    final bd = ByteData.sublistView(bytes);
    final count = bytes.length ~/ 2;
    final out = Float32List(count);
    for (var i = 0; i < count; i++) {
      out[i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return out;
  }

  static double _computeRms(Float32List pcm) {
    if (pcm.isEmpty) return 0.0;
    var sumSq = 0.0;
    for (var i = 0; i < pcm.length; i++) {
      final v = pcm[i];
      sumSq += v * v;
    }
    return math.sqrt(sumSq / pcm.length);
  }

  @override
  Future<void> stop() async {
    final gen = _generation;
    _stopping = true;
    final stdoutSub = _stdoutSub;
    final stderrSub = _stderrSub;
    final process = _process;
    _stdoutSub = null;
    _stderrSub = null;
    _process = null;
    if (process != null) {
      await _killTree(process);
      // Let any already-buffered stdout chunks flush before tearing down.
      await Future<void>.delayed(Duration.zero);
    }
    if (_generation == gen) {
      _generation++;
      _capturing = false;
      _stopping = false;
    }
    await stdoutSub?.cancel();
    await stderrSub?.cancel();
  }

  @override
  void dispose() {
    unawaited(stop());
  }
}
