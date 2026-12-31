import 'dart:io';

import 'package:bao_markdown/bao_markdown.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer.dart';
import 'package:baocode/chat/composer/composer_controller.dart';
import 'package:baocode/chat/review/change_review.dart';
import 'package:baocode/chat/review/review_store_io.dart';
import 'package:baocode/chat/rewind_files_setting.dart';
import 'package:baocode/chat/user_message_style.dart';
import 'package:baocode/chat/widgets/code_citation.dart'
    show MarkdownSnapshotScope;
import 'package:baocode/chat/widgets/inline_code.dart';
import 'package:baocode/chat/widgets/own_selection.dart';
import 'package:baocode/chat/widgets/user_message_bubble.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/theme_surface_style.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../kernel_test.dart' show FakeCli;

class _RewindKernel
    with KernelEventSource
    implements AgentKernel, RewindsConversation, AcceptsImages {
  @override
  late KernelDescriptor descriptor;

  final List<String> log = [];
  final List<KernelTurn> sent = [];
  final List<Map<String, Object?>> rewindRequests = [];
  bool rewinds = true;
  String? active;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => 'fake-session';

  @override
  Future<void> get stopped => Future.value();

  @override
  void send(KernelTurn turn) {
    sent.add(turn);
    active = turn.id;
    emit(TurnStarted(nextSeq, turn.id));
    emit(
      ItemUpserted(
        nextSeq,
        turn.id,
        UserMessageItem(text: turn.text, images: turn.images),
      ),
    );
  }

  void endTurn() {
    final id = active;
    if (id == null) return;
    active = null;
    emit(TurnEnded(nextSeq, id));
  }

  void reply(String id, String text) =>
      emit(ItemUpserted(nextSeq, id, AssistantTextItem(text)));

  @override
  void cancel() {
    log.add('cancel');
    if (active case final id?) {
      active = null;
      emit(TurnEnded(nextSeq, id, interrupted: true));
    }
  }

  @override
  Future<bool> rewind({
    required String itemId,
    required int index,
    required int turns,
    String? lastSeen,
  }) async {
    log.add('rewind');
    rewindRequests.add({
      'itemId': itemId,
      'index': index,
      'turns': turns,
      'lastSeen': lastSeen,
    });
    if (!rewinds) return false;
    emit(Rewound(nextSeq, itemId: itemId, index: index));
    return true;
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release({bool force = false}) {}

  @override
  void dispose() => closeEvents();
}

class _PlainKernel with KernelEventSource implements AgentKernel {
  @override
  late KernelDescriptor descriptor;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => 'plain-session';

  @override
  Future<void> get stopped => Future.value();

  @override
  void send(KernelTurn turn) {
    emit(TurnStarted(nextSeq, turn.id));
    emit(ItemUpserted(nextSeq, turn.id, UserMessageItem(text: turn.text)));
    emit(TurnEnded(nextSeq, turn.id));
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release({bool force = false}) {}

  @override
  void dispose() => closeEvents();
}

({KernelDescriptor descriptor, _RewindKernel kernel}) _rewindKernel() {
  final kernel = _RewindKernel();
  final descriptor = KernelDescriptor(
    id: 'rewind-fake',
    label: 'Rewind Fake',
    icon: Icons.auto_awesome_rounded,
    description: '',
    create: (_) => kernel,
  );
  kernel.descriptor = descriptor;
  return (descriptor: descriptor, kernel: kernel);
}

class _DynamicRewindKernel extends _RewindKernel
    implements DynamicCapabilities, QueuesMessages {
  Set<KernelCapability> caps = const {};
  final List<KernelTurn> queuedTurns = [];

  @override
  Set<KernelCapability> get capabilities => caps;

  @override
  void send(KernelTurn turn) {
    if (active != null && !turn.now) {
      queuedTurns.add(turn);
      emit(
        ItemUpserted(
          nextSeq,
          turn.id,
          UserMessageItem(text: turn.text, images: turn.images, queued: true),
        ),
      );
      return;
    }
    super.send(turn);
  }

  @override
  bool get holdsQueuedOnError => false;

  @override
  Future<bool> cancelQueued(String id) async => false;

  @override
  void sendQueuedNow(String id) {}

  @override
  void moveQueued(String id, int index) {}
}

({KernelDescriptor descriptor, _DynamicRewindKernel kernel})
_dynamicRewindKernel({
  Set<KernelCapability> capabilities = const {KernelCapability.rewind},
}) {
  final kernel = _DynamicRewindKernel()..caps = capabilities;
  final descriptor = KernelDescriptor(
    id: 'dynamic-rewind-fake',
    label: 'Dynamic Rewind Fake',
    icon: Icons.auto_awesome_rounded,
    description: '',
    create: (_) => kernel,
  );
  kernel.descriptor = descriptor;
  return (descriptor: descriptor, kernel: kernel);
}

({KernelDescriptor descriptor, _PlainKernel kernel}) _plainKernel() {
  final kernel = _PlainKernel();
  final descriptor = KernelDescriptor(
    id: 'plain-fake',
    label: 'Plain Fake',
    icon: Icons.auto_awesome_rounded,
    description: '',
    create: (_) => kernel,
  );
  kernel.descriptor = descriptor;
  return (descriptor: descriptor, kernel: kernel);
}

Finder _bubble(String text) => find.byWidgetPredicate(
  (widget) => widget is UserMessageBubble && widget.text == text,
);

Finder _rewindButton() => find.byWidgetPredicate(
  (widget) => widget is IdeHover && widget.message == 'Rewind to here',
);

/// The rewind button of a bubble while it is shown (mounted only on hover).
Finder _visibleRewind() => _rewindButton();

/// Hovers the bubble showing [text], so its rewind button shows.
Future<TestGesture> _hoverBubble(WidgetTester tester, String text) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await gesture.addPointer(location: Offset.zero);
  addTearDown(gesture.removePointer);
  await gesture.moveTo(tester.getCenter(_bubble(text).first));
  await tester.pumpAndSettle();
  return gesture;
}

Finder _composerEditor() => find.descendant(
  of: find.byType(ChatComposer),
  matching: find.byType(MarkdownEditor),
);

String _composerText(WidgetTester tester) {
  final editor = tester.widget<MarkdownEditor>(_composerEditor());
  return (editor.controller as ComposerController).text;
}

List<String> _said(ChatSession session) => [
  for (var i = 0; i < session.itemCount; i++)
    if (session.itemAt(i) case UserMessageItem(:final text)) text,
];

Future<({ChatSession session, FakeCli cli})> _pumpChat(
  WidgetTester tester, {
  bool rewinds = true,
}) async {
  tester.view.physicalSize = const Size(1000, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final cli = FakeCli(
    answers: {
      'rewind_conversation': {'rewound': rewinds},
    },
  );
  late final KernelDescriptor descriptor;
  descriptor = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.auto_awesome_rounded,
    description: '',
    create: (context) =>
        ClaudeCodeKernel(descriptor, context, start: (_) async => cli),
  );
  final session = ChatSession(
    kernel: descriptor,
    kernels: [descriptor],
    historyCount: 0,
  );
  addTearDown(session.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      home: ChatScreen(session: session, embedded: true),
    ),
  );
  await tester.pump();
  return (session: session, cli: cli);
}

