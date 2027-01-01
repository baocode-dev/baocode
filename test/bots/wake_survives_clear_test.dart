import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/bots/bot.dart';
import 'package:baocode/bots/bot_files.dart';
import 'package:baocode/bots/bot_folders.dart';
import 'package:baocode/bots/bot_pacer.dart';
import 'package:baocode/bots/bot_watch.dart';
import 'package:baocode/bots/bots.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeCli implements ClaudeCodeTransport {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();
  final List<Map<String, Object?>> written = [];

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  void push(Map<String, Object?> message) {
    if (!_out.isClosed) _out.add(message);
  }

  List<String> get userTexts => [
    for (final m in written)
      if (m['type'] == 'user')
        [
          for (final block
              in ((m['message'] as Map?)?['content'] as List? ?? const []))
            if (block is Map && block['type'] == 'text') '${block['text']}',
        ].join('\n'),
  ];

  List<Map<String, Object?>> get users => [
    for (final m in written)
      if (m['type'] == 'user') m,
  ];

  List<Map<String, Object?>> requests(String subtype) => [
    for (final m in written)
      if (m['type'] == 'control_request' &&
          ((m['request'] as Map)['subtype'] == subtype))
        (m['request'] as Map).cast<String, Object?>(),
  ];

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
    if (message['type'] != 'control_request') return;
    push({
      'type': 'control_response',
      'response': {
        'subtype': 'success',
        'request_id': message['request_id'],
        'response': const <String, Object?>{},
      },
    });
  }

  @override
  void close() => unawaited(_out.close());

  @override
  Future<void> get exited async {}
}

class _H {
  late Directory app;
  late List<_FakeCli> clis;
  late Workspace ws;
  late MemoryBotFolders folders;
  late Bots bots;
  late Bot bot;
  var now = DateTime(2026, 12, 31, 8, 43, 44);

  Future<void> boot() async {
    app = Directory.systemTemp.createTempSync('wake-clear-');
    clis = [];
    late KernelDescriptor desc;
    desc = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      create: (ctx) => ClaudeCodeKernel(
        desc,
        ctx,
        start: (_) async {
          final c = _FakeCli();
          clis.add(c);
          return c;
        },
      ),
    );
    folders = MemoryBotFolders();
    ws = Workspace(kernels: [desc], projects: [Project('app', app.path)]);
    bots = Bots(
      workspace: ws,
      folders: folders,
      store: MemoryPreferenceStore(),
      clock: () => now,
      computer: () async => 'Test',
    );
    bots.hasPhone = () => true;
    addTearDown(() {
      bots.dispose();
      ws.dispose();
      if (app.existsSync()) app.deleteSync(recursive: true);
    });
    await bots.start();
    final assistant = bots.bots.first;
    bot = bots.save(
      id: assistant.id,
      name: assistant.name,
      identity: assistant.identity,
      abilities: {...assistant.abilities, BotAbility.proactive},
      by: assistant,
    );
    bots.setWatchRules(bot, const [
      BotWatchRule(
        kinds: {BotEventKind.done, BotEventKind.failed},
        action: BotWatchAction.tell,
      ),
    ]);
  }

  Future<void> settle() async {
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await pumpEventQueue();
  }

  Future<({AgentThread agent, _FakeCli cli})> agent(
    String text, {
    bool fail = false,
  }) async {
    final agent = ws.startAgent(ws.projectAt(app.path));
    return (agent: agent, cli: await turn(agent, text, fail: fail));
  }

  Future<_FakeCli> turn(
    AgentThread agent,
    String text, {
    bool fail = false,
    _FakeCli? cli,
  }) async {
    agent.session.send(ComposerMessage(text: text));
    await settle();
    ws.notifyListeners();
    await settle();
    final c = cli ?? clis.last;
    c.push({
      'type': 'result',
      'subtype': fail ? 'error_during_execution' : 'success',
      'is_error': fail,
      if (fail) 'result': 'boom',
    });
    await settle();
    ws.notifyListeners();
    await settle();
    return c;
  }

  void initBot(_FakeCli cli) {
    cli.push({
      'type': 'system',
      'subtype': 'init',
      'session_id': 'bot-session',
      'capabilities': ['interrupt_send_now_v1'],
    });
  }

  Future<void> startClear(_FakeCli cli, String wakeId, String clearId) async {
    final clearUser = cli.users.last;
    final texts = [
      for (final block in (clearUser['message'] as Map)['content'] as List)
        (block as Map)['text'] as String,
    ];
    cli
      ..push({
        'type': 'result',
        'subtype': 'error_during_execution',
        'is_error': true,
      })
      ..push({
        'type': 'command_lifecycle',
        'command_uuid': wakeId,
        'state': 'cancelled',
      })
      ..push({
        'type': 'user',
        'uuid': clearId,
        'isReplay': true,
        'message': {
          'role': 'user',
          'content': [
            for (final text in texts) {'type': 'text', 'text': text},
          ],
        },
      })
      ..push({
        'type': 'command_lifecycle',
        'command_uuid': clearId,
        'state': 'started',
      });
    await settle();
  }

  Future<void> endClear(_FakeCli cli) async {
    cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
    await settle();
    await settle();
  }

  Future<void> finishClear(_FakeCli cli, String wakeId, String clearId) async {
    await startClear(cli, wakeId, clearId);
    await endClear(cli);
  }

  /// Schedules a reminder due at [now], runs one agent event, and delivers
  /// both in one wake.
  Future<({_FakeCli cli, String wakeId, DateTime laterAt})> twoInOne() async {
    final laterAt = bots.later(
      bot,
      const Duration(seconds: 3),
      'one-shot-note',
    );
    await agent('old job');
    now = now.add(const Duration(seconds: 100));
    final before = clis.length;
    bots.deliver();
    await settle();
    expect(clis.length, greaterThan(before));
    final cli = clis.last;
    initBot(cli);
    await settle();
    expect(cli.userTexts, hasLength(1));
    final wake = cli.userTexts.single;
    expect(wake, contains('Since you last heard:'));
    expect(wake, contains('one-shot-note'));
    return (
      cli: cli,
      wakeId: cli.users.first['uuid'] as String,
      laterAt: laterAt,
    );
  }

  void expectWakeOnce(List<String> texts) {
    final wake = texts.join('\n');
    expect('Since you last heard:'.allMatches(wake).length, 1);
    expect('one-shot-note'.allMatches(wake).length, 1);
    expect(bots.laters(bot), isEmpty);
  }
}

