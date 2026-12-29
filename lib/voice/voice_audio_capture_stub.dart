import 'voice_audio_capture.dart';

VoiceAudioCapture createLinuxVoiceAudioCapture() =>
    const _StubVoiceAudioCapture();

class _StubVoiceAudioCapture implements VoiceAudioCapture {
  const _StubVoiceAudioCapture();

  @override
  Future<void> start({
    required void Function(VoiceAudioChunk chunk) onChunk,
    required void Function(VoiceCaptureException error) onError,
  }) async {
    throw const VoiceCaptureException(
      VoiceCaptureErrorCode.unsupported,
      'Voice capture is not supported on this platform.',
    );
  }

  @override
  Future<void> stop() async {}

  @override
  void dispose() {}
}
