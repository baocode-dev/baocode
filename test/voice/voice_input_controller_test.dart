import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:bao_asr/bao_asr.dart' show AsrException;
import 'package:baocode/voice/tinyasr_manifest.dart';
import 'package:baocode/voice/voice_asr_backend.dart';
import 'package:baocode/voice/voice_asr_backend_io.dart';
import 'package:baocode/voice/voice_audio_capture.dart';
import 'package:baocode/voice/voice_input_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void _crashingIsolateEntry(SendPort replyPort) {
  final rx = ReceivePort();
  replyPort.send(rx.sendPort);
  rx.listen((_) {
    // Exit abruptly without answering the pending request.
    rx.close();
    Isolate.exit();
  });
}

class _FakeCapture implements VoiceAudioCapture {
  _FakeCapture({this.onStopEmitSamples = const []});

  final List<int> onStopEmitSamples;
  void Function(VoiceAudioChunk)? _onChunk;
  void Function(VoiceCaptureException)? _onError;
  bool started = false;
  int stopCount = 0;

  @override
  Future<void> start({
    required void Function(VoiceAudioChunk chunk) onChunk,
    required void Function(VoiceCaptureException error) onError,
  }) async {
    started = true;
    _onChunk = onChunk;
    _onError = onError;
  }

  void emitSamples(int count, {double rms = 0.25}) {
    _onChunk?.call(VoiceAudioChunk(pcm: Float32List(count), rms: rms));
  }

  void emitError(VoiceCaptureException err) {
    _onError?.call(err);
  }

  @override
  Future<void> stop() async {
    for (final count in onStopEmitSamples) {
      _onChunk?.call(VoiceAudioChunk(pcm: Float32List(count), rms: 0.2));
    }
    started = false;
    stopCount++;
    _onChunk = null;
    _onError = null;
  }

  @override
  void dispose() {}
}

class _FakeModelStore implements VoiceModelStore {
  _FakeModelStore({this.switchDelay, this.failLanguageDownload = false});

  final Completer<void>? switchDelay;
  final bool failLanguageDownload;
  final List<String> downloadedLanguages = [];

  static TinyAsrManifest _manifest() => TinyAsrManifest(
    schemaVersion: 1,
    version: '8bdecc4d2bdd',
    upstreamCommit: '8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0',
    baseUrl: 'https://dl.baocode.dev/models/tinyasr/8bdecc4d2bdd/',
    tinylid: const TinyAsrArtifact(
      file: 'tinylid.bin.gz',
      unpackedFile: 'tinylid.bin',
      size: 100,
      unpackedSize: 200,
      sha256:
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    ),
    vad: const TinyAsrArtifact(
      file: 'silero_vad.onnx.gz',
      unpackedFile: 'silero_vad.onnx',
      size: 100,
      unpackedSize: 200,
      sha256:
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    ),
    paragraph: const TinyAsrArtifact(
      file: 'tinypar.tpar.gz',
      unpackedFile: 'tinypar.tpar',
      size: 100,
      unpackedSize: 200,
      sha256:
          'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
    ),
    models: const [
      TinyAsrArtifact(
        file: 'zh.tzf.gz',
        unpackedFile: 'zh.tzf',
        size: 1000,
        unpackedSize: 2000,
        sha256:
            'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd',
        langs: ['zh-Hans', 'zh-Hant'],
      ),
      TinyAsrArtifact(
        file: 'en-ru-uk.tzf.gz',
        unpackedFile: 'en-ru-uk.tzf',
        size: 1000,
        unpackedSize: 2000,
        sha256:
            'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee',
        langs: ['en', 'ru', 'uk'],
      ),
    ],
    languageMap: const {
      'zh': 'zh.tzf.gz',
      'en': 'en-ru-uk.tzf.gz',
      'ru': 'en-ru-uk.tzf.gz',
    },
    codeAliases: const {},
    lidThresholds: const [(1.0, 0.85), (2.0, 0.75)],
    lidMoveThreshold: 0.4,
  );

