import 'package:bao_link/bao_link.dart';
import 'package:baocode/bots/bot_folders.dart';
import 'package:baocode/bots/bot_groups.dart';
import 'package:baocode/bots/bots.dart';
import 'package:baocode/chat/chat_session.dart' show ComposerMessage;
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/link/workspace_bridge.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kernel_test.dart' show FakeCli;
import 'workspace_bridge_test.dart' show peers;

/// What the user writes a bot in private from the phone is read at once; a
/// group's, a project agent's and what the app sends wait as before.
void main() {
  final clis = <FakeCli>[];
  late Workspace workspace;
  late Bots bots;
  late WorkspaceBridge bridge;

  setUp(() async {
    clis.clear();
    late final KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      catalog: _EmptyCatalog(),
      create: (context) => ClaudeCodeKernel(
        descriptor,
        context,
        start: (_) async {
          clis.add(FakeCli());
          return clis.last;
        },
        providerEnvironment: (_, _) async => const {},
      ),
    );
    workspace = Workspace(
      projects: const [Project('p', '/p')],
      kernels: [descriptor],
    );
    bots = Bots(workspace: workspace, folders: MemoryBotFolders());
    await bots.start();
    bots.groups.tell = (_, _, _) {};
    final (_, desktop) = await peers();
    bridge = WorkspaceBridge(
      workspace: workspace,
      peer: desktop,
      device: () => const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
      bots: bots,
    )..start();
    addTearDown(() {
      bridge.dispose();
      bots.dispose();
      workspace.dispose();
    });
  });

  Future<void> settle() async {
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await pumpEventQueue();
  }

  /// The CLI of the conversation just sent to, at work on it.
  Future<FakeCli> working({
    String? version,
    bool tool = true,
    bool sendsNow = true,
  }) async {
    await settle();
    final cli = clis.last
      ..push({
        'type': 'system',
        'subtype': 'init',
        'session_id': 's${clis.length}',
        'capabilities': [if (sendsNow) 'interrupt_send_now_v1'],
        'claude_code_version': ?version,
      })
      ..push({
        'type': 'assistant',
        'uuid': 'a${clis.length}',
        'message': {
          'id': 'm${clis.length}',
          'role': 'assistant',
          'content': [
            if (tool)
              {
                'type': 'tool_use',
                'id': 't${clis.length}',
                'name': 'Bash',
                'input': {'command': 'sleep 600'},
              }
            else
              {'type': 'text', 'text': 'Working on a long answer...'},
          ],
        },
      });
    await settle();
    return cli;
  }

  List<String> blocks(Map<String, Object?> message) => [
    for (final block in (message['message'] as Map)['content'] as List<Object?>)
      (block as Map)['text'] as String,
  ];

  Map<String, Object?>? interrupt(FakeCli cli) =>
      cli.requests('interrupt').firstOrNull;

  test('a bot\'s private chat: its turn is stopped for it', () async {
    final sent =
        (await bridge.handle(LinkMethods.send, {
              'bot': 'assistant',
              'text': 'first',
            }))!
            as Map;
    final cli = await working();

    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'two'});
    await settle();
    // By its conversation's id, as the phone sends one it has open.
    expect(cli.requests('interrupt'), [
      {
        'subtype': 'interrupt',
        'send_now': true,
        'message_uuid': cli.users.last['uuid'],
      },
    ]);
    expect(cli.users, hasLength(2));
    expect(sent['session'], isNotNull);
  });

  test('a bot\'s private chat on a CLI that hands the call over', () async {
    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'go'});
    final cli = await working(version: '2.1.287');

    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'two'});
    await settle();
    expect(cli.users.last['priority'], 'now');
    expect(cli.users.last['origin'], {'kind': 'human'});
    final told = blocks(cli.users.last);
    expect(told, hasLength(2));
    expect(told.first, contains('carry on with whatever was left'));
    expect(told.first, isNot(contains('stopped your turn')));
    expect(told.last, 'two');
    expect(cli.requests('interrupt'), isEmpty);
  });

  test(
    'three quick messages are all handed over in order, nothing stopped',
    () async {
      await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'go'});
      final cli = await working(version: '2.1.358');

      for (final text in ['two', 'three', 'four']) {
        await bridge.handle(LinkMethods.send, {
          'bot': 'assistant',
          'text': text,
        });
      }
      await settle();
      expect(
        [for (final m in cli.users.skip(1)) m['priority']],
        ['now', 'now', 'now'],
      );
      expect(
        [for (final m in cli.users.skip(1)) m['origin']],
        [
          {'kind': 'human'},
          {'kind': 'human'},
          {'kind': 'human'},
        ],
      );
      expect(
        [for (final m in cli.users.skip(1)) blocks(m).last],
        ['two', 'three', 'four'],
      );
      expect(cli.requests('interrupt'), isEmpty);
    },
  );

  test(
    'while the agent is writing a long answer it is handed over the same way',
    () async {
      await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'go'});
      final cli = await working(tool: false, version: '2.1.358');

      await bridge.handle(LinkMethods.send, {
        'bot': 'assistant',
        'text': 'two',
      });
      await settle();
      expect(cli.users.last['priority'], 'now');
      expect(cli.users.last['origin'], {'kind': 'human'});
      final told = blocks(cli.users.last);
      expect(told.first, contains('carry on with whatever was left'));
      expect(told.last, 'two');
      expect(cli.requests('interrupt'), isEmpty);
    },
  );

  test('an older CLI is stopped for it as before', () async {
    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'go'});
    final cli = await working(version: '2.1.286');

    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'two'});
    await settle();
    expect(cli.users.last['priority'], 'next');
    expect(cli.users.last['origin'], isNull);
    expect(interrupt(cli), {
      'subtype': 'interrupt',
      'send_now': true,
      'message_uuid': cli.users.last['uuid'],
    });
  });

  test('a version too large to parse falls back instead of breaking the '
      'listener', () async {
    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'go'});
    final cli = await working(version: '2.1.99999999999999999999999999');

    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'two'});
    await settle();
    expect(cli.users.last['priority'], 'next');
    expect(cli.users.last['origin'], isNull);
    expect(interrupt(cli), {
      'subtype': 'interrupt',
      'send_now': true,
      'message_uuid': cli.users.last['uuid'],
    });
  });

  test('a question waiting on the user is stopped for it as before', () async {
    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'go'});
    final cli = await working(version: '2.1.358');
    cli.push({
      'type': 'control_request',
      'request_id': 'mcp1',
      'request': {
        'subtype': 'elicitation',
        'mcp_server_name': 'tools',
        'message': 'Name?',
        'requested_schema': {
          'type': 'object',
          'properties': {
            'name': {'type': 'string'},
          },
        },
      },
    });
    await settle();

    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'two'});
    await settle();
    expect(cli.users.last['priority'], 'next');
    expect(cli.users.last['origin'], isNull);
    expect(interrupt(cli), {
      'subtype': 'interrupt',
      'send_now': true,
      'message_uuid': cli.users.last['uuid'],
    });
  });

  test('a slash command is stopped for it as before', () async {
    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'go'});
    final cli = await working(version: '2.1.358');

    await bridge.handle(LinkMethods.send, {
      'bot': 'assistant',
      'text': '/compact',
    });
    await settle();
    expect(cli.users.last['priority'], 'next');
    expect(cli.users.last['origin'], isNull);
    expect(interrupt(cli), {
      'subtype': 'interrupt',
      'send_now': true,
      'message_uuid': cli.users.last['uuid'],
    });
  });

  test('while compacting it stays queued', () async {
    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'go'});
    final cli = await working(version: '2.1.358');
    cli.push({'type': 'system', 'subtype': 'status', 'status': 'compacting'});
    await settle();

    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'two'});
    await settle();
    expect(cli.users.last['priority'], 'next');
    expect(cli.users.last['origin'], isNull);
    expect(cli.requests('interrupt'), isEmpty);
  });

  test('a CLI that cannot send now itself is left to its queue', () async {
    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'go'});
    final cli = await working(version: '2.1.286', sendsNow: false);

    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'two'});
    await settle();
    expect(cli.users.last['priority'], 'next');
    expect(cli.users.last['origin'], isNull);
    expect(cli.requests('interrupt'), isEmpty);
  });

  test('what the app or an agent sends the bot waits its turn', () async {
    await bridge.handle(LinkMethods.send, {'bot': 'assistant', 'text': 'go'});
    final cli = await working(version: '2.1.358');

    final session = bots.threadFor(bots.byId('assistant')!).session;
    session.send(const ComposerMessage(text: 'an app event'));
    await settle();
    expect(cli.users.last['priority'], 'next');
    expect(cli.users.last['origin'], isNull);
    expect(cli.requests('interrupt'), isEmpty);
    expect(blocks(cli.users.last).last, 'an app event');
  });

  test('a group\'s conversation is not stopped', () async {
    final assistant = bots.byId('assistant')!;
    final thread = workspace.startAgent(
      workspace.projectAt(BotGroups.memberFolder(assistant, 'g1')),
    );
    final sent =
        (await bridge.handle(LinkMethods.send, {
              'session': WorkspaceBridge.idOf(thread),
              'text': 'first',
            }))!
            as Map;
    final cli = await working(version: '2.1.358');

    await bridge.handle(LinkMethods.send, {
      'session': sent['session'],
      'text': 'two',
    });
    await settle();
    expect(cli.users.last['priority'], 'next');
    expect(cli.users.last['origin'], isNull);
    expect(cli.requests('interrupt'), isEmpty);
  });

  test('a project\'s agent is not stopped', () async {
    final sent =
        (await bridge.handle(LinkMethods.send, {
              'project': '/p',
              'text': 'first',
            }))!
            as Map;
    final cli = await working(version: '2.1.358');

    await bridge.handle(LinkMethods.send, {
      'session': sent['session'],
      'text': 'two',
    });
    await settle();
    // In afterTurn mode (#1809), a project agent holds follow-up prompts
    // until the active turn finishes instead of interrupting or sending early.
    expect(cli.users, hasLength(1));
    expect(cli.requests('interrupt'), isEmpty);
    expect(
      workspace.threads
          .singleWhere((t) => WorkspaceBridge.idOf(t) == sent['session'])
          .session
          .queued
          .length,
      1,
    );
  });
}

class _EmptyCatalog implements SessionCatalog {
  @override
  Future<List<ProjectRecord>> projects() async => const [];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => const [];

  @override
  Future<void> delete(String id) async {}
}
