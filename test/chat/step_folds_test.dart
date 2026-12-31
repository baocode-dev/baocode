import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/step_folds.dart';

const _thought = ThinkingItem(text: 'Hm.', tokens: 3, seconds: 4);
const _read = ToolCallItem(kind: ToolKind.read, target: 'a.dart');
const _grep = ToolCallItem(kind: ToolKind.grep, target: 'foo');
const _edit = CodeDiffItem(fileName: 'a.dart', directory: 'lib', lines: []);
const _words = AssistantTextItem('Looking.');
const _answer = AssistantTextItem('Done.');

UserMessageItem _prompt([Duration? worked = const Duration(seconds: 65)]) =>
    UserMessageItem(text: 'Fix it', worked: worked);

StepFolds _fold(
  List<ChatItem> items, {
  bool live = false,
  bool verbose = false,
}) => StepFolds.of(items.length, (i) => items[i], live: live, verbose: verbose);

/// The folds as `kind start-end`, each once, in order.
List<String> _folds(
  List<ChatItem> items, {
  bool live = false,
  bool verbose = false,
}) {
  final folds = _fold(items, live: live, verbose: verbose);
  return {
    for (var i = 0; i < items.length; i++) ...[
      if (folds.workAt(i) case final fold?) 'work ${fold.start}-${fold.end}',
      if (folds.stepsAt(i) case final fold?) 'steps ${fold.start}-${fold.end}',
    ],
  }.toList();
}