  @override
  Future<TinyAsrReadyFiles> ensureCoreAndLanguage({
    String? savedLanguage,
    String? uiLocaleTag,
    VoiceDownloadCancelToken? cancel,
    void Function(VoiceDownloadProgress progress)? onProgress,
  }) async {
    final m = _manifest();
    final lang =
        savedLanguage ?? (uiLocaleTag?.startsWith('zh') == true ? 'zh' : 'en');
    final art = m.modelForLanguage(lang)!;
    return TinyAsrReadyFiles(
      manifest: m,
      tinylidPath: '/fake/tinylid.bin',
      vadPath: '/fake/silero_vad.onnx',
      paragraphPath: '/fake/tinypar.tpar',
      asrPath: '/fake/${art.unpackedFile}',
      asrArtifact: art,
      initialLanguage: lang,
    );
  }

  @override
  Future<({String path, TinyAsrArtifact artifact})?> ensureLanguageModel(
    String langCode, {
    VoiceDownloadCancelToken? cancel,
    void Function(VoiceDownloadProgress progress)? onProgress,
  }) async {
    downloadedLanguages.add(langCode);
    if (switchDelay != null) {
      onProgress?.call(
        VoiceDownloadProgress(
          fileName: 'en-ru-uk.tzf.gz',
          displayName: 'English',
          receivedBytes: 500,
          totalBytes: 1000,
        ),
      );
      await switchDelay!.future;
      if (cancel?.isCancelled ?? false) {
        throw const VoiceModelException('Download cancelled', cancelled: true);
      }
    }
    if (failLanguageDownload) {
      throw const VoiceModelException('Offline');
    }
    final art = _manifest().modelForLanguage(langCode);
    if (art == null) return null;
    return (path: '/fake/${art.unpackedFile}', artifact: art);
  }
}

class _FakeAsrBackend implements VoiceAsrBackend {
  String? activeModelKey;
  String? activeLanguage;
  int activeBeam = 0;
  int discardCount = 0;
  int finishCount = 0;
  final List<int> pushedChunkLengths = [];
  List<int>? replayedChunkLengths;
  String? replayedLanguage;
  bool? replayedFinish;

  List<VoiceAsrEvent> Function(String lang, int chunkIndex)? onPush;
  List<VoiceAsrEvent> Function(String lang, bool finish)? onReplay;
  Completer<void>? replayGate;
  List<VoiceAsrEvent> Function(String lang)? onFinish;

  @override
  Future<List<String>> loadModel({
    required String modelKey,
    required String asrPath,
    required String vadPath,
    String? paraPath,
  }) async => switch (modelKey) {
    'zh.tzf' => const ['zh-Hans', 'zh-Hant'],
    'en-ru-uk.tzf' => const ['en', 'ru', 'uk'],
    _ => const ['en'],
  };

  @override
  Future<String> startSession({
    required String modelKey,
    required String language,
    int beam = 4,
  }) async {
    activeModelKey = modelKey;
    activeLanguage = language;
    activeBeam = beam;
    return language;
  }

  @override
  Future<List<VoiceAsrEvent>> push(Float32List pcm) async {
    pushedChunkLengths.add(pcm.length);
    return onPush?.call(activeLanguage ?? '', pushedChunkLengths.length) ??
        const [];
  }

  @override
  Future<List<VoiceAsrEvent>> replay({
    required String modelKey,
    required String language,
    required List<Float32List> chunks,
    int beam = 4,
    bool finish = false,
  }) async {
    activeModelKey = modelKey;
    activeLanguage = language;
    activeBeam = beam;
    replayedLanguage = language;
    replayedFinish = finish;
    replayedChunkLengths = [for (final c in chunks) c.length];
    if (replayGate != null) {
      await replayGate!.future;
    }
    return onReplay?.call(language, finish) ?? const [];
  }

  @override
  Future<List<VoiceAsrEvent>> finish() async {
    finishCount++;
    return onFinish?.call(activeLanguage ?? '') ?? const [];
  }

  @override
  Future<void> discard() async {
    discardCount++;
  }

  @override
  Future<void> dispose() async {}
}