void main() {
  for (final cmd in ['/clear', '/new', '/compact', '/compact keep summary']) {
    test('$cmd cut-in restores event and reminder once', () async {
      final h = _H();
      await h.boot();
      final (:cli, :wakeId, laterAt: _) = await h.twoInOne();
      final session = h.bots.threadFor(h.bot).session;
      final clearId = session.send(
        ComposerMessage(text: cmd),
        now: true,
        fromUser: true,
      );
      expect(clearId, isNotNull);
      await h.settle();
      expect(cli.requests('interrupt'), isNotEmpty);

      await h.finishClear(cli, wakeId, clearId!);
      // deliver() may wait for the pacer timer unless triggered or due immediately.
      h.now = h.now.add(const Duration(seconds: 100));
      h.bots.deliver();
      await h.settle();
      expect(cli.userTexts, hasLength(3));
      final post = cli.userTexts.skip(2).toList();
      expect(post, hasLength(1));
      h.expectWakeOnce(post);
    });
  }

  test(
    'newer event for same agent replaces the older restored event',
    () async {
      final h = _H();
      await h.boot();
      final (:agent, cli: agentCli) = await h.agent('old job', fail: true);
      h.now = h.now.add(const Duration(seconds: 100));
      final before = h.clis.length;
      h.bots.deliver();
      await h.settle();
      expect(h.clis.length, greaterThan(before));
      final cli = h.clis.last;
      h.initBot(cli);
      await h.settle();
      expect(cli.userTexts.single, contains('failed:'));
      final wakeId = cli.users.first['uuid'] as String;

      final clearId = h.bots
          .threadFor(h.bot)
          .session
          .send(ComposerMessage(text: '/clear'), now: true, fromUser: true)!;
      await h.settle();
      await h.startClear(cli, wakeId, clearId);

      // While the clearing turn runs, the same agent finishes a newer turn.
      await h.turn(agent, 'new job', cli: agentCli);
      h.now = h.now.add(const Duration(seconds: 100));

      await h.endClear(cli);
      h.bots.deliver();
      await h.settle();
      expect(cli.userTexts, hasLength(3));
      final post = cli.userTexts.skip(2).toList();
      expect(post, hasLength(1));
      expect(post.single, contains('done:'));
      expect(post.single, isNot(contains('failed:')));
    },
  );

  test('normal turn finish then /clear does not resend', () async {
    final h = _H();
    await h.boot();
    final (:cli, wakeId: _, laterAt: _) = await h.twoInOne();
    cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
    await h.settle();
    expect(h.bots.threadFor(h.bot).session.isStreaming, isFalse);

    final clearId = h.bots
        .threadFor(h.bot)
        .session
        .send(ComposerMessage(text: '/clear'), now: true, fromUser: true);
    await h.settle();
    if (clearId != null) {
      cli.push({'type': 'result', 'subtype': 'success', 'is_error': false});
      await h.settle();
    }
    h.now = h.now.add(const Duration(seconds: 100));
    h.bots.deliver();
    await h.settle();
    expect(cli.userTexts, hasLength(2));
    expect(cli.userTexts.skip(1).join('\n'), isNot(contains('one-shot-note')));
    expect(
      cli.userTexts.skip(1).join('\n'),
      isNot(contains('Since you last heard:')),
    );
  });

  test('two consecutive /clear cut-ins restore once, not doubled', () async {
    final h = _H();
    await h.boot();
    final (:cli, :wakeId, laterAt: _) = await h.twoInOne();
    final session = h.bots.threadFor(h.bot).session;
    final c1 = session.send(
      ComposerMessage(text: '/clear'),
      now: true,
      fromUser: true,
    )!;
    await h.settle();
    await h.startClear(cli, wakeId, c1);
    final c2 = session.send(
      ComposerMessage(text: '/clear'),
      now: true,
      fromUser: true,
    )!;
    await h.settle();
    expect(cli.requests('interrupt').length, greaterThanOrEqualTo(2));
    await h.startClear(cli, c1, c2);
    await h.endClear(cli);
    h.now = h.now.add(const Duration(seconds: 100));
    h.bots.deliver();
    await h.settle();
    expect(cli.userTexts, hasLength(4));
    final post = cli.userTexts.skip(3).toList();
    expect(post, hasLength(1));
    h.expectWakeOnce(post);
  });

  test('user stop does not resend wake items', () async {
    final h = _H();
    await h.boot();
    final (:cli, wakeId: _, laterAt: _) = await h.twoInOne();
    h.bots.threadFor(h.bot).session.stop();
    await h.settle();
    h.now = h.now.add(const Duration(minutes: 2));
    h.bots.deliver();
    await h.settle();
    expect(cli.userTexts, hasLength(1));
  });

  test('clearChat brings nothing back', () async {
    final h = _H();
    await h.boot();
    final (:cli, wakeId: _, laterAt: _) = await h.twoInOne();
    h.bots.clearChat(h.bot);
    await h.settle();
    h.now = h.now.add(const Duration(minutes: 2));
    h.bots.deliver();
    await h.settle();
    expect(h.bots.laters(h.bot), isEmpty);
    expect(cli.userTexts, hasLength(1));
  });

  test('proactive off drops the in-flight wake', () async {
    final h = _H();
    await h.boot();
    final (:cli, :wakeId, laterAt: _) = await h.twoInOne();
    final clearId = h.bots
        .threadFor(h.bot)
        .session
        .send(ComposerMessage(text: '/clear'), now: true, fromUser: true)!;
    await h.settle();
    await h.startClear(cli, wakeId, clearId);
    h.bot = h.bots.save(
      id: h.bot.id,
      name: h.bot.name,
      identity: h.bot.identity,
      abilities: {...h.bot.abilities}..remove(BotAbility.proactive),
      by: h.bot,
    );
    expect(h.bot.can(BotAbility.proactive), isFalse);
    h.bots.hasPhone = () => false;
    await h.endClear(cli);
    expect(h.bots.laters(h.bot), isEmpty);

    h.bots.hasPhone = () => true;
    h.now = h.now.add(const Duration(minutes: 2));
    h.bots.deliver();
    await h.settle();
    expect(cli.userTexts, hasLength(2));
  });

  test(
    'untouched future reminders stay intact when due reminder is restored',
    () async {
      final h = _H();
      await h.boot();
      final otherAt = h.bots.later(
        h.bot,
        const Duration(hours: 2),
        'future-note',
      );
      final (:cli, :wakeId, :laterAt) = await h.twoInOne();
      final clearId = h.bots
          .threadFor(h.bot)
          .session
          .send(ComposerMessage(text: '/clear'), now: true, fromUser: true)!;
      await h.settle();
      await h.startClear(cli, wakeId, clearId);
      h.bots.hasPhone = () => false;
      await h.endClear(cli);

      final laters = h.bots.laters(h.bot);
      expect(laters.where((l) => l.note == 'one-shot-note').single.at, laterAt);
      expect(laters.where((l) => l.note == 'future-note').single.at, otherAt);
    },
  );

  test('LATER.md free-form lines are kept when a wake is restored', () async {
    final h = _H();
    await h.boot();
    final (:cli, :wakeId, laterAt: _) = await h.twoInOne();
    final clearId = h.bots
        .threadFor(h.bot)
        .session
        .send(ComposerMessage(text: '/clear'), now: true, fromUser: true)!;
    await h.settle();
    await h.startClear(cli, wakeId, clearId);
    final path = p.join(h.bot.folder, BotFiles.later);
    h.folders.writeFile(path, Uint8List.fromList(utf8.encode('mine\n')));
    h.bots.hasPhone = () => false;
    await h.endClear(cli);

    final text = utf8.decode(h.folders.readFile(path)!);
    expect(text, contains('mine\n'));
    expect(h.bots.laters(h.bot).single.note, 'one-shot-note');
  });
}