void main() {
  group('runs of steps', () {
    test('fold from two calls on, thoughts among them', () {
      expect(_folds([_prompt(null), _thought, _read, _thought, _grep]), [
        'steps 1-5',
      ]);
    });

    test('one call paired with thoughts folds in compact mode and stays standalone in verbose mode', () {
      expect(_folds([_prompt(null), _thought, _read, _thought]), ['steps 1-4']);
      expect(_folds([_prompt(null), _read]), isEmpty);
      expect(
        _folds([_prompt(null), _thought, _read, _thought], verbose: true),
        isEmpty,
      );
    });

    test('words, edits, and refused calls break a run; subagents fold in compact mode and break in verbose mode', () {
      const denied = ToolCallItem(
        kind: ToolKind.read,
        target: 'x',
        status: ToolStatus.denied,
      );
      const agent = AgentItem(description: 'Look around');
      const background = TerminalItem(
        command: 'flutter run',
        output: '',
        background: true,
      );
      for (final breaker in <ChatItem>[_words, _edit, denied, background]) {
        expect(
          _folds([_prompt(null), _read, breaker, _grep]),
          isEmpty,
          reason: '${breaker.runtimeType}',
        );
      }
      expect(_folds([_prompt(null), _read, agent, _grep]), ['steps 1-4']);
      expect(
        _folds([_prompt(null), _read, agent, _grep], verbose: true),
        isEmpty,
      );
    });

    test('TodoWrite and TaskList are hidden from the stream and never break runs or create empty folds', () {
      const todoWrite = ToolCallItem(
        kind: ToolKind.todo,
        tool: 'TodoWrite',
        target: 'Plan',
        input: {
          'todos': [
            {'content': 'Inspect', 'status': 'in_progress'},
          ],
        },
      );
      const taskList = ToolCallItem(
        kind: ToolKind.todo,
        tool: 'TaskList',
        target: '',
        output: '#1 [in_progress] Inspect',
      );
      final items = <ChatItem>[
        _prompt(null),
        _read,
        todoWrite,
        taskList,
        _grep,
      ];
      final folds = _fold(items);
      expect(_folds(items), ['steps 1-5']);
      // Even when expanded, hidden todos never render a row.
      expect(folds.rowAt(2, todoWrite, (_) => true).item, isFalse);
      expect(folds.rowAt(3, taskList, (_) => true).item, isFalse);
      expect(folds.rowAt(1, _read, (_) => true).item, isTrue);
      expect(folds.rowAt(4, _grep, (_) => true).item, isTrue);

      // A turn with only a hidden todo and an answer creates no empty work fold.
      expect(_folds([_prompt(), todoWrite, _answer]), isEmpty);
      expect(StepTally([todoWrite, taskList, _read]).counts, {
        StepAction.read: 1,
      });
    });

    test('whitespace-only assistant text is transparent inside a run', () {
      const blank = AssistantTextItem('\n\n  ');
      final items = <ChatItem>[_prompt(null), _thought, blank, _read];
      final folds = _fold(items);
      expect(_folds(items), ['steps 1-4']);
      expect(folds.rowAt(2, blank, (_) => true).item, isFalse);
    });
  });

  group('a turn\'s work', () {
    test('folds before its answer once timed', () {
      expect(_folds([_prompt(), _read, _grep, _words, _edit, _answer]), [
        'work 1-5',
        'steps 1-3',
      ]);
    });

    test('not while under way, nor untimed, nor without work', () {
      final items = [_prompt(), _read, _grep, _words, _answer];
      expect(_folds(items, live: true), ['steps 1-3']);
      expect(_folds([_prompt(null), ...items.skip(1)]), ['steps 1-3']);
      expect(_folds([_prompt(), _answer]), isEmpty);
      expect(_folds([_prompt(), _read, _answer]), ['work 1-2']);
      expect(_folds([_prompt(), _thought, _read, _thought, _answer]), [
        'work 1-4',
      ]);
      expect(_folds([_prompt(), _thought, _answer]), ['work 1-2']);
    });

    test('standalone images and answered questions alone do not fold', () {
      final picture = ToolCallItem(
        kind: ToolKind.image,
        target: 'a fox',
        images: [ImageAttachment(bytes: Uint8List(4), mediaType: 'image/png')],
      );
      const asked = ToolCallItem(
        kind: ToolKind.question,
        target: 'Color',
        input: {
          'questions': [
            {'question': 'Red or blue?', 'header': 'Color'},
          ],
          'answers': {'Red or blue?': 'Red'},
        },
      );
      expect(_folds([_prompt(), picture, _answer]), isEmpty);
      expect(_folds([_prompt(), asked, _answer]), isEmpty);
    });

    test('a plan\'s card stands out of it: what came after the last folds', () {
      const sentBack = PlanItem(
        path: '/p/plans/a.md',
        round: 1,
        status: PlanStatus.sentBack,
      );
      const approved = PlanItem(
        path: '/p/plans/a.md',
        round: 2,
        status: PlanStatus.approved,
      );
      expect(
        _folds([
          _prompt(),
          _read,
          _grep,
          sentBack,
          _read,
          approved,
          _edit,
          _read,
          _answer,
        ]),
        ['steps 1-3', 'work 6-8'],
      );
      // Single step after it still folds into the turn's work.
      expect(_folds([_prompt(), _read, _grep, approved, _edit, _answer]), [
        'steps 1-3',
        'work 4-5',
      ]);
      // Nothing after it: no empty work fold.
      expect(_folds([_prompt(), _read, _grep, approved, _answer]), [
        'steps 1-3',
      ]);
    });

    test('not without an answer: an error ends it', () {
      const error = NoticeItem(NoticeKind.error, 'Overloaded');
      expect(_folds([_prompt(), _edit, _words, error]), isEmpty);
    });

    test('stopped, all of it folds, an answer or not, but why it stopped', () {
      final stopped = UserMessageItem(
        text: 'Fix it',
        worked: const Duration(seconds: 9),
        stopped: true,
      );
      expect(_folds([stopped, _read, _grep, _edit]), ['work 1-4', 'steps 1-3']);
      const error = NoticeItem(NoticeKind.error, 'Overloaded');
      expect(_folds([stopped, _edit, _read, error]), ['work 1-3']);
      expect(_folds([stopped, _read, _edit, _answer]), ['work 1-3']);
      expect(_fold([stopped, _read, _edit]).workAt(1)?.stopped, isTrue);
      // Untimed (stopped before this was kept), it shows as it is.
      expect(
        _folds([
          const UserMessageItem(text: 'Fix it', stopped: true),
          _edit,
          _read,
        ]),
        isEmpty,
      );
    });

    test('its answer is all the words after its last step', () {
      expect(_folds([_prompt(), _edit, _read, _words, _thought, _answer]), [
        'work 1-3',
      ]);
    });

    test('the turn under way is the last sent, not one queued after it', () {
      final items = [
        _prompt(),
        _edit,
        _read,
        _answer,
        _prompt(null),
        _read,
        const UserMessageItem(text: 'Then this', queued: true),
      ];
      expect(_folds(items, live: true), ['work 1-3']);
    });

    test('a finished summary reply is not folded when unprompted teammate '
        'follow-up work comes after it (#709)', () {
      const summary = AssistantTextItem(
        'Summary for the user.',
        finalReply: true,
      );
      const replyToTeammate = ToolCallItem(
        kind: ToolKind.message,
        target: 'teammate',
      );
      const followUp = AssistantTextItem(
        'Replied to teammate.',
        finalReply: true,
      );

      final items = <ChatItem>[
        _prompt(),
        _read,
        _words,
        _edit,
        summary,
        replyToTeammate,
        _read,
        _grep,
        followUp,
      ];
      final folds = _fold(items);
      expect(_folds(items), ['work 1-4', 'steps 5-8']);
      expect(folds.workAt(4), isNull);
      expect(folds.rowAt(4, summary, (_) => false).item, isTrue);
      expect(folds.rowAt(8, followUp, (_) => false).item, isTrue);
      expect(folds.turnEndingAt(4), 0);
      expect(folds.turnEndingAt(8), isNull);

      // Leading thinking of the follow-up turn stays outside the earlier turn.
      final withThinking = <ChatItem>[
        _prompt(),
        _read,
        _edit,
        summary,
        _thought,
        replyToTeammate,
        followUp,
      ];
      final withThinkingFolds = _fold(withThinking);
      expect(_folds(withThinking), ['work 1-3', 'steps 4-6']);
      expect(withThinkingFolds.turnEndingAt(3), 0);
      expect(withThinkingFolds.rowAt(3, summary, (_) => false).item, isTrue);

      // While the unprompted follow-up is still streaming, the earlier turn
      // stays folded and its summary remains visible.
      final liveFollowUp = <ChatItem>[
        _prompt(),
        _read,
        _edit,
        summary,
        replyToTeammate,
        const LiveStatusItem('Planning next move', visible: false),
      ];
      expect(_folds(liveFollowUp, live: true), ['work 1-3']);
      expect(
        _fold(liveFollowUp, live: true).rowAt(3, summary, (_) => false).item,
        isTrue,
      );

      // Multiple unprompted follow-ups leave every completed reply visible.
      const followUp2 = AssistantTextItem(
        'Second follow-up.',
        finalReply: true,
      );
      final multiRound = <ChatItem>[
        _prompt(),
        _read,
        _edit,
        summary,
        replyToTeammate,
        followUp,
        replyToTeammate,
        followUp2,
      ];
      final multiFolds = _fold(multiRound);
      expect(_folds(multiRound), ['work 1-3']);
      expect(multiFolds.rowAt(3, summary, (_) => false).item, isTrue);
      expect(multiFolds.rowAt(5, followUp, (_) => false).item, isTrue);
      expect(multiFolds.rowAt(7, followUp2, (_) => false).item, isTrue);
    });

    test('intermediate waiting text before finalReply folds into work even '
        'with only thinking between them', () {
      const waiting = AssistantTextItem('Waiting for frontend build...');
      const finalAnswer = AssistantTextItem(
        'All edits and builds passed.',
        finalReply: true,
      );
      final items = <ChatItem>[
        _prompt(),
        _edit,
        _read,
        waiting,
        _thought,
        finalAnswer,
      ];
      final folds = _fold(items);
      expect(_folds(items), ['work 1-5']);
      expect(folds.workAt(1)?.end, 5);
      expect(folds.rowAt(3, waiting, (_) => false).item, isFalse);
      expect(folds.rowAt(5, finalAnswer, (_) => false).item, isTrue);
      expect(folds.turnEndingAt(5), 0);
    });
  });

  group('rows', () {
    final items = <ChatItem>[
      _prompt(),
      _thought,
      _read,
      _grep,
      _words,
      _edit,
      _answer,
    ];
    final folds = _fold(items);
    StepRow row(int i, {Set<StepFoldKind> open = const {}}) =>
        folds.rowAt(i, items[i], (fold) => open.contains(fold.kind));

    test('a closed turn shows its line, then its answer', () {
      expect(row(1), (work: folds.workAt(1), steps: null, item: false));
      for (final i in [2, 3, 4, 5]) {
        expect(row(i), (work: null, steps: null, item: false));
      }
      expect(row(6), (work: null, steps: null, item: true));
    });

    test('open, its runs show as their lines until opened too', () {
      const work = {StepFoldKind.work};
      expect(row(1, open: work), (
        work: folds.workAt(1),
        steps: folds.stepsAt(1),
        item: false,
      ));
      expect(row(2, open: work).item, isFalse);
      expect(row(4, open: work).item, isTrue);
      final all = {StepFoldKind.work, StepFoldKind.steps};
      expect(
        [
          for (final i in [1, 2, 3]) row(i, open: all).item,
        ],
        [true, true, true],
      );
    });

    test('a closed run under way hides duplicate trailing rows in compact mode and shows them in verbose mode', () {
      const running = ToolCallItem(
        kind: ToolKind.grep,
        target: 'foo',
        status: ToolStatus.running,
      );
      final live = <ChatItem>[
        _prompt(null),
        _read,
        _thought,
        running,
        const LiveStatusItem('Planning next move', visible: false),
      ];
      final compactFolds = _fold(live, live: true);
      expect(
        [
          for (var i = 1; i < 4; i++)
            compactFolds.rowAt(i, live[i], (_) => false).item,
        ],
        [false, false, false],
      );

      final verboseFolds = _fold(live, live: true, verbose: true);
      expect(
        [
          for (var i = 1; i < 4; i++)
            verboseFolds.rowAt(i, live[i], (_) => false).item,
        ],
        [false, false, true],
      );
      // Done, it folds with the rest.
      final done = [...live]..[3] = _grep;
      final settled = _fold(done, live: true, verbose: true);
      expect(settled.rowAt(3, done[3], (_) => false).item, isFalse);
    });

    test('pictures made break a run, and show out of a closed turn', () {
      final picture = ToolCallItem(
        kind: ToolKind.image,
        target: 'a fox',
        images: [ImageAttachment(bytes: Uint8List(4), mediaType: 'image/png')],
      );
      final turn = <ChatItem>[
        _prompt(),
        _read,
        _grep,
        picture,
        _read,
        _grep,
        _answer,
      ];
      expect(_folds(turn), ['work 1-6', 'steps 1-3', 'steps 4-6']);
      final folds = _fold(turn);
      bool shown(int i) => folds.rowAt(i, turn[i], (_) => false).item;
      expect(
        [for (var i = 1; i < 7; i++) shown(i)],
        [false, false, true, false, false, true],
      );
      // Not while it is made, nor when it failed.
      for (final status in [ToolStatus.running, ToolStatus.failed]) {
        final other = [...turn]
          ..[3] = ToolCallItem(
            kind: ToolKind.image,
            target: 'a fox',
            status: status,
          );
        expect(_fold(other).rowAt(3, other[3], (_) => false).item, isFalse);
      }
    });
  });

  test('a question the user answered breaks a run, and shows out of a '
      'closed turn, with what they said', () {
    const asked = ToolCallItem(
      kind: ToolKind.question,
      target: 'Color',
      input: {
        'questions': [
          {'question': 'Red or blue?', 'header': 'Color'},
        ],
        'answers': {'Red or blue?': 'Red'},
      },
    );
    final turn = <ChatItem>[
      _prompt(),
      _read,
      _grep,
      asked,
      _read,
      _grep,
      _answer,
    ];
    expect(_folds(turn), ['work 1-6', 'steps 1-3', 'steps 4-6']);
    final folds = _fold(turn);
    expect(folds.rowAt(3, asked, (_) => false).item, isTrue);
    // Still being asked: in the panel over the composer, not out of it.
    final asking = [...turn]
      ..[3] = const ToolCallItem(
        kind: ToolKind.question,
        target: 'Color',
        status: ToolStatus.running,
      );
    expect(_fold(asking).rowAt(3, asking[3], (_) => false).item, isFalse);
  });

  group('thoughts one after another', () {
    const empty = ThinkingItem(text: '', tokens: 0, seconds: 12);
    const titled = ThinkingItem(
      text: '**Plan**\nFirst.',
      tokens: 5,
      seconds: 3,
    );

    test('show as one, in the first one\'s row', () {
      final items = <ChatItem>[_prompt(null), _read, empty, titled, empty];
      final folds = _fold(items);
      expect(
        [
          for (var i = 1; i < items.length; i++)
            folds.rowAt(i, items[i], (_) => true).item,
        ],
        [true, true, false, false],
      );
      final shown = folds.shownAt(2, items[2]) as ThinkingItem;
      expect(shown.text, '**Plan**\nFirst.');
      expect(shown.seconds, 27);
      expect(shown.tokens, 5);
      // The others are as they are.
      expect(folds.shownAt(1, items[1]), same(_read));
      expect(folds.shownAt(3, items[3]), same(titled));
    });

    test('anything between them keeps them apart', () {
      final items = <ChatItem>[_prompt(null), empty, _read, empty];
      final folds = _fold(items);
      expect(folds.shownAt(1, items[1]), same(empty));
      expect(folds.rowAt(3, items[3], (_) => true).item, isTrue);
    });

    test('streaming while the last is, its time counting from the first', () {
      final now = DateTime(2026, 10, 17, 12);
      final live = ThinkingItem(text: '', tokens: 0, startedAt: now);
      final merged = mergeThoughts([empty, empty, live]);
      expect(merged.streaming, isTrue);
      expect(merged.startedAt, now.subtract(const Duration(seconds: 24)));
    });

    test('a closed run under way hides streaming thought in compact mode and shows it in verbose mode', () {
      final live = ThinkingItem(text: '', tokens: 0, startedAt: DateTime(2026));
      final items = <ChatItem>[
        _prompt(null),
        _read,
        _grep,
        empty,
        live,
        const LiveStatusItem('Planning next move', visible: false),
      ];
      final compactFolds = _fold(items, live: true);
      expect(
        [
          for (var i = 1; i < 5; i++)
            compactFolds.rowAt(i, items[i], (_) => false).item,
        ],
        [false, false, false, false],
      );

      final verboseFolds = _fold(items, live: true, verbose: true);
      expect(
        [
          for (var i = 1; i < 5; i++)
            verboseFolds.rowAt(i, items[i], (_) => false).item,
        ],
        [false, false, true, false],
      );
    });

    test('a turn ending in them ends at their row', () {
      final items = [_prompt(), _read, empty, empty];
      expect(_fold(items).turnEndingAt(2), 0);
      expect(_fold(items).turnEndingAt(3), isNull);
    });
  });

  test('a run counts what its steps did; commands by their words', () {
    final tally = StepTally([
      _thought,
      _read,
      _thought,
      _grep,
      const TerminalItem(command: "sed -n '1,80p' lib/a.dart", output: ''),
      const TerminalItem(
        command: 'cd /p && grep -rn foo lib 2>/dev/null | head',
        output: '',
      ),
      const TerminalItem(command: 'ls lib', output: ''),
      const TerminalItem(
        command: 'flutter test',
        output: '',
        status: CommandStatus.failed,
      ),
      const ToolCallItem(kind: ToolKind.mcp, target: 'query', label: 'Docs'),
    ]);
    expect(tally.counts, {
      StepAction.read: 2,
      StepAction.search: 2,
      StepAction.list: 1,
      StepAction.run: 1,
      StepAction.use: 1,
    });
    expect(tally.thought, 8);
  });

  test('a command that writes, chains or edits in place runs', () {
    for (final command in [
      "sed -i '' 's/a/b/' lib/a.dart",
      'cat a > b',
      'grep foo lib; rm -rf build',
      'flutter analyze && flutter test',
      'python3 - <<EOF\nprint(1)\nEOF',
    ]) {
      expect(commandAction(command), StepAction.run, reason: command);
    }
  });

  group('turn ends', () {
    test('a finished turn ends at its last item, queued messages aside', () {
      const queued = UserMessageItem(text: 'Next', queued: true);
      final items = [_prompt(), _read, _answer, _prompt(), _read, queued];
      final folds = _fold(items);
      expect(
        [for (var i = 0; i < items.length; i++) folds.turnEndingAt(i)],
        [null, null, 0, null, 3, null],
      );
    });

    test('the turn under way, and one not timed, end nowhere', () {
      final items = [_prompt(null), _answer, _prompt(), _read];
      final folds = _fold(items, live: true);
      expect(folds.turnEndingAt(1), isNull);
      expect(folds.turnEndingAt(3), isNull);
    });

    test(
      'a kernel switch before the next turn leaves the prior turn intact',
      () {
        const switched = KernelSwitchItem(
          fromKernel: 'claude-code',
          toKernel: 'antigravity-acp',
        );
        final items = [
          _prompt(),
          _read,
          _grep,
          _answer,
          switched,
          _prompt(),
          _answer,
        ];
        final folds = _fold(items);
        expect(folds.turnEndingAt(3), 0);
        expect(folds.turnEndingAt(4), isNull);
        expect(folds.workAt(1)?.end, 3);
        expect(folds.workAt(4), isNull);
      },
    );

    test('a compaction divider has no turn footer and leaves prior turns intact', () {
      const compacted = NoticeItem(
        NoticeKind.compaction,
        'Conversation compacted',
      );
      // Pure /compact turn: no footer under the compaction divider.
      final manual = _fold([_prompt(), compacted]);
      expect(manual.turnEndingAt(0), isNull);
      expect(manual.turnEndingAt(1), isNull);

      // Auto-compaction appended after a turn's answer: footer stays on answer.
      final auto = _fold([
        _prompt(),
        _read,
        _grep,
        _answer,
        compacted,
        _prompt(),
        _answer,
      ]);
      expect(auto.turnEndingAt(3), 0);
      expect(auto.turnEndingAt(4), isNull);
      expect(auto.workAt(1)?.end, 3);
      expect(auto.workAt(4), isNull);
      expect(standsOutOfWork(compacted), isTrue);
    });
  });

  test('standsOutOfWork keeps succeeded image steps with saved imageFiles', () {
    const fileOnly = ToolCallItem(
      kind: ToolKind.image,
      target: 'mascot',
      status: ToolStatus.succeeded,
      imageFiles: ['/Users/me/images/mascot.png'],
    );
    const failed = ToolCallItem(
      kind: ToolKind.image,
      target: 'mascot',
      status: ToolStatus.failed,
      imageFiles: ['/Users/me/images/mascot.png'],
    );
    const empty = ToolCallItem(
      kind: ToolKind.image,
      target: 'mascot',
      status: ToolStatus.succeeded,
    );
    expect(standsOutOfWork(fileOnly), isTrue);
    expect(standsOutOfWork(failed), isFalse);
    expect(standsOutOfWork(empty), isFalse);
  });

  test("a turn's tokens are what it read and wrote", () {
    expect(
      const TurnUsage(inputTokens: 1200, outputTokens: 300).totalTokens,
      1500,
    );
    expect(const TurnUsage(outputTokens: 300).totalTokens, 300);
    expect(const TurnUsage(costUsd: 0.1).totalTokens, isNull);
  });

  group('orchestrated turns', () {
    test('merges peer agent messages into one turn and suppresses folds while orchestrationLive', () {
      const peer = UserMessageItem(
        fromAgent: '右搏·拆招',
        text: '#1 [align] sync',
        worked: Duration(seconds: 66),
      );
      const reply = AssistantTextItem('Final verdict.', finalReply: true);
      final items = <ChatItem>[
        _prompt(const Duration(seconds: 127)),
        _read,
        _thought,
        peer,
        _read,
        _grep,
        reply,
      ];

      // While orchestration has not stopped: no work fold and no turn end.
      final liveFolds = StepFolds.of(
        items.length,
        (i) => items[i],
        live: true,
        mergeAgentMessages: true,
        orchestrationLive: true,
      );
      expect(liveFolds.turnEndingAt(2), isNull);
      expect(liveFolds.turnEndingAt(6), isNull);
      expect(liveFolds.workAt(1), isNull);
      expect(liveFolds.workAt(4), isNull);

      // Once stopped: only one turn end at the final reply, and the full turn's
      // work (including peer messages) folds cleanly with summed duration.
      final doneFolds = StepFolds.of(
        items.length,
        (i) => items[i],
        live: false,
        mergeAgentMessages: true,
        orchestrationLive: false,
      );
      expect(doneFolds.turnEndingAt(2), isNull);
      expect(doneFolds.turnEndingAt(6), 0);
      expect(doneFolds.workAt(1)?.start, 1);
      expect(doneFolds.workAt(1)?.end, 6);
      expect(doneFolds.workAt(3), same(doneFolds.workAt(1)));
      expect(doneFolds.workAt(1)?.worked, const Duration(seconds: 193));
    });

    test('folds Swarm, SwarmBoard, board_post, and intra-turn peer messages into steps and work folds, while keeping pure worker prompts visible', () {
      const swarmAdd = ToolCallItem(
        kind: ToolKind.agent,
        tool: 'Swarm',
        target: '@engine-fix',
      );
      const waitBoard = ToolCallItem(
        kind: ToolKind.message,
        tool: 'SwarmBoard',
        target: '',
        detail: '#20+',
      );
      const readBoard = ToolCallItem(
        kind: ToolKind.message,
        tool: 'SwarmBoard',
        target: '',
        detail: '#24+',
      );
      const boardRead = ToolCallItem(
        kind: ToolKind.read,
        tool: 'board_read',
        target: 'since #1',
      );
      const boardPost = ToolCallItem(
        kind: ToolKind.message,
        tool: 'board_post',
        target: '@all',
      );
      const peer1 = UserMessageItem(
        fromAgent: '@engine-fix',
        text: 'Fixed race condition',
      );
      const peer2 = UserMessageItem(
        fromAgent: '@qa-verifier',
        text: 'All checks passed',
      );
      const cmd = TerminalItem(command: 'git diff --stat', output: '');
      const answer = AssistantTextItem('全部修复完毕。', finalReply: true);

      // Human turn with native /swarm & board tools (even without mergeAgentMessages):
      final swarmItems = <ChatItem>[
        _prompt(const Duration(minutes: 28, seconds: 15)),
        swarmAdd,
        waitBoard,
        peer1,
        readBoard,
        boardRead,
        boardPost,
        peer2,
        cmd,
        answer,
      ];
      // Live (before final answer lands): all consecutive swarm/board/message/
      // command steps fold into one run.
      expect(_folds(swarmItems.sublist(0, 9), live: true), ['steps 1-9']);
      // Finished: entire turn collapses into one WorkFold covering [1, 9)
      // without a redundant double-nested steps fold in compact mode.
      final done = _fold(swarmItems);
      expect(_folds(swarmItems), ['work 1-9']);
      expect(_folds(swarmItems, verbose: true), ['work 1-9', 'steps 1-9']);
      expect(done.workAt(3), same(done.workAt(1)));
      expect(done.workAt(1)?.worked, const Duration(minutes: 28, seconds: 15));

      // Tally classifies Swarm as `agent`, SwarmBoard/board_read as `use`, and
      // board_post + inbound peer messages as `message`.
      final tally = StepTally(swarmItems.sublist(1, 9));
      expect(tally.counts, {
        StepAction.run: 1,
        StepAction.agent: 1,
        StepAction.use: 3,
        StepAction.message: 3,
      });

      // Pure worker conversation (no human prompt): commander's prompts stay
      // visible outside folds while worker's own board_post / tools fold.
      const workerPrompt = UserMessageItem(
        fromAgent: '指挥官',
        text: '审查内核锁',
        worked: Duration(seconds: 40),
      );
      final workerItems = <ChatItem>[workerPrompt, _read, boardPost, _answer];
      final workerFolds = _fold(workerItems);
      expect(workerFolds.workAt(0), isNull);
      expect(workerFolds.stepsAt(0), isNull);
      expect(workerFolds.workAt(1)?.start, 1);
      expect(workerFolds.workAt(1)?.end, 3);
      expect(workerFolds.stepsAt(1), isNull);
    });
  });
}
