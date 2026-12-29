import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'tinyasr_catalog.dart';
import 'tinyasr_manifest.dart';
import 'voice_asr_backend.dart';
import 'voice_audio_capture.dart';

/// Current lifecycle phase of on-device voice input.
enum VoiceInputPhase { idle, downloading, listening, finalizing }

/// Structured streaming transcript matching `tinyasr/web/index.html`:
/// - [frozen]: finalized committed text
/// - [open]: full-context re-decoded open sentence (normal foreground color)
/// - [tail]: newest streaming tail words (rendered muted gray)
@immutable
class VoiceTranscript {
  const VoiceTranscript({
    this.frozen = '',
    this.open = '',
    this.tail = '',
    this.openSeparator = '',
    this.tailSeparator = '',
  });

  static const empty = VoiceTranscript();

  final String frozen;
  final String open;
  final String tail;
  final String openSeparator;
  final String tailSeparator;

  /// Stable portion rendered in normal foreground text color (`frozen + open`).
  String get stableText => '$frozen$openSeparator$open';

  /// Unstable trailing portion rendered in muted color (`tail`).
  String get tailText => tail.isEmpty ? '' : '$tailSeparator$tail';

  /// Combined display text (`stableText + tailText`).
  String get fullText => '$stableText$tailText';

  bool get isEmpty => frozen.isEmpty && open.isEmpty && tail.isEmpty;

  @override
  bool operator ==(Object other) =>
      other is VoiceTranscript &&
      other.frozen == frozen &&
      other.open == open &&
      other.tail == tail &&
      other.openSeparator == openSeparator &&
      other.tailSeparator == tailSeparator;

  @override
  int get hashCode =>
      Object.hash(frozen, open, tail, openSeparator, tailSeparator);
}

/// Persistence hooks for remembering `lastLang` across voice sessions.
abstract interface class VoiceLanguagePreference {
  String? readLastLanguage();
  Future<void> saveLastLanguage(String lang);
}

class MemoryVoiceLanguagePreference implements VoiceLanguagePreference {
  MemoryVoiceLanguagePreference([this._lang]);
  String? _lang;

  @override
  String? readLastLanguage() => _lang;

  @override
  Future<void> saveLastLanguage(String lang) async {
    _lang = lang;
  }
}

/// Error emitted when microphone capture, model download, or inference fails.
class VoiceInputError {
  const VoiceInputError(this.message, {this.captureCode});

  final String message;
  final VoiceCaptureErrorCode? captureCode;
}

/// Coordinates on-device `tinyasr` streaming recognition, `tinylid` auto-detect
/// language switching (with full audio replay), model downloading, and
/// `beam=4` second-pass finalization.
class VoiceInputController extends ChangeNotifier {
  VoiceInputController({
    required this.capture,
    required this.models,
    required this.asr,
    required this.lid,
    required VoiceLanguagePreference languagePreference,
    this.beam = 4,
    this.maxBufferedSamples = 5 * 60 * 16000,
  }) : _langPref = languagePreference;

  final VoiceAudioCapture capture;
  final VoiceModelStore models;
  final VoiceAsrBackend asr;
  final VoiceLidBackend lid;
  final VoiceLanguagePreference _langPref;
  final int beam;
  final int maxBufferedSamples;

  VoiceInputPhase _phase = VoiceInputPhase.idle;
  VoiceTranscript _transcript = VoiceTranscript.empty;
  VoiceDownloadProgress? _downloadProgress;
  String? _activeLanguage;
  bool _languageConfirmed = false;
  double _rmsLevel = 0.0;
  VoiceInputError? _lastError;

  /// Current lifecycle phase.
  VoiceInputPhase get phase => _phase;
  bool get isIdle => _phase == VoiceInputPhase.idle;
  bool get isDownloading => _phase == VoiceInputPhase.downloading;
  bool get isListening => _phase == VoiceInputPhase.listening;
  bool get isFinalizing => _phase == VoiceInputPhase.finalizing;
  bool get isActive => _phase != VoiceInputPhase.idle;

