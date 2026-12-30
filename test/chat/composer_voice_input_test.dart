import 'dart:async';

import 'package:bao_markdown/bao_markdown.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer.dart';
import 'package:baocode/chat/composer/composer_controller.dart';
import 'package:baocode/chat/composer/composer_embeds.dart';
import 'package:baocode/chat/composer/composer_mock_data.dart';
import 'package:baocode/ide/ide_notifications.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/voice/tinyasr_manifest.dart';
import 'package:baocode/voice/voice_asr_backend.dart';
import 'package:baocode/voice/voice_audio_capture.dart';
import 'package:baocode/voice/voice_input_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestCapture implements VoiceAudioCapture {
  void Function(VoiceAudioChunk)? _onChunk;
  bool active = false;

  @override
  Future<void> start({
    required void Function(VoiceAudioChunk chunk) onChunk,
    required void Function(VoiceCaptureException error) onError,
  }) async {
    active = true;
    _onChunk = onChunk;
  }

  void emitAudio({double rms = 0.3}) {
    _onChunk?.call(VoiceAudioChunk(pcm: Float32List(640), rms: rms));
  }

  @override
  Future<void> stop() async {
    active = false;
    _onChunk = null;
  }

  @override
  void dispose() {}
}

class _TestModels implements VoiceModelStore {
  _TestModels({this.downloadGate, this.failAfterGate = false});

  final Completer<void>? downloadGate;
  final bool failAfterGate;
  int ensureCoreCalls = 0;

  static TinyAsrManifest _manifest() => TinyAsrManifest(
    schemaVersion: 1,
    version: '8bdecc4d2bdd',
    upstreamCommit: '8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0',
    baseUrl: 'https://dl.baocode.dev/models/tinyasr/8bdecc4d2bdd/',
    tinylid: const TinyAsrArtifact(
      file: 'tinylid.bin.gz',
      unpackedFile: 'tinylid.bin',
      size: 10,
      unpackedSize: 20,
      sha256:
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    ),
    vad: const TinyAsrArtifact(
      file: 'silero_vad.onnx.gz',
      unpackedFile: 'silero_vad.onnx',
      size: 10,
      unpackedSize: 20,
      sha256:
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    ),
    paragraph: const TinyAsrArtifact(
      file: 'tinypar.tpar.gz',
      unpackedFile: 'tinypar.tpar',
      size: 10,
      unpackedSize: 20,
      sha256:
          'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
    ),
    models: const [
      TinyAsrArtifact(
        file: 'zh.tzf.gz',
        unpackedFile: 'zh.tzf',
        size: 37 * 1024 * 1024,
        unpackedSize: 40 * 1024 * 1024,
        sha256:
            'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd',
        langs: ['zh-Hans'],
      ),
      TinyAsrArtifact(
        file: 'en-ru-uk.tzf.gz',
        unpackedFile: 'en-ru-uk.tzf',
        size: 33 * 1024 * 1024,
        unpackedSize: 36 * 1024 * 1024,
        sha256:
            'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee',
        langs: ['en', 'ru', 'uk'],
      ),
    ],
    languageMap: const {'zh': 'zh.tzf.gz', 'en': 'en-ru-uk.tzf.gz'},
    codeAliases: const {},
    lidThresholds: const [(1.0, 0.85)],
    lidMoveThreshold: 0.4,
  );

  @override
  Future<TinyAsrReadyFiles> ensureCoreAndLanguage({
    String? savedLanguage,
    String? uiLocaleTag,
    VoiceDownloadCancelToken? cancel,
    void Function(VoiceDownloadProgress progress)? onProgress,
  }) async {
    ensureCoreCalls++;
    if (downloadGate != null) {
      onProgress?.call(
        const VoiceDownloadProgress(
          fileName: 'zh.tzf.gz',
          displayName: '中文',
          receivedBytes: 12 * 1024 * 1024,
          totalBytes: 37 * 1024 * 1024,
        ),
      );
      await downloadGate!.future;
      if (cancel?.isCancelled ?? false) {
        throw const VoiceModelException('Download cancelled', cancelled: true);
      }
      if (failAfterGate) {
        throw const VoiceModelException('Network error');
      }
    }
    final m = _manifest();
    final lang = uiLocaleTag?.startsWith('zh') == true ? 'zh' : 'en';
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
    final art = _manifest().modelForLanguage(langCode);
    if (art == null) return null;
    return (path: '/fake/${art.unpackedFile}', artifact: art);
  }
}

class _TestAsr implements VoiceAsrBackend {
  List<VoiceAsrEvent> pushEvents = const [];
  List<VoiceAsrEvent> finishEvents = const [];

  @override
  Future<List<String>> loadModel({
    required String modelKey,
    required String asrPath,
    required String vadPath,
    String? paraPath,
  }) async => const ['zh-Hans', 'en'];

