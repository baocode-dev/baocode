import 'package:bao_markdown/bao_markdown.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer.dart';
import 'package:baocode/chat/composer/composer_controller.dart';
import 'package:baocode/chat/composer/composer_embeds.dart';
import 'package:baocode/chat/widgets/user_message_bubble.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

import '../kernel_test.dart' show FakeCli;

const _firstMessage = 'First prompt to edit';
const _secondMessage = 'Second prompt to edit';
const _replyText = 'Assistant reply text for clicking outside.';

final _tinyPng = Uint8List.fromList(const [
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x02,
  0x00,
  0x00,
  0x00,
  0x90,
  0x77,
  0x53,
  0xDE,
  0x00,
  0x00,
  0x00,
  0x0C,
  0x49,
  0x44,
  0x41,
  0x54,
  0x08,
  0xD7,
  0x63,
  0xF8,
  0xCF,
  0xC0,
  0x00,
  0x00,
  0x03,
  0x01,
  0x01,
  0x00,
  0x18,
  0xDD,
  0x8D,
  0xB0,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

Finder _bubble(String text) => find.descendant(
  of: find.byType(SuperListView),
  matching: find.byWidgetPredicate(
    (widget) => widget is UserMessageBubble && widget.text == text,
  ),
);

Finder _historyEditor() => find.descendant(
  of: find.byType(ChatHistoryView),
  matching: find.byType(ChatComposer),
);

ComposerController _historyEditorController(WidgetTester tester) {
  final editor = find.descendant(
    of: _historyEditor(),
    matching: find.byType(MarkdownEditor),
  );
  return tester.widget<MarkdownEditor>(editor).controller as ComposerController;
}

Future<({ChatSession session, FakeCli cli})> _pumpChat(
  WidgetTester tester, {
  List<ImageAttachment> firstImages = const [],
  bool twoTurns = false,
  Map<String, Map<String, Object?>> answers = const {},
}) async {
  tester.view.physicalSize = const Size(1000, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final cli = FakeCli(answers: answers);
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
  session.send(ComposerMessage(text: _firstMessage, images: firstImages));
  await tester.pump(const Duration(milliseconds: 50));
  cli.push({
    'type': 'assistant',
    'message': {
      'id': 'reply-1',
      'role': 'assistant',
      'content': [
        {'type': 'text', 'text': _replyText},
      ],
    },
  });
  await tester.pump();
  session.stop();
  await tester.pumpAndSettle();

  if (twoTurns) {
    session.send(const ComposerMessage(text: _secondMessage));
    await tester.pump(const Duration(milliseconds: 50));
    cli.push({
      'type': 'assistant',
      'message': {
        'id': 'reply-2',
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': 'Second assistant reply.'},
        ],
      },
    });
    await tester.pump();
    session.stop();
    await tester.pumpAndSettle();
  }

  return (session: session, cli: cli);
}

Future<void> _openEdit(WidgetTester tester, String text) async {
  await tester.tap(
    find.descendant(
      of: _bubble(text),
      matching: find.textContaining(text, findRichText: true),
    ),
    kind: PointerDeviceKind.mouse,
  );
  await tester.pumpAndSettle();
  expect(_historyEditor(), findsOneWidget);
}

Future<void> _disposeChat(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  // UsageLedger.end() schedules a 250ms debounce notification timer.
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _clickOutside(WidgetTester tester, {String target = _replyText}) =>
    tester
        .tap(
          find.textContaining(target, findRichText: true).first,
          kind: PointerDeviceKind.mouse,
        )
        .then((_) => tester.pumpAndSettle());

void main() {
  testWidgets('unmodified history editor closes when clicking outside', (
    tester,
  ) async {
    await _pumpChat(tester);
    await _openEdit(tester, _firstMessage);

    await _clickOutside(tester);
    expect(_historyEditor(), findsNothing);
    expect(_bubble(_firstMessage), findsOneWidget);
    await _disposeChat(tester);
  });

  testWidgets('unsent text edit stays open on blur and discards on Escape', (
    tester,
  ) async {
    await _pumpChat(tester);
    await _openEdit(tester, _firstMessage);

    final controller = _historyEditorController(tester);
    controller.replace(
      controller.length,
      controller.length,
      ' with unsent draft',
    );
    await tester.pumpAndSettle();

    await _clickOutside(tester);
    expect(_historyEditor(), findsOneWidget);
    expect(
      _historyEditorController(tester).text,
      '$_firstMessage with unsent draft',
    );

    // Explicit Escape closes the editor and discards the edit.
    await tester.tap(_historyEditor(), kind: PointerDeviceKind.mouse);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_historyEditor(), findsNothing);

    await _openEdit(tester, _firstMessage);
    expect(_historyEditorController(tester).text, _firstMessage);
    await _disposeChat(tester);
  });

  testWidgets('reverted text edit closes when clicking outside', (
    tester,
  ) async {
    await _pumpChat(tester);
    await _openEdit(tester, _firstMessage);

    final controller = _historyEditorController(tester);
    final original = controller.text;
    controller.replace(controller.length, controller.length, 'x');
    await tester.pump();
    controller.replace(controller.length - 1, controller.length, '');
    await tester.pump();
    expect(controller.text, original);

    await _clickOutside(tester);
    expect(_historyEditor(), findsNothing);
    await _disposeChat(tester);
  });

  testWidgets('attached image change keeps history editor open on blur', (
    tester,
  ) async {
    await _pumpChat(tester);
    await _openEdit(tester, _firstMessage);

    final controller = _historyEditorController(tester);
    final imageEmbed = ComposerImageEmbed.of(99).atom;
    controller.replace(controller.length, controller.length, ' $imageEmbed');
    await tester.pumpAndSettle();

    await _clickOutside(tester);
    expect(_historyEditor(), findsOneWidget);
    expect(_historyEditorController(tester).text, contains(imageEmbed));
    await _disposeChat(tester);
  });

  testWidgets('removing an existing image keeps history editor open on blur', (
    tester,
  ) async {
    await _pumpChat(
      tester,
      firstImages: [
        ImageAttachment(bytes: _tinyPng, mediaType: 'image/png', number: 1),
      ],
    );
    await _openEdit(tester, _firstMessage);

    final controller = _historyEditorController(tester);
    final imageEmbed = ComposerImageEmbed.of(1).atom;
    final at = controller.text.indexOf(imageEmbed);
    expect(at, greaterThanOrEqualTo(0));
    controller.replace(at, at + imageEmbed.length, '');
    await tester.pumpAndSettle();

    await _clickOutside(tester);
    expect(_historyEditor(), findsOneWidget);
    expect(_historyEditorController(tester).text, isNot(contains(imageEmbed)));
    await _disposeChat(tester);
  });

  testWidgets(
    'switching to edit another message preserves and restores dirty draft',
    (tester) async {
      await _pumpChat(tester, twoTurns: true);
      await _openEdit(tester, _firstMessage);

      final first = _historyEditorController(tester);
      first.replace(first.length, first.length, ' saved draft');
      await tester.pumpAndSettle();

      await _openEdit(tester, _secondMessage);
      expect(_historyEditorController(tester).text, _secondMessage);

      await _openEdit(tester, _firstMessage);
      expect(
        _historyEditorController(tester).text,
        '$_firstMessage saved draft',
      );

      await _disposeChat(tester);
    },
  );

  testWidgets(
    'sending a new message from main composer closes dirty editor and drops draft',
    (tester) async {
      final (:session, cli: _) = await _pumpChat(tester);
      await _openEdit(tester, _firstMessage);

      final controller = _historyEditorController(tester);
      controller.replace(controller.length, controller.length, ' discarded');
      await tester.pumpAndSettle();

      await _clickOutside(tester);
      expect(_historyEditor(), findsOneWidget);

      // Sending a new turn replaces the live state and clears edit drafts.
      session.send(
        const ComposerMessage(text: 'Fresh message'),
        fromUser: true,
      );
      await tester.pumpAndSettle();
      expect(_historyEditor(), findsNothing);

      session.stop();
      await tester.pumpAndSettle();

      await _openEdit(tester, _firstMessage);
      expect(_historyEditorController(tester).text, _firstMessage);
      await _disposeChat(tester);
    },
  );

  testWidgets(
    'switching conversations keeps clean/reverted edits closable on blur and preserves dirty baseline',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final cliA = FakeCli();
      final cliB = FakeCli();
      late final KernelDescriptor descA;
      late final KernelDescriptor descB;
      descA = KernelDescriptor(
        id: 'claude-code-a',
        label: 'Claude Code A',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) =>
            ClaudeCodeKernel(descA, context, start: (_) async => cliA),
      );
      descB = KernelDescriptor(
        id: 'claude-code-b',
        label: 'Claude Code B',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) =>
            ClaudeCodeKernel(descB, context, start: (_) async => cliB),
      );
      final sessionA = ChatSession(
        kernel: descA,
        kernels: [descA],
        historyCount: 0,
      );
      final sessionB = ChatSession(
        kernel: descB,
        kernels: [descB],
        historyCount: 0,
      );
      addTearDown(sessionA.dispose);
      addTearDown(sessionB.dispose);

      Future<void> pumpSession(ChatSession session) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: ChatScreen(session: session, embedded: true),
          ),
        );
        await tester.pumpAndSettle();
      }

      await pumpSession(sessionA);
      sessionA.send(const ComposerMessage(text: _firstMessage));
      await tester.pump(const Duration(milliseconds: 50));
      cliA.push({
        'type': 'assistant',
        'message': {
          'id': 'reply-a',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': _replyText},
          ],
        },
      });
      await tester.pump();
      sessionA.stop();
      await tester.pumpAndSettle();

      await pumpSession(sessionB);
      sessionB.send(const ComposerMessage(text: 'Other session prompt'));
      await tester.pump(const Duration(milliseconds: 50));
      cliB.push({
        'type': 'assistant',
        'message': {
          'id': 'reply-b',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Other session reply.'},
          ],
        },
      });
      await tester.pump();
      sessionB.stop();
      await tester.pumpAndSettle();

      // 1) Switch via didUpdateWidget with only caret moved (draft.saved = true).
      await pumpSession(sessionA);
      await _openEdit(tester, _firstMessage);
      final controller1 = _historyEditorController(tester);
      controller1.selection = const TextSelection.collapsed(offset: 0);
      await tester.pump();
      expect(sessionA.editing?.draft.saved, isTrue);

      await pumpSession(sessionB);
      await pumpSession(sessionA);
      expect(_historyEditor(), findsOneWidget);
      await _clickOutside(tester);
      expect(_historyEditor(), findsNothing);

      // 2) Switch via didUpdateWidget after editing then reverting to original.
      await _openEdit(tester, _firstMessage);
      final controller2 = _historyEditorController(tester);
      controller2.replace(controller2.length, controller2.length, '!');
      await tester.pump();
      controller2.replace(controller2.length - 1, controller2.length, '');
      await tester.pump();

      await pumpSession(sessionB);
      await pumpSession(sessionA);
      expect(_historyEditor(), findsOneWidget);
      await _clickOutside(tester);
      expect(_historyEditor(), findsNothing);

      // 3) Unmount/dispose & remount while dirty: stays open on blur,
      //    then closes cleanly once reverted back to original.
      await _openEdit(tester, _firstMessage);
      final controller3 = _historyEditorController(tester);
      controller3.replace(controller3.length, controller3.length, ' draft');
      await tester.pump();

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await pumpSession(sessionA);
      expect(_historyEditor(), findsOneWidget);
      expect(_historyEditorController(tester).text, '$_firstMessage draft');

      await _clickOutside(tester);
      expect(_historyEditor(), findsOneWidget);

      final restored = _historyEditorController(tester);
      restored.replace(restored.length - ' draft'.length, restored.length, '');
      await tester.pump();
      await _clickOutside(tester);
      expect(_historyEditor(), findsNothing);

      await _disposeChat(tester);
    },
  );

  testWidgets(
    'unprompted turn starting preserves active and saved edit drafts',
    (tester) async {
      final (:session, :cli) = await _pumpChat(tester, twoTurns: true);

      // Save a dirty draft on the first message.
      await _openEdit(tester, _firstMessage);
      final first = _historyEditorController(tester);
      first.replace(first.length, first.length, ' first draft');
      await tester.pump();

      // Switch to edit the second message and leave an active unsent draft.
      await _openEdit(tester, _secondMessage);
      final second = _historyEditorController(tester);
      second.replace(second.length, second.length, ' second draft');
      await tester.pump();

      // Background/scheduled wakeup starts an unprompted turn.
      cli.push({
        'type': 'system',
        'subtype': 'status',
        'status': 'requesting',
        'uuid': 'unprompted-1',
      });
      await tester.pump();
      expect(session.isStreaming, isTrue);
      expect(session.isUnprompted, isTrue);

      // Active editor and its unsent text remain intact.
      expect(_historyEditor(), findsOneWidget);
      expect(
        _historyEditorController(tester).text,
        '$_secondMessage second draft',
      );

      session.stop();
      await tester.pumpAndSettle();

      // Saved draft on the first message is also preserved.
      await _openEdit(tester, _firstMessage);
      expect(
        _historyEditorController(tester).text,
        '$_firstMessage first draft',
      );

      await _disposeChat(tester);
    },
  );

  testWidgets(
    'agent-message wakeup after human turn preserves drafts; subsequent human send clears them',
    (tester) async {
      final (:session, :cli) = await _pumpChat(tester, twoTurns: true);

      // Save a dirty draft on the first message and leave an active draft on the second.
      await _openEdit(tester, _firstMessage);
      final first = _historyEditorController(tester);
      first.replace(first.length, first.length, ' first draft');
      await tester.pump();

      await _openEdit(tester, _secondMessage);
      final second = _historyEditorController(tester);
      second.replace(second.length, second.length, ' second draft');
      await tester.pump();

      // Idle session receives an inbound <agent-message> (unprompted == false,
      // previous turn was human so TurnStarted arrives before ItemUpserted).
      session.send(
        const ComposerMessage(
          text: '<agent-message from="peer">wakeup update</agent-message>',
        ),
      );
      await tester.pump();
      expect(session.isStreaming, isTrue);
      expect(session.isUnprompted, isFalse);

      // Active editor and unsent text remain intact.
      expect(_historyEditor(), findsOneWidget);
      expect(
        _historyEditorController(tester).text,
        '$_secondMessage second draft',
      );

      // Finish the agent turn and verify the saved draft on message 1 survived.
      cli.push({
        'type': 'assistant',
        'message': {
          'id': 'reply-agent',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Agent reply.'},
          ],
        },
      });
      await tester.pump();
      session.stop();
      await tester.pumpAndSettle();

      await _openEdit(tester, _firstMessage);
      expect(
        _historyEditorController(tester).text,
        '$_firstMessage first draft',
      );

      // Now send a real human message right after an agent-message turn:
      // drafts must be cleared and the editor must close.
      session.send(
        const ComposerMessage(text: 'Human follow-up'),
        fromUser: true,
      );
      await tester.pumpAndSettle();
      expect(_historyEditor(), findsNothing);

      session.stop();
      await tester.pumpAndSettle();

      await _openEdit(tester, _firstMessage);
      expect(_historyEditorController(tester).text, _firstMessage);
      await _openEdit(tester, _secondMessage);
      expect(_historyEditorController(tester).text, _secondMessage);

      await _disposeChat(tester);
    },
  );
  testWidgets(
    'queued human message during streaming clears active and saved edit drafts',
    (tester) async {
      final (:session, :cli) = await _pumpChat(tester, twoTurns: true);

      // Start an unprompted streaming turn first.
      cli.push({
        'type': 'system',
        'subtype': 'status',
        'status': 'requesting',
        'uuid': 'unprompted-queue',
      });
      await tester.pump();
      expect(session.isStreaming, isTrue);

      await _openEdit(tester, _firstMessage);
      final first = _historyEditorController(tester);
      first.replace(first.length, first.length, ' first draft');
      await tester.pump();

      await _openEdit(tester, _secondMessage);
      final second = _historyEditorController(tester);
      second.replace(second.length, second.length, ' second draft');
      await tester.pump();

      // Queued human message while streaming must still clear drafts.
      session.send(
        const ComposerMessage(text: 'Queued human message'),
        fromUser: true,
      );
      await tester.pumpAndSettle();
      expect(_historyEditor(), findsNothing);

      session.stop();
      await tester.pumpAndSettle();

      await _openEdit(tester, _firstMessage);
      expect(_historyEditorController(tester).text, _firstMessage);

      await _disposeChat(tester);
    },
  );

  testWidgets('submitting an edit on a later message preserves earlier draft', (
    tester,
  ) async {
    final (:session, :cli) = await _pumpChat(
      tester,
      twoTurns: true,
      answers: {
        'rewind_conversation': {'rewound': true},
      },
    );

    // Leave a dirty draft on the first message.
    await _openEdit(tester, _firstMessage);
    final first = _historyEditorController(tester);
    first.replace(first.length, first.length, ' kept draft');
    await tester.pump();

    // Switch to edit the second message and submit it.
    await _openEdit(tester, _secondMessage);
    final second = _historyEditorController(tester);
    second.replace(second.length, second.length, ' edited');
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    // Let rewind finish and the edited turn start.
    cli.push({
      'type': 'assistant',
      'message': {
        'id': 'reply-edited',
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': 'Edited reply.'},
        ],
      },
    });
    await tester.pump();
    session.stop();
    await tester.pumpAndSettle();

    // Earlier message's dirty draft must still be preserved.
    await _openEdit(tester, _firstMessage);
    expect(_historyEditorController(tester).text, '$_firstMessage kept draft');

    await _disposeChat(tester);
  });

  testWidgets(
    'promoting a previously queued human message does not clear a newer edit draft',
    (tester) async {
      final (:session, :cli) = await _pumpChat(tester, twoTurns: true);

      // Start an unprompted streaming turn.
      cli.push({
        'type': 'system',
        'subtype': 'status',
        'status': 'requesting',
        'uuid': 'unprompted-promote',
      });
      await tester.pump();
      expect(session.isStreaming, isTrue);

      // Queue a human message while streaming (queuedInPlace == false).
      final queuedId = session.send(
        const ComposerMessage(text: 'Queued then promoted'),
        fromUser: true,
      );
      expect(queuedId, isNotNull);
      await tester.pump();
      expect(session.queued, hasLength(1));

      // After queueing, open a fresh edit and leave a dirty draft.
      await _openEdit(tester, _firstMessage);
      final first = _historyEditorController(tester);
      first.replace(first.length, first.length, ' newer draft');
      await tester.pump();

      // End the active turn cleanly so the queued message promotes into history.
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await tester.pump();
      cli.push({
        'type': 'command_lifecycle',
        'command_uuid': queuedId,
        'state': 'started',
      });
      await tester.pump();
      expect(session.queued, isEmpty);

      // The newer edit draft opened after queueing must remain intact.
      expect(_historyEditor(), findsOneWidget);
      expect(
        _historyEditorController(tester).text,
        '$_firstMessage newer draft',
      );

      await _disposeChat(tester);
    },
  );

  testWidgets(
    'automated non-user send (fromUser: false) preserves active and saved edit drafts',
    (tester) async {
      final (:session, :cli) = await _pumpChat(tester, twoTurns: true);

      await _openEdit(tester, _firstMessage);
      final first = _historyEditorController(tester);
      first.replace(first.length, first.length, ' first draft');
      await tester.pump();

      await _openEdit(tester, _secondMessage);
      final second = _historyEditorController(tester);
      second.replace(second.length, second.length, ' second draft');
      await tester.pump();

      // Automated event/bot/resume send defaults to fromUser: false.
      session.send(
        const ComposerMessage(text: '<bao-event>bot retry</bao-event>'),
      );
      await tester.pump();
      expect(session.isStreaming, isTrue);

      // Active editor and its unsent text remain intact.
      expect(_historyEditor(), findsOneWidget);
      expect(
        _historyEditorController(tester).text,
        '$_secondMessage second draft',
      );

      cli.push({
        'type': 'assistant',
        'message': {
          'id': 'reply-auto',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Auto reply.'},
          ],
        },
      });
      await tester.pump();
      session.stop();
      await tester.pumpAndSettle();

      await _openEdit(tester, _firstMessage);
      expect(
        _historyEditorController(tester).text,
        '$_firstMessage first draft',
      );

      await _disposeChat(tester);
    },
  );

  testWidgets(
    'async kernel user send closes editor immediately without clearing later draft on delayed event',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      late final _AsyncFakeKernel kernel;
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'async-fake',
        label: 'Async Fake',
        icon: Icons.bolt,
        description: '',
        create: (_) {
          kernel = _AsyncFakeKernel(descriptor);
          return kernel;
        },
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

      // Seed one completed turn.
      kernel.emitTurn(_firstMessage, _replyText);
      await tester.pumpAndSettle();

      // Open dirty draft on the first message.
      await _openEdit(tester, _firstMessage);
      final first = _historyEditorController(tester);
      first.replace(first.length, first.length, ' before async send');
      await tester.pump();

      // Async kernel does NOT emit anything synchronously in send().
      session.send(
        const ComposerMessage(text: 'Async user prompt'),
        fromUser: true,
      );
      await tester.pump();

      // Editor must close immediately (no wait for delayed plugin event).
      expect(_historyEditor(), findsNothing);

      // User starts editing again before the delayed plugin event arrives.
      await _openEdit(tester, _firstMessage);
      final reopened = _historyEditorController(tester);
      expect(reopened.text, _firstMessage);
      reopened.replace(reopened.length, reopened.length, ' after async send');
      await tester.pump();

      // Delayed kernel events arrive for the previously sent turn.
      kernel.emitDelayedSend();
      await tester.pump();

      // The newer draft opened after send() must NOT be cleared.
      expect(_historyEditor(), findsOneWidget);
      expect(
        _historyEditorController(tester).text,
        '$_firstMessage after async send',
      );

      await _disposeChat(tester);
    },
  );
}