void main() {
  setUp(() {
    RewindFilesSetting.current = () => RewindFilesSetting.ask;
    RewindFilesSetting.write = null;
  });

  group('ChatSession.rewindToMessage', () {
    test(
      'truncates the message and after, returns it, sends nothing',
      () async {
        final (:descriptor, :kernel) = _rewindKernel();
        final session = ChatSession(
          kernel: descriptor,
          kernels: [descriptor],
          historyCount: 0,
        );
        addTearDown(session.dispose);
        session.send(const ComposerMessage(text: 'first'));
        kernel.endTurn();
        session.send(const ComposerMessage(text: 'second'));
        kernel.endTurn();
        expect(_said(session), ['first', 'second']);
        final sentBefore = kernel.sent.length;

        final message = await session.rewindToMessage(0);

        expect(message?.text, 'first');
        expect(kernel.sent.length, sentBefore);
        expect(session.itemCount, 0);
        expect(session.isStreaming, isFalse);
        expect(kernel.rewindRequests.single, {
          'itemId': kernel.sent.first.id,
          'index': 0,
          'turns': 2,
          'lastSeen': kernel.sent.last.id,
        });
      },
    );

    test('returns the images of the message', () async {
      final (:descriptor, :kernel) = _rewindKernel();
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);
      final image = ImageAttachment(
        bytes: Uint8List.fromList([1, 2, 3]),
        mediaType: 'image/png',
      );
      session.send(ComposerMessage(text: 'pic', images: [image]));
      kernel.endTurn();

      final message = await session.rewindToMessage(0);

      expect(message?.text, 'pic');
      expect(message?.images, [image]);
    });

    test('stops the turn under way before rewinding', () async {
      final (:descriptor, :kernel) = _rewindKernel();
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);
      session.send(const ComposerMessage(text: 'running'));
      expect(session.isStreaming, isTrue);

      final message = await session.rewindToMessage(0);

      expect(message?.text, 'running');
      expect(kernel.log, ['cancel', 'rewind']);
      expect(session.isStreaming, isFalse);
      expect(session.itemCount, 0);
    });

    test('a refused rewind returns null and leaves the conversation', () async {
      final (:descriptor, :kernel) = _rewindKernel();
      kernel.rewinds = false;
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);
      session.send(const ComposerMessage(text: 'first'));
      kernel.endTurn();
      session.send(const ComposerMessage(text: 'second'));
      kernel.endTurn();

      final message = await session.rewindToMessage(0);

      expect(message, isNull);
      expect(_said(session), ['first', 'second']);
      expect(kernel.sent.length, 2);
    });

    test('returns null where there is no user message to rewind to', () async {
      final (:descriptor, :kernel) = _rewindKernel();
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);
      session.send(const ComposerMessage(text: 'first'));
      kernel.endTurn();
      kernel.reply('a1', 'answer');

      expect(await session.rewindToMessage(1), isNull);
      expect(await session.rewindToMessage(-1), isNull);
      expect(await session.rewindToMessage(99), isNull);
      expect(kernel.rewindRequests, isEmpty);
    });

    test('returns null when the kernel cannot rewind', () async {
      final (:descriptor, :kernel) = _plainKernel();
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);
      session.send(const ComposerMessage(text: 'first'));
      expect(session.canEditMessages, isFalse);

      expect(await session.rewindToMessage(0), isNull);
      expect(_said(session), ['first']);
    });

    test(
      'respects DynamicCapabilities.capabilities for KernelCapability.rewind',
      () async {
        final (:descriptor, :kernel) = _dynamicRewindKernel(
          capabilities: const {},
        );
        final session = ChatSession(
          kernel: descriptor,
          kernels: [descriptor],
          historyCount: 0,
        );
        addTearDown(session.dispose);
        session.send(const ComposerMessage(text: 'first'));
        kernel.endTurn();

        expect(session.canEditMessages, isFalse);
        expect(await session.rewindToMessage(0), isNull);
        expect(kernel.log, isEmpty);
        expect(_said(session), ['first']);

        kernel.caps = const {KernelCapability.rewind};
        expect(session.canEditMessages, isTrue);
        final rewound = await session.rewindToMessage(0);
        expect(rewound?.text, 'first');
        expect(session.itemCount, 0);
      },
    );

    test(
      'rejects queued user messages without stopping the running turn',
      () async {
        final (:descriptor, :kernel) = _dynamicRewindKernel(
          capabilities: const {KernelCapability.rewind},
        );
        final session = ChatSession(
          kernel: descriptor,
          kernels: [descriptor],
          kernelContext: KernelContext(
            workspace: () =>
                const KernelWorkspace(folders: [], queuedInPlace: true),
          ),
          historyCount: 0,
        );
        addTearDown(session.dispose);
        session.send(const ComposerMessage(text: 'running turn'));
        session.send(const ComposerMessage(text: 'queued follow-up'));
        final queuedIndex = [
          for (var i = 0; i < session.itemCount; i++)
            if (session.itemAt(i) case UserMessageItem(queued: true)) i,
        ].single;

        expect(await session.rewindToMessage(queuedIndex), isNull);
        expect(kernel.log, isEmpty);
        expect(kernel.rewindRequests, isEmpty);
        expect(session.isStreaming, isTrue);
        expect(_said(session), ['running turn', 'queued follow-up']);
      },
    );

    group('files', () {
      late Directory temp;
      late String root;
      late String checkpoints;

      String file(String name) => p.join(root, name);
      String read(String name) => File(file(name)).readAsStringSync();

      setUp(() {
        temp = Directory.systemTemp.createTempSync('baocode-rewind-msg-');
        root = p.join(temp.path, 'project');
        checkpoints = p.join(temp.path, 'checkpoints');
        Directory(root).createSync();
        File(file('a.txt')).writeAsStringSync('one\n');
      });

      tearDown(() => temp.deleteSync(recursive: true));

      Future<(ChatSession, ChangeReview, _RewindKernel, String)> open() async {
        final (:descriptor, :kernel) = _rewindKernel();
        final session = ChatSession(
          kernel: descriptor,
          kernels: [descriptor],
          kernelContext: KernelContext(cwd: root),
          historyCount: 0,
          openReview: (root, {session}) async =>
              ChangeReview(BlobReviewStore.open(checkpoints), root: root),
        );
        addTearDown(session.dispose);
        final review = (await session.ensureReview())!;
        session.send(const ComposerMessage(text: 'first'));
        kernel.endTurn();
        final turnId = kernel.sent.first.id;
        await review.before(file('a.txt'), turn: turnId);
        File(file('a.txt')).writeAsStringSync('changed\n');
        await review.after(file('a.txt'), turn: turnId);
        expect(await session.rewindPlanAt(0), isNotEmpty);
        return (session, review, kernel, turnId);
      }

      test('rewindFiles: true puts the changed files back', () async {
        final (session, _, _, _) = await open();

        final message = await session.rewindToMessage(0, rewindFiles: true);

        expect(message?.text, 'first');
        expect(read('a.txt'), 'one\n');
        expect(session.itemCount, 0);
      });

      test(
        'rewindFiles: false keeps the files and forgets the turns',
        () async {
          final (session, review, _, turnId) = await open();

          final message = await session.rewindToMessage(0);

          expect(message?.text, 'first');
          expect(read('a.txt'), 'changed\n');
          expect(review.changedIn({turnId}), isFalse);
          expect(await review.planRewind({turnId}), isEmpty);
        },
      );
    });
  });

  group('rewind to here in the chat', () {
    testWidgets('hover shows rewind, confirms, rewinds without sending, and '
        'fills the composer', (tester) async {
      final (:session, :cli) = await _pumpChat(tester);
      await _sendTwoTurns(tester, session, cli);
      expect(_said(session), ['first prompt', 'second prompt']);
      final sentBefore = cli.users.length;
      expect(_visibleRewind(), findsNothing);

      final gesture = await _hoverBubble(tester, 'first prompt');
      expect(_visibleRewind(), findsOneWidget);

      await tester.tap(_visibleRewind());
      await tester.pumpAndSettle();
      expect(find.text('Rewind to this message?'), findsOneWidget);
      // The click went to the button, not the bubble's edit gesture.
      expect(find.byType(ChatComposer), findsOneWidget);

      await tester.tap(find.text('Rewind to here'));
      await tester.pumpAndSettle();

      expect(_said(session), isEmpty);
      expect(cli.users.length, sentBefore);
      expect(_composerText(tester), contains('first prompt'));
      expect(find.text('Rewind to this message?'), findsNothing);
      await gesture.moveTo(Offset.zero);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('cancelling the confirmation changes nothing', (tester) async {
      final (:session, :cli) = await _pumpChat(tester);
      await _sendTwoTurns(tester, session, cli);
      final sentBefore = cli.users.length;

      await _hoverBubble(tester, 'first prompt');
      await tester.tap(_visibleRewind());
      await tester.pumpAndSettle();
      expect(find.text('Rewind to this message?'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(_said(session), ['first prompt', 'second prompt']);
      expect(cli.users.length, sentBefore);
      expect(_composerText(tester), isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('right-clicking the message offers rewind to here', (
      tester,
    ) async {
      final (:session, :cli) = await _pumpChat(tester);
      await _sendTwoTurns(tester, session, cli);
      final sentBefore = cli.users.length;

      await tester.tap(
        _bubble('first prompt').first,
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(find.text('Rewind to here'), findsOneWidget);

      await tester.tap(find.text('Rewind to here'));
      await tester.pumpAndSettle();
      expect(find.text('Rewind to this message?'), findsOneWidget);

      await tester.tap(find.text('Rewind to here'));
      await tester.pumpAndSettle();

      expect(_said(session), isEmpty);
      expect(cli.users.length, sentBefore);
      expect(_composerText(tester), contains('first prompt'));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the rewind entry does not move the bubble', (tester) async {
      final (:session, :cli) = await _pumpChat(tester);
      await _sendTwoTurns(tester, session, cli);
      final placed = tester.getRect(_bubble('first prompt').first);

      final gesture = await _hoverBubble(tester, 'first prompt');
      expect(_visibleRewind(), findsOneWidget);
      expect(tester.getRect(_bubble('first prompt').first), placed);
      await gesture.moveTo(Offset.zero);
      await tester.pumpAndSettle();

      // The same conversation where the kernel cannot rewind: same place.
      final (:descriptor, :kernel) = _plainKernel();
      final plain = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(plain.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: ChatScreen(session: plain, embedded: true),
        ),
      );
      await tester.pump();
      plain.send(const ComposerMessage(text: 'first prompt'));
      await tester.pumpAndSettle();
      expect(tester.getRect(_bubble('first prompt').first), placed);
      expect(_rewindButton(), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('short bubble in bubble style floats circular rewind on right '
        'rim without moving the bubble', (tester) async {
      final previous = UserMessageStyle.current.value;
      UserMessageStyle.current.value = UserMessageStyle.bubble;
      addTearDown(() => UserMessageStyle.current.value = previous);

      final (:session, :cli) = await _pumpChat(tester);
      session.send(const ComposerMessage(text: 'ok'));
      await tester.pump(const Duration(milliseconds: 50));
      cli.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'duration_ms': 10,
      });
      await tester.pumpAndSettle();

      // Unhovered messages do not mount any rewind button.
      expect(_rewindButton(), findsNothing);
      final bubbleBox = find.ancestor(
        of: find.text('ok', findRichText: true),
        matching: find.byType(Container),
      );
      final before = tester.getRect(bubbleBox.first);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(before.center);
      await tester.pumpAndSettle();

      expect(_rewindButton(), findsOneWidget);
      final after = tester.getRect(bubbleBox.first);
      final button = tester.getRect(_rewindButton());
      expect(after, before);
      expect(button.width, closeTo(28, 0.5));
      expect(button.height, closeTo(28, 0.5));
      expect(button.right, closeTo(after.right, 0.5));
      expect(button.left, lessThan(after.right));
      final svg = tester.widget<SvgPicture>(
        find.descendant(of: _rewindButton(), matching: find.byType(SvgPicture)),
      );
      expect(
        (svg.bytesLoader as SvgAssetLoader).assetName,
        'assets/icons/lucide-undo-2.svg',
      );

      await gesture.moveTo(Offset.zero);
      await tester.pumpAndSettle();
      expect(_rewindButton(), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('hidden when the kernel cannot rewind', (tester) async {
      tester.view.physicalSize = const Size(1000, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final (:descriptor, :kernel) = _plainKernel();
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: ChatScreen(session: session, embedded: true),
        ),
      );
      await tester.pump();
      session.send(const ComposerMessage(text: 'first prompt'));
      await tester.pumpAndSettle();

      expect(find.byType(UserMessageBubble), findsWidgets);
      expect(_rewindButton(), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'hidden when a DynamicCapabilities kernel lacks KernelCapability.rewind',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final (:descriptor, :kernel) = _dynamicRewindKernel(
          capabilities: const {},
        );
        final session = ChatSession(
          kernel: descriptor,
          kernels: [descriptor],
          historyCount: 0,
        );
        addTearDown(session.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: ChatScreen(session: session, embedded: true),
          ),
        );
        await tester.pump();
        session.send(const ComposerMessage(text: 'first prompt'));
        kernel.endTurn();
        await tester.pumpAndSettle();

        await _hoverBubble(tester, 'first prompt');
        expect(_rewindButton(), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'hides rewind button and context menu on queued in-place messages',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final (:descriptor, :kernel) = _dynamicRewindKernel(
          capabilities: const {KernelCapability.rewind},
        );
        final session = ChatSession(
          kernel: descriptor,
          kernels: [descriptor],
          kernelContext: KernelContext(
            workspace: () =>
                const KernelWorkspace(folders: [], queuedInPlace: true),
          ),
          historyCount: 0,
        );
        addTearDown(session.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: ChatScreen(session: session, embedded: true),
          ),
        );
        await tester.pump();
        session.send(const ComposerMessage(text: 'running turn'));
        session.send(const ComposerMessage(text: 'queued follow-up'));
        await tester.pumpAndSettle();

        expect(_bubble('queued follow-up'), findsWidgets);
        await _hoverBubble(tester, 'queued follow-up');
        expect(_rewindButton(), findsNothing);

        await tester.tap(
          _bubble('queued follow-up').first,
          buttons: kSecondaryButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(find.text('Rewind to here'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'shows lightweight failure feedback when the kernel refuses rewind',
      (tester) async {
        final (:session, :cli) = await _pumpChat(tester, rewinds: false);
        await _sendTwoTurns(tester, session, cli);

        await _hoverBubble(tester, 'first prompt');
        await tester.tap(_visibleRewind());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Rewind to here'));
        await tester.pumpAndSettle();

        expect(find.text("Couldn't rewind to this message."), findsOneWidget);
        expect(_said(session), ['first prompt', 'second prompt']);
        expect(_composerText(tester), isEmpty);

        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(find.text("Couldn't rewind to this message."), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      're-resolves target by itemId when earlier items shift its index while '
      'confirm dialog is open',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final (:descriptor, :kernel) = _dynamicRewindKernel(
          capabilities: const {KernelCapability.rewind},
        );
        final session = ChatSession(
          kernel: descriptor,
          kernels: [descriptor],
          historyCount: 0,
        );
        addTearDown(session.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: ChatScreen(session: session, embedded: true),
          ),
        );
        await tester.pump();

        // index 0: first prompt, index 1: reply a1, index 2: second prompt,
        // index 3: third prompt.
        session.send(const ComposerMessage(text: 'first prompt'));
        kernel.reply('a1', 'first answer');
        kernel.endTurn();
        session.send(const ComposerMessage(text: 'second prompt'));
        kernel.endTurn();
        session.send(const ComposerMessage(text: 'third prompt'));
        kernel.endTurn();
        await tester.pumpAndSettle();
        final secondId = session.itemIdAt(2);
        expect(secondId, isNotNull);

        await _hoverBubble(tester, 'second prompt');
        await tester.tap(_visibleRewind());
        await tester.pumpAndSettle();
        expect(find.text('Rewind to this message?'), findsOneWidget);

        // Removing 'a1' shifts 'second prompt' from index 2 to 1 and moves
        // 'third prompt' into the stale index 2.
        kernel.emit(ItemRemoved(kernel.nextSeq, 'a1'));
        await tester.pumpAndSettle();
        expect(session.indexOfItem(secondId!), 1);

        await tester.tap(find.text('Rewind to here'));
        await tester.pumpAndSettle();

        expect(kernel.rewindRequests.single['itemId'], secondId);
        expect(kernel.rewindRequests.single['index'], 1);
        expect(_said(session), ['first prompt']);
        expect(_composerText(tester), contains('second prompt'));
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'aborts cleanly when target disappears while confirm dialog is open',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final (:descriptor, :kernel) = _dynamicRewindKernel(
          capabilities: const {KernelCapability.rewind},
        );
        final session = ChatSession(
          kernel: descriptor,
          kernels: [descriptor],
          historyCount: 0,
        );
        addTearDown(session.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: ChatScreen(session: session, embedded: true),
          ),
        );
        await tester.pump();

        // Send two turns; target is the second message (index 1).
        session.send(const ComposerMessage(text: 'first prompt'));
        kernel.endTurn();
        session.send(const ComposerMessage(text: 'second prompt'));
        kernel.endTurn();
        await tester.pumpAndSettle();
        final secondId = session.itemIdAt(1);
        expect(secondId, isNotNull);

        // Open confirm dialog on 'second prompt'.
        await _hoverBubble(tester, 'second prompt');
        await tester.tap(_visibleRewind());
        await tester.pumpAndSettle();
        expect(find.text('Rewind to this message?'), findsOneWidget);

        // While dialog is open, rewind removes 'second prompt' completely and
        // a brand-new message takes index 1.
        kernel.emit(Rewound(kernel.nextSeq, itemId: secondId!, index: 1));
        session.send(const ComposerMessage(text: 'unrelated replacement'));
        kernel.endTurn();
        await tester.pumpAndSettle();

        // Confirming the stale dialog must NOT rewind 'unrelated replacement'.
        await tester.tap(find.text('Rewind to here'));
        await tester.pumpAndSettle();

        expect(kernel.rewindRequests, isEmpty);
        expect(_said(session), ['first prompt', 'unrelated replacement']);
        expect(find.text("Couldn't rewind to this message."), findsOneWidget);
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'sticky style reserves trailing action lane so long text is never '
      'occluded and clicking rewind does not fire onEdit',
      (tester) async {
        final previous = UserMessageStyle.current.value;
        UserMessageStyle.current.value = UserMessageStyle.sticky;
        addTearDown(() => UserMessageStyle.current.value = previous);

        var edited = 0;
        var rewound = 0;
        const longText =
            'This is a deliberately long first line that fills the entire '
            'width of a sticky user message bubble and wraps onto a second '
            'and third line so the top-right corner would overlap without a '
            'reserved action lane.';

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 360,
                  child: UserMessageBubble(
                    text: longText,
                    onEdit: () => edited++,
                    onRewind: () => rewound++,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final bubbleRect = tester.getRect(find.byType(UserMessageBubble));
        final textRect = tester.getRect(find.byType(InlineCodeText));
        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);
        await gesture.moveTo(bubbleRect.center);
        await tester.pumpAndSettle();

        expect(_rewindButton(), findsOneWidget);
        final buttonRect = tester.getRect(_rewindButton());
        expect(buttonRect.left, greaterThanOrEqualTo(textRect.right));
        expect(buttonRect.right, lessThanOrEqualTo(bubbleRect.right));

        await tester.tap(_rewindButton());
        await tester.pumpAndSettle();
        expect(rewound, 1);
        expect(edited, 0);
      },
    );

    testWidgets(
      'narrow column keeps hover rewind button unclipped in both bubble and '
      'sticky styles',
      (tester) async {
        final previous = UserMessageStyle.current.value;
        addTearDown(() => UserMessageStyle.current.value = previous);

        const longText =
            'Narrow column message that wraps across multiple lines without '
            'clipping the rewind button.';

        for (final style in UserMessageStyle.values) {
          UserMessageStyle.current.value = style;
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 180,
                    child: UserMessageBubble(
                      text: longText,
                      onEdit: () {},
                      onRewind: () {},
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final hostRect = tester.getRect(find.byType(UserMessageBubble));
          final gesture = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await gesture.addPointer(location: Offset.zero);
          await gesture.moveTo(hostRect.center);
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(_rewindButton(), findsOneWidget);
          final buttonRect = tester.getRect(_rewindButton());
          expect(buttonRect.width, closeTo(28, 0.5));
          expect(buttonRect.height, closeTo(28, 0.5));
          expect(buttonRect.left, greaterThanOrEqualTo(hostRect.left));
          expect(buttonRect.right, lessThanOrEqualTo(hostRect.right));
          final bubbleBox = find.ancestor(
            of: find.byType(InlineCodeText),
            matching: find.byType(Container),
          );
          final bubbleRect = tester.getRect(bubbleBox.first);
          if (style == UserMessageStyle.bubble) {
            expect(buttonRect.right, closeTo(bubbleRect.right, 0.5));
            expect(buttonRect.left, lessThan(bubbleRect.right));
          } else {
            final textRect = tester.getRect(find.byType(InlineCodeText));
            expect(buttonRect.left, greaterThanOrEqualTo(textRect.right));
            expect(buttonRect.right, lessThanOrEqualTo(bubbleRect.right));
          }
          await gesture.moveTo(Offset.zero);
          await gesture.removePointer();
          await tester.pumpWidget(const SizedBox());
        }
      },
    );

    testWidgets('clicking floating rewind circle fires only onRewind and '
        'keeps frameIn identical across hover states', (tester) async {
      final previous = UserMessageStyle.current.value;
      addTearDown(() => UserMessageStyle.current.value = previous);

      for (final style in UserMessageStyle.values) {
        UserMessageStyle.current.value = style;
        var edited = 0;
        var rewound = 0;
        final bubbleKey = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 360,
                  child: UserMessageBubble(
                    key: bubbleKey,
                    text: '好的',
                    onEdit: () => edited++,
                    onRewind: () => rewound++,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final beforeFrame = UserMessageBubble.frameIn(
          bubbleKey.currentContext!.findRenderObject()!,
        );
        expect(beforeFrame, isNotNull);

        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await gesture.addPointer(location: Offset.zero);
        final bubbleBox = find.ancestor(
          of: find.byType(InlineCodeText),
          matching: find.byType(Container),
        );
        await gesture.moveTo(tester.getRect(bubbleBox.first).center);
        await tester.pumpAndSettle();

        final afterFrame = UserMessageBubble.frameIn(
          bubbleKey.currentContext!.findRenderObject()!,
        );
        expect(afterFrame, beforeFrame);

        expect(_rewindButton(), findsOneWidget);
        final buttonRect = tester.getRect(_rewindButton());
        // Tapping even near the top edge hits the rewind button, not onEdit.
        await tester.tapAt(Offset(buttonRect.center.dx, buttonRect.top + 2));
        await tester.pumpAndSettle();
        expect(rewound, 1);
        expect(edited, 0);

        // Moving pointer off fades out and unmounts cleanly.
        await gesture.moveTo(Offset.zero);
        await tester.pumpAndSettle();
        expect(_rewindButton(), findsNothing);
        await gesture.removePointer();
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('hides rewind button completely inside MarkdownSnapshotScope', (
      tester,
    ) async {
      final previous = UserMessageStyle.current.value;
      addTearDown(() => UserMessageStyle.current.value = previous);

      for (final style in UserMessageStyle.values) {
        UserMessageStyle.current.value = style;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: const Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 360,
                  child: MarkdownSnapshotScope(
                    child: UserMessageBubble(text: '好的', onRewind: _noop),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await gesture.addPointer(location: Offset.zero);
        final bubbleBox = find.ancestor(
          of: find.byType(InlineCodeText),
          matching: find.byType(Container),
        );
        await gesture.moveTo(tester.getRect(bubbleBox.first).center);
        await tester.pumpAndSettle();

        expect(_rewindButton(), findsNothing);
        await gesture.removePointer();
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('renders circular rewind cleanly across Bao Light and Obsidian '
        'Indigo for ultra-short and long multiline messages', (tester) async {
      final themes = WorkbenchThemeService.instance;
      final before = themes.colorTheme;
      final previousStyle = UserMessageStyle.current.value;
      addTearDown(() {
        UserMessageStyle.current.value = previousStyle;
        themes.restore(
          setting: before.settingsId,
          data: before.isLoaded ? before.toStorage() : null,
        );
      });

      const messages = [
        '好的',
        '这是一条用来验证多行用户消息气泡在悬停回退按钮时不会溢出也不会错位或抖动的超长测试文本。'
            '第二行继续填充更多文字以确认右上角锚点与行高对齐稳定。'
            '第三行再补一段内容确保折叠态与常规态均正常。',
      ];

      BoxDecoration? lightDecoration;
      BoxDecoration? obsidianDecoration;

      for (final themeId in [
        ThemeSettingDefaults.colorThemeLight,
        ThemeSettingDefaults.colorThemeObsidianIndigo,
      ]) {
        await tester.runAsync(() => themes.setColorTheme(themeId));
        if (themeId == ThemeSettingDefaults.colorThemeObsidianIndigo) {
          expect(ThemeSurfaceStyle.current, isNotNull);
        } else {
          expect(ThemeSurfaceStyle.current, isNull);
        }
        for (final style in UserMessageStyle.values) {
          UserMessageStyle.current.value = style;
          for (final text in messages) {
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(),
                home: Scaffold(
                  body: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: 340,
                      child: UserMessageBubble(
                        text: text,
                        onEdit: () {},
                        onRewind: () {},
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();

            final gesture = await tester.createGesture(
              kind: PointerDeviceKind.mouse,
            );
            await gesture.addPointer(location: Offset.zero);
            final bubbleBox = find.ancestor(
              of: find.byType(InlineCodeText),
              matching: find.byType(Container),
            );
            await gesture.moveTo(tester.getRect(bubbleBox.first).center);
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull);
            expect(_rewindButton(), findsOneWidget);
            expect(find.bySemanticsLabel('Rewind to here'), findsOneWidget);
            final rect = tester.getRect(_rewindButton());
            expect(rect.width, closeTo(28, 0.5));
            expect(rect.height, closeTo(28, 0.5));
            expect(find.byType(SvgPicture), findsOneWidget);

            if (style == UserMessageStyle.bubble && text == '好的') {
              final circle = tester.widget<Container>(
                find.descendant(
                  of: _rewindButton(),
                  matching: find.byType(Container),
                ),
              );
              final decoration = circle.decoration! as BoxDecoration;
              if (themeId == ThemeSettingDefaults.colorThemeLight) {
                lightDecoration = decoration;
              } else {
                obsidianDecoration = decoration;
              }
            }

            await gesture.removePointer();
            await tester.pumpWidget(const SizedBox());
          }
        }
      }

      expect(lightDecoration, isNotNull);
      expect(obsidianDecoration, isNotNull);
      expect(lightDecoration!.color, isNotNull);
      expect(obsidianDecoration!.gradient, isA<LinearGradient>());
      final obsidianTop =
          (obsidianDecoration.gradient! as LinearGradient).colors.first;
      expect(obsidianTop, isNot(equals(lightDecoration.color)));
    });

    testWidgets(
      'disableAnimations unmounts cleanly and disables AnimatedScale',
      (tester) async {
        final previousStyle = UserMessageStyle.current.value;
        UserMessageStyle.current.value = UserMessageStyle.bubble;
        addTearDown(() => UserMessageStyle.current.value = previousStyle);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 340,
                    child: UserMessageBubble(
                      text: '好的',
                      onEdit: () {},
                      onRewind: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final bubbleBox = find.ancestor(
          of: find.byType(InlineCodeText),
          matching: find.byType(Container),
        );
        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);

        await gesture.moveTo(tester.getRect(bubbleBox.first).center);
        await tester.pump();
        expect(_rewindButton(), findsOneWidget);

        // Hover the button itself; AnimatedScale must stay instant at 1.0.
        await gesture.moveTo(tester.getRect(_rewindButton()).center);
        await tester.pump();
        final scale = tester.widget<AnimatedScale>(
          find.descendant(
            of: _rewindButton(),
            matching: find.byType(AnimatedScale),
          ),
        );
        expect(scale.scale, 1.0);
        expect(scale.duration, Duration.zero);

        // Exit and verify unmount happens cleanly without sync setState errors.
        await gesture.moveTo(Offset.zero);
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(_rewindButton(), findsNothing);
      },
    );

    testWidgets('same-frame enter then exit unmounts cleanly without leaking', (
      tester,
    ) async {
      final previousStyle = UserMessageStyle.current.value;
      UserMessageStyle.current.value = UserMessageStyle.bubble;
      addTearDown(() => UserMessageStyle.current.value = previousStyle);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 340,
                child: UserMessageBubble(
                  text: '好的',
                  onEdit: () {},
                  onRewind: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final bubbleBox = find.ancestor(
        of: find.byType(InlineCodeText),
        matching: find.byType(Container),
      );
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);

      // Enter then immediately exit before any animation frame ticks.
      await gesture.moveTo(tester.getRect(bubbleBox.first).center);
      await gesture.moveTo(Offset.zero);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(_rewindButton(), findsNothing);
    });

    testWidgets('OwnSelection prevents drag or Shift+click on rewind from '
        'altering chat text selection', (tester) async {
      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final (:session, :cli) = await _pumpChat(tester);
      await _sendTwoTurns(tester, session, cli);

      // Select 'second prompt' in ChatHistoryView.
      final textFinder = find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText() == 'second prompt',
      );
      final paragraph = tester.renderObject<RenderParagraph>(textFinder.first);
      final boxes = paragraph.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: 13),
      );
      final start = paragraph.localToGlobal(
        Offset(boxes.first.left + 0.5, boxes.first.toRect().center.dy),
      );
      final end = paragraph.localToGlobal(
        Offset(boxes.last.right - 0.5, boxes.last.toRect().center.dy),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: start);
      addTearDown(mouse.removePointer);
      await mouse.down(start);
      await tester.pump();
      await mouse.moveTo(end);
      await tester.pump();
      await mouse.up();
      await tester.pump();

      final copyModifier = defaultTargetPlatform == TargetPlatform.macOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      Future<void> copy() async {
        await tester.sendKeyDownEvent(copyModifier);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(copyModifier);
        await tester.pump();
      }

      // Confirm 'second prompt' is selected before touching the rewind button.
      await copy();
      expect(copied, 'second prompt');
      copied = null;

      // Hover 'first prompt' so its circular rewind button appears.
      await mouse.moveTo(tester.getCenter(_bubble('first prompt').first));
      await tester.pumpAndSettle();
      expect(_rewindButton(), findsOneWidget);
      expect(
        find.ancestor(of: _rewindButton(), matching: find.byType(OwnSelection)),
        findsOneWidget,
      );

      // Press and micro-drag across the rewind button while holding Shift,
      // then cancel before tap fires: selection must remain untouched.
      final btnCenter = tester.getRect(_rewindButton()).center;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await mouse.moveTo(btnCenter);
      await tester.pump();
      await mouse.down(btnCenter);
      await tester.pump();
      await mouse.moveTo(btnCenter + const Offset(8, 0));
      await tester.pump();
      await mouse.cancel();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      expect(find.text('Rewind to this message?'), findsNothing);
      await copy();
      expect(copied, 'second prompt');
      copied = null;

      // Press and drag past touchSlop with Shift held: OwnSelection must
      // neither start a new selection nor clear the existing one.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await mouse.moveTo(btnCenter);
      await tester.pump();
      await mouse.down(btnCenter);
      await tester.pump();
      await mouse.moveTo(btnCenter + const Offset(28, 0));
      await tester.pump();
      await mouse.up();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      expect(find.text('Rewind to this message?'), findsNothing);
      await copy();
      expect(copied, 'second prompt');

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Default High Contrast uses opaque icon and distinct hover '
        'border without duplicate semantics', (tester) async {
      final themes = WorkbenchThemeService.instance;
      final before = themes.colorTheme;
      final previousStyle = UserMessageStyle.current.value;
      UserMessageStyle.current.value = UserMessageStyle.bubble;
      addTearDown(() {
        UserMessageStyle.current.value = previousStyle;
        themes.restore(
          setting: before.settingsId,
          data: before.isLoaded ? before.toStorage() : null,
        );
      });
      await tester.runAsync(
        () => themes.setColorTheme(
          ThemeSettingDefaults.colorThemeHcDark,
          preview: true,
        ),
      );
      expect(themeColors.highContrast, isTrue);

      final semanticsHandle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 340,
                  child: UserMessageBubble(
                    text: '好的',
                    onEdit: () {},
                    onRewind: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final bubbleBox = find.ancestor(
          of: find.byType(InlineCodeText),
          matching: find.byType(Container),
        );
        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);
        await gesture.moveTo(tester.getRect(bubbleBox.first).center);
        await tester.pumpAndSettle();

        // Hover label is excluded from semantics so 'Rewind to here' is unique.
        final hoverWidget = tester.widget<IdeHover>(_rewindButton());
        expect(hoverWidget.excludeFromSemantics, isTrue);
        expect(find.bySemanticsLabel('Rewind to here'), findsOneWidget);

        BoxDecoration circleDecoration() {
          final circle = tester.widget<Container>(
            find.descendant(
              of: _rewindButton(),
              matching: find.byType(Container),
            ),
          );
          return circle.decoration! as BoxDecoration;
        }

        // Check resting opaque icon color and 1px border.
        final restSvg = tester.widget<SvgPicture>(
          find.descendant(
            of: _rewindButton(),
            matching: find.byType(SvgPicture),
          ),
        );
        expect(
          restSvg.colorFilter,
          ColorFilter.mode(AppColors.textPrimary, BlendMode.srcIn),
        );
        expect(AppColors.textPrimary.a, 1.0);
        final restBorder = circleDecoration().border! as Border;
        expect(restBorder.top.width, 1.0);

        // Hover the rewind button itself for clear high-contrast border feedback.
        await gesture.moveTo(tester.getRect(_rewindButton()).center);
        await tester.pumpAndSettle();
        final hoverBorder = circleDecoration().border! as Border;
        expect(hoverBorder.top.width, 2.0);
        expect(
          hoverBorder.top.color,
          themeColors.get('contrastActiveBorder') ?? AppColors.borderStrong,
        );
      } finally {
        semanticsHandle.dispose();
      }
    });

    testWidgets(
      'dragging the latest sent message into the composer recalls it directly without confirmation',
      (tester) async {
        final (:session, :cli) = await _pumpChat(tester);
        await _sendTwoTurns(tester, session, cli);
        expect(_said(session), ['first prompt', 'second prompt']);

        final bubbleCenter = tester.getCenter(
          find
              .ancestor(
                of: find.text('second prompt'),
                matching: find.byType(UserMessageBubble),
              )
              .first,
        );
        final composerCenter = tester.getCenter(find.byType(ChatComposer));

        final drag = await tester.startGesture(bubbleCenter);
        await tester.pump(const Duration(milliseconds: 260));
        await drag.moveTo(composerCenter);
        await tester.pump();
        expect(find.text('Release to recall and edit'), findsOneWidget);

        await drag.up();
        await tester.pumpAndSettle();

        expect(find.text('Rewind to this message?'), findsNothing);
        expect(_said(session), ['first prompt']);
        expect(_composerText(tester), contains('second prompt'));
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'dragging an earlier message into the composer still asks for confirmation',
      (tester) async {
        final (:session, :cli) = await _pumpChat(tester);
        await _sendTwoTurns(tester, session, cli);

        final bubbleCenter = tester.getCenter(
          find
              .ancestor(
                of: find.text('first prompt'),
                matching: find.byType(UserMessageBubble),
              )
              .first,
        );
        final composerCenter = tester.getCenter(find.byType(ChatComposer));

        final drag = await tester.startGesture(bubbleCenter);
        await tester.pump(const Duration(milliseconds: 260));
        await drag.moveTo(composerCenter);
        await tester.pump();
        expect(find.text('Release to recall and edit'), findsOneWidget);

        await drag.up();
        await tester.pumpAndSettle();

        expect(find.text('Rewind to this message?'), findsOneWidget);
        await tester.tap(find.text('Rewind to here'));
        await tester.pumpAndSettle();

        expect(_said(session), isEmpty);
        expect(_composerText(tester), contains('first prompt'));
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}

Future<void> _sendTwoTurns(
  WidgetTester tester,
  ChatSession session,
  FakeCli cli,
) async {
  for (final text in ['first prompt', 'second prompt']) {
    session.send(ComposerMessage(text: text));
    await tester.pump(const Duration(milliseconds: 50));
    cli.push({
      'type': 'result',
      'subtype': 'success',
      'is_error': false,
      'session_id': 's',
    });
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void _noop() {}