  @override
  Future<String> startSession({
    required String modelKey,
    required String language,
    int beam = 4,
  }) async => language;

  @override
  Future<List<VoiceAsrEvent>> push(Float32List pcm) async => pushEvents;

  @override
  Future<List<VoiceAsrEvent>> replay({
    required String modelKey,
    required String language,
    required List<Float32List> chunks,
    int beam = 4,
    bool finish = false,
  }) async => finish ? finishEvents : pushEvents;

  @override
  Future<List<VoiceAsrEvent>> finish() async => finishEvents;

  @override
  Future<void> discard() async {}

  @override
  Future<void> dispose() async {}
}

class _TestLid implements VoiceLidBackend {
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

void main() {
  Future<({ComposerController controller, FocusNode otherFocus})> pumpComposer(
    WidgetTester tester, {
    required VoiceInputController voice,
    ChatSession? session,
    Locale locale = const Locale('en'),
    IdeNotifications? notifications,
  }) async {
    final activeSession = session ?? ChatSession(historyCount: 0);
    if (session == null) addTearDown(activeSession.dispose);
    final otherFocus = FocusNode();
    addTearDown(otherFocus.dispose);

    final composer = ComposerVocabulary(
      commands: const [
        Suggestion(
          kind: SuggestionKind.command,
          label: 'clear',
          detail: 'Clear conversation',
        ),
      ],
      child: ChatComposer(
        session: activeSession,
        draft: activeSession.draft,
        voiceController: voice,
        voiceHoldDuration: const Duration(milliseconds: 380),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        theme: buildAppTheme(),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Column(
            children: [
              Focus(focusNode: otherFocus, child: const SizedBox(height: 10)),
              notifications == null
                  ? composer
                  : IdeNotificationsScope(
                      notifications: notifications,
                      child: composer,
                    ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    final controller =
        tester.widget<MarkdownEditor>(find.byType(MarkdownEditor)).controller
            as ComposerController;
    return (controller: controller, otherFocus: otherFocus);
  }

  /// Simulates OS Space key press + text insertion (as desktop text input does).
  Future<void> pressSpaceWithInsertion(
    WidgetTester tester,
    ComposerController controller,
  ) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    final sel = controller.selection;
    final start = sel.isValid ? sel.start : controller.length;
    final end = sel.isValid ? sel.end : start;
    controller.replace(
      start,
      end,
      ' ',
      selection: TextSelection.collapsed(offset: start + 1),
    );
    await tester.pump();
  }

  testWidgets(
    'idle state renders zero voice chrome; short Space tap inserts immediately without starting voice',
    (tester) async {
      final capture = _TestCapture();
      final voice = VoiceInputController(
        capture: capture,
        models: _TestModels(),
        asr: _TestAsr(),
        lid: _TestLid(),
        languagePreference: MemoryVoiceLanguagePreference('en'),
      );
      addTearDown(voice.dispose);

      final (:controller, otherFocus: _) = await pumpComposer(
        tester,
        voice: voice,
      );

      // Zero idle voice UI clutter.
      expect(find.byKey(const Key('voice-status-strip')), findsNothing);

      controller.replace(
        0,
        0,
        'hello',
        selection: const TextSelection.collapsed(offset: 5),
      );
      await tester.pump();

      // Short tap: space inserted immediately with zero latency, released at 120ms.
      await pressSpaceWithInsertion(tester, controller);
      expect(controller.text, 'hello ');
      await tester.pump(const Duration(milliseconds: 120));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      await tester.pump(const Duration(milliseconds: 400));

      expect(controller.text, 'hello ');
      expect(voice.isIdle, isTrue);
      expect(capture.active, isFalse);
      expect(find.byKey(const Key('voice-status-strip')), findsNothing);
    },
  );

  testWidgets(
    'long-press Space withdraws trigger space, streams normal open + muted tail, and finalizes on Space release',
    (tester) async {
      final capture = _TestCapture();
      final asr = _TestAsr()
        ..pushEvents = const [
          VoicePartialEvent(
            open: [VoiceWord(text: 'Fix', start: 0, end: 0.2)],
            tail: [VoiceWord(text: 'bug', start: 0.2, end: 0.4)],
          ),
        ]
        ..finishEvents = const [
          VoiceCommitEvent([
            VoiceWord(text: 'Fix', start: 0, end: 0.2),
            VoiceWord(text: 'the', start: 0.2, end: 0.3),
            VoiceWord(text: 'bug.', start: 0.3, end: 0.5),
          ]),
        ];
      final voice = VoiceInputController(
        capture: capture,
        models: _TestModels(),
        asr: asr,
        lid: _TestLid(),
        languagePreference: MemoryVoiceLanguagePreference('en'),
      );
      addTearDown(voice.dispose);

      final (:controller, otherFocus: _) = await pumpComposer(
        tester,
        voice: voice,
      );
      controller.replace(
        0,
        0,
        'Please ',
        selection: const TextSelection.collapsed(offset: 7),
      );
      await tester.pump();

      // Hold Space past 380ms threshold.
      await pressSpaceWithInsertion(tester, controller);
      expect(controller.text, 'Please  ');
      await tester.pump(const Duration(milliseconds: 200));
      // OS key repeat before threshold must be intercepted (no duplicate spaces).
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
      await tester.pump(const Duration(milliseconds: 220));

      // Trigger space withdrawn cleanly; voice is actively listening; compact strip visible.
      expect(voice.isListening, isTrue);
      expect(controller.text, 'Please ');
      expect(find.byKey(const Key('voice-status-strip')), findsOneWidget);

      // Stream audio chunk -> open rendered normal, tail rendered muted.
      capture.emitAudio(rms: 0.4);
      await tester.pump();
      await tester.pump();

      expect(controller.text, 'Please Fix bug');
      expect(controller.mutedRange, const TextRange(start: 10, end: 14));

      // Release Space -> second-pass finalizes text and clears mutedRange & strip.
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      await tester.pump();
      await tester.pump();

      expect(controller.text, 'Please Fix the bug.');
      expect(controller.mutedRange, isNull);
      expect(voice.isIdle, isTrue);
      expect(find.byKey(const Key('voice-status-strip')), findsNothing);

      // Single Undo takes back the whole dictated insertion cleanly.
      controller.undo();
      await tester.pump();
      expect(controller.text, 'Please ');
    },
  );

  testWidgets('Esc cancels voice input and restores exact pre-hold text', (
    tester,
  ) async {
    final capture = _TestCapture();
    final asr = _TestAsr()
      ..pushEvents = const [
        VoicePartialEvent(
          open: [VoiceWord(text: 'temporary', start: 0, end: 0.3)],
          tail: [VoiceWord(text: 'words', start: 0.3, end: 0.5)],
        ),
      ];
    final voice = VoiceInputController(
      capture: capture,
      models: _TestModels(),
      asr: asr,
      lid: _TestLid(),
      languagePreference: MemoryVoiceLanguagePreference('en'),
    );
    addTearDown(voice.dispose);

    final (:controller, otherFocus: _) = await pumpComposer(
      tester,
      voice: voice,
    );
    controller.replace(
      0,
      0,
      'keep me',
      selection: const TextSelection.collapsed(offset: 7),
    );
    await tester.pump();

    await pressSpaceWithInsertion(tester, controller);
    await tester.pump(const Duration(milliseconds: 420));
    capture.emitAudio();
    await tester.pump();
    await tester.pump();
    expect(controller.text, 'keep metemporary words');

    // Press Esc -> cancels and restores exact pre-hold text & caret.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.pump();
    await tester.pump();

    expect(controller.text, 'keep me');
    expect(controller.selection, const TextSelection.collapsed(offset: 7));
    expect(controller.mutedRange, isNull);
    expect(voice.isIdle, isTrue);
    expect(find.byKey(const Key('voice-status-strip')), findsNothing);
  });

  testWidgets('losing focus while listening cancels and restores text', (
    tester,
  ) async {
    final capture = _TestCapture();
    final asr = _TestAsr()
      ..pushEvents = const [
        VoicePartialEvent(
          open: [VoiceWord(text: 'draft', start: 0, end: 0.2)],
          tail: [],
        ),
      ];
    final voice = VoiceInputController(
      capture: capture,
      models: _TestModels(),
      asr: asr,
      lid: _TestLid(),
      languagePreference: MemoryVoiceLanguagePreference('en'),
    );
    addTearDown(voice.dispose);

    final (:controller, :otherFocus) = await pumpComposer(tester, voice: voice);
    controller.replace(
      0,
      0,
      'before',
      selection: const TextSelection.collapsed(offset: 6),
    );
    await tester.pump();

    await pressSpaceWithInsertion(tester, controller);
    await tester.pump(const Duration(milliseconds: 420));
    capture.emitAudio();
    await tester.pump();
    await tester.pump();
    expect(controller.text, 'beforedraft');

    otherFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.pump();

    expect(controller.text, 'before');
    expect(voice.isIdle, isTrue);
  });

  testWidgets(
    'does NOT trigger while IME composing, with modifier, or with slash menu open',
    (tester) async {
      final capture = _TestCapture();
      final voice = VoiceInputController(
        capture: capture,
        models: _TestModels(),
        asr: _TestAsr(),
        lid: _TestLid(),
        languagePreference: MemoryVoiceLanguagePreference('en'),
      );
      addTearDown(voice.dispose);

      final (:controller, otherFocus: _) = await pumpComposer(
        tester,
        voice: voice,
      );

      // 1. IME composing active -> must NOT trigger voice input.
      controller.replace(
        0,
        0,
        'ni',
        selection: const TextSelection.collapsed(offset: 2),
        composing: const TextRange(start: 0, end: 2),
      );
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      await tester.pump(const Duration(milliseconds: 450));
      expect(voice.isIdle, isTrue);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      controller.composing = TextRange.empty;
      await tester.pump();

      // 2. Shift + Space -> must NOT trigger voice input.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      await tester.pump(const Duration(milliseconds: 450));
      expect(voice.isIdle, isTrue);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      // 3. Slash command menu open (`/c`) -> must NOT trigger voice input.
      controller.replace(
        0,
        controller.length,
        '/c',
        selection: const TextSelection.collapsed(offset: 2),
      );
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      await tester.pump(const Duration(milliseconds: 450));
      expect(voice.isIdle, isTrue);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      await tester.pump();
    },
  );

  testWidgets(
    'first-time download shows compact progress strip with cancel button',
    (tester) async {
      final gate = Completer<void>();
      final voice = VoiceInputController(
        capture: _TestCapture(),
        models: _TestModels(downloadGate: gate),
        asr: _TestAsr(),
        lid: _TestLid(),
        languagePreference: MemoryVoiceLanguagePreference(),
      );
      addTearDown(voice.dispose);

      final (:controller, otherFocus: _) = await pumpComposer(
        tester,
        voice: voice,
        locale: const Locale('zh'),
      );

      await pressSpaceWithInsertion(tester, controller);
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pump();

      expect(voice.isDownloading, isTrue);
      expect(find.byKey(const Key('voice-status-strip')), findsOneWidget);
      expect(find.textContaining('12.0 / 37.0 MB'), findsOneWidget);
      expect(find.byKey(const Key('voice-download-cancel')), findsOneWidget);

      await tester.tap(find.byKey(const Key('voice-download-cancel')));
      gate.complete();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      await tester.pump();
      await tester.pump();

      expect(voice.isIdle, isTrue);
      expect(find.byKey(const Key('voice-status-strip')), findsNothing);
    },
  );

  testWidgets(
    'typing (including Space) during first-time download is preserved when download finishes or fails and does not restart download',
    (tester) async {
      final gate = Completer<void>();
      final models = _TestModels(downloadGate: gate);
      final voice = VoiceInputController(
        capture: _TestCapture(),
        models: models,
        asr: _TestAsr(),
        lid: _TestLid(),
        languagePreference: MemoryVoiceLanguagePreference(),
      );
      addTearDown(voice.dispose);

      final (:controller, otherFocus: _) = await pumpComposer(
        tester,
        voice: voice,
        locale: const Locale('zh'),
      );
      final composerState = tester.state<ChatComposerState>(
        find.byType(ChatComposer),
      );

      // Start initial model download via long-press Space.
      await pressSpaceWithInsertion(tester, controller);
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pump();
      expect(voice.isDownloading, isTrue);
      expect(models.ensureCoreCalls, 1);
      // Downloading must not block chatComposing.
      expect(composerState.chatComposing, isFalse);

      // Release Space and type normally (including holding Space past 380ms).
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      await tester.pump();
      controller.replace(
        0,
        0,
        'hello',
        selection: const TextSelection.collapsed(offset: 5),
      );
      await pressSpaceWithInsertion(tester, controller);
      await tester.pump(const Duration(milliseconds: 450));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      controller.replace(
        controller.length,
        controller.length,
        'world',
        selection: TextSelection.collapsed(offset: controller.length + 5),
      );
      await tester.pump();

      // Still the same single download (not cancelled & restarted).
      expect(models.ensureCoreCalls, 1);
      expect(controller.text, 'hello world');

      // Download completes while Space is released -> typed text stays intact.
      gate.complete();
      await tester.pump();
      await tester.pump();
      expect(voice.isIdle, isTrue);
      expect(controller.text, 'hello world');

      // Also verify typed text survives when download fails.
      final failGate = Completer<void>();
      final failModels = _TestModels(
        downloadGate: failGate,
        failAfterGate: true,
      );
      final failVoice = VoiceInputController(
        capture: _TestCapture(),
        models: failModels,
        asr: _TestAsr(),
        lid: _TestLid(),
        languagePreference: MemoryVoiceLanguagePreference(),
      );
      addTearDown(failVoice.dispose);

      final (controller: c2, otherFocus: _) = await pumpComposer(
        tester,
        voice: failVoice,
      );
      await pressSpaceWithInsertion(tester, c2);
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pump();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      c2.replace(
        0,
        c2.length,
        'typed during failure',
        selection: const TextSelection.collapsed(offset: 20),
      );
      await tester.pump();

      failGate.complete();
      await tester.pump();
      await tester.pump();
      expect(failVoice.isIdle, isTrue);
      expect(c2.text, 'typed during failure');
    },
  );
}