  /// Current structured streaming transcript (`frozen`, `open`, `tail`).
  VoiceTranscript get transcript => _transcript;

  /// Active model download progress (non-null during initial download or
  /// mid-stream new-language download).
  VoiceDownloadProgress? get downloadProgress => _downloadProgress;

  /// Active detected / initial base language code (e.g. `zh`, `en`, `vi`).
  String? get activeLanguage => _activeLanguage;

  /// Whether `tinylid` has confidently confirmed [activeLanguage].
  bool get languageConfirmed => _languageConfirmed;

  /// Smoothed normalized microphone loudness (`0.0..1.0`) for UI level bars.
  double get rmsLevel => _rmsLevel;

  /// Most recent error (cleared on next start).
  VoiceInputError? get lastError => _lastError;

  int _generation = 0;
  bool _disposed = false;
  String? _uiLocaleTag;
  TinyAsrManifest? _manifest;
  String? _vadPath;
  String? _paraPath;
  final Map<String, List<String>> _loadedModelLangs = {};

  VoiceDownloadCancelToken? _downloadCancel;
  Future<void>? _pendingSwitch;
  Future<void> _pushChain = Future.value();

  static const int _lidInsufficientSpeechBackoffSamples =
      12000; // 0.75 s at 16 kHz

  final List<Float32List> _recordedChunks = [];
  int _recordedSamples = 0;
  int _queuedChunkCount = 0;
  int _lidStep = 0;
  int _nextLidMinSamples = 0;
  bool _lidBusy = false;
  bool _acceptingAudio = false;

  final List<VoiceWord> _frozenWords = [];
  List<VoiceWord> _openWords = const [];
  List<VoiceWord> _tailWords = const [];

