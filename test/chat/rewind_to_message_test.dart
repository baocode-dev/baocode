import 'dart:io';
import 'dart:typed_data';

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
import 'package:baocode/chat/widgets/user_message_bubble.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/material.dart';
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
  void release() {}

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
  void release() {}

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

    testWidgets('short bubble in bubble style places rewind outside without '
        'covering or moving the bubble', (tester) async {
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
      expect(button.right, lessThanOrEqualTo(after.left));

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
