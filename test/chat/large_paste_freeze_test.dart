import 'dart:convert';
import 'dart:io';

import 'package:bao_markdown/bao_markdown.dart';
import 'package:baocode/chat/chat_feed.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer.dart';
import 'package:baocode/chat/composer/composer_controller.dart';
import 'package:baocode/chat/composer/composer_draft.dart';
import 'package:baocode/chat/composer/composer_embeds.dart';
import 'package:baocode/chat/composer/composer_files.dart';
import 'package:baocode/chat/composer/composer_polish.dart';
import 'package:baocode/chat/composer/paste_store.dart';
import 'package:baocode/chat/widgets/user_message_bubble.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

String _make20kLines({String prefix = 'line'}) => [
  for (var i = 1; i <= 20000; i++)
    '$prefix $i: SELECT `col_$i` FROM `tbl_$i` [tag_$i](unclosed @"bad',
].join('\n');

void _mockClipboardText(WidgetTester tester, String text) {
  tester.binding.defaultBinaryMessenger
    ..setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': text};
      return null;
    })
    ..setMockMethodCallHandler(const MethodChannel('baocode/window'), (
      call,
    ) async {
      return switch (call.method) {
        'readPasteboardFiles' => const <Object?>[],
        'readPasteboardImages' => const <Object?>[],
        'readPasteboardMarkdown' => null,
        _ => null,
      };
    });
  addTearDown(() {
    tester.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(SystemChannels.platform, null)
      ..setMockMethodCallHandler(const MethodChannel('baocode/window'), null);
  });
}

class _FakeCatalog implements SessionCatalog {
  _FakeCatalog(this.record);
  final SessionRecord record;

  @override
  Future<List<ProjectRecord>> projects() async => [
    ProjectRecord(path: record.cwd, sessions: [record]),
  ];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async =>
      cwd == record.cwd ? [record] : const [];

  @override
  Future<void> delete(String id) async {}
}

class _StaticFeed extends ChangeNotifier implements ChatFeed {
  _StaticFeed(this.items);
  final List<ChatItem> items;

  @override
  int get itemCount => items.length;
  @override
  ChatItem itemAt(int index) => items[index];
  @override
  bool get isStreaming => false;
  @override
  bool get isUnprompted => false;
  @override
  bool get canEditMessages => false;
  @override
  ({int index, ComposerDraft draft})? get editing => null;
  @override
  set editing(({int index, ComposerDraft draft})? value) {}
  @override
  void editMessage(int index, ComposerMessage message, {UserPlace? from}) {}
  @override
  VoidCallback? moveToBackgroundAt(int index) => null;
  @override
  VoidCallback? stopAt(int index) => null;
}