  /// Starts a voice input session: ensures core + initial language models are
  /// cached (downloading with progress on first use), opens the microphone,
  /// and begins dual-track ASR streaming + `tinylid` auto-detection.
  ///
  /// Returns `true` when live recording actually started, or `false` if
  /// cancelled, failed, or [shouldStartRecording] returned `false` after
  /// download / permission prompt completed.
  Future<bool> start({
    String? uiLocaleTag,
    bool Function()? shouldStartRecording,
  }) async {
    if (_disposed) return false;
    await cancel();
    if (_disposed) return false;

    final gen = ++_generation;
    _uiLocaleTag = uiLocaleTag;
    _lastError = null;
    _resetSessionBuffers();

    final cancelToken = VoiceDownloadCancelToken();
    _downloadCancel = cancelToken;

    TinyAsrReadyFiles ready;
    try {
      ready = await models.ensureCoreAndLanguage(
        savedLanguage: _langPref.readLastLanguage(),
        uiLocaleTag: uiLocaleTag,
        cancel: cancelToken,
        onProgress: (progress) {
          if (_generation != gen || _disposed) return;
          _phase = VoiceInputPhase.downloading;
          _downloadProgress = progress;
          notifyListeners();
        },
      );
    } on VoiceModelException catch (e) {
      if (_generation != gen || _disposed) return false;
      _downloadProgress = null;
      _phase = VoiceInputPhase.idle;
      if (!e.cancelled) {
        _lastError = VoiceInputError(e.message);
      }
      notifyListeners();
      return false;
    } on Object catch (e) {
      if (_generation != gen || _disposed) return false;
      _downloadProgress = null;
      _phase = VoiceInputPhase.idle;
      _lastError = VoiceInputError('$e');
      notifyListeners();
      return false;
    }

    if (_generation != gen || _disposed) return false;
    _manifest = ready.manifest;
    _vadPath = ready.vadPath;
    _paraPath = ready.paragraphPath;
    _downloadProgress = null;

    // If the user already released Space while downloading models for the first
    // time, models are now cached and ready for the next press without starting
    // an unexpected recording.
    if (shouldStartRecording != null && !shouldStartRecording()) {
      _phase = VoiceInputPhase.idle;
      notifyListeners();
      return false;
    }

    // Load tinylid + initial ASR model concurrently in their worker isolates.
    final modelKey = ready.asrArtifact.unpackedFile;
    final initialLang = ready.initialLanguage;
    try {
      final results = await Future.wait([
        asr.loadModel(
          modelKey: modelKey,
          asrPath: ready.asrPath,
          vadPath: ready.vadPath,
          paraPath: ready.paragraphPath,
        ),
        lid.load(lidPath: ready.tinylidPath, vadPath: ready.vadPath),
      ]);
      if (_generation != gen || _disposed) return false;
      final modelLangs = results[0] as List<String>;
      _loadedModelLangs[modelKey] = modelLangs;

      final sessionLang = TinyAsrCatalog.resolveSessionLanguage(
        initialLang,
        modelLangs: modelLangs,
        codeAliases: ready.manifest.codeAliases,
        preferredUiLocale: uiLocaleTag,
      );
      await asr.startSession(
        modelKey: modelKey,
        language: sessionLang,
        beam: beam,
      );
    } on Object catch (e) {
      if (_generation != gen || _disposed) return false;
      _phase = VoiceInputPhase.idle;
      _lastError = VoiceInputError('$e');
      notifyListeners();
      return false;
    }

    if (_generation != gen || _disposed) {
      await asr.discard();
      return false;
    }

    // Re-check after model load in case user released Space.
    if (shouldStartRecording != null && !shouldStartRecording()) {
      await asr.discard();
      _phase = VoiceInputPhase.idle;
      notifyListeners();
      return false;
    }

    _activeLanguage = initialLang;
    _languageConfirmed = false;
    _rmsLevel = 0.0;
    _acceptingAudio = true;

    try {
      await capture.start(
        onChunk: (chunk) => _onAudioChunk(gen, chunk),
        onError: (err) => _onCaptureError(gen, err),
      );
    } on VoiceCaptureException catch (e) {
      if (_generation != gen || _disposed) return false;
      _acceptingAudio = false;
      await asr.discard();
      _phase = VoiceInputPhase.idle;
      _lastError = VoiceInputError(e.message, captureCode: e.code);
      notifyListeners();
      return false;
    } on Object catch (e) {
      if (_generation != gen || _disposed) return false;
      _acceptingAudio = false;
      await asr.discard();
      _phase = VoiceInputPhase.idle;
      _lastError = VoiceInputError('$e');
      notifyListeners();
      return false;
    }

    if (_generation != gen || _disposed) {
      _acceptingAudio = false;
      await capture.stop();
      await asr.discard();
      return false;
    }

    // If permission dialog caused Space release while opening mic, stop cleanly.
    if (shouldStartRecording != null && !shouldStartRecording()) {
      _acceptingAudio = false;
      await capture.stop();
      await asr.discard();
      _phase = VoiceInputPhase.idle;
      notifyListeners();
      return false;
    }

    _phase = VoiceInputPhase.listening;
    notifyListeners();
    return true;
  }

