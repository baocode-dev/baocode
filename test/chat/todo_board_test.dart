import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/todo_board.dart';
import 'package:baocode/kernel/antigravity/acp_to_claude.dart' show claudeTodos;
import 'package:flutter_test/flutter_test.dart';

ToolCallItem _write(
  List<(String, String)> todos, {
  ToolStatus status = ToolStatus.succeeded,
}) => ToolCallItem(
  kind: ToolKind.todo,
  tool: 'TodoWrite',
  target: '',
  status: status,
  input: {
    'todos': [
      for (final (content, status) in todos)
        {'content': content, 'status': status},
    ],
  },
);

ToolCallItem _create(String subject, String id) => ToolCallItem(
  kind: ToolKind.todo,
  tool: 'TaskCreate',
  target: subject,
  input: {'subject': subject},
  output: 'Task #$id created successfully: $subject',
);

ToolCallItem _update(String id, String status, {String target = ''}) =>
    ToolCallItem(
      kind: ToolKind.todo,
      tool: 'TaskUpdate',
      target: target.isEmpty ? '#$id' : target,
      input: {'taskId': id, 'status': status},
      output: 'Updated task #$id status',
    );

const _prompt = UserMessageItem(text: 'go');

TodoBoard? _board(List<ChatItem> items, {bool running = true}) =>
    todoBoardOf(items.length, (i) => items[i], running: running);

List<String> _contents(TodoBoard? board) => [
  for (final todo in board!.items) '${todo.status}:${todo.content}',
];