void main() {
  setUp(() {
    final folder = Directory(DataDirectory.current.pastesDir);
    if (folder.existsSync()) folder.deleteSync(recursive: true);
  });

  testWidgets(
    'pasting 20,000 lines offloads immediately to PasteStore and keeps '
    'composer & draft tiny',
    (tester) async {
      final huge = _make20kLines();
      _mockClipboardText(tester, huge);

      final session = ChatSession(historyCount: 0);
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: ChatComposer(session: session, draft: session.draft),
          ),
        ),
      );
      await tester.pump();

      final editor = tester.state<MarkdownEditorState>(
        find.byType(MarkdownEditor),
      );
      await tester.runAsync(() => editor.paste());
      await tester.pump();

      final controller = editor.controller as ComposerController;
      expect(
        controller.text.length,
        lessThan(400),
        reason: 'composer text must store a file pointer, not 20k lines inline',
      );
      expect(
        session.draft.content!.length,
        lessThan(400),
        reason: 'draft must stay tiny so drafts.json never bloats',
      );

      final embeds = controller.embeds.toList();
      expect(embeds, hasLength(1));
      expect(embeds.single.embed.type, ComposerPastedTextEmbed.type);
      final pasted = ComposerPastedTextEmbed.decode(embeds.single.embed.data);
      expect(pasted.text, isEmpty);
      expect(pasted.file, isNotNull);
      expect(pasted.extraLines, 19999);
      expect(find.byType(ComposerPastedTextChip), findsOneWidget);

      final stored = await tester.runAsync(() => PasteStore.read(pasted.file!));
      expect(stored, huge);

      // Remote sends can still inline the full content when needed.
      final msg = '${pasted.reference}${codeAppendix([pasted])}';
      final inlined = PasteStore.inline(msg);
      expect(inlined, contains('line 20000:'));
      expect(PasteStore.offload(inlined), msg);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'raw paste (Shift+Cmd+V) of 20,000 lines still collapses and offloads '
    'instead of dumping 20,000 raw lines into the composer',
    (tester) async {
      final huge = _make20kLines();
      _mockClipboardText(tester, huge);

      final session = ChatSession(historyCount: 0);
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: ChatComposer(session: session, draft: session.draft),
          ),
        ),
      );
      await tester.pump();

      await tester.runAsync(() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await Future<void>.delayed(const Duration(milliseconds: 250));
      });
      await tester.pump();

      final controller =
          tester
                  .state<MarkdownEditorState>(find.byType(MarkdownEditor))
                  .controller
              as ComposerController;
      expect(controller.text.length, lessThan(400));
      final embeds = controller.embeds.toList();
      expect(embeds, hasLength(1));
      final pasted = ComposerPastedTextEmbed.decode(embeds.single.embed.data);
      expect(pasted.file, isNotNull);
      expect(pasted.extraLines, 19999);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'direct raw insertion (e.g. IME/OS paste fallback) of 20,000 lines is '
    'automatically collapsed and offloaded in ChatComposer',
    (tester) async {
      final huge = _make20kLines();
      final session = ChatSession(historyCount: 0);
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: ChatComposer(session: session, draft: session.draft),
          ),
        ),
      );
      await tester.pump();

      final controller =
          tester
                  .state<MarkdownEditorState>(find.byType(MarkdownEditor))
                  .controller
              as ComposerController;
      controller.replace(0, 0, huge);
      await tester.pump();

      expect(controller.text.length, lessThan(400));
      expect(session.draft.content!.length, lessThan(400));
      final embeds = controller.embeds.toList();
      expect(embeds, hasLength(1));
      final pasted = ComposerPastedTextEmbed.decode(embeds.single.embed.data);
      expect(pasted.file, isNotNull);
      expect(pasted.extraLines, 19999);
      expect(await tester.runAsync(() => PasteStore.read(pasted.file!)), huge);
    },
  );

  testWidgets(
    'reopening with an oversized legacy draft in drafts.json automatically '
    'heals and offloads it without losing content',
    (tester) async {
      final huge = _make20kLines();
      final tempDir = Directory.systemTemp.createTempSync(
        'baocode_draft_heal_',
      );
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final draftPath = p.join(tempDir.path, 'drafts.json');
      final record = SessionRecord(
        id: 'stuck-session',
        cwd: tempDir.path,
        title: 'Stuck draft',
        updatedAt: DateTime(2026, 12, 25),
      );

      // Write both a legacy inline PastedText atom and a huge raw draft
      // directly to drafts.json as if left behind before a force-quit.
      final legacyAtom = ComposerPastedTextEmbed.of(
        PastedText(number: 1, text: huge),
      ).atom;
      File(draftPath).writeAsStringSync(
        jsonEncode({
          record.id: {
            'text': '$legacyAtom ',
            'base': legacyAtom.length + 1,
            'extent': legacyAtom.length + 1,
            'images': const <Object?>[],
          },
          'new:${tempDir.path}': {
            'text': huge,
            'base': huge.length,
            'extent': huge.length,
            'images': const <Object?>[],
          },
        }),
      );

      late final KernelDescriptor kernel;
      kernel = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        catalog: _FakeCatalog(record),
        create: (context) => ClaudeCodeKernel(
          kernel,
          context,
          start: MockClaudeCodeTransport.start,
          readHistory: (_) async => const [],
        ),
      );

      final store = PreferenceStore.file(draftPath, true);
      final workspace = Workspace(kernels: [kernel], drafts: store);
      addTearDown(workspace.dispose);
      await tester.runAsync(workspace.load);

      final keptThread = workspace.threads.firstWhere((t) => t.id == record.id);
      final healedDraft = keptThread.session.draft;
      expect(healedDraft.content, isNotNull);
      expect(healedDraft.content!.length, lessThan(400));
      final embeds = composerEmbedsIn(healedDraft.content!).toList();
      expect(embeds, hasLength(1));
      final pasted = ComposerPastedTextEmbed.decode(embeds.single.embed.data);
      expect(pasted.file, isNotNull);
      expect(pasted.extraLines, 19999);
      expect(await tester.runAsync(() => PasteStore.read(pasted.file!)), huge);

      // Creating a new thread picks up and heals the raw 20k-line draft too.
      final newThread = workspace.create(project: keptThread.project);
      final newDraft = newThread.session.draft;
      expect(newDraft.content, isNotNull);
      expect(newDraft.content!.length, lessThan(400));
      final newEmbed = composerEmbedsIn(newDraft.content!).single.embed;
      final newPasted = ComposerPastedTextEmbed.decode(newEmbed.data);
      expect(newPasted.file, isNotNull);
      expect(
        await tester.runAsync(() => PasteStore.read(newPasted.file!)),
        huge,
      );

      // Background isolate write persists the shrunk drafts.json back to disk.
      await tester.runAsync(() async {
        for (var i = 0; i < 40; i++) {
          if (File(draftPath).lengthSync() < 4096) break;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      expect(File(draftPath).lengthSync(), lessThan(4096));
    },
  );

  testWidgets(
    'UserMessageBubble, UserMessagePreview, UserMessageViewer, ChatHistoryView '
    'minimap and plainUserMessagePreview handle 20,000 raw lines fast',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final huge = _make20kLines();

      final sw = Stopwatch()..start();
      final preview = plainUserMessagePreview(huge);
      expect(preview, isNotNull);
      expect(preview, startsWith('line 1:'));
      expect(sw.elapsedMilliseconds, lessThan(500));

      sw.reset();
      expect(composerHasPolishWords(huge), isTrue);
      expect(sw.elapsedMilliseconds, lessThan(100));

      sw.reset();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: Column(
              children: [
                UserMessageBubble(text: huge),
                UserMessagePreview(text: huge),
                Expanded(
                  child: UserMessageViewer(text: huge, onClose: () {}),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(sw.elapsedMilliseconds, lessThan(2000));
      expect(
        find.descendant(
          of: find.byType(UserMessageViewer),
          matching: find.byType(ListView),
        ),
        findsOneWidget,
      );

      // ChatHistoryView (including ChatMinimap) stays fast on 20k raw lines.
      final feed = _StaticFeed([
        UserMessageItem(text: huge),
        const AssistantTextItem('Done.'),
      ]);
      addTearDown(feed.dispose);
      sw.reset();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(body: ChatHistoryView(feed: feed)),
        ),
      );
      await tester.pump();
      expect(sw.elapsedMilliseconds, lessThan(2000));
    },
  );

  testWidgets(
    'SwarmWorkerComposer offloads a 20,000-line paste instead of laying it '
    'all out inside TextField',
    (tester) async {
      final huge = _make20kLines();
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: SwarmWorkerComposer(
              workerName: 'worker-1',
              canSend: true,
              controller: controller,
              onSend: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.enterText(find.byType(TextField), huge);
      await tester.pump();

      expect(controller.text.length, lessThan(400));
      expect(controller.text, contains('saved in full to `'));
    },
  );
}