  /// Ends microphone recording, runs a final language verification check if
  /// needed, runs full-context `beam=4` second-pass decoding (and `tinypar`),
  /// and returns the finalized text.
  Future<String> finish() async {
    if (_disposed) return '';
    if (_phase != VoiceInputPhase.listening) {
      await cancel();
      return '';
    }

    final gen = _generation;
    _phase = VoiceInputPhase.finalizing;
    _rmsLevel = 0.0;
    notifyListeners();

    // Keep `_acceptingAudio = true` while `capture.stop()` drains any in-flight
    // native audio chunks so trailing syllables are not truncated.
    await capture.stop();
    if (_generation != gen || _disposed) return '';
    _acceptingAudio = false;

    // Drain any in-flight live push and mid-stream language switch first.
    await _pushChain;
    if (_pendingSwitch != null) {
      await _pendingSwitch;
      await _pushChain;
    }
    if (_generation != gen || _disposed) return '';

    // Port of `finalCheck` from tinyasr/web/index.html: if no check confirmed
    // the language while speaking, evaluate all speech in [0.5s, 30s].
    var switchedAndFinished = false;
    if (!_languageConfirmed && _recordedSamples > 0) {
      switchedAndFinished = await _runFinalLanguageCheck(gen);
    }
    if (_generation != gen || _disposed) return '';

    if (!switchedAndFinished) {
      try {
        final finalEvents = await asr.finish();
        if (_generation != gen || _disposed) return '';
        _applyEvents(finalEvents);
      } on Object catch (e) {
        if (_generation != gen || _disposed) return '';
        _lastError = VoiceInputError('$e');
      }
    }

    final result = _transcript.fullText.trim();
    _downloadProgress = null;
    _phase = VoiceInputPhase.idle;
    notifyListeners();
    return result;
  }

  /// Cancels any active download, recording, or finalization and resets state.
  Future<void> cancel() async {
    _generation++;
    _acceptingAudio = false;
    _downloadCancel?.cancel();
    _downloadCancel = null;
    _pendingSwitch = null;
    _lidBusy = false;
    _downloadProgress = null;
    _rmsLevel = 0.0;
    _resetSessionBuffers();
    final wasActive = _phase != VoiceInputPhase.idle;
    _phase = VoiceInputPhase.idle;
    if (wasActive && !_disposed) notifyListeners();
    await capture.stop();
    await asr.discard();
  }

  /// Cancels only an in-flight download (identical to [cancel]).
  Future<void> cancelDownload() => cancel();

  void _resetSessionBuffers() {
    _recordedChunks.clear();
    _recordedSamples = 0;
    _queuedChunkCount = 0;
    _lidStep = 0;
    _nextLidMinSamples = 0;
    _lidBusy = false;
    _frozenWords.clear();
    _openWords = const [];
    _tailWords = const [];
    _transcript = VoiceTranscript.empty;
  }

  void _onCaptureError(int gen, VoiceCaptureException err) {
    if (_generation != gen || _disposed) return;
    _lastError = VoiceInputError(err.message, captureCode: err.code);
    unawaited(cancel());
  }

  void _onAudioChunk(int gen, VoiceAudioChunk chunk) {
    if (_generation != gen || _disposed || !_acceptingAudio) {
      return;
    }
    if (_phase != VoiceInputPhase.listening &&
        _phase != VoiceInputPhase.finalizing) {
      return;
    }

    // Smooth loudness visually while actively listening.
    if (_phase == VoiceInputPhase.listening) {
      final scaled = (chunk.rms * 6.0).clamp(0.0, 1.0);
      _rmsLevel = _rmsLevel * 0.45 + scaled * 0.55;
    }

    final copy = Float32List.fromList(chunk.pcm);
    if (_recordedSamples + copy.length <= maxBufferedSamples) {
      _recordedChunks.add(copy);
      _recordedSamples += copy.length;
    }

    // While switching languages (downloading/replaying), keep buffering audio
    // so replay catches everything up cleanly without feeding the old session.
    if (_pendingSwitch == null) {
      _queuedChunkCount = _recordedChunks.length;
      _pushChain = _pushChain.then((_) async {
        if (_generation != gen ||
            _disposed ||
            (_phase != VoiceInputPhase.listening &&
                _phase != VoiceInputPhase.finalizing) ||
            _pendingSwitch != null) {
          return;
        }
        try {
          final events = await asr.push(copy);
          if (_generation != gen || _disposed || _pendingSwitch != null) {
            return;
          }
          if (events.isNotEmpty) {
            _applyEvents(events);
          }
        } on Object {
          // Ignore transient push errors on cancelled/replaced sessions.
        }
      });
    }

    if (_phase == VoiceInputPhase.listening) {
      _maybeRunLidStep(gen);
      notifyListeners();
    }
  }

