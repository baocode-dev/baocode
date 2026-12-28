import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/transcript.dart';

/// A turn as a kernel reports it: a thought and a reply streamed in parts,
/// a question asked and answered, a file changed.
List<KernelEvent> turn() => const [
  TurnStarted(1, 't1'),
  ItemUpserted(2, 'u', UserMessageItem(text: 'hi')),
  ItemUpserted(3, 'th', ThinkingItem(text: '', tokens: 0), streaming: true),
  TextDelta(4, 'th', 0, 'Let me ', tokens: 7),
  TextDelta(5, 'th', 7, 'look.', tokens: 12),
  ItemCompleted(
    6,
    'th',
    item: ThinkingItem(text: 'Let me look.', tokens: 12, seconds: 2),
  ),
  ItemUpserted(7, 'a', AssistantTextItem(''), streaming: true),
  TextDelta(8, 'a', 0, 'Hel'),
  TextDelta(9, 'a', 3, 'lo'),
  ItemCompleted(10, 'a'),
  InteractionRequested(
    11,
    QuestionRequest(
      id: 'q',
      title: 'Ask',
      questions: [
        Question(
          prompt: 'Which?',
          options: [QuestionOption('A'), QuestionOption('B')],
        ),
      ],
    ),
  ),
  InteractionResolved(12, 'q'),
  FileEdited(13, FileChange(path: 'lib/a.dart', added: 3, removed: 1)),
  UsageReported(14, ContextUsage(window: 1000, used: 400)),
  TurnEnded(15, 't1'),
];

/// What a projection or a screen would show of [transcript].
String describe(Transcript transcript) => [
  for (var i = 0; i < transcript.length; i++)
    switch (transcript.itemAt(i)) {
      UserMessageItem(:final text) => 'user:$text',
      ThinkingItem(:final text, :final tokens, :final seconds) =>
        'thought:$text/$tokens/$seconds',
      AssistantTextItem(:final text) => 'text:$text',
      final item => '$item',
    },
  'active:${transcript.activeTurn}',
  'pending:${transcript.pendingInteraction?.id}',
  'edits:${transcript.edits.map((e) => e.change.path).join(',')}',
  'used:${transcript.usage?.used}',
  'ended:${transcript.lastTurnEndSeq}',
].join('\n');

