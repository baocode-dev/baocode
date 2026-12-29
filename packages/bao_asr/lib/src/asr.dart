import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'ffi.dart';

/// Sample rate expected by all `bao_asr` recognition calls (16 kHz mono f32).
const int asrSampleRate = 16000;

/// Default full-context beam width (`4`, matching upstream `tinyasr`).
const int asrDefaultBeam = 4;

/// Failure returned by the native `bao_asr` engine.
class AsrException implements Exception {
  const AsrException(this.message);

  final String message;

  @override
  String toString() => 'AsrException: $message';
}

/// A recognized word or character unit emitted by `tinyasr`.
class AsrWord {
  const AsrWord({
    required this.text,
    required this.start,
    required this.end,
    this.join = false,
  });

  factory AsrWord.fromJson(Map<String, Object?> json) => AsrWord(
    text: json['text'] as String? ?? '',
    start: (json['start'] as num?)?.toDouble() ?? 0.0,
    end: (json['end'] as num?)?.toDouble() ?? 0.0,
    join: json['join'] as bool? ?? false,
  );

  final String text;
  final double start;
  final double end;

  /// When true, written without a preceding space (e.g. Chinese characters,
  /// Khmer syllables, or paragraph breaks).
  final bool join;

  Map<String, Object?> toJson() => {
    'text': text,
    'start': start,
    'end': end,
    if (join) 'join': true,
  };

  @override
  bool operator ==(Object other) =>
      other is AsrWord &&
      other.text == text &&
      other.start == start &&
      other.end == end &&
      other.join == join;

  @override
  int get hashCode => Object.hash(text, start, end, join);

  @override
  String toString() => 'AsrWord($text, join: $join)';
}

/// Events produced by [AsrSession.push] and [AsrSession.finish].
sealed class AsrEvent {
  const AsrEvent();

  static List<AsrEvent> parseList(String jsonText) {
    final decoded = jsonDecode(jsonText);
    if (decoded is! List) return const [];
    final out = <AsrEvent>[];
    for (final entry in decoded) {
      if (entry is! Map<String, Object?>) continue;
      switch (entry['type']) {
        case 'commit':
          out.add(AsrCommitEvent(_parseWords(entry['words'])));
        case 'replace':
          out.add(AsrReplaceEvent(_parseWords(entry['words'])));
        case 'partial':
          out.add(
            AsrPartialEvent(
              open: _parseWords(entry['open']),
              tail: _parseWords(entry['tail']),
            ),
          );
        case 'eou':
          out.add(
            AsrEouEvent(
              at: (entry['at'] as num?)?.toDouble() ?? 0.0,
              probability: (entry['p'] as num?)?.toDouble() ?? 0.0,
            ),
          );
      }
    }
    return out;
  }

  static List<AsrWord> _parseWords(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map<String, Object?>) AsrWord.fromJson(item),
    ];
  }
}

/// Finalized words appended to the frozen transcript.
final class AsrCommitEvent extends AsrEvent {
  const AsrCommitEvent(this.words);
  final List<AsrWord> words;
}

/// Replaces all committed words of the session (emitted at `finish` when
/// `tinypar` formats multi-sentence transcripts).
final class AsrReplaceEvent extends AsrEvent {
  const AsrReplaceEvent(this.words);
  final List<AsrWord> words;
}

/// Live unstable transcript: `open` (full-context re-decoded) + `tail`
/// (newest streaming pass, rendered muted).
final class AsrPartialEvent extends AsrEvent {
  const AsrPartialEvent({required this.open, required this.tail});
  final List<AsrWord> open;
  final List<AsrWord> tail;
}

/// End-of-utterance probability at a pause or at finish.
final class AsrEouEvent extends AsrEvent {
  const AsrEouEvent({required this.at, required this.probability});
  final double at;
  final double probability;
}

/// A single language probability entry from [AsrLid.predict].
class AsrLidScore {
  const AsrLidScore(this.language, this.probability);

  final String language;
  final double probability;

  @override
  String toString() => '$language (${(probability * 100).toStringAsFixed(1)}%)';
}

/// Native library metadata.
abstract final class BaoAsr {
  /// Upstream `tinyasr` format/API version (`10`).
  static int version() => baoAsrVersion();

  /// Recommended inference thread count on this machine (`1..=4`).
  static int defaultThreads() => baoAsrDefaultThreads();
}

/// Loaded `.tzf` recognizer + Silero VAD (+ optional `tinypar.tpar`).
class AsrModels {
  AsrModels._(this._ptr) : _languages = _readLanguages(_ptr) {
    _finalizer.attach(this, _ptr, detach: this);
  }

  static final Finalizer<Pointer<BaoAsrModels>> _finalizer = Finalizer(
    baoAsrModelsFree,
  );