class _AsyncFakeKernel
    with KernelEventSource
    implements AgentKernel, RewindsConversation {
  _AsyncFakeKernel(this._descriptor);

  final KernelDescriptor _descriptor;
  int _seq = 0;
  KernelTurn? _pending;

  @override
  KernelDescriptor get descriptor => _descriptor;

  @override
  KernelHealth get health => KernelHealth.idle;

  @override
  String? get sessionId => null;

  @override
  void send(KernelTurn turn) {
    // Deliberately emit nothing synchronously (simulates PluginKernel).
    _pending = turn;
  }

  void emitTurn(String prompt, String reply) {
    final turnId = 't-${++_seq}';
    emit(TurnStarted(_seq, turnId));
    emit(ItemUpserted(++_seq, turnId, UserMessageItem(text: prompt)));
    emit(ItemUpserted(++_seq, 'a-$_seq', AssistantTextItem(reply)));
    emit(TurnEnded(++_seq, turnId, interrupted: false));
  }

  void emitDelayedSend() {
    final turn = _pending;
    if (turn == null) return;
    _pending = null;
    emit(TurnStarted(++_seq, turn.id));
    emit(ItemUpserted(++_seq, turn.id, UserMessageItem(text: turn.text)));
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  Future<bool> rewind({
    required String itemId,
    required int index,
    required int turns,
    String? lastSeen,
  }) async => true;

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release({bool force = false}) {}

  @override
  Future<void> get stopped => Future.value();

  @override
  void dispose() => closeEvents();
}