class _FakeLidBackend implements VoiceLidBackend {
  VoiceLidVerdict Function(int samples, double minSec, bool useAll)? onPredict;

  @override
  Future<void> load({required String lidPath, required String vadPath}) async {}

  @override
  Future<VoiceLidVerdict> predict({
    required Float32List audio,
    required double minSpeechSeconds,
    double maxSpeechSeconds = 30.0,
    bool useAllSpeech = false,
  }) async =>
      onPredict?.call(audio.length, minSpeechSeconds, useAllSpeech) ??
      const VoiceLidVerdict(enoughSpeech: false, speechSeconds: 0.0);

  @override
  Future<void> dispose() async {}
}

void main() {
  group('VoiceInputController.buildTranscript', () {
    test(
      'joins frozen, open, and tail words respecting join flag and newlines',
      () {
        final latin = VoiceInputController.buildTranscript(
          frozen: const [VoiceWord(text: 'Hello,', start: 0, end: 0.4)],
          open: const [
            VoiceWord(text: 'how', start: 0.5, end: 0.7),
            VoiceWord(text: 'are', start: 0.7, end: 0.9),
          ],
          tail: const [VoiceWord(text: 'you', start: 0.9, end: 1.1)],
        );
        expect(latin.stableText, 'Hello, how are');
        expect(latin.tailText, ' you');
        expect(latin.fullText, 'Hello, how are you');

        final cjk = VoiceInputController.buildTranscript(
          frozen: const [
            VoiceWord(text: '你', start: 0, end: 0.2, join: true),
            VoiceWord(text: '好', start: 0.2, end: 0.4, join: true),
          ],
          open: const [VoiceWord(text: '世', start: 0.4, end: 0.6, join: true)],
          tail: const [VoiceWord(text: '界', start: 0.6, end: 0.8, join: true)],
        );
        expect(cjk.stableText, '你好世');
        expect(cjk.tailText, '界');
        expect(cjk.fullText, '你好世界');
      },
    );
  });

  group('VoiceInputController streaming & auto-detect', () {
    test(
      'streams partial frozen/open/tail and finishes with beam=4 second-pass',
      () async {
        final capture = _FakeCapture();
        final asr = _FakeAsrBackend()
          ..onPush = (_, idx) {
            if (idx == 1) {
              return const [
                VoicePartialEvent(
                  open: [VoiceWord(text: 'Hello', start: 0, end: 0.3)],
                  tail: [VoiceWord(text: 'worl', start: 0.3, end: 0.5)],
                ),
              ];
            }
            return const [];
          }
          ..onFinish = (_) => const [
            VoiceCommitEvent([
              VoiceWord(text: 'Hello,', start: 0, end: 0.3),
              VoiceWord(text: 'world.', start: 0.3, end: 0.7),
            ]),
          ];
        final lid = _FakeLidBackend();
        final pref = MemoryVoiceLanguagePreference('en');

        final controller = VoiceInputController(
          capture: capture,
          models: _FakeModelStore(),
          asr: asr,
          lid: lid,
          languagePreference: pref,
        );
        addTearDown(controller.dispose);

        final started = await controller.start(uiLocaleTag: 'en-US');
        expect(started, isTrue);
        expect(controller.isListening, isTrue);
        expect(asr.activeBeam, 4);

        capture.emitSamples(640, rms: 0.3);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(controller.transcript.stableText, 'Hello');
        expect(controller.transcript.tailText, ' worl');

        final finalText = await controller.finish();
        expect(finalText, 'Hello, world.');
        expect(asr.finishCount, 1);
        expect(controller.isIdle, isTrue);
        expect(capture.started, isFalse);
      },
    );

    test('auto-detect switches language mid-stream, downloads target model, replays all recorded audio from sample 0, and saves lastLang', () async {
      final capture = _FakeCapture();
      final downloadGate = Completer<void>();
      final store = _FakeModelStore(switchDelay: downloadGate);
      final asr = _FakeAsrBackend();
      asr.onPush = (lang, idx) => [
        VoicePartialEvent(
          open: const [],
          tail: [
            VoiceWord(
              text: lang == 'zh-Hans' ? '误识别' : 'after-replay',
              start: 0,
              end: 0.4,
              join: lang == 'zh-Hans',
            ),
          ],
        ),
      ];
      asr.onReplay = (lang, finish) => const [
        VoiceCommitEvent([
          VoiceWord(text: 'Good', start: 0, end: 0.4),
          VoiceWord(text: 'morning.', start: 0.4, end: 0.9),
        ]),
      ];
      asr.onFinish = (_) => const [];

      var lidCalled = 0;
      final lid = _FakeLidBackend()
        ..onPredict = (samples, minSec, useAll) {
          lidCalled++;
          return const VoiceLidVerdict(
            enoughSpeech: true,
            speechSeconds: 1.2,
            top: [VoiceLidCandidate('en', 0.96), VoiceLidCandidate('zh', 0.02)],
          );
        };

      final pref = MemoryVoiceLanguagePreference();
      final controller = VoiceInputController(
        capture: capture,
        models: store,
        asr: asr,
        lid: lid,
        languagePreference: pref,
      );
      addTearDown(controller.dispose);

      await controller.start(uiLocaleTag: 'zh-CN');
      expect(controller.activeLanguage, 'zh');
      expect(asr.activeLanguage, 'zh-Hans');

      // Emit 1.0s of audio (16000 samples in two 8000-sample chunks) -> triggers 1.0s LID check.
      capture.emitSamples(8000);
      capture.emitSamples(8000);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(lidCalled, 1);
      expect(store.downloadedLanguages, ['en']);
      // Download progress is surfaced while downloading new language model.
      expect(controller.downloadProgress?.fileName, 'en-ru-uk.tzf.gz');

      // User keeps speaking another 4000 samples while model downloads!
      capture.emitSamples(4000);

      // Complete download -> controller replays ALL 3 chunks (8000+8000+4000) from sample 0!
      downloadGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(controller.activeLanguage, 'en');
      expect(pref.readLastLanguage(), 'en');
      expect(asr.replayedLanguage, 'en');
      expect(asr.replayedFinish, isFalse);
      expect(asr.replayedChunkLengths, [8000, 8000, 4000]);
      expect(controller.transcript.fullText, 'Good morning.');

      final finalText = await controller.finish();
      expect(finalText, 'Good morning.');
    });

    test(
      'finalCheck switches on short clip at finish when LID >= moveThreshold',
      () async {
        final capture = _FakeCapture();
        final store = _FakeModelStore();
        final asr = _FakeAsrBackend()
          ..onReplay = (lang, finish) {
            expect(lang, 'en');
            expect(finish, isTrue);
            return const [
              VoiceCommitEvent([
                VoiceWord(text: 'Ship', start: 0, end: 0.3),
                VoiceWord(text: 'it.', start: 0.3, end: 0.6),
              ]),
            ];
          };
        final lid = _FakeLidBackend()
          ..onPredict = (samples, minSec, useAll) {
            if (useAll) {
              return const VoiceLidVerdict(
                enoughSpeech: true,
                speechSeconds: 0.7,
                top: [
                  VoiceLidCandidate(
                    'en',
                    0.52,
                  ), // >= 0.40 LID_MOVE, < 0.60 sure
                  VoiceLidCandidate('zh', 0.30),
                ],
              );
            }
            return const VoiceLidVerdict(
              enoughSpeech: false,
              speechSeconds: 0.0,
            );
          };

        final controller = VoiceInputController(
          capture: capture,
          models: store,
          asr: asr,
          lid: lid,
          languagePreference: MemoryVoiceLanguagePreference('zh'),
        );
        addTearDown(controller.dispose);

        await controller.start(uiLocaleTag: 'zh-CN');
        capture.emitSamples(11200); // 0.7s (< 1.0s live threshold)
        await Future<void>.delayed(const Duration(milliseconds: 10));

        final finalText = await controller.finish();
        expect(finalText, 'Ship it.');
        expect(asr.replayedFinish, isTrue);
        expect(asr.replayedChunkLengths, [11200]);
      },
    );

    test(
      'cancel aborts recording, discards session, and returns cleanly to idle',
      () async {
        final capture = _FakeCapture();
        final asr = _FakeAsrBackend()
          ..onPush = (_, _) => const [
            VoicePartialEvent(
              open: [VoiceWord(text: 'discarded', start: 0, end: 0.3)],
              tail: [],
            ),
          ];

        final controller = VoiceInputController(
          capture: capture,
          models: _FakeModelStore(),
          asr: asr,
          lid: _FakeLidBackend(),
          languagePreference: MemoryVoiceLanguagePreference('en'),
        );
        addTearDown(controller.dispose);

        await controller.start(uiLocaleTag: 'en');
        capture.emitSamples(640);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(controller.transcript.fullText, 'discarded');

        await controller.cancel();
        expect(controller.isIdle, isTrue);
        expect(controller.transcript.isEmpty, isTrue);
        expect(capture.started, isFalse);
        expect(asr.discardCount, greaterThanOrEqualTo(1));
      },
    );

    test('finish preserves trailing audio chunks flushed while capture.stop() completes', () async {
      final capture = _FakeCapture(onStopEmitSamples: const [640, 320]);
      final asr = _FakeAsrBackend()
        ..onFinish = (_) => const [
          VoiceCommitEvent([
            VoiceWord(text: 'complete', start: 0, end: 0.4),
            VoiceWord(text: 'tail.', start: 0.4, end: 0.8),
          ]),
        ];
      final controller = VoiceInputController(
        capture: capture,
        models: _FakeModelStore(),
        asr: asr,
        lid: _FakeLidBackend(),
        languagePreference: MemoryVoiceLanguagePreference('en'),
      );
      addTearDown(controller.dispose);

      await controller.start(uiLocaleTag: 'en-US');
      capture.emitSamples(640);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final result = await controller.finish();
      expect(result, 'complete tail.');
      // Live chunk (640) + both trailing chunks delivered inside capture.stop() (640, 320).
      expect(asr.pushedChunkLengths, [640, 640, 320]);
    });

    test('MethodChannelVoiceAudioCapture drains in-flight native audio chunks before stop completes', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('baocode/voice_audio_test_drain');
      final received = <int>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'stop') {
          // Simulate native stop flushing a tail audio packet back to Dart
          // before returning the stop reply.
          final bytes = const StandardMethodCodec().encodeMethodCall(
            MethodCall('audio', {'pcm': Float32List(320), 'rms': 0.25}),
          );
          await messenger.handlePlatformMessage(channel.name, bytes, null);
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final capture = MethodChannelVoiceAudioCapture(channel: channel);
      await capture.start(
        onChunk: (chunk) => received.add(chunk.pcm.length),
        onError: (_) {},
      );
      await capture.stop();
      expect(received, [320]);
    });

    test('releasing Space while language-switch replay is in flight catches up post-snapshot chunks before finish', () async {
      final capture = _FakeCapture();
      final replayGate = Completer<void>();
      final asr = _FakeAsrBackend()
        ..replayGate = replayGate
        ..onReplay = (lang, finish) {
          return const [
            VoiceCommitEvent([VoiceWord(text: 'First', start: 0, end: 0.5)]),
          ];
        }
        ..onPush = (lang, idx) {
          if (lang == 'en') {
            return const [
              VoicePartialEvent(
                open: [VoiceWord(text: 'tail', start: 0.5, end: 0.9)],
                tail: [],
              ),
            ];
          }
          return const [];
        }
        ..onFinish = (_) {
          return const [
            VoiceCommitEvent([VoiceWord(text: 'tail.', start: 0.5, end: 0.9)]),
          ];
        };
      final lid = _FakeLidBackend()
        ..onPredict = (_, _, _) => const VoiceLidVerdict(
          enoughSpeech: true,
          speechSeconds: 1.1,
          top: [VoiceLidCandidate('en', 0.95)],
        );
      final controller = VoiceInputController(
        capture: capture,
        models: _FakeModelStore(),
        asr: asr,
        lid: lid,
        languagePreference: MemoryVoiceLanguagePreference('zh'),
      );
      addTearDown(controller.dispose);

      await controller.start(uiLocaleTag: 'zh-CN');
      // Trigger 1.0s LID -> enters replay and blocks on replayGate.
      capture.emitSamples(16000);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(asr.replayedChunkLengths, [16000]);

      // More speech arrives AFTER snapshot was taken while replay is running.
      capture.emitSamples(4800);
      asr.pushedChunkLengths.clear();

      // User releases Space mid-replay -> finish() moves phase to finalizing
      // and awaits _pendingSwitch.
      final finishFuture = controller.finish();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(controller.isFinalizing, isTrue);

      replayGate.complete();
      final finalText = await finishFuture;

      // Post-snapshot chunk (4800) must have been pushed into the new 'en' session.
      expect(asr.pushedChunkLengths, [4800]);
      expect(finalText, 'First tail.');
    });

    test('LID backs off when enoughSpeech is false and does not save lastLang on failed model download', () async {
      final capture = _FakeCapture();
      var lidCalls = 0;
      final lid = _FakeLidBackend()
        ..onPredict = (samples, minSec, useAll) {
          if (!useAll) lidCalls++;
          return const VoiceLidVerdict(enoughSpeech: false, speechSeconds: 0.1);
        };
      final controller = VoiceInputController(
        capture: capture,
        models: _FakeModelStore(),
        asr: _FakeAsrBackend(),
        lid: lid,
        languagePreference: MemoryVoiceLanguagePreference('en'),
      );
      addTearDown(controller.dispose);

      await controller.start(uiLocaleTag: 'en-US');
      // Emit 50 x 40ms chunks (2.0s total silence = 32,000 samples).
      // Without backoff, LID would fire ~25 times after the 1.0s mark.
      // With 0.75s (12,000-sample) backoff, it fires at 16,000 and 28,000 (2 times).
      for (var i = 0; i < 50; i++) {
        capture.emitSamples(640, rms: 0.001);
        await Future<void>.delayed(Duration.zero);
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(lidCalls, lessThanOrEqualTo(3));
      await controller.cancel();

      // Failed mid-stream language download must NOT dirty saved lastLang.
      final pref = MemoryVoiceLanguagePreference('zh');
      final failCapture = _FakeCapture();
      final failAsr = _FakeAsrBackend();
      final failLid = _FakeLidBackend()
        ..onPredict = (_, _, useAll) => useAll
            ? const VoiceLidVerdict(enoughSpeech: false, speechSeconds: 0)
            : const VoiceLidVerdict(
                enoughSpeech: true,
                speechSeconds: 1.1,
                top: [VoiceLidCandidate('en', 0.95)],
              );
      final failController = VoiceInputController(
        capture: failCapture,
        models: _FakeModelStore(failLanguageDownload: true),
        asr: failAsr,
        lid: failLid,
        languagePreference: pref,
      );
      addTearDown(failController.dispose);

      await failController.start(uiLocaleTag: 'zh-CN');
      failCapture.emitSamples(16000);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(failController.activeLanguage, 'zh');
      expect(failController.languageConfirmed, isFalse);
      expect(pref.readLastLanguage(), 'zh');
    });

    test('IsolateAsrBackend and IsolateLidBackend fail pending futures if worker isolate exits unexpectedly', () async {
      final asrBackend = IsolateAsrBackend(entryPoint: _crashingIsolateEntry);
      addTearDown(asrBackend.dispose);
      await expectLater(
        asrBackend.push(Float32List(640)),
        throwsA(
          isA<AsrException>().having(
            (e) => e.message,
            'message',
            contains('exited unexpectedly'),
          ),
        ),
      );

      final lidBackend = IsolateLidBackend(entryPoint: _crashingIsolateEntry);
      addTearDown(lidBackend.dispose);
      await expectLater(
        lidBackend.predict(audio: Float32List(640), minSpeechSeconds: 1.0),
        throwsA(
          isA<AsrException>().having(
            (e) => e.message,
            'message',
            contains('exited unexpectedly'),
          ),
        ),
      );
    });
  });
}