  Pointer<BaoAsrModels> _ptr;
  bool _disposed = false;
  final List<String> _languages;

  /// Loads models directly from disk paths (streaming `.tzf` tensor-by-tensor).
  factory AsrModels.loadFile({
    required String asrPath,
    required String vadPath,
    String? paraPath,
    int threads = 0,
  }) {
    const errCap = 512;
    final asrPtr = asrPath.toNativeUtf8();
    final vadPtr = vadPath.toNativeUtf8();
    final paraPtr = paraPath != null && paraPath.isNotEmpty
        ? paraPath.toNativeUtf8()
        : nullptr;
    final errPtr = malloc<Uint8>(errCap).cast<Utf8>();
    errPtr.cast<Uint8>().value = 0;
    try {
      final ptr = baoAsrModelsLoadFile(
        asrPtr,
        vadPtr,
        paraPtr,
        threads,
        errPtr,
        errCap,
      );
      if (ptr == nullptr) {
        final msg = errPtr.toDartString();
        throw AsrException(
          msg.isEmpty ? 'Failed to load ASR model from $asrPath' : msg,
        );
      }
      return AsrModels._(ptr);
    } finally {
      malloc.free(asrPtr);
      malloc.free(vadPtr);
      if (paraPtr != nullptr) malloc.free(paraPtr);
      malloc.free(errPtr);
    }
  }

  /// Loads models from in-memory bytes.
  factory AsrModels.loadBytes({
    required Uint8List asrBytes,
    required Uint8List vadBytes,
    Uint8List? paraBytes,
    int threads = 0,
  }) {
    const errCap = 512;
    final asrPtr = _allocBytes(asrBytes);
    final vadPtr = _allocBytes(vadBytes);
    final paraPtr = paraBytes != null && paraBytes.isNotEmpty
        ? _allocBytes(paraBytes)
        : nullptr;
    final errPtr = malloc<Uint8>(errCap).cast<Utf8>();
    errPtr.cast<Uint8>().value = 0;
    try {
      final ptr = baoAsrModelsLoadBytes(
        asrPtr,
        asrBytes.length,
        vadPtr,
        vadBytes.length,
        paraPtr,
        paraBytes?.length ?? 0,
        threads,
        errPtr,
        errCap,
      );
      if (ptr == nullptr) {
        final msg = errPtr.toDartString();
        throw AsrException(
          msg.isEmpty ? 'Failed to load ASR model bytes' : msg,
        );
      }
      return AsrModels._(ptr);
    } finally {
      malloc.free(asrPtr);
      malloc.free(vadPtr);
      if (paraPtr != nullptr) malloc.free(paraPtr);
      malloc.free(errPtr);
    }
  }

  static List<String> _readLanguages(Pointer<BaoAsrModels> ptr) {
    final count = baoAsrModelsLangCount(ptr);
    return List.unmodifiable([
      for (var i = 0; i < count; i++) baoAsrModelsLang(ptr, i).toDartString(),
    ]);
  }

  bool get isDisposed => _disposed;

  /// Streaming chunk duration in milliseconds.
  int get chunkMs {
    _checkOpen();
    return baoAsrModelsChunkMs(_ptr);
  }

  /// Language codes supported by this `.tzf` model file.
  List<String> get languages => _languages;

  /// Creates a live streaming ASR session for a single language code.
  AsrSession startSession(
    String language, {
    int beam = asrDefaultBeam,
    bool lowCpu = false,
  }) {
    _checkOpen();
    const errCap = 512;
    final langPtr = language.toNativeUtf8();
    final errPtr = malloc<Uint8>(errCap).cast<Utf8>();
    errPtr.cast<Uint8>().value = 0;
    try {
      final ptr = baoAsrSessionNew(
        _ptr,
        langPtr,
        beam,
        lowCpu ? 1 : 0,
        errPtr,
        errCap,
      );
      if (ptr == nullptr) {
        final msg = errPtr.toDartString();
        throw AsrException(
          msg.isEmpty ? 'Failed to start ASR session for "$language"' : msg,
        );
      }
      return AsrSession._(ptr);
    } finally {
      malloc.free(langPtr);
      malloc.free(errPtr);
    }
  }