  void _maybeRunLidStep(int gen) {
    if (_lidBusy || _pendingSwitch != null) return;
    final thresholds =
        _manifest?.lidThresholds ?? TinyAsrCatalog.defaultLidThresholds;
    if (_lidStep >= thresholds.length) return;
    final (targetSec, minP) = thresholds[_lidStep];
    final requiredSamples = math.max(
      (targetSec * 16000).round(),
      _nextLidMinSamples,
    );
    if (_recordedSamples < requiredSamples) return;

    _lidBusy = true;
    final audio = _concatRecordedAudio();
    unawaited(
      lid
          .predict(audio: audio, minSpeechSeconds: targetSec)
          .then((verdict) {
            _lidBusy = false;
            if (_generation != gen ||
                _disposed ||
                _phase != VoiceInputPhase.listening) {
              return;
            }
            if (!verdict.enoughSpeech) {
              // Back off until at least 0.75 s of additional audio arrives
              // so silence never triggers 25 Hz full-buffer copies.
              _nextLidMinSamples = math.max(
                _nextLidMinSamples,
                audio.length + _lidInsufficientSpeechBackoffSamples,
              );
              return;
            }
            _lidStep++;
            _nextLidMinSamples = 0;
            final best = verdict.best;
            if (best == null) return;
            final sure = best.probability >= minP && best.language != 'other';
            if (!sure) return;
            if (!_isSupportedLanguage(best.language)) return;

            final detected = TinyAsrCatalog.baseLanguage(best.language);
            if (detected == _activeLanguage) {
              _languageConfirmed = true;
              unawaited(_langPref.saveLastLanguage(detected));
              notifyListeners();
              return;
            }
            // Once confirmed, require >= 0.80 to prevent close-language flip-flop.
            if (_languageConfirmed &&
                best.probability < TinyAsrCatalog.confirmedSwitchThreshold) {
              return;
            }
            _pendingSwitch =
                _switchLanguage(
                  gen,
                  detected,
                  finishImmediately: false,
                  savePreference: true,
                ).whenComplete(() {
                  if (_generation == gen) _pendingSwitch = null;
                });
          })
          .catchError((Object _) {
            _lidBusy = false;
          }),
    );
  }

  Future<bool> _runFinalLanguageCheck(int gen) async {
    final audio = _concatRecordedAudio();
    final VoiceLidVerdict verdict;
    try {
      verdict = await lid.predict(
        audio: audio,
        minSpeechSeconds: 0.5,
        maxSpeechSeconds: 30.0,
        useAllSpeech: true,
      );
    } on Object {
      return false;
    }
    if (_generation != gen || _disposed) return false;
    if (!verdict.enoughSpeech || verdict.speechSeconds > 30.0) return false;

    final best = verdict.best;
    if (best == null) return false;

    final sure = best.probability >= 0.60 && best.language != 'other';
    if (sure) {
      if (!_isSupportedLanguage(best.language)) return false;
      final detected = TinyAsrCatalog.baseLanguage(best.language);
      if (detected == _activeLanguage) {
        await _langPref.saveLastLanguage(detected);
        return false;
      }
      return _switchLanguage(
        gen,
        detected,
        finishImmediately: true,
        savePreference: true,
      );
    }

    // Unsure verdict (short phrase): move only if top supported candidate meets
    // `moveThreshold` (0.40, matching `LID_MOVE` in tinyasr/web/index.html).
    final moveThreshold =
        _manifest?.lidMoveThreshold ?? TinyAsrCatalog.defaultLidMoveThreshold;
    for (final candidate in verdict.top) {
      if (candidate.probability < 0.10) break;
      if (_isSupportedLanguage(candidate.language)) {
        final detected = TinyAsrCatalog.baseLanguage(candidate.language);
        if (candidate.probability >= moveThreshold &&
            detected != _activeLanguage) {
          return _switchLanguage(
            gen,
            detected,
            finishImmediately: true,
            savePreference: false,
          );
        }
        break;
      }
    }
    return false;
  }