void main() {
  test('applies a turn', () {
    final transcript = Transcript();
    for (final event in turn()) {
      transcript.apply(event);
    }
    expect(
      describe(transcript),
      [
        'user:hi',
        'thought:Let me look./12/2',
        'text:Hello',
        'active:null',
        'pending:null',
        'edits:lib/a.dart',
        'used:400',
        'ended:15',
      ].join('\n'),
    );
  });

  test('applying events again changes nothing', () {
    final once = Transcript();
    final twice = Transcript();
    for (final event in turn()) {
      once.apply(event);
      twice.apply(event);
      expect(twice.apply(event), isFalse);
    }
    // Replayed whole, from the start, after the fact.
    for (final event in turn()) {
      expect(twice.apply(event), isFalse);
    }
    expect(describe(twice), describe(once));
  });

  test('a delta overlapping what is there adds only the rest', () {
    final transcript = Transcript()
      ..apply(const ItemUpserted(1, 'a', AssistantTextItem('Hel')))
      ..apply(const TextDelta(2, 'a', 0, 'Hello'))
      ..apply(const TextDelta(3, 'a', 2, 'llo!'));
    expect(describe(transcript), startsWith('text:Hello!'));

    // A gap would lose text: ignored until the item comes whole.
    expect(transcript.apply(const TextDelta(4, 'a', 10, 'x')), isFalse);
    expect(describe(transcript), startsWith('text:Hello!'));
  });

  test('an item is replaced by its id, in place', () {
    final transcript = Transcript()
      ..apply(const ItemUpserted(1, 'a', AssistantTextItem('one')))
      ..apply(const ItemUpserted(2, 'b', AssistantTextItem('two')))
      ..apply(const ItemUpserted(3, 'a', AssistantTextItem('ONE')));
    expect(describe(transcript), startsWith('text:ONE\ntext:two\n'));
  });

  test('a turn ended twice ends once; a stale start is ignored', () {
    final transcript = Transcript()
      ..apply(const TurnStarted(1, 't1'))
      ..apply(const TurnEnded(2, 't1'));
    expect(transcript.apply(const TurnEnded(3, 't1')), isFalse);
    expect(transcript.lastTurnEndSeq, 2);
    expect(transcript.apply(const TurnStarted(4, 't1')), isFalse);
    expect(transcript.activeTurn, isNull);
  });

  test('the last turn to end is told unprompted when the agent took it up '
      'on its own', () {
    final transcript = Transcript()
      ..apply(const TurnStarted(1, 't1', unprompted: true))
      ..apply(const TurnEnded(2, 't1'));
    expect(transcript.lastTurnUnprompted, isTrue);
    transcript
      ..apply(const TurnStarted(3, 't2'))
      ..apply(const TurnEnded(4, 't2'));
    expect(transcript.lastTurnUnprompted, isFalse);
  });

  test('a turn that ends mid-thought settles it', () {
    final transcript = Transcript()
      ..apply(const TurnStarted(1, 't1'))
      ..apply(
        const ItemUpserted(
          2,
          'th',
          ThinkingItem(text: 'hm', tokens: 2),
          streaming: true,
        ),
      )
      ..apply(const TurnEnded(3, 't1', interrupted: true));
    expect(transcript.hasStreamingItem, isFalse);
    expect(describe(transcript), startsWith('thought:hm/2/1'));
  });

  test('rewinding into the history drops it and what followed', () {
    final transcript = Transcript(
      historyCount: 10,
      history: (index) => UserMessageItem(text: '$index'),
      changes: const [FileChange(path: 'x', added: 1, removed: 0)],
    )..apply(const ItemUpserted(1, 'a', AssistantTextItem('live')));
    expect(transcript.length, 11);
    transcript.apply(const Rewound(2, index: 4));
    expect(transcript.length, 4);
    expect(transcript.edits, isEmpty);
    expect(transcript.liveItems, isEmpty);
  });

  test('rewinding to a live item drops it and what followed', () {
    final transcript = Transcript()
      ..apply(const ItemUpserted(1, 'u1', UserMessageItem(text: 'one')))
      ..apply(const ItemUpserted(2, 'a1', AssistantTextItem('reply')))
      ..apply(const ItemUpserted(3, 'u2', UserMessageItem(text: 'two')))
      ..apply(const Rewound(4, itemId: 'u2', index: 99));
    expect(describe(transcript), startsWith('user:one\ntext:reply\nactive'));
  });

  test('a removed item is gone, and removing it again changes nothing', () {
    final transcript = Transcript()
      ..apply(const ItemUpserted(1, 'a', AssistantTextItem('one')))
      ..apply(const ItemUpserted(2, 'q', UserMessageItem(text: 'queued')))
      ..apply(const ItemUpserted(3, 'b', AssistantTextItem('two')));
    expect(transcript.apply(const ItemRemoved(4, 'q')), isTrue);
    expect(transcript.apply(const ItemRemoved(5, 'q')), isFalse);
    expect(describe(transcript), startsWith('text:one\ntext:two\n'));
    // Ids still find their items after the shift.
    transcript.apply(const ItemUpserted(6, 'b', AssistantTextItem('TWO')));
    expect(describe(transcript), startsWith('text:one\ntext:TWO\n'));
  });

  test('a queued message waits apart, and joins the conversation after all '
      'before it once taken up', () {
    final transcript = Transcript()
      ..apply(const ItemUpserted(1, 'u1', UserMessageItem(text: 'one')))
      ..apply(
        const ItemUpserted(2, 'u2', UserMessageItem(text: 'two', queued: true)),
      )
      ..apply(
        const ItemUpserted(
          3,
          'u3',
          UserMessageItem(text: 'three', queued: true),
        ),
      )
      ..apply(const ItemUpserted(4, 'a', AssistantTextItem('answer')));
    expect(transcript.length, 2);
    expect([for (final (id, _) in transcript.queued) id], ['u2', 'u3']);

    expect(transcript.apply(const ItemRemoved(5, 'u3')), isTrue);
    transcript.apply(const ItemUpserted(6, 'u2', UserMessageItem(text: 'two')));
    expect(transcript.queued, isEmpty);
    expect(transcript.indexOf('u2'), 2);
    expect(describe(transcript), startsWith('user:one\ntext:answer\nuser:two'));
  });

  test('the queued messages are put in the order told, the next first', () {
    final transcript = Transcript()
      ..apply(const ItemUpserted(1, 'u1', UserMessageItem(text: 'one')))
      ..apply(
        const ItemUpserted(2, 'u2', UserMessageItem(text: 'two', queued: true)),
      )
      ..apply(
        const ItemUpserted(
          3,
          'u3',
          UserMessageItem(text: 'three', queued: true),
        ),
      )
      ..apply(
        const ItemUpserted(
          4,
          'u4',
          UserMessageItem(text: 'four', queued: true),
        ),
      );
    List<String> queued() => [for (final (id, _) in transcript.queued) id];
    expect(queued(), ['u2', 'u3', 'u4']);

    expect(
      transcript.apply(const QueueReordered(5, ['u4', 'u2', 'u3'])),
      isTrue,
    );
    expect(queued(), ['u4', 'u2', 'u3']);
    expect(
      transcript.apply(const QueueReordered(6, ['u4', 'u2', 'u3'])),
      isFalse,
    );
    // One not queued is left out, and one not named keeps its place.
    expect(transcript.apply(const QueueReordered(7, ['u3', 'gone'])), isTrue);
    expect(queued(), ['u3', 'u4', 'u2']);
  });

  test('in place, a queued message is where it was sent, and stays there '
      'taken up, timed as it was sent', () {
    final sent = DateTime(2026, 10, 29, 14);
    final transcript = Transcript(queuedInPlace: true)
      ..apply(const ItemUpserted(1, 'u1', UserMessageItem(text: 'one')))
      ..apply(const ItemUpserted(2, 'a1', AssistantTextItem('said')))
      ..apply(
        ItemUpserted(
          3,
          'u2',
          UserMessageItem(text: 'two', queued: true, sentAt: sent),
        ),
      )
      ..apply(const ItemUpserted(4, 'a2', AssistantTextItem('said on')));
    expect(transcript.queued, isEmpty);
    expect(
      describe(transcript),
      startsWith('user:one\ntext:said\nuser:two\ntext:said on'),
    );
    transcript.apply(
      ItemUpserted(
        5,
        'u2',
        UserMessageItem(text: 'two', sentAt: DateTime(2027)),
      ),
    );
    final taken = transcript.itemAt(2) as UserMessageItem;
    expect(taken.queued, isFalse);
    expect(taken.sentAt, sent);
    expect(transcript.length, 4);
    // Taken back: gone from where it was.
    transcript
      ..apply(
        const ItemUpserted(
          6,
          'u3',
          UserMessageItem(text: 'three', queued: true),
        ),
      )
      ..apply(const ItemRemoved(7, 'u3'));
    expect(transcript.length, 4);
  });

  test('a turn done or stopped keeps its worked duration; a stopped one is '
      'marked stopped', () {
    const worked = Duration(minutes: 4, seconds: 32);
    UserMessageItem messageOf(Transcript transcript) =>
        transcript.itemAt(0) as UserMessageItem;
    final done = Transcript()
      ..apply(const TurnStarted(1, 'u'))
      ..apply(const ItemUpserted(2, 'u', UserMessageItem(text: 'hi')))
      ..apply(const TurnEnded(3, 'u', worked: worked));
    expect(messageOf(done).worked, worked);
    expect(messageOf(done).stopped, isFalse);
    expect(messageOf(done).text, 'hi');

    final stopped = Transcript()
      ..apply(const TurnStarted(1, 'u'))
      ..apply(const ItemUpserted(2, 'u', UserMessageItem(text: 'hi')))
      ..apply(const TurnEnded(3, 'u', interrupted: true, worked: worked));
    expect(messageOf(stopped).worked, worked);
    expect(messageOf(stopped).stopped, isTrue);
  });

  test('a turn finished normally marks its trailing answer as finalReply; '
      'an interrupted turn does not (#709)', () {
    final normal = Transcript()
      ..apply(const TurnStarted(1, 'u1'))
      ..apply(const ItemUpserted(2, 'u1', UserMessageItem(text: 'hi')))
      ..apply(const ItemUpserted(3, 'w1', AssistantTextItem('Working...')))
      ..apply(
        const ItemUpserted(
          4,
          't1',
          ToolCallItem(kind: ToolKind.read, target: 'a.dart'),
        ),
      )
      ..apply(const ItemUpserted(5, 'a1', AssistantTextItem('Summary reply.')))
      ..apply(const TurnEnded(6, 'u1', worked: Duration(seconds: 12)));
    expect((normal.itemAt(1) as AssistantTextItem).finalReply, isFalse);
    expect((normal.itemAt(3) as AssistantTextItem).finalReply, isTrue);

    final stopped = Transcript()
      ..apply(const TurnStarted(1, 'u2'))
      ..apply(const ItemUpserted(2, 'u2', UserMessageItem(text: 'hi')))
      ..apply(const ItemUpserted(3, 'a2', AssistantTextItem('Partial')))
      ..apply(
        const TurnEnded(
          4,
          'u2',
          interrupted: true,
          worked: Duration(seconds: 5),
        ),
      );
    expect((stopped.itemAt(1) as AssistantTextItem).finalReply, isFalse);
  });

  test('an unprompted turn records worked, usage, and finishedAt on its '
      'trailing assistant reply without touching earlier turns', () {
    final firstAt = DateTime(2026, 11, 30, 10, 11);
    final followUpAt = DateTime(2026, 11, 30, 10, 25);
    const followUpUsage = TurnUsage(
      inputTokens: 12000,
      outputTokens: 450,
      tokensPerSecond: 81.5,
      costUsd: 0.042,
    );
    final transcript = Transcript()
      ..apply(const TurnStarted(1, 'u1'))
      ..apply(const ItemUpserted(2, 'u1', UserMessageItem(text: 'build')))
      ..apply(
        ItemUpserted(3, 'a1', AssistantTextItem('Initial reply', at: firstAt)),
      )
      ..apply(
        TurnEnded(
          4,
          'u1',
          worked: const Duration(minutes: 2),
          finishedAt: firstAt,
        ),
      )
      ..apply(const TurnStarted(5, 'own:5', unprompted: true))
      ..apply(
        const ItemUpserted(
          6,
          't1',
          ToolCallItem(kind: ToolKind.command, target: 'get links'),
        ),
      )
      ..apply(const ItemUpserted(7, 'a2', AssistantTextItem('Download links')))
      ..apply(
        TurnEnded(
          8,
          'own:5',
          worked: const Duration(seconds: 18),
          usage: followUpUsage,
          finishedAt: followUpAt,
        ),
      );

    final firstReply = transcript.itemAt(1) as AssistantTextItem;
    expect(firstReply.worked, isNull);
    expect(firstReply.usage, isNull);

    final followUp = transcript.itemAt(3) as AssistantTextItem;
    expect(followUp.finalReply, isTrue);
    expect(followUp.worked, const Duration(seconds: 18));
    expect(followUp.usage?.tokensPerSecond, 81.5);
    expect(followUp.usage?.costUsd, 0.042);
    expect(followUp.at, followUpAt);

    // An unprompted turn that produced no assistant prose leaves the earlier
    // reply's stats untouched.
    transcript
      ..apply(const TurnStarted(9, 'own:9', unprompted: true))
      ..apply(
        const ItemUpserted(
          10,
          't2',
          ToolCallItem(kind: ToolKind.read, target: 'log.txt'),
        ),
      )
      ..apply(const TurnEnded(11, 'own:9', worked: Duration(seconds: 3)));
    final unchanged = transcript.itemAt(3) as AssistantTextItem;
    expect(unchanged.worked, const Duration(seconds: 18));
  });

  test('tasks are replaced whole', () {
    final started = DateTime(2026);
    final transcript = Transcript()
      ..apply(
        TasksReported(1, [
          KernelTask(
            id: 't',
            description: 'flutter test',
            kind: KernelTaskKind.command,
            status: CommandStatus.running,
            startedAt: started,
          ),
        ]),
      )
      ..apply(const TasksReported(2, []));
    expect(transcript.tasks, isEmpty);
  });

  test('a continuation turn clears prior finalReply and accumulates worked '
      'and usage onto its prompt', () {
    final transcript = Transcript()
      ..apply(const TurnStarted(1, 'u1'))
      ..apply(const ItemUpserted(2, 'u1', UserMessageItem(text: 'Fix it')))
      ..apply(
        const ItemUpserted(3, 'a1', AssistantTextItem('Waiting for build...')),
      )
      ..apply(
        const TurnEnded(
          4,
          'u1',
          worked: Duration(seconds: 10),
          usage: TurnUsage(inputTokens: 100, outputTokens: 20, costUsd: 0.01),
        ),
      );
    expect((transcript.itemAt(1) as AssistantTextItem).finalReply, isTrue);

    transcript
      ..apply(
        const TurnStarted(5, 'own:5', unprompted: true, continuesTurnId: 'u1'),
      )
      ..apply(const ItemUpserted(6, 'a2', AssistantTextItem('All done.')))
      ..apply(
        const TurnEnded(
          7,
          'own:5',
          worked: Duration(seconds: 5),
          usage: TurnUsage(inputTokens: 50, outputTokens: 10, costUsd: 0.005),
        ),
      );

    final prompt = transcript.itemAt(0) as UserMessageItem;
    final waiting = transcript.itemAt(1) as AssistantTextItem;
    final done = transcript.itemAt(2) as AssistantTextItem;
    expect(waiting.finalReply, isFalse);
    expect(done.finalReply, isTrue);
    expect(done.worked, isNull);
    expect(prompt.worked, const Duration(seconds: 15));
    expect(prompt.usage?.inputTokens, 150);
    expect(prompt.usage?.outputTokens, 30);
    expect(prompt.usage?.costUsd, closeTo(0.015, 1e-9));
  });

  test('a continuation turn with an unknown prompt id leaves prior prompt '
      'finalReply intact', () {
    final transcript = Transcript()
      ..apply(const TurnStarted(1, 'u1'))
      ..apply(const ItemUpserted(2, 'u1', UserMessageItem(text: 'Earlier')))
      ..apply(const ItemUpserted(3, 'a1', AssistantTextItem('Earlier answer.')))
      ..apply(const TurnEnded(4, 'u1', worked: Duration(seconds: 3)));
    expect((transcript.itemAt(1) as AssistantTextItem).finalReply, isTrue);

    transcript.apply(
      const TurnStarted(
        5,
        'own:5',
        unprompted: true,
        continuesTurnId: 'rewound-u2',
      ),
    );
    expect((transcript.itemAt(1) as AssistantTextItem).finalReply, isTrue);
  });
}