  /// Runs a full-context `beam` pass over recorded 16 kHz mono f32 audio.
  List<AsrWord> transcribe(
    Float32List pcm, {
    required String language,
    int beam = asrDefaultBeam,
  }) {
    _checkOpen();
    if (pcm.isEmpty) return const [];
    const errCap = 512;
    final langPtr = language.toNativeUtf8();
    final errPtr = malloc<Uint8>(errCap).cast<Utf8>();
    errPtr.cast<Uint8>().value = 0;
    final pcmPtr = pcm.isEmpty ? nullptr : malloc<Float>(pcm.length);
    if (pcmPtr != nullptr) {
      pcmPtr.asTypedList(pcm.length).setAll(0, pcm);
    }
    try {
      final outPtr = baoAsrTranscribe(
        _ptr,
        langPtr,
        beam,
        pcmPtr,
        pcm.length,
        errPtr,
        errCap,
      );
      if (outPtr == nullptr) {
        final msg = errPtr.toDartString();
        throw AsrException(msg.isEmpty ? 'Transcription failed' : msg);
      }
      try {
        final decoded = jsonDecode(outPtr.toDartString());
        if (decoded is! List) return const [];
        return [
          for (final item in decoded)
            if (item is Map<String, Object?>) AsrWord.fromJson(item),
        ];
      } finally {
        baoAsrStringFree(outPtr);
      }
    } finally {
      malloc.free(langPtr);
      malloc.free(errPtr);
      if (pcmPtr != nullptr) malloc.free(pcmPtr);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _finalizer.detach(this);
    baoAsrModelsFree(_ptr);
    _ptr = nullptr;
  }

  void _checkOpen() {
    if (_disposed) throw StateError('AsrModels already disposed');
  }
}

/// Live streaming + second-pass ASR session.
class AsrSession {
  AsrSession._(this._ptr) : language = baoAsrSessionLang(_ptr).toDartString() {
    _finalizer.attach(this, _ptr, detach: this);
  }

  static final Finalizer<Pointer<BaoAsrSession>> _finalizer = Finalizer(
    baoAsrSessionFree,
  );

  Pointer<BaoAsrSession> _ptr;
  bool _disposed = false;

  /// Resolved model language code for this session.
  final String language;

  bool get isDisposed => _disposed;

  /// Pushes 16 kHz mono f32 PCM samples and returns emitted streaming events.
  List<AsrEvent> push(Float32List pcm) {
    _checkOpen();
    if (pcm.isEmpty) return const [];
    final buf = malloc<Float>(pcm.length);
    try {
      buf.asTypedList(pcm.length).setAll(0, pcm);
      final jsonPtr = baoAsrSessionPush(_ptr, buf, pcm.length);
      if (jsonPtr == nullptr) return const [];
      return AsrEvent.parseList(jsonPtr.toDartString());
    } finally {
      malloc.free(buf);
    }
  }

  /// Finishes the session, running full-context beam re-decode & formatting.
  List<AsrEvent> finish() {
    _checkOpen();
    final jsonPtr = baoAsrSessionFinish(_ptr);
    if (jsonPtr == nullptr) return const [];
    return AsrEvent.parseList(jsonPtr.toDartString());
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _finalizer.detach(this);
    baoAsrSessionFree(_ptr);
    _ptr = nullptr;
  }

  void _checkOpen() {
    if (_disposed) throw StateError('AsrSession already disposed');
  }
}

/// Spoken language identification (`tinylid` + optional Silero VAD).
class AsrLid {
  AsrLid._(this._ptr) : _languages = _readLanguages(_ptr) {
    _finalizer.attach(this, _ptr, detach: this);
  }

  static final Finalizer<Pointer<BaoAsrLid>> _finalizer = Finalizer(
    baoAsrLidFree,
  );

  Pointer<BaoAsrLid> _ptr;
  bool _disposed = false;
  final List<String> _languages;

  /// Loads `tinylid.bin` and optional `silero_vad.onnx` from disk paths.
  factory AsrLid.loadFile({
    required String lidPath,
    String? vadPath,
    int threads = 0,
  }) {
    const errCap = 512;
    final lidPtr = lidPath.toNativeUtf8();
    final vadPtr = vadPath != null && vadPath.isNotEmpty
        ? vadPath.toNativeUtf8()
        : nullptr;
    final errPtr = malloc<Uint8>(errCap).cast<Utf8>();
    errPtr.cast<Uint8>().value = 0;
    try {
      final ptr = baoAsrLidLoadFile(lidPtr, vadPtr, threads, errPtr, errCap);
      if (ptr == nullptr) {
        final msg = errPtr.toDartString();
        throw AsrException(
          msg.isEmpty ? 'Failed to load tinylid from $lidPath' : msg,
        );
      }
      return AsrLid._(ptr);
    } finally {
      malloc.free(lidPtr);
      if (vadPtr != nullptr) malloc.free(vadPtr);
      malloc.free(errPtr);
    }
  }

