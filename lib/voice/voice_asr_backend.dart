import 'dart:typed_data';

/// A single recognized word/character unit from `tinyasr`.
class VoiceWord {
  const VoiceWord({
    required this.text,
    required this.start,
    required this.end,
    this.join = false,
  });

  final String text;
  final double start;
  final double end;

  /// When true, rendered without a preceding space (Chinese characters, Khmer
  /// syllables, line/paragraph breaks).
  final bool join;

  @override
  bool operator ==(Object other) =>
      other is VoiceWord &&
      other.text == text &&
      other.start == start &&
      other.end == end &&
      other.join == join;

  @override
  int get hashCode => Object.hash(text, start, end, join);
}

/// Structured streaming events emitted by the ASR backend.
sealed class VoiceAsrEvent {
  const VoiceAsrEvent();
}

final class VoiceCommitEvent extends VoiceAsrEvent {
  const VoiceCommitEvent(this.words);
  final List<VoiceWord> words;
}

final class VoiceReplaceEvent extends VoiceAsrEvent {
  const VoiceReplaceEvent(this.words);
  final List<VoiceWord> words;
}

final class VoicePartialEvent extends VoiceAsrEvent {
  const VoicePartialEvent({required this.open, required this.tail});
  final List<VoiceWord> open;
  final List<VoiceWord> tail;
}

final class VoiceEouEvent extends VoiceAsrEvent {
  const VoiceEouEvent({required this.at, required this.probability});
  final double at;
  final double probability;
}

/// A ranked language score from `tinylid`.
class VoiceLidCandidate {
  const VoiceLidCandidate(this.language, this.probability);

  final String language;
  final double probability;
}

/// Result of a speech-only `tinylid` check.
class VoiceLidVerdict {
  const VoiceLidVerdict({
    required this.enoughSpeech,
    required this.speechSeconds,
    this.top = const [],
  });

  final bool enoughSpeech;
  final double speechSeconds;
  final List<VoiceLidCandidate> top;

  VoiceLidCandidate? get best => top.isNotEmpty ? top.first : null;
}

/// Background streaming ASR engine contract (implemented via worker Isolate on
/// desktop, mockable in tests).
abstract interface class VoiceAsrBackend {
  /// Loads (or reuses cached) `.tzf` + VAD + optional `tinypar` models and
  /// returns the model's supported language codes.
  Future<List<String>> loadModel({
    required String modelKey,
    required String asrPath,
    required String vadPath,
    String? paraPath,
  });

  /// Starts a live streaming session on an already-loaded [modelKey].
  Future<String> startSession({
    required String modelKey,
    required String language,
    int beam = 4,
  });

  /// Pushes 16 kHz mono Float32 PCM samples into the active session.
  Future<List<VoiceAsrEvent>> push(Float32List pcm);

  /// Drops any active session, opens a new session on [modelKey] / [language],
  /// replays [chunks] from sample 0, and optionally finishes with full-context
  /// beam decoding.
  Future<List<VoiceAsrEvent>> replay({
    required String modelKey,
    required String language,
    required List<Float32List> chunks,
    int beam = 4,
    bool finish = false,
  });

  /// Finishes the active session (second-pass `beam=4` + EoU + `tinypar`).
  Future<List<VoiceAsrEvent>> finish();

  /// Discards any active session without running final decode.
  Future<void> discard();

  Future<void> dispose();
}

/// Background `tinylid` + Silero VAD engine contract.
abstract interface class VoiceLidBackend {
  /// Loads (or reuses) `tinylid.bin` and `silero_vad.onnx`.
  Future<void> load({required String lidPath, required String vadPath});

  /// Extracts speech-only audio via Silero VAD and, once at least
  /// [minSpeechSeconds] of speech is available (or all speech if
  /// [useAllSpeech] is true), predicts top language probabilities.
  Future<VoiceLidVerdict> predict({
    required Float32List audio,
    required double minSpeechSeconds,
    double maxSpeechSeconds = 30.0,
    bool useAllSpeech = false,
  });

  Future<void> dispose();
}
