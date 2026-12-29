import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';

import 'voice_audio_capture_linux.dart'
    if (dart.library.js_interop) 'voice_audio_capture_stub.dart'
    as linux_capture;

/// A single 16 kHz mono Float32 PCM audio chunk and its RMS loudness (`0..1`).
class VoiceAudioChunk {
  const VoiceAudioChunk({required this.pcm, required this.rms});

  final Float32List pcm;
  final double rms;
}

/// Categorized microphone capture failure codes.
enum VoiceCaptureErrorCode {
  permissionDenied,
  noDevice,
  deviceLost,
  noAudioBackend,
  captureFailed,
  unsupported,
}

/// Failure while requesting permission or capturing audio from the microphone.
class VoiceCaptureException implements Exception {
  const VoiceCaptureException(this.code, this.message);

  final VoiceCaptureErrorCode code;
  final String message;

  static VoiceCaptureErrorCode parseCode(String? code) => switch (code) {
    'permission_denied' => VoiceCaptureErrorCode.permissionDenied,
    'no_device' => VoiceCaptureErrorCode.noDevice,
    'device_lost' => VoiceCaptureErrorCode.deviceLost,
    'no_audio_backend' => VoiceCaptureErrorCode.noAudioBackend,
    'unsupported' => VoiceCaptureErrorCode.unsupported,
    _ => VoiceCaptureErrorCode.captureFailed,
  };

  @override
  String toString() => 'VoiceCaptureException(${code.name}): $message';
}

/// Platform-abstracted 16 kHz mono Float32 microphone capture.
abstract interface class VoiceAudioCapture {
  /// Starts streaming 16 kHz mono Float32 PCM chunks via [onChunk].
  ///
  /// Throws [VoiceCaptureException] if permission is denied, no microphone is
  /// available, or capture cannot start. Runtime errors (e.g. device unplugged)
  /// are reported via [onError].
  Future<void> start({
    required void Function(VoiceAudioChunk chunk) onChunk,
    required void Function(VoiceCaptureException error) onError,
  });

  /// Stops capture and releases native audio resources / child processes.
  Future<void> stop();

  void dispose();
}

/// Creates the native desktop [VoiceAudioCapture] for the current platform.
VoiceAudioCapture createPlatformVoiceAudioCapture() {
  if (kIsWeb) return const _UnsupportedVoiceAudioCapture();
  return switch (defaultTargetPlatform) {
    TargetPlatform.macOS ||
    TargetPlatform.windows => MethodChannelVoiceAudioCapture(),
    TargetPlatform.linux => linux_capture.createLinuxVoiceAudioCapture(),
    _ => const _UnsupportedVoiceAudioCapture(),
  };
}

/// macOS (`AVAudioEngine`) and Windows (`WASAPI`) capture via `baocode/voice_audio`.
class MethodChannelVoiceAudioCapture implements VoiceAudioCapture {
  MethodChannelVoiceAudioCapture({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('baocode/voice_audio');

  final MethodChannel _channel;
  void Function(VoiceAudioChunk chunk)? _onChunk;
  void Function(VoiceCaptureException error)? _onError;
  bool _capturing = false;
  bool _stopping = false;
  bool _handlerInstalled = false;
  int _sessionGen = 0;

  @override
  Future<void> start({
    required void Function(VoiceAudioChunk chunk) onChunk,
    required void Function(VoiceCaptureException error) onError,
  }) async {
    _sessionGen++;
    _onChunk = onChunk;
    _onError = onError;
    if (!_handlerInstalled) {
      _channel.setMethodCallHandler(_handleNativeCall);
      _handlerInstalled = true;
    }
    _stopping = false;
    _capturing = true;
    try {
      await _channel.invokeMethod<void>('start');
    } on PlatformException catch (e) {
      _capturing = false;
      throw VoiceCaptureException(
        VoiceCaptureException.parseCode(e.code),
        e.message ?? 'Could not start microphone capture.',
      );
    } on MissingPluginException {
      _capturing = false;
      throw const VoiceCaptureException(
        VoiceCaptureErrorCode.unsupported,
        'Native microphone capture channel is unavailable.',
      );
    }
  }

  Future<void> _handleNativeCall(MethodCall call) async {
    if (!_capturing) return;
    final args = call.arguments;
    if (args is! Map) return;
    switch (call.method) {
      case 'audio':
        final rawPcm = args['pcm'];
        final Float32List? pcm = switch (rawPcm) {
          final Float32List list => list,
          final Uint8List bytes when bytes.lengthInBytes % 4 == 0 =>
            bytes.buffer.asFloat32List(
              bytes.offsetInBytes,
              bytes.lengthInBytes ~/ 4,
            ),
          _ => null,
        };
        if (pcm == null || pcm.isEmpty) return;
        final rms = (args['rms'] as num?)?.toDouble() ?? 0.0;
        _onChunk?.call(VoiceAudioChunk(pcm: pcm, rms: rms));
      case 'error':
        if (_stopping) return;
        _capturing = false;
        _onError?.call(
          VoiceCaptureException(
            VoiceCaptureException.parseCode(args['code'] as String?),
            (args['message'] as String?) ?? 'Microphone capture interrupted.',
          ),
        );
    }
  }

  @override
  Future<void> stop() async {
    final gen = _sessionGen;
    _stopping = true;
    try {
      await _channel.invokeMethod<void>('stop');
    } on PlatformException {
      // Best-effort shutdown.
    } on MissingPluginException {
      // Ignore in tests without platform runner.
    } finally {
      if (_sessionGen == gen) {
        _capturing = false;
        _stopping = false;
        _onChunk = null;
        _onError = null;
      }
    }
  }

  @override
  void dispose() {
    unawaited(stop());
    if (_handlerInstalled) {
      _channel.setMethodCallHandler(null);
      _handlerInstalled = false;
    }
  }
}

class _UnsupportedVoiceAudioCapture implements VoiceAudioCapture {
  const _UnsupportedVoiceAudioCapture();

  @override
  Future<void> start({
    required void Function(VoiceAudioChunk chunk) onChunk,
    required void Function(VoiceCaptureException error) onError,
  }) async {
    throw const VoiceCaptureException(
      VoiceCaptureErrorCode.unsupported,
      'Voice input is only supported on desktop platforms.',
    );
  }

  @override
  Future<void> stop() async {}

  @override
  void dispose() {}
}