  /// Loads `tinylid.bin` and optional `silero_vad.onnx` from memory bytes.
  factory AsrLid.loadBytes({
    required Uint8List lidBytes,
    Uint8List? vadBytes,
    int threads = 0,
  }) {
    const errCap = 512;
    final lidPtr = _allocBytes(lidBytes);
    final vadPtr = vadBytes != null && vadBytes.isNotEmpty
        ? _allocBytes(vadBytes)
        : nullptr;
    final errPtr = malloc<Uint8>(errCap).cast<Utf8>();
    errPtr.cast<Uint8>().value = 0;
    try {
      final ptr = baoAsrLidLoadBytes(
        lidPtr,
        lidBytes.length,
        vadPtr,
        vadBytes?.length ?? 0,
        threads,
        errPtr,
        errCap,
      );
      if (ptr == nullptr) {
        final msg = errPtr.toDartString();
        throw AsrException(msg.isEmpty ? 'Failed to load tinylid bytes' : msg);
      }
      return AsrLid._(ptr);
    } finally {
      malloc.free(lidPtr);
      if (vadPtr != nullptr) malloc.free(vadPtr);
      malloc.free(errPtr);
    }
  }

  static List<String> _readLanguages(Pointer<BaoAsrLid> ptr) {
    final count = baoAsrLidNumLanguages(ptr);
    return List.unmodifiable([
      for (var i = 0; i < count; i++) baoAsrLidLanguage(ptr, i).toDartString(),
    ]);
  }

  bool get isDisposed => _disposed;

  /// Output class codes known to this `tinylid` model.
  List<String> get languages => _languages;

  /// Returns only speech segments from 16 kHz mono f32 audio using Silero VAD,
  /// or `null` if no VAD model was attached.
  Float32List? extractSpeech(Float32List pcm) {
    _checkOpen();
    if (pcm.isEmpty) return Float32List(0);
    final inBuf = malloc<Float>(pcm.length);
    final outBuf = malloc<Float>(pcm.length);
    try {
      inBuf.asTypedList(pcm.length).setAll(0, pcm);
      final written = baoAsrLidSpeech(_ptr, inBuf, pcm.length, outBuf);
      if (written < 0) return null;
      return Float32List.fromList(outBuf.asTypedList(written));
    } finally {
      malloc.free(inBuf);
      malloc.free(outBuf);
    }
  }

  /// Predicts language probabilities (descending by probability) for mono f32
  /// audio at [sampleRate] (default 16 kHz).
  List<AsrLidScore> predict(
    Float32List pcm, {
    int sampleRate = asrSampleRate,
    bool exact = false,
  }) {
    _checkOpen();
    final nLangs = _languages.length;
    if (nLangs == 0 || pcm.isEmpty) return const [];
    final audioPtr = malloc<Float>(pcm.length);
    final probsPtr = malloc<Float>(nLangs);
    try {
      audioPtr.asTypedList(pcm.length).setAll(0, pcm);
      final rc = baoAsrLidPredict(
        _ptr,
        audioPtr,
        pcm.length,
        sampleRate,
        exact ? 1 : 0,
        probsPtr,
      );
      if (rc != 0) {
        throw const AsrException('tinylid prediction failed');
      }
      final probs = probsPtr.asTypedList(nLangs);
      final scores = [
        for (var i = 0; i < nLangs; i++) AsrLidScore(_languages[i], probs[i]),
      ]..sort((a, b) => b.probability.compareTo(a.probability));
      return scores;
    } finally {
      malloc.free(audioPtr);
      malloc.free(probsPtr);
    }
  }

  /// Detects a single language among optional [candidates] in 16 kHz mono f32
  /// audio, returning `null` if no speech is detected.
  AsrLidScore? detect(Float32List pcm, {List<String> candidates = const []}) {
    _checkOpen();
    if (pcm.isEmpty) return null;
    const langCap = 64;
    final audioPtr = malloc<Float>(pcm.length);
    final candPtr = candidates.isEmpty
        ? nullptr
        : candidates.join(',').toNativeUtf8();
    final langPtr = malloc<Uint8>(langCap).cast<Utf8>();
    final probPtr = malloc<Float>(1);
    try {
      audioPtr.asTypedList(pcm.length).setAll(0, pcm);
      final rc = baoAsrLidDetect(
        _ptr,
        audioPtr,
        pcm.length,
        candPtr,
        langPtr,
        langCap,
        probPtr,
      );
      if (rc != 1) return null;
      return AsrLidScore(langPtr.toDartString(), probPtr.value);
    } finally {
      malloc.free(audioPtr);
      if (candPtr != nullptr) malloc.free(candPtr);
      malloc.free(langPtr);
      malloc.free(probPtr);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _finalizer.detach(this);
    baoAsrLidFree(_ptr);
    _ptr = nullptr;
  }

  void _checkOpen() {
    if (_disposed) throw StateError('AsrLid already disposed');
  }
}

Pointer<Uint8> _allocBytes(Uint8List bytes) {
  final ptr = malloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
  if (bytes.isNotEmpty) {
    ptr.asTypedList(bytes.length).setAll(0, bytes);
  }
  return ptr;
}