  Future<void> _catchUpExistingSession(int gen) async {
    if (_generation != gen || _disposed) return;
    if (_phase != VoiceInputPhase.listening &&
        _phase != VoiceInputPhase.finalizing) {
      return;
    }
    while (_queuedChunkCount < _recordedChunks.length) {
      if (_generation != gen || _disposed) return;
      final chunk = Float32List.fromList(_recordedChunks[_queuedChunkCount]);
      _queuedChunkCount++;
      try {
        final ev = await asr.push(chunk);
        if (_generation != gen || _disposed) return;
        if (ev.isNotEmpty) _applyEvents(ev);
      } on Object {
        return;
      }
    }
  }

  Future<bool> _switchLanguage(
    int gen,
    String targetLang, {
    required bool finishImmediately,
    required bool savePreference,
  }) async {
    final cancelToken = _downloadCancel;
    ({String path, TinyAsrArtifact artifact})? model;
    try {
      model = await models.ensureLanguageModel(
        targetLang,
        cancel: cancelToken,
        onProgress: (progress) {
          if (_generation != gen || _disposed) return;
          _downloadProgress = progress;
          notifyListeners();
        },
      );
    } on VoiceModelException {
      if (_generation == gen && !_disposed) {
        _downloadProgress = null;
        notifyListeners();
        if (!finishImmediately) await _catchUpExistingSession(gen);
      }
      return false;
    } on Object {
      if (_generation == gen && !_disposed) {
        _downloadProgress = null;
        notifyListeners();
        if (!finishImmediately) await _catchUpExistingSession(gen);
      }
      return false;
    }

    if (_generation != gen || _disposed || model == null) return false;
    _downloadProgress = null;
    notifyListeners();

    final modelKey = model.artifact.unpackedFile;
    final vadPath = _vadPath;
    if (vadPath == null) return false;

    try {
      final modelLangs = await asr.loadModel(
        modelKey: modelKey,
        asrPath: model.path,
        vadPath: vadPath,
        paraPath: _paraPath,
      );
      if (_generation != gen || _disposed) return false;
      _loadedModelLangs[modelKey] = modelLangs;

      final sessionLang = TinyAsrCatalog.resolveSessionLanguage(
        targetLang,
        modelLangs: modelLangs,
        codeAliases:
            _manifest?.codeAliases ?? TinyAsrCatalog.defaultCodeAliases,
        preferredUiLocale: _uiLocaleTag,
      );

      // Drain any prior push before replacing the active session.
      await _pushChain;
      if (_generation != gen || _disposed) return false;

      // Snapshot all audio recorded from sample 0 (including chunks buffered
      // while the new model was downloading).
      final snapshot = [
        for (final c in _recordedChunks) Float32List.fromList(c),
      ];
      final replayEvents = await asr.replay(
        modelKey: modelKey,
        language: sessionLang,
        chunks: snapshot,
        beam: beam,
        finish: finishImmediately,
      );
      if (_generation != gen || _disposed) return false;

      _activeLanguage = targetLang;
      _languageConfirmed = true;
      _queuedChunkCount = snapshot.length;
      if (savePreference) {
        unawaited(_langPref.saveLastLanguage(targetLang));
      }
      _frozenWords.clear();
      _openWords = const [];
      _tailWords = const [];
      _applyEvents(replayEvents);

      // Catch up any new chunks captured during replay while still listening or
      // finalizing (so releasing Space mid-replay never drops trailing speech).
      if (!finishImmediately &&
          (_phase == VoiceInputPhase.listening ||
              _phase == VoiceInputPhase.finalizing)) {
        var cursor = snapshot.length;
        while (cursor < _recordedChunks.length) {
          if (_generation != gen || _disposed) return true;
          final ev = await asr.push(
            Float32List.fromList(_recordedChunks[cursor]),
          );
          cursor++;
          _queuedChunkCount = cursor;
          if (_generation != gen || _disposed) return true;
          if (ev.isNotEmpty) _applyEvents(ev);
        }
      }
      return true;
    } on Object catch (e) {
      if (_generation == gen && !_disposed) {
        _lastError = VoiceInputError('$e');
        notifyListeners();
        if (!finishImmediately) await _catchUpExistingSession(gen);
      }
      return false;
    }
  }

