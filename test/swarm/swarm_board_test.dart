import 'dart:convert';

import 'package:baocode/swarm/swarm_board.dart';
import 'package:flutter_test/flutter_test.dart';

/// The rules of docs/swarm-plugin.md, 3: each as the real swarm has it.
void main() {
  late SwarmBoard board;

  /// A swarm of [names], each briefed and in its first turn; the
  /// coordinator's over.
  void swarm(List<String> names) {
    board = SwarmBoard(title: 'parser', clock: () => DateTime(2026, 12, 26));
    board.members[SwarmBoard.coordinator] = SwarmBoardMember(
      SwarmBoard.coordinator,
      conversation: 'lead',
    );
    board
      ..checkNew(names)
      ..add(SwarmBoard.coordinator, [
        for (final name in names)
          (
            member: SwarmBoardMember(name, addedBy: SwarmBoard.coordinator),
            brief: 'your part',
          ),
      ])
      ..turnEnded(SwarmBoard.coordinator, SwarmTurnEnd.replied);
  }

  SwarmBoardMember of(String name) => board.members[name]!;
  bool sleeps(String name, [SwarmTurnEnd how = SwarmTurnEnd.replied]) =>
      board.turnEnded(name, how, said: 'bye') == null;
  String refused(void Function() act) {
    try {
      act();
    } on SwarmRefusal catch (refusal) {
      return '$refusal';
    }
    return 'not refused';
  }

  setUp(() => swarm(['parser', 'docs']));

  group('files', () {
    test('are the first one\'s who changes them, until their turn ends, '
        'however it does', () {
      for (final how in SwarmTurnEnd.values) {
        board.turnStarted('parser');
        expect(board.claim('parser', '/app/reader.go'), isNull);
        expect(board.claim('parser', '/app/reader.go'), isNull);
        expect(board.claim('docs', '/app/./reader.go'), 'parser');
        expect(board.claim('docs', '/app/lexer.go'), isNull);
        board.turnEnded('parser', how);
        expect(board.claim('docs', '/app/reader.go'), isNull, reason: '$how');
        board
          ..turnEnded('docs', SwarmTurnEnd.replied)
          ..turnStarted('docs');
      }
    });

    test('of one that was ended are free; a working copy has its own', () {
      board
        ..claim('parser', '/app/reader.go')
        ..kill('parser');
      expect(board.claim('docs', '/app/reader.go'), isNull);
      expect(board.claim('docs', '/app-copy/reader.go'), isNull);
    });

    test('are not kept by one in no turn, which has no end to let go at', () {
      board.turnEnded('docs', SwarmTurnEnd.replied);
      expect(board.claim('docs', '/app/reader.go'), isNull);
      expect(board.claim('parser', '/app/reader.go'), isNull);
      expect(board.claim('docs', '/app/reader.go'), 'parser');
    });
  });

  group('briefs', () {
    test('are on the board, ring nobody, and are nothing to read', () {
      expect(
        [
          for (final post in board.posts)
            '${post.seq} ${post.kind} ${post.text}',
        ],
        ['1 brief @parser your part', '2 brief @docs your part'],
      );
      expect(of('parser').wake, SwarmWake.working);
      expect(of('parser').lastRead, 2);
      expect(board.unread('parser'), 0);
      expect(board.unread(SwarmBoard.coordinator), 0);
      // One added later is none of the others' business either.
      board.add(SwarmBoard.coordinator, [
        (member: SwarmBoardMember('tests'), brief: 'test @parser too'),
      ]);
      expect(board.unread('parser'), 0);
    });
  });

  group('a post', () {
    test('wakes one asleep that it calls on, once, and not one at work', () {
      expect(sleeps('parser'), isTrue);
      final called = board.post('docs', '@parser what is the API?');
      expect(called.rings, ['parser']);
      expect(of('parser').wake, SwarmWake.working);
      // Rung already: another post does not ring it again.
      expect(board.post('docs', '@parser hurry').rings, isEmpty);
      expect(board.post('parser', '@docs reader.go:40').rings, isEmpty);
    });

    test('calls by name in any case, by group, and on all; not in code', () {
      swarm(['fix-1', 'fix-2', 'docs']);
      for (final name in ['fix-1', 'fix-2', 'docs']) {
        sleeps(name);
      }
      expect(board.post(SwarmBoard.coordinator, 'nobody').rings, isEmpty);
      expect(
        board
            .post(SwarmBoard.coordinator, 'say `@docs` or\n```\n@all\n```')
            .rings,
        isEmpty,
      );
      expect(board.post(SwarmBoard.coordinator, 'me@docs.dev').rings, isEmpty);
      expect(board.post(SwarmBoard.coordinator, '@FIX go').rings, [
        'fix-1',
        'fix-2',
      ]);
      expect(board.post('fix-1', '@all the API changed').rings, [
        SwarmBoard.coordinator,
        'docs',
      ]);
    });

    test('that calls on nobody wakes only one waiting for anything', () {
      sleeps('parser');
      expect(board.askToSleep('docs', SwarmWake.anything), isEmpty);
      sleeps('docs');
      expect(board.post(SwarmBoard.coordinator, 'work is free').rings, [
        'docs',
      ]);
    });

    test('says whom it calls on that is not there', () {
      board.kill('docs');
      expect(board.post('parser', '@docs and @ghost, @coordinator').warnings, [
        '@docs was ended: it reads nothing any more.',
        '@ghost is no member of the swarm.',
      ]);
    });

    test('user posts reject invalid recipients without changing the board', () {
      board.kill('docs');
      final head = board.head;
      for (final text in [
        '@docs go',
        '@无效',
        '@parser @oops go',
        '@name go',
        'x' * SwarmBoard.maxText,
      ]) {
        expect(
          () => board.post(SwarmBoard.user, text),
          throwsA(isA<SwarmRefusal>()),
        );
      }
      expect(board.head, head);
      expect(board.post(SwarmBoard.user, '@parser go').post.text, '@parser go');
      expect(board.post(SwarmBoard.user, '@all go').post.text, '@all go');
      expect(
        board.post(SwarmBoard.user, 'see `@oops`').post.text,
        '@all see `@oops`',
      );
    });

    test('is refused empty, too long, or with a placeholder', () {
      expect(refused(() => board.post('parser', '  ')), contains('empty'));
      expect(
        refused(() => board.post('parser', '好' * 22000)),
        contains('64 KB'),
      );
      for (final text in ['@name done', 'hi @mention', '@<worker> go']) {
        expect(refused(() => board.post('parser', text)), contains('nobody'));
      }
      expect(board.head, 2);
      expect(board.post('parser', 'write `@name`').post.seq, 3);
    });

    test('is not one its author has to read', () {
      board.post('parser', 'a');
      expect(board.unread('parser'), 0);
      expect(board.unread('docs'), 1);
    });
  });

  group('sleeping', () {
    test('is refused once with a call unread, then let', () {
      board.post('docs', '@parser look at #1');
      expect(
        [
          for (final post in board.askToSleep('parser', SwarmWake.mentions))
            post.seq,
        ],
        [3],
      );
      expect(board.askToSleep('parser', SwarmWake.mentions), isEmpty);
      // A new post is another reason.
      board.post('docs', '@parser really');
      expect(board.askToSleep('parser', SwarmWake.mentions), hasLength(2));
    });

    test('at a turn\'s end rings at once for a call left unread, once', () {
      final call = board.post('docs', '@parser look').post;
      // For the call, not for what it said itself since.
      board.post('parser', '@docs I, @parser, am done');
      expect(board.turnEnded('parser', SwarmTurnEnd.replied), call);
      expect(of('parser').wake, SwarmWake.working);
      // It never read it: not woken for ever.
      board.turnStarted('parser');
      expect(board.turnEnded('parser', SwarmTurnEnd.replied), isNull);
      // Nor does naming itself call on it.
      expect(board.calledOn(board.posts.last), ['docs']);
    });

    test('after an error, a stop or a limit is quiet, until the next call', () {
      for (final how in [
        SwarmTurnEnd.failed,
        SwarmTurnEnd.stopped,
        SwarmTurnEnd.outOfQuota,
      ]) {
        swarm(['parser', 'docs']);
        board.post('docs', '@parser look');
        expect(sleeps('parser', how), isTrue, reason: how.name);
        expect(board.post('docs', '@parser again').rings, ['parser']);
      }
    });
  });

  test('a message sent one tells of what is unread, once per post', () {
    sleeps('parser');
    board.post('docs', 'for whoever reads');
    expect(board.nudge('parser'), 3);
    expect(board.nudge('parser'), isNull);
    board.read('parser');
    board.post('docs', 'more');
    expect(board.nudge('parser'), 4);
    board.read('parser');
    expect(board.nudge('parser'), isNull);
  });

  group('reading', () {
    test('goes on from where one was, and passes over no call', () {
      board
        ..post('docs', 'one')
        ..post('docs', '@parser two')
        ..post('docs', 'three');
      final first = board.read('parser', limit: 1);
      expect([for (final post in first.posts) post.seq], [3]);
      expect(first.more, isTrue);
      expect(of('parser').lastRead, 3);
      // Named ones move nothing.
      expect(board.read('parser', seqs: [1, 5, 9]).posts, hasLength(2));
      expect(of('parser').lastRead, 3);
      // Past the one that calls on it: told, and not counted as read.
      final skipped = board.read('parser', since: 4);
      expect(skipped.missed, 4);
      expect(of('parser').lastRead, 3);
      expect(board.read('parser').posts, hasLength(2));
      expect(of('parser').lastRead, 5);
      expect(board.askToSleep('parser', SwarmWake.mentions), isEmpty);
    });

    test('a long page is cut, a long post alone', () {
      board
        ..post('docs', 'a' * 15000)
        ..post('docs', 'b' * 30000)
        ..post('docs', 'c');
      expect(board.read('parser').posts, hasLength(1));
      expect(board.read('parser').posts.single.text, startsWith('b'));
      expect(board.read('parser').posts.single.text, 'c');
    });
  });

  group('members', () {
    test('names, each once', () {
      String add(List<String> names) => refused(() => board.checkNew(names));
      expect(add(['Parser']), contains('lowercase'));
      expect(add(['a' * 25]), contains('at most 24'));
      expect(add(['all']), contains('reserved'));
      expect(add(['coordinator-2']), contains('reserved'));
      expect(add(['parser']), contains('already'));
      expect(add(['x', 'x']), contains('same name'));
      // As many as there are parts.
      expect(add([for (var i = 1; i <= 20; i++) 'x-$i']), 'not refused');
      // One ended: its name stays taken.
      board.kill('docs');
      expect(add(['docs']), contains('already'));
    });

    test('manage those they added, the coordinator all', () {
      board.add('parser', [
        (member: SwarmBoardMember('lexer', addedBy: 'parser'), brief: 'help'),
      ]);
      String kill(String by, String name) =>
          refused(() => board.checkManages(by, name, 'end'));
      expect(kill('parser', 'lexer'), 'not refused');
      expect(kill('docs', 'lexer'), contains('ask @parser'));
      expect(kill(SwarmBoard.coordinator, 'lexer'), 'not refused');
      expect(
        refused(() => board.kill(SwarmBoard.coordinator)),
        contains('cannot be ended'),
      );
      board.kill('lexer');
      expect(refused(() => board.alive('lexer')), contains('was ended'));
      expect(refused(() => board.post('lexer', 'hi')), contains('was ended'));
      expect(board.turnEnded('lexer', SwarmTurnEnd.replied), isNull);
    });
  });

  test('failed or stopped workers no longer wake on every post', () {
    for (final how in [
      SwarmTurnEnd.failed,
      SwarmTurnEnd.outOfQuota,
      SwarmTurnEnd.stopped,
    ]) {
      swarm(['parser', 'docs']);
      board.askToSleep('parser', SwarmWake.anything);
      board.turnEnded('parser', how);
      expect(board.post('docs', 'ordinary progress').rings, isEmpty);
      expect(board.post('docs', '@parser ready').rings, ['parser']);
    }
  });

  test('stopped work still resumes after saving and reopening the board', () {
    board.held = true;
    sleeps('parser', SwarmTurnEnd.stopped);
    sleeps('docs');
    final restored = SwarmBoard.fromJson(board.toJson(), [
      for (final post in board.posts) jsonEncode(post.toJson()),
    ]);
    expect(restored.goOn(), [(name: 'parser', post: null)]);
  });

  test('an ended member cannot manage its former helpers', () {
    board.members['docs'] = SwarmBoardMember('docs', addedBy: 'parser');
    board.kill('parser');
    expect(
      refused(() => board.checkManages('parser', 'docs', 'end')),
      contains('was ended'),
    );
  });

  group('stopped by the user', () {
    test('none is woken until they go on; then those cut off resume', () {
      board.held = true;
      sleeps('parser', SwarmTurnEnd.stopped);
      sleeps('docs');
      final (:post, :rings, warnings: _) = board.post(
        SwarmBoard.coordinator,
        '@docs go',
      );
      expect(rings, isEmpty);
      expect(board.goOn(), [
        (name: 'parser', post: null),
        (name: 'docs', post: post),
      ]);
      expect(board.paused, isFalse);
      expect(of('docs').wake, SwarmWake.working);
    });
  });

  group('one paused alone by the user', () {
    setUp(() {
      of('docs').held = true;
      sleeps('docs', SwarmTurnEnd.stopped);
      board
        ..post('parser', '@coordinator [done] parser')
        ..read(SwarmBoard.coordinator)
        ..turnEnded(SwarmBoard.coordinator, SwarmTurnEnd.replied);
      sleeps('parser');
    });

    test('is woken for nothing, the others as ever; then it resumes', () {
      expect(board.post(SwarmBoard.coordinator, '@docs go').rings, isEmpty);
      expect(board.post(SwarmBoard.coordinator, '@all go').rings, ['parser']);
      expect(board.goOn(only: 'docs'), [(name: 'docs', post: null)]);
      expect(of('docs').held, isFalse);
      expect(of('docs').wake, SwarmWake.working);
    });

    test('at rest as it was paused, is rung for what came meanwhile', () {
      board
        ..goOn(only: 'docs')
        ..turnStarted('docs');
      sleeps('docs');
      of('docs').held = true;
      final (:post, :rings, warnings: _) = board.post('parser', '@docs look');
      expect(rings, isEmpty);
      expect(board.goOn(only: 'docs'), [(name: 'docs', post: post)]);
      // Nothing came: there is nothing to wake it for.
      board.read('docs');
      sleeps('docs');
      of('docs').held = true;
      expect(board.goOn(only: 'docs'), isEmpty);
      expect(of('docs').asleep, isTrue);
    });

    test('stays so as all go on, and goes on with them where all stopped', () {
      expect(board.paused, isFalse, reason: 'it alone is not');
      board.held = true;
      sleeps('parser', SwarmTurnEnd.stopped);
      expect(board.goOn(), [(name: 'parser', post: null)]);
      expect(of('docs').held, isTrue);

      board.held = true;
      sleeps('parser', SwarmTurnEnd.stopped);
      expect(board.goOn(only: 'docs'), isEmpty);
      expect(board.goOn(), [
        (name: 'parser', post: null),
        (name: 'docs', post: null),
      ]);
    });

    test('is no stall: the user\'s to have go on, not the coordinator\'s', () {
      expect(board.stall(), isNull);
      of('docs').held = false;
      expect(board.stall(), '@docs was stopped before it was finished');
    });

    test('is so still as the app starts again', () {
      final again = SwarmBoard.fromJson(board.toJson(), [
        for (final post in board.posts) jsonEncode(post.toJson()),
      ]);
      expect(again.members['docs']!.held, isTrue);
      expect(again.members['parser']!.held, isFalse);
      expect(again.goOn(), isEmpty);
      expect(again.goOn(only: 'docs'), [(name: 'docs', post: null)]);
    });
  });

  test('closed on in the middle of it: theirs to have go on, and nobody by '
      'itself', () {
    sleeps('docs');
    expect(board.paused, isFalse, reason: 'parser is at work');
    final again = SwarmBoard.fromJson(board.toJson(), [
      for (final post in board.posts) jsonEncode(post.toJson()),
    ]);
    expect(again.live.every((member) => member.asleep), isTrue);
    expect(again.paused, isTrue);
    expect(again.goOn(), [(name: 'parser', post: null)]);
    // All of it done, there is nothing to go on with.
    sleeps('parser');
    expect(board.paused, isFalse);
  });

  group('a stall', () {
    test('is told the coordinator once: who failed, what no one was told', () {
      board.post('docs', 'the docs are done');
      expect(board.stall(), isNull, reason: 'two at work');
      sleeps('docs');
      board.turnEnded('parser', SwarmTurnEnd.outOfQuota, said: 'its limit');
      expect(
        board.stall(),
        '@parser stopped on its limit\n'
        '#3 called on nobody, and you have not read it',
      );
      expect(board.stall(), isNull);
    });

    test('is one who ended without a word on the board', () {
      board.turnEnded('parser', SwarmTurnEnd.replied, said: 'All fixed.');
      board
        ..post('docs', '@coordinator [done] docs')
        ..read(SwarmBoard.coordinator)
        ..turnEnded(SwarmBoard.coordinator, SwarmTurnEnd.replied);
      sleeps('docs');
      expect(
        board.stall(),
        '@parser ended its turn without posting. It said: All fixed.',
      );
    });

    test('is none once done, with nothing wrong, or stopped by the user', () {
      for (final name in ['parser', 'docs']) {
        board.post(name, '@coordinator [done] $name');
      }
      board
        ..read(SwarmBoard.coordinator)
        ..turnEnded(SwarmBoard.coordinator, SwarmTurnEnd.replied);
      sleeps('parser');
      sleeps('docs');
      expect(board.stall(), isNull);
      board
        ..post('docs', 'late')
        ..post(SwarmBoard.coordinator, '[done] all merged');
      expect(board.finished, isTrue);
      expect(board.stall(), isNull);
      // More work: not done any more.
      board.add(SwarmBoard.coordinator, [
        (member: SwarmBoardMember('more'), brief: 'x'),
      ]);
      expect(board.finished, isFalse);
      sleeps('more');
      board.turnEnded(SwarmBoard.coordinator, SwarmTurnEnd.stopped);
      expect(board.stall(), isNull);
    });
  });

  test('comes back as it was kept; a line cut short passed over', () {
    swarm(['parser', 'docs', 'old']);
    board
      ..post('docs', '@parser look')
      ..askToSleep('docs', SwarmWake.anything)
      ..turnEnded('docs', SwarmTurnEnd.replied)
      ..kill('old');
    final lines = [for (final post in board.posts) jsonEncode(post.toJson())];
    final again = SwarmBoard.fromJson(
      jsonDecode(jsonEncode(board.toJson())) as Map,
      [...lines, '{"seq": 5, "ag'],
    );
    expect(again.title, 'parser');
    expect(again.head, 4);
    expect(again.posts.first.isBrief, isTrue);
    expect(again.members.keys, ['coordinator', 'parser', 'docs', 'old']);
    expect(again.members['old']!.killed, isTrue);
    expect(again.members['docs']!.wake, SwarmWake.anything);
    // In a turn as the app closed: asleep, its work cut off.
    expect(again.members['parser']!.asleep, isTrue);
    expect(again.members['parser']!.cutOff, isTrue);
    expect(again.members[SwarmBoard.coordinator]!.conversation, 'lead');
    expect(again.members['parser']!.conversation, isNull);
    expect(again.unread('parser'), 1);
  });
}
