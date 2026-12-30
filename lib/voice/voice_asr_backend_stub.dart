import 'dart:typed_data';

import 'voice_asr_backend.dart';

VoiceAsrBackend createPlatformAsrBackend() => const _StubAsrBackend();
VoiceLidBackend createPlatformLidBackend() => const _StubLidBackend();

class _StubAsrBackend implements VoiceAsrBackend {
  const _StubAsrBackend();

  @override
  Future<List<String>> loadModel({
    required String modelKey,
    required String asrPath,
    required String vadPath,
    String? paraPath,
  }) => throw UnsupportedError('Voice ASR is only available on desktop.');

  @override
  Future<String> startSession({
    required String modelKey,
    required String language,
    int beam = 4,
  }) => throw UnsupportedError('Voice ASR is only available on desktop.');

  @override
  Future<List<VoiceAsrEvent>> push(Float32List pcm) async => const [];

  @override
  Future<List<VoiceAsrEvent>> replay({
    required String modelKey,
    required String language,
    required List<Float32List> chunks,
    int beam = 4,
    bool finish = false,
  }) async => const [];

  @override
  Future<List<VoiceAsrEvent>> finish() async => const [];

  @override
  Future<void> discard() async {}

  @override
  Future<void> dispose() async {}
}

class _StubLidBackend implements VoiceLidBackend {
  const _StubLidBackend();

  @override
  Future<void> load({required String lidPath, required String vadPath}) async {}

  @override
  Future<VoiceLidVerdict> predict({
    required Float32List audio,
    required double minSpeechSeconds,
    double maxSpeechSeconds = 30.0,
    bool useAllSpeech = false,
  }) async => const VoiceLidVerdict(enoughSpeech: false, speechSeconds: 0.0);

  @override
  Future<void> dispose() async {}
}