  bool _isSupportedLanguage(String lang) {
    final base = TinyAsrCatalog.baseLanguage(lang);
    final manifest = _manifest;
    if (manifest != null) {
      return manifest.modelForLanguage(lang) != null ||
          manifest.modelForLanguage(base) != null;
    }
    return TinyAsrCatalog.defaultLanguageMap.containsKey(base);
  }

  Float32List _concatRecordedAudio() {
    final out = Float32List(_recordedSamples);
    var offset = 0;
    for (final chunk in _recordedChunks) {
      final take = math.min(chunk.length, out.length - offset);
      if (take <= 0) break;
      out.setRange(offset, offset + take, chunk);
      offset += take;
    }
    return out;
  }

  void _applyEvents(List<VoiceAsrEvent> events) {
    if (events.isEmpty) return;
    for (final event in events) {
      switch (event) {
        case VoiceCommitEvent(:final words):
          _frozenWords.addAll(words);
          _openWords = const [];
          _tailWords = const [];
        case VoiceReplaceEvent(:final words):
          _frozenWords
            ..clear()
            ..addAll(words);
          _openWords = const [];
          _tailWords = const [];
        case VoicePartialEvent(:final open, :final tail):
          _openWords = open;
          _tailWords = tail;
        case VoiceEouEvent():
          break;
      }
    }
    _transcript = buildTranscript(
      frozen: _frozenWords,
      open: _openWords,
      tail: _tailWords,
    );
    notifyListeners();
  }

  /// Joins `frozen`, `open`, and `tail` word lists faithfully matching
  /// `tinyasr/web/index.html`'s `spans()` + `show()` logic.
  @visibleForTesting
  static VoiceTranscript buildTranscript({
    required List<VoiceWord> frozen,
    required List<VoiceWord> open,
    required List<VoiceWord> tail,
  }) {
    final frozenStr = _joinWords(frozen);
    final openStr = _joinWords(open);
    final tailStr = _joinWords(tail);

    final openSep =
        frozenStr.isNotEmpty &&
            open.isNotEmpty &&
            !open.first.join &&
            !_isLineBreak(open.first.text) &&
            !frozenStr.endsWith('\n')
        ? ' '
        : '';

    final stable = '$frozenStr$openSep$openStr';
    final tailSep =
        stable.isNotEmpty &&
            tail.isNotEmpty &&
            !tail.first.join &&
            !_isLineBreak(tail.first.text) &&
            !stable.endsWith('\n')
        ? ' '
        : '';

    return VoiceTranscript(
      frozen: frozenStr,
      open: openStr,
      tail: tailStr,
      openSeparator: openSep,
      tailSeparator: tailSep,
    );
  }

  static bool _isLineBreak(String text) => text == '\n' || text == '\n\n';

  static String _joinWords(List<VoiceWord> words) {
    if (words.isEmpty) return '';
    final buf = StringBuffer();
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      if (_isLineBreak(w.text)) {
        buf.write(w.text);
        continue;
      }
      if (i > 0 && !w.join) {
        final prev = words[i - 1].text;
        if (!_isLineBreak(prev)) {
          buf.write(' ');
        }
      }
      buf.write(w.text);
    }
    return buf.toString();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _downloadCancel?.cancel();
    _downloadCancel = null;
    capture.dispose();
    unawaited(asr.dispose());
    unawaited(lid.dispose());
    super.dispose();
  }
}