void main() {
  group('TodoWrite', () {
    test(
      'the latest list is the board while running, gone once the turn ends',
      () {
        final items = <ChatItem>[
          _prompt,
          _write([('A', 'in_progress'), ('B', 'pending')]),
          _write([('A', 'completed'), ('B', 'in_progress')]),
        ];
        final working = _board(items)!;
        expect(_contents(working), ['completed:A', 'in_progress:B']);
        expect(working.phase, TodoBoardPhase.working);
        expect((working.done, working.total), (1, 2));
        expect(working.current?.content, 'B');

        // Once the turn ends, the dock disappears instead of lingering.
        expect(_board(items, running: false), isNull);
      },
    );

    test(
      'every item completed is done while running, gone once the turn ends',
      () {
        final items = <ChatItem>[
          _prompt,
          _write([('A', 'completed'), ('B', 'completed')]),
        ];
        expect(_board(items)!.phase, TodoBoardPhase.done);
        expect(_board(items, running: false), isNull);
      },
    );

    test('skipped counts as resolved; failed stays working and leads the '
        'headline when nothing is in progress', () {
      final skippedDone = _board([
        _prompt,
        _write([('A', 'completed'), ('B', 'skipped'), ('C', 'completed')]),
      ])!;
      expect(skippedDone.phase, TodoBoardPhase.done);
      expect((skippedDone.done, skippedDone.total), (3, 3));
      expect(_contents(skippedDone), [
        'completed:A',
        'skipped:B',
        'completed:C',
      ]);

      final withFailed = _board([
        _prompt,
        _write([('A', 'completed'), ('B', 'failed'), ('C', 'pending')]),
      ])!;
      expect(withFailed.phase, TodoBoardPhase.working);
      expect((withFailed.done, withFailed.total), (1, 3));
      expect(withFailed.current, isNull);
      expect(withFailed.headline?.content, 'B');

      final onlyPending = _board([
        _prompt,
        _write([('A', 'completed'), ('B', 'pending')]),
      ])!;
      expect(onlyPending.phase, TodoBoardPhase.working);
      expect(onlyPending.current, isNull);
      expect(onlyPending.headline?.content, 'B');

      // Turn ended with failed/pending items: gone.
      expect(
        _board([
          _prompt,
          _write([('A', 'completed'), ('B', 'failed')]),
        ], running: false),
        isNull,
      );
    });

    test('an empty list clears it; a failed call changes nothing', () {
      expect(
        _board([
          _prompt,
          _write([('A', 'pending')]),
          _write([]),
        ]),
        isNull,
      );
      final failed = _board([
        _prompt,
        _write([('A', 'pending')]),
        _write([('B', 'pending')], status: ToolStatus.failed),
      ]);
      expect(_contents(failed), ['pending:A']);
    });

    test('none at all is no board', () {
      expect(_board(const []), isNull);
      expect(_board(const [_prompt]), isNull);
    });
  });

  group('ACP', () {
    test('a plan update reads as the same list', () {
      final input = claudeTodos({
        'entries': [
          {'content': 'Read', 'status': 'completed'},
          {'content': 'Fix', 'status': 'in_progress'},
          {'content': 'Ship', 'status': 'pending'},
        ],
      });
      final board = _board([
        _prompt,
        ToolCallItem(
          kind: ToolKind.todo,
          tool: 'TodoWrite',
          target: 'Fix',
          input: input,
        ),
      ])!;
      expect(_contents(board), [
        'completed:Read',
        'in_progress:Fix',
        'pending:Ship',
      ]);
    });

    test('an empty plan clears the board', () {
      final cleared = ToolCallItem(
        kind: ToolKind.todo,
        tool: 'TodoWrite',
        target: '',
        input: claudeTodos({'entries': const []}),
      );
      expect(
        _board([
          _prompt,
          _write([('A', 'pending')]),
          cleared,
        ]),
        isNull,
      );
    });
  });

  group('Task tools', () {
    test('adds, updates and removes items by id', () {
      final board = _board([
        _prompt,
        _create('Ship it', '1'),
        _create('Tag it', '2'),
        _create('Tell them', '3'),
        _update('1', 'completed'),
        _update('2', 'in_progress'),
        _update('3', 'deleted'),
      ])!;
      expect(_contents(board), ['completed:Ship it', 'in_progress:Tag it']);
      expect(board.phase, TodoBoardPhase.working);
    });

    test('TaskList sets the list to what it returned', () {
      final board = _board([
        _prompt,
        _create('Old', '9'),
        ToolCallItem(
          kind: ToolKind.todo,
          tool: 'TaskList',
          target: '',
          output: '#1 [completed] Ship it\n#2 [in_progress] Tag it (alice)',
        ),
      ])!;
      expect(_contents(board), [
        'completed:Ship it',
        'in_progress:Tag it (alice)',
      ]);
    });

    test('a call still running without an id is added, its id found later', () {
      final board = _board([
        _prompt,
        const ToolCallItem(
          kind: ToolKind.todo,
          tool: 'TaskCreate',
          target: 'Ship it',
          status: ToolStatus.running,
          input: {'subject': 'Ship it'},
        ),
      ])!;
      expect(_contents(board), ['pending:Ship it']);
    });

    test('an update of an item not seen is added only if it names it', () {
      expect(_board([_prompt, _update('7', 'completed')]), isNull);
      final named = _board([
        _prompt,
        _update('7', 'completed', target: 'Ship it'),
      ]);
      expect(_contents(named), ['completed:Ship it']);
    });
  });

  group('across turns', () {
    test('a finished list ends at the next prompt', () {
      final items = <ChatItem>[
        _prompt,
        _write([('A', 'completed')]),
        const AssistantTextItem('done', finalReply: true),
        _prompt,
      ];
      expect(_board(items), isNull);
    });

    test('an unfinished one is gone from view till the agent mentions it', () {
      final items = <ChatItem>[
        _prompt,
        _write([('A', 'completed'), ('B', 'in_progress')]),
        _prompt,
      ];
      // The new turn has not touched it: not shown, running or not.
      expect(_board(items), isNull);
      expect(_board(items, running: false), isNull);
      // Touched again, it shows, with what was left.
      items.add(_write([('A', 'completed'), ('B', 'completed')]));
      expect(_board(items)!.phase, TodoBoardPhase.done);
    });

    test('Task tools go on with the items of an earlier turn', () {
      final board = _board([
        _prompt,
        _create('Ship it', '1'),
        _create('Tag it', '2'),
        _update('1', 'completed'),
        _prompt,
        _update('2', 'in_progress'),
      ])!;
      expect(_contents(board), ['completed:Ship it', 'in_progress:Tag it']);
    });

    test('queued messages, a subagent\'s and another conversation\'s do not '
        'end a plan', () {
      final items = <ChatItem>[
        _prompt,
        _write([('A', 'in_progress')]),
        const UserMessageItem(text: 'later', queued: true),
        const UserMessageItem(text: 'psst', fromAgent: 'worker'),
        const UserMessageItem(
          text: 'report',
          fromAgent: 'other',
          fromSession: 'abc',
        ),
      ];
      expect(_contents(_board(items)), ['in_progress:A']);
    });

    test('a subagent\'s todos are its own card\'s, not the board\'s', () {
      final board = _board([
        _prompt,
        _write([('Mine', 'in_progress')]),
        AgentItem(
          description: 'worker',
          children: [
            _write([('Theirs', 'pending')]),
          ],
        ),
      ])!;
      expect(_contents(board), ['in_progress:Mine']);
    });
  });

  test('a long conversation is read in well under a frame', () {
    final items = <ChatItem>[
      for (var i = 0; i < 20000; i++)
        i % 500 == 0 ? _prompt : const AssistantTextItem('x'),
      _write([('A', 'in_progress')]),
    ];
    final watch = Stopwatch()..start();
    for (var i = 0; i < 20; i++) {
      _board(items);
    }
    watch.stop();
    expect(watch.elapsedMilliseconds / 20, lessThan(8));
  });
}
