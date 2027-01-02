import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:baocode/bots/bot.dart';
import 'package:baocode/bots/bot_files.dart';
import 'package:baocode/bots/bot_folders.dart';
import 'package:baocode/bots/bot_pacer.dart';
import 'package:baocode/bots/bot_permissions.dart';
import 'package:baocode/bots/bot_prompt.dart';
import 'package:baocode/bots/bot_tools.dart';
import 'package:baocode/bots/bot_watch.dart';
import 'package:baocode/bots/bots.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/queued_messages.dart';
import 'package:baocode/link/chat_codec.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/images/image_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:bao_link/bao_link.dart' show linkGroupLeastPasses;
import 'package:bao_remote/claude.dart' show ClaudeHistoryPage;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('a new bot runs on the first DeepSeek model offered; none, the '
      "app's", () {
    KernelOption model(String id, String label) =>
        KernelOption(id, label, Icons.circle, '');
    expect(
      Bots.newBotModelOf([
        model('sonnet', 'Sonnet'),
        model('@ds/deepseek-v4', 'DeepSeek V4'),
        model('@ds/deepseek-chat', 'DeepSeek Chat'),
      ]),
      '@ds/deepseek-v4',
    );
    expect(Bots.newBotModelOf([model('@x/m1', 'DeepSeek R1')]), '@x/m1');
    expect(Bots.newBotModelOf([model('sonnet', 'Sonnet')]), isNull);
  });

  group('BotSuggestions', () {
    List<String> notes(bool wanted, bool? told, {bool suggested = false}) =>
        BotSuggestions.notes(wanted: wanted, told: told, suggested: suggested);

    test('turned on: told in full, then a word with each message', () {
      expect(notes(true, null), [BotSuggestions.on]);
      expect(notes(true, false), [BotSuggestions.on]);
      expect(notes(true, true), [BotSuggestions.stillOn]);
    });

    test('turned off: told once, then nothing', () {
      expect(notes(false, true), [BotSuggestions.off]);
      expect(notes(false, false), isEmpty);
      expect(notes(false, null), isEmpty);
      // On before the app started again: its last reply still suggests.
      expect(notes(false, null, suggested: true), [BotSuggestions.off]);
    });
  });

  group('BotPacer', () {
    final start = DateTime(2026, 10, 29, 14);
    BotEvent event(String chat, BotEventKind kind, DateTime at) => BotEvent(
      chat: chat,
      title: 'Agent $chat',
      project: 'monad',
      kind: kind,
      at: at,
    );

    test('what comes close together is told at once, what needs the user '
        'first', () {
      final pacer = BotPacer();
      pacer
        ..add(event('a', BotEventKind.done, start))
        ..add(event('b', BotEventKind.failed, start.add(seconds(20))))
        ..add(event('c', BotEventKind.waiting, start.add(seconds(40))));
      expect(pacer.take(start.add(seconds(60))), isNull);
      final told = pacer.take(start.add(seconds(90)))!;
      expect(told.map((e) => e.chat), ['c', 'b', 'a']);
      expect(pacer.hasPending, isFalse);
    });

    test('an agent\'s latest only', () {
      final pacer = BotPacer()
        ..add(event('a', BotEventKind.waiting, start))
        ..add(event('a', BotEventKind.done, start.add(seconds(10))));
      final told = pacer.take(start.add(const Duration(minutes: 5)))!;
      expect(told.single.kind, BotEventKind.done);
    });

    test('told as soon as gathered, whatever the hour: the bot judges', () {
      final night = DateTime(2026, 10, 29, 23, 30);
      final pacer = BotPacer()..add(event('a', BotEventKind.failed, night));
      expect(pacer.dueAt(night), night.add(seconds(90)));
      expect(pacer.take(night.add(seconds(90))), isNotNull);
      // And again at once, of what came since.
      final later = night.add(minutes(2));
      pacer.add(event('b', BotEventKind.failed, later));
      expect(pacer.take(later.add(seconds(90))), isNotNull);
    });

    test('what was done long ago is not worth telling', () {
      final pacer = BotPacer()
        ..add(event('a', BotEventKind.done, start))
        ..add(event('b', BotEventKind.waiting, start));
      final told = pacer.take(start.add(const Duration(hours: 7)))!;
      expect(told.map((e) => e.chat), ['b']);
    });
  });

  group('what a bot is told', () {
    const bot = Bot(
      id: 'b',
      name: 'Mia',
      folder: '/bots/b',
      gender: 'female',
      signature: 'Tea first.',
      identity: 'An old friend, playful and kind.',
      style: 'Lowercase, lots of emoji.',
      abilities: {BotAbility.agents},
    );

    test('the rules first, then who the user made it', () {
      final told = botInstructions(bot, memory: 'Likes tea.');
      expect(told.indexOf('<bot_rules>'), 0);
      expect(told, contains('Keep strictly to the identity'));
      expect(told, contains('12356'));
      expect(told, contains('cannot approve or deny'));
      expect(
        told.indexOf('<bot_rules>'),
        lessThan(told.indexOf('An old friend')),
      );
      expect(told, contains('Your name is Mia.'));
      expect(told, contains('Your gender, as the user put it: female.'));
      expect(told, contains('Tea first.'));
      expect(told, contains('How you talk, in the user\'s words:'));
      expect(told, contains('Lowercase, lots of emoji.'));
      expect(told, contains('Likes tea.'));
    });

    test('all it is: its picture, when and where', () {
      final made = DateTime(2026, 10, 1, 9);
      final told = botInstructions(
        Bot(
          id: 'b',
          name: 'Mia',
          folder: '/bots/b',
          avatar: '🌸',
          created: made,
        ),
        memory: '',
        self: '- Grew up by the sea',
        computer: 'Leo 的 MacBook',
      );
      expect(
        told,
        contains(
          'Your picture (what the user sees beside your '
          'messages): the emoji 🌸.',
        ),
      );
      expect(told, contains('The user made you on Thursday 2026-10-01.'));
      expect(told, contains('("Leo 的 MacBook")'));
      // A person of its own, the same each time.
      expect(told, contains('<personality>'));
      expect(told, contains('Grew up by the sea'));
      // A picture of the user's choosing: looked at, if not noted.
      final pictured = botIdentity(
        const Bot(id: 'b', name: 'Mia', folder: '/b', avatar: 'avatar-1.png'),
      );
      expect(pictured, contains('bot_my_picture'));
      expect(
        botIdentity(const Bot(id: 'b', name: 'Mia', folder: '/b')),
        contains("your name's first letter"),
      );
    });

    test('when a bot was made, from its id if its card does not say', () {
      final at = DateTime(2026, 10, 29, 14);
      final id = 'b${at.microsecondsSinceEpoch.toRadixString(36)}';
      expect(BotFiles.read('/b/$id', '---\nname: x\n---\n')!.created, at);
      expect(
        BotFiles.read('/b/assistant', '---\nname: x\n---\n')!.created,
        isNull,
      );
    });

    test('what it may do, and may not', () {
      final told = botAbilities(bot);
      expect(told, contains('session_list'));
      expect(told, contains('session_stop'));
      // All an agent has, unless it only chats.
      expect(told, contains('You can work on the computer as an agent does'));
      expect(
        botAbilities(
          Bot(
            id: bot.id,
            name: bot.name,
            folder: bot.folder,
            abilities: bot.abilities,
            chatOnly: true,
          ),
        ),
        contains('You do not change files nor run commands'),
      );
      expect(
        botAbilities(const Bot(id: 'q', name: 'Q', folder: '/bots/q')),
        contains("You cannot see the user's agents"),
      );
      expect(told, contains('You cannot use the browser.'));
      // Pictures, every bot's.
      expect(told, contains('generate_image'));
    });

    test('what of Claude Code\'s it has: an agent\'s but what waits on the '
        'user at the computer; only chatting, the web\'s, the browser\'s by '
        'the tool search, no files, no commands', () {
      Bot bot(Set<BotAbility> abilities, {bool chatOnly = false}) => Bot(
        id: 'b1',
        name: 'Mia',
        folder: '/bots/b1',
        abilities: abilities,
        chatOnly: chatOnly,
      );
      // An agent's, but for what would wait on someone at the computer.
      final agent = BotPermissions.tools(bot({}));
      expect(agent, containsAll(['Bash', 'Read', 'Edit', 'ToolSearch']));
      for (final waits in [
        'AskUserQuestion',
        'EnterPlanMode',
        'ExitPlanMode',
        'Workflow',
        'EnterWorktree',
        'CronCreate',
        'ScheduleWakeup',
        'SendMessage',
      ]) {
        expect(agent, isNot(contains(waits)));
      }
      for (final abilities in [
        <BotAbility>{},
        {BotAbility.agents},
      ]) {
        expect(BotPermissions.tools(bot(abilities, chatOnly: true)), [
          'WebSearch',
          'WebFetch',
        ]);
      }
      expect(BotPermissions.tools(bot({BotAbility.browser}, chatOnly: true)), [
        'WebSearch',
        'WebFetch',
        'ToolSearch',
      ]);
      // Kept on its card; not said, all of it.
      final card = BotFiles.cardText(bot({}, chatOnly: true));
      expect(card, contains('chat_only: true'));
      expect(BotFiles.read('/bots/b1', card)!.chatOnly, isTrue);
      expect(
        BotFiles.read('/bots/b1', BotFiles.cardText(bot({})))!.chatOnly,
        isFalse,
      );
      // Writing first: on unless turned off, and only then said.
      final plain = BotFiles.cardText(bot({}));
      expect(plain, isNot(contains('writes_first')));
      expect(BotFiles.read('/bots/b1', plain)!.writesFirst, isTrue);
      final quiet = BotFiles.cardText(bot({}).copyWith(writesFirst: false));
      expect(quiet, contains('writes_first: false'));
      expect(BotFiles.read('/bots/b1', quiet)!.writesFirst, isFalse);
      // Its files not shown it: its tools keep them.
      final told = botInstructions(bot(BotAbility.values.toSet()), memory: '');
      expect(told, contains('bot_remember'));
      expect(told, contains('bot_edit_me'));
      expect(told, isNot(contains('<your_files>')));
      expect(told, contains('received/image-3.png'));
    });

    test('pictures: made with the image model, or said there is none', () {
      const painter = Bot(id: 'p', name: 'Pia', folder: '/bots/p');
      expect(botAbilities(painter), contains('generate_image'));
      expect(
        botAbilities(painter, imageModel: false),
        contains('no image model turned on'),
      );
      // Emoji, not the app's stickers; pictures of its own.
      expect(botChatStyle, contains('emoji'));
      expect(botChatStyle, isNot(contains('bot_send_sticker')));
      expect(botChatStyle, contains('bot_send_image'));
    });

    test('a chat from the bot_say tool\'s days is told it is gone', () {
      expect(
        botChatStyle,
        contains(
          'Earlier in this chat you may have sent messages with a '
          'bot_say tool',
        ),
      );
      expect(botChatStyle, contains('Those tools are gone'));
    });
  });

  group('Bots', () {
    final launches = <ClaudeLaunch>[];
    late KernelDescriptor kernel;
    kernel = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      create: (context) => ClaudeCodeKernel(
        kernel,
        context,
        start: (launch) {
          launches.add(launch);
          return MockClaudeCodeTransport.start(launch);
        },
      ),
    );
    late Workspace workspace;
    late Bots bots;
    late MemoryBotFolders folders;
    late MemoryPreferenceStore store;
    late DateTime now;
    late String app;

    setUp(() async {
      launches.clear();
      app = Directory.systemTemp.createTempSync('bots-app').path;
      addTearDown(() => Directory(app).deleteSync(recursive: true));
      workspace = Workspace(kernels: [kernel], projects: [Project('app', app)]);
      folders = MemoryBotFolders();
      store = MemoryPreferenceStore();
      now = DateTime(2026, 10, 29, 14);
      bots = Bots(
        workspace: workspace,
        folders: folders,
        store: store,
        chinese: true,
        clock: () => now,
        computer: () async => 'Leo 的 MacBook',
      );
      await bots.start();
    });

    tearDown(() {
      bots.dispose();
      workspace.dispose();
    });

    Future<List<String>> offered(String cwd) async {
      final answer = await ClaudeSdkTools.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/list',
      }, ClaudeSdkCall(cwd: cwd));
      return [
        for (final tool
            in ((answer['result'] as Map)['tools'] as List).cast<Map>())
          tool['name'] as String,
      ];
    }

    /// What the app told [bot]: its notes in its conversation.
    List<String> notes(Bot bot) {
      final session = bots.threadFor(bot).session;
      return [
        for (var i = 0; i < session.itemCount; i++)
          if (session.itemAt(i) case final UserMessageItem item)
            ?ChatCodec.botEvent(item),
      ];
    }

    /// The assistant, told of every agent: the user turned it on.
    Bot toldOfAll() {
      final assistant = bots.bots.single;
      return bots.save(
        id: assistant.id,
        name: assistant.name,
        identity: assistant.identity,
        abilities: {...assistant.abilities, BotAbility.proactive},
        // Not told of it, a turn of its own.
        by: assistant,
      );
    }

    test('a failure to keep the bots\' preferences is caught, the next '
        'tried', () async {
      bots.dispose();
      final failing = _FailingBotStore();
      bots = Bots(
        workspace: workspace,
        folders: folders,
        store: failing,
        clock: () => now,
        computer: () async => 'Test computer',
      );
      await bots.start();
      final bot = bots.bots.single;
      final thread = workspace.startAgent(workspace.projectAt(app));
      bots.watch(bot, thread);
      await pumpEventQueue();
      expect(failing.writes, 1);
      expect(bots.watching(bot), [BotTools.idOf(thread)]);
      bots.watch(bot, thread);
      await pumpEventQueue();
      expect(failing.writes, 2);
    });

    test('start with the assistant, its abilities on but being told of '
        'every agent, kept', () async {
      final assistant = bots.bots.single;
      expect(assistant.assistant, isTrue);
      expect(assistant.name, '小宝');
      expect(assistant.abilities, {BotAbility.agents, BotAbility.browser});
      // Its card, a file of its folder.
      final card = utf8.decode(folders.files['${assistant.folder}/BOT.md']!);
      expect(card, contains('name: 小宝'));
      expect(card, contains('agents: true'));
      expect(card, contains('proactive: false'));
      expect(card, isNot(contains('files:')));
      expect(card, contains('assistant: true'));
      expect(store.preferences, isNot(contains('bots')));
    });

    test('a bot\'s conversation never shows on the desktop', () {
      final thread = bots.threadFor(bots.bots.single);
      final shown = workspace.current;
      workspace.select(thread);
      expect(workspace.current, shown);
      // Shown before the bots were (kept from the last run): no longer.
      final setup = workspace.agentSetup;
      final root = workspace.appFolderRoot;
      workspace
        ..agentSetup = null
        ..appFolderRoot = null;
      workspace.select(thread);
      expect(workspace.current, thread);
      workspace
        ..appFolderRoot = root
        ..agentSetup = setup;
      expect(workspace.grid.contains(thread), isFalse);
      expect(workspace.current, isNot(thread));
      expect(workspace.current!.project.path, app);
    });

    test('a bot\'s folder is no project of the sidebar\'s', () {
      final bot = bots.bots.single;
      final thread = bots.threadFor(bot);
      expect(workspace.isHidden(thread.project), isTrue);
      expect(workspace.listsInSidebar(thread), isFalse);
      expect(bots.threadFor(bot), same(thread));
      expect(workspace.agentSetup!(bot.folder)!.settings, Bots.settings);
      // A folder left behind, its bot gone: still the app's own, no
      // project of the sidebar's (nor of the phone's).
      expect(workspace.isAppFolder('/bots/left-behind'), isTrue);
      expect(workspace.isAppFolder('/elsewhere'), isFalse);
      expect(
        workspace.sidebarProjects.map((project) => project.path),
        isNot(contains('/bots/left-behind')),
      );
      // Named by none of what it is told.
      thread.session.send(const ComposerMessage(text: '<bao-event>x'));
      workspace.notifyListeners();
      expect(thread.title, isNot(contains('bao-event')));
      expect(workspace.agentSetup!(app), isNull);
    });

    test('the bots\' folders are off the sidebar as soon as they start, '
        'nothing waited for first', () async {
      final fresh = Workspace(kernels: [kernel]);
      addTearDown(fresh.dispose);
      final named = Completer<String?>();
      final starting = Bots(
        workspace: fresh,
        folders: MemoryBotFolders(),
        store: MemoryPreferenceStore(),
        computer: () => named.future,
      );
      addTearDown(starting.dispose);
      final started = starting.start();
      // The computer's name not told yet: the sidebar shows meanwhile.
      expect(fresh.isAppFolder('/bots/left-behind'), isTrue);
      named.complete('Leo 的 MacBook');
      await started;
    });

    test('a bot deleted: every session kept of it gone, its groups\' of '
        'before too; not another\'s', () async {
      final catalog = _KeptSessions({
        '/bots/b1': ['s1', 's2'],
        '/bots/b1/groups/g1': ['s3'],
        '/bots/b10': ['s4'],
        app: ['s5'],
      });
      final kept = Workspace(
        kernels: [
          KernelDescriptor(
            id: 'claude-code',
            label: 'Claude Code',
            icon: Icons.auto_awesome_rounded,
            description: '',
            create: kernel.create,
            catalog: catalog,
          ),
        ],
        projects: [Project('app', app)],
      );
      addTearDown(kept.dispose);
      final own = Bots(workspace: kept, folders: MemoryBotFolders());
      Bots.stopping = Duration.zero;
      addTearDown(() => Bots.stopping = const Duration(seconds: 3));
      await own.forgetSessions('/bots/b1');
      expect(catalog.deleted, unorderedEquals(['s1', 's2', 's3']));
    });

    test('what is said with the user, in its timeline once its turn is '
        'done', () async {
      final bot = bots.bots.single;
      final session = bots.threadFor(bot).session;
      session.send(const ComposerMessage(text: '在吗'));
      for (var i = 0; i < 300 && !session.isStreaming; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      session.stop();
      for (var i = 0; i < 300 && bots.timeline(bot).count == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(bots.timeline(bot).lines.first, '- 14:00 [私聊] 用户: 在吗');
      expect(bots.unread(bot), 0);
    });

    test('when its chat with the user went on: not when a group did', () async {
      final bot = bots.bots.single;
      final session = bots.threadFor(bot).session;
      Future<void> told(String text) async {
        final had = session.itemCount;
        session.send(ComposerMessage(text: text));
        for (var i = 0; i < 300 && session.itemCount == had; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        session.stop();
        for (var i = 0; i < 300 && session.isStreaming; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }

      expect(bots.chattedAt(bot), isNull);
      await told(
        botEventMessage('[group g1] The group chat "Team": you.\nNew in it.'),
      );
      expect(bots.chattedAt(bot), isNull);
      final before = DateTime.now();
      await told('在吗');
      expect(bots.chattedAt(bot), isNotNull);
      expect(bots.chattedAt(bot)!.isBefore(before), isFalse);
    });

    test('its agent is told who it is, with all an agent has', () async {
      final bot = bots.bots.single;
      bots.threadFor(bot).session.send(const ComposerMessage(text: '在吗'));
      for (var i = 0; i < 50 && launches.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final launch = launches.single;
      expect(launch.cwd, bot.folder);
      expect(launch.instructions, contains('<bot_rules>'));
      expect(launch.instructions, contains('小宝'));
      // Its prompt in place of a coding agent's: none of the chat's notes
      // on citing code either.
      expect(launch.ownPrompt, isTrue);
      expect(launch.arguments, contains('--system-prompt'));
      expect(launch.arguments, isNot(contains('--append-system-prompt')));
      expect(launch.arguments.join(' '), isNot(contains('<citing_code>')));
      // What the user writes meanwhile, taken up as it talks.
      expect(
        workspace.agentSetup!(bot.folder)!.workspace().queuedMessages,
        QueuedMessages.duringTurn,
      );
      // Full access, nothing asked: the CLI accepting edits, the rest
      // approved by the kernel, what the CLI would ask about too.
      expect(launch.permissionMode, 'acceptEdits');
      expect(
        workspace.agentSetup!(bot.folder)!.workspace().approvesAll,
        isTrue,
      );
      expect(launch.sdkServers, [ClaudeSdkTools.server]);
      // An agent's tools, but for what would wait on the user at the
      // computer; the user's MCP servers too, as an agent's.
      expect(launch.tools, BotPermissions.agentTools);
      expect(launch.arguments, contains('--tools'));
      expect(launch.arguments, isNot(contains('--strict-mcp-config')));
      // Nothing it is made to ask about.
      expect(
        (launch.settings['permissions'] as Map?)?.containsKey('ask'),
        isNot(true),
      );
      // No project of its own: it works where the conversation takes it.
      expect(launch.directories, isEmpty);
    });

    test(
      'a bot is offered its abilities\' tools; a project\'s agent none',
      () async {
        final assistant = bots.bots.single;
        final its = await offered(assistant.folder);
        expect(its, containsAll(['session_list', 'session_stop']));
        // Its tools as well as its files: they keep the same.
        for (final tool in [
          'bot_remember',
          'bot_later',
          'bot_cancel_later',
          'bot_my_picture',
          'bot_user_picture',
          'bot_list_bots',
          'bot_save_bot',
          'bot_delete_bot',
          'bot_edit_me',
        ]) {
          expect(its, contains(tool));
        }
        // A project's agent: the session tools alone, none of the bots'.
        expect(await offered(app), everyElement(isNot(startsWith('bot_'))));

        // A new one may do nothing until the user says.
        final mia = bots.save(
          name: 'Mia',
          identity: '',
          abilities: {BotAbility.agents},
        );
        final hers = await offered(mia.folder);
        expect(
          hers,
          containsAll(['session_list', 'session_read', 'session_stop']),
        );
        expect(hers, contains('bot_remember'));
        final none = bots.save(name: 'Quiet', identity: '', abilities: {});
        expect(await offered(none.folder), [
          'bot_later',
          'bot_cancel_later',
          'bot_send_image',
          'bot_remember',
          'bot_send',
          'bot_my_picture',
          'bot_user_picture',
          'bot_edit_me',
        ]);
        // The assistant's alone: its contacts looked after.
        expect(await offered(mia.folder), isNot(contains('bot_list_bots')));
        // Nor called, though named.
        final refused = await ClaudeSdkTools.handle({
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': {'name': 'session_list', 'arguments': <String, Object?>{}},
        }, ClaudeSdkCall(cwd: none.folder));
        expect((refused['result'] as Map)['isError'], isTrue);
      },
    );

    test('bots are changed and deleted; the assistant stays', () {
      final mia = bots.save(name: ' Mia ', identity: 'x', abilities: {});
      expect(mia.name, 'Mia');
      final changed = bots.save(
        id: mia.id,
        name: 'Mia',
        avatar: '🌸',
        identity: 'y',
        abilities: {BotAbility.proactive},
        proactive: const BotProactive(perDay: 0),
      );
      expect(changed.avatar, '🌸');
      expect(bots.byId(mia.id)!.proactive.perDay, 0);
      bots.delete(mia.id);
      expect(bots.byId(mia.id), isNull);
      expect(folders.made, isNot(contains(mia.folder)));
      expect(() => bots.delete('assistant'), throwsStateError);
      expect(
        () => bots.save(name: ' ', identity: '', abilities: {}),
        throwsArgumentError,
      );
    });

    test('who it is, all the user wrote, kept; its model too', () async {
      final mia = bots.save(
        name: 'Mia',
        gender: ' female ',
        signature: 'Tea first.',
        identity: 'An old friend.',
        style: 'Short.',
        abilities: {},
      );
      expect(
        (mia.gender, mia.signature, mia.style),
        ('female', 'Tea first.', 'Short.'),
      );
      bots.setModel(mia, 'opus');
      expect(workspace.agentSetup!(mia.folder)!.settings, {
        ...Bots.settings,
        'model': 'opus',
      });
      await pumpEventQueue();
      final kept = BotFiles.read(
        mia.folder,
        utf8.decode(folders.files['${mia.folder}/BOT.md']!),
        style: utf8.decode(folders.files['${mia.folder}/STYLE.md']!),
      )!;
      expect(
        (kept.gender, kept.signature, kept.style, kept.model),
        ('female', 'Tea first.', 'Short.', 'opus'),
      );
    });

    test('its picture: kept in its folder, named by what it shows', () {
      final png = Uint8List.fromList([137, 80, 78, 71, 1, 2, 3]);
      final mia = bots.save(
        name: 'Mia',
        identity: '',
        abilities: {},
        avatarImage: (bytes: png, type: 'image/png'),
      );
      expect(mia.avatar, matches(RegExp(r'^avatar-[0-9a-f]{12}\.png$')));
      expect(isAvatarImage(mia.avatar), isTrue);
      expect(folders.files[mia.avatarFile], png);
      expect(bots.avatarImage(mia), (bytes: png, type: 'image/png'));

      // Kept as it is, by its name; not another file by a name.
      final kept = bots.save(
        id: mia.id,
        name: 'Mia',
        avatar: mia.avatar,
        identity: 'x',
        abilities: {},
      );
      expect(kept.avatar, mia.avatar);
      expect(
        bots
            .save(
              id: mia.id,
              name: 'Mia',
              avatar: 'avatar-000000000000.png',
              identity: 'x',
              abilities: {},
            )
            .avatar,
        isNull,
      );
      // An emoji in its place: the file gone.
      final again = bots.save(
        id: mia.id,
        name: 'Mia',
        identity: '',
        abilities: {},
        avatarImage: (bytes: png, type: 'image/png'),
      );
      final emoji = bots.save(
        id: mia.id,
        name: 'Mia',
        avatar: '🌸',
        identity: '',
        abilities: {},
      );
      expect(emoji.avatar, '🌸');
      expect(folders.files, isNot(contains(again.avatarFile)));
      expect(bots.avatarImage(emoji), isNull);
    });

    test('pictures are made by those that may, the model not asked', () async {
      ClaudeSdkTools.register(
        ClaudeSdkTool(
          name: ImageTools.name,
          description: '',
          inputSchema: const {'type': 'object'},
          run: (input, call) async => '',
        ),
      );
      addTearDown(() => ClaudeSdkTools.unregister(ImageTools.name));
      final assistant = bots.bots.single;
      expect(await offered(assistant.folder), contains(ImageTools.name));
      final mia = bots.save(name: 'Mia', identity: '', abilities: {});
      expect(await offered(mia.folder), contains(ImageTools.name));
      // No one at the computer to pick the model for it.
      expect(ClaudeSdkTools.asksUser(assistant.folder), isFalse);
      expect(ClaudeSdkTools.asksUser(app), isTrue);
    });

    test('it sends pictures from the web', () async {
      Future<Map> call(
        Bot bot,
        String tool,
        Map<String, Object?> input,
      ) async =>
          (await ClaudeSdkTools.handle({
                'jsonrpc': '2.0',
                'id': 4,
                'method': 'tools/call',
                'params': {'name': tool, 'arguments': input},
              }, ClaudeSdkCall(cwd: bot.folder)))['result']
              as Map;
      final assistant = bots.bots.single;
      // No stickers of the app's now: emoji in its messages.
      expect(
        await offered(assistant.folder),
        isNot(contains('bot_send_sticker')),
      );
      expect(
        (await call(assistant, 'bot_send_image', {
          'url': 'https://example.com/cat.png',
        }))['isError'],
        isNot(isTrue),
      );
      expect(
        (await call(assistant, 'bot_send_image', {
          'url': 'file:///etc/x',
        }))['isError'],
        isTrue,
      );
    });

    Future<Map> call(Bot bot, String tool, Map<String, Object?> input) async =>
        (await ClaudeSdkTools.handle({
              'jsonrpc': '2.0',
              'id': 5,
              'method': 'tools/call',
              'params': {'name': tool, 'arguments': input},
            }, ClaudeSdkCall(cwd: bot.folder)))['result']
            as Map;

    test('it looks after the agents with the session tools', () async {
      final assistant = bots.bots.single;
      String text(Map result) =>
          ((result['content'] as List).single as Map)['text'] as String;

      // Never behind the tool search, which one that only chats lacks.
      final listed = await ClaudeSdkTools.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/list',
      }, ClaudeSdkCall(cwd: assistant.folder));
      final tools = ((listed['result'] as Map)['tools'] as List).cast<Map>();
      expect(tools.firstWhere((t) => t['name'] == 'session_new')['_meta'], {
        'anthropic/alwaysLoad': true,
      });

      // No project of its own to start one in.
      final unnamed = await call(assistant, 'session_new', {'text': 'Fix it'});
      expect(unnamed['isError'], isTrue);
      expect(text(unnamed), contains('Name its project'));

      final started = await call(assistant, 'session_new', {
        'project': 'app',
        'text': 'Fix the tests',
      });
      expect(started['isError'], isNot(true));
      final agent = workspace.threads.singleWhere(
        (thread) => !bots.isBotThread(thread),
      );
      expect(agent.project.path, app);
      // Told of it as its rules say: not at all, those off.
      expect(bots.watching(assistant), [BotTools.idOf(agent)]);
      expect(text(started), contains('You are not told of it'));
      // From it, by its name.
      final sent = agent.session.itemAt(0) as UserMessageItem;
      expect(sent.fromAgent, assistant.name);
      expect(sent.text, 'Fix the tests');

      expect(
        text(await call(assistant, 'session_list', {'mine': true})),
        allOf(contains(BotTools.idOf(agent)), contains('yours')),
      );
      // Its own conversation none of them.
      expect(
        text(await call(assistant, 'session_list', {})),
        isNot(contains(assistant.folder)),
      );
    });

    test('it goes on in its conversation of the last run', () async {
      // The kernels' sessions read slowly, as Claude Code's all are.
      final listed = Completer<List<ProjectRecord>>();
      final slow = KernelDescriptor(
        id: kernel.id,
        label: kernel.label,
        icon: kernel.icon,
        description: kernel.description,
        create: kernel.create,
        catalog: _Catalog(listed.future),
      );
      final loading = Workspace(
        kernels: [slow],
        projects: [Project('app', app)],
      )..load();
      addTearDown(loading.dispose);
      final later = Bots(
        workspace: loading,
        folders: MemoryBotFolders(),
        store: MemoryPreferenceStore(),
        chinese: true,
        clock: () => now,
        computer: () async => 'Leo 的 MacBook',
      );
      addTearDown(later.dispose);
      final started = later.start();
      await pumpEventQueue();
      expect(loading.threads, isEmpty);
      listed.complete([
        ProjectRecord(
          path: '/bots/assistant',
          sessions: [
            SessionRecord(
              id: 'kept',
              title: '在吗',
              updatedAt: now.subtract(const Duration(hours: 1)),
              cwd: '/bots/assistant',
            ),
          ],
        ),
      ]);
      await started;
      final assistant = later.bots.single;
      expect(later.threadOf(assistant)!.record?.id, 'kept');
      expect([
        for (final t in loading.threads)
          if (t.project.path == assistant.folder) t,
      ], hasLength(1));
    });

    test('its chat read again as the app starts, and read further back, '
        'is nothing new', () async {
      Map<String, Object?> turn(String id) => {
        'type': 'assistant',
        'uuid': 'a-$id',
        'message': {
          'id': 'm-$id',
          'role': 'assistant',
          'model': 'claude-opus-5-5',
          'content': [
            {'type': 'text', 'text': '<bot_say>$id</bot_say>'},
          ],
        },
      };
      final reading = Completer<void>();
      late final KernelDescriptor reads;
      reads = KernelDescriptor(
        id: kernel.id,
        label: kernel.label,
        icon: kernel.icon,
        description: kernel.description,
        catalog: _Catalog(
          Future.value([
            ProjectRecord(
              path: '/bots/assistant',
              sessions: [
                SessionRecord(
                  id: 'kept',
                  title: '在吗',
                  updatedAt: now.subtract(const Duration(hours: 1)),
                  cwd: '/bots/assistant',
                ),
              ],
            ),
          ]),
        ),
        create: (context) => ClaudeCodeKernel(
          reads,
          context,
          start: MockClaudeCodeTransport.start,
          readHistoryPage: (session, {required turns, before}) async {
            if (before == null) {
              await reading.future;
              return ClaudeHistoryPage([
                turn('b4'),
                turn('b5'),
              ], earlier: 'a-b4');
            }
            return ClaudeHistoryPage([turn('b1'), turn('b2'), turn('b3')]);
          },
        ),
      );
      final kept = Workspace(kernels: [reads], projects: [Project('app', app)])
        ..load();
      addTearDown(kept.dispose);
      final later = Bots(
        workspace: kept,
        folders: MemoryBotFolders(),
        store: MemoryPreferenceStore(),
        chinese: true,
        clock: () => now,
        computer: () async => 'Leo 的 MacBook',
      );
      addTearDown(later.dispose);
      await later.start();
      final assistant = later.bots.single;
      final session = later.threadFor(assistant).session;
      for (var i = 0; i < 100 && !session.loadingHistory; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(session.loadingHistory, isTrue);
      // Asked while it is read (the phones', the pushes'): none yet.
      expect(later.unread(assistant), 0);
      reading.complete();
      for (var i = 0; i < 100 && session.loadingHistory; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(session.itemCount, greaterThan(0));
      expect(later.unread(assistant), 0);
      await session.loadEarlier();
      expect(session.prependedCount, greaterThan(0));
      expect(later.unread(assistant), 0);
    });

    test('it comes back later on its own, when it said', () async {
      final bot = bots.save(name: 'Mia', identity: '', abilities: {});
      final set = await call(bot, 'bot_later', {
        'seconds': 90 * 60,
        'note': 'Ask how the interview went',
      });
      expect(set['isError'], isNot(isTrue));
      expect('${set['content']}', contains('15:30'));
      expect(bots.laters(bot).single.at, DateTime(2026, 10, 29, 15, 30));
      // A line of its LATER.md.
      expect(
        utf8.decode(folders.files['${bot.folder}/LATER.md']!),
        '- 2026-10-29 15:30 Ask how the interview went\n',
      );
      // Not before its time.
      now = DateTime(2026, 10, 29, 15);
      bots.deliver();
      expect(bots.threadOf(bot)!.session.itemCount, 0);
      now = DateTime(2026, 10, 29, 15, 31);
      bots.deliver();
      final note = bots.threadOf(bot)!.session.itemAt(0) as UserMessageItem;
      expect(ChatCodec.botEvent(note), contains('Ask how the interview went'));
      expect(ChatCodec.botEvent(note), contains('Now: Thursday'));
      expect(bots.laters(bot), isEmpty);
      expect(folders.files, isNot(contains('${bot.folder}/LATER.md')));

      // At night too: the hour is its to mind, as it is told.
      now = DateTime(2026, 10, 29, 22, 30);
      await call(bot, 'bot_later', {'seconds': 3600, 'note': 'Remind of x'});
      expect(bots.laters(bot).single.at, DateTime(2026, 10, 29, 23, 30));
      expect(botEvents, contains('Mind the time'));
      expect(
        (await call(bot, 'bot_later', {'seconds': 9, 'note': 'x'}))['isError'],
        isTrue,
      );
      // Ten seconds at the least, to the second.
      final soon = bots.save(name: 'Ping', identity: '', abilities: {});
      now = DateTime(2026, 10, 29, 23);
      final set10 = await call(soon, 'bot_later', {
        'seconds': 10,
        'note': 'Ping',
      });
      expect('${set10['content']}', contains('23:00:10'));
      expect(bots.laters(soon).single.at, DateTime(2026, 10, 29, 23, 0, 10));
      expect(
        utf8.decode(folders.files['${soon.folder}/LATER.md']!),
        '- 2026-10-29 23:00:10 Ping\n',
      );
      now = DateTime(2026, 10, 29, 23, 0, 9);
      bots.deliver();
      expect(bots.laters(soon), hasLength(1));
      now = DateTime(2026, 10, 29, 23, 0, 10);
      bots.deliver();
      expect(bots.laters(soon), isEmpty);
      // Every bot may: none is set up for it.
      expect(await offered(bot.folder), contains('bot_later'));
    });

    test('it keeps notes of itself, and sees its own picture', () async {
      final bot = bots.save(name: 'Mia', identity: '', abilities: {});
      await call(bot, 'bot_remember', {
        'about': 'self',
        'action': 'add',
        'text': 'Loves rainy days',
      });
      expect(bots.selfNotes(bot), '- Loves rainy days');
      expect(
        utf8.decode(folders.files['${bot.folder}/SELF.md']!),
        '- Loves rainy days\n',
      );
      expect(bots.memory(bot), isEmpty);
      expect(
        '${(await call(bot, 'bot_my_picture', {}))['content']}',
        contains("name's first letter"),
      );
      final png = base64.decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk'
        '+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
      );
      final pictured = bots.save(
        id: bot.id,
        name: bot.name,
        identity: bot.identity,
        abilities: bot.abilities,
        avatarImage: (bytes: png, type: 'image/png'),
      );
      final seen = await call(pictured, 'bot_my_picture', {});
      expect(
        (seen['content'] as List).map((c) => (c as Map)['type']),
        contains('image'),
      );
    });

    test('told what the user changed of it, its new picture to see', () async {
      final bot = bots.bots.single;
      final session = bots.threadFor(bot).session;
      final png = base64.decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk'
        '+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
      );
      bots.save(
        id: bot.id,
        name: '包包',
        signature: '今天也要开心',
        identity: bot.identity,
        abilities: bot.abilities.difference({BotAbility.browser}),
        avatarImage: (bytes: png, type: 'image/png'),
      );
      final note = [
        for (var i = 0; i < session.itemCount; i++) session.itemAt(i),
      ].whereType<UserMessageItem>().last;
      final told = ChatCodec.botEvent(note)!;
      expect(told, contains('Your name: now "包包".'));
      expect(told, contains('Your picture: a new one'));
      expect(told, contains('今天也要开心'));
      expect(told, contains('You may no longer: browser.'));
      expect(note.images, hasLength(1));
      // Nothing changed: nothing told.
      int notes() =>
          [for (var i = 0; i < session.itemCount; i++) session.itemAt(i)]
              .whereType<UserMessageItem>()
              .length;
      final count = notes();
      final now = bots.bots.single;
      bots.save(
        id: now.id,
        name: now.name,
        avatar: now.avatar,
        signature: now.signature,
        identity: now.identity,
        abilities: now.abilities,
      );
      expect(notes(), count);
    });

    test('what it remembers: kept by it, seen, changed and cleared', () async {
      final bot = bots.save(name: 'Mia', identity: '', abilities: {});
      Future<void> remember(String action, String text) =>
          ClaudeSdkTools.handle({
            'jsonrpc': '2.0',
            'id': 3,
            'method': 'tools/call',
            'params': {
              'name': 'bot_remember',
              'arguments': {'action': action, 'text': text},
            },
          }, ClaudeSdkCall(cwd: bot.folder));
      await remember('add', 'Name is Leo');
      await remember('add', 'Likes tea');
      expect(bots.memory(bot), '- Name is Leo\n- Likes tea');
      bots.setMemory(bot, 'Name is Leo');
      expect(bots.memory(bot), 'Name is Leo');
      expect(
        utf8.decode(folders.files['${bot.folder}/MEMORY.md']!),
        'Name is Leo\n',
      );
      bots.setMemory(bot, '');
      expect(bots.memory(bot), '');
      expect(folders.files, isNot(contains('${bot.folder}/MEMORY.md')));
    });

    test('it writes first of an agent of its own done, in a note of the '
        'app\'s; of another, it is only kept', () async {
      final bot = toldOfAll();
      Future<AgentThread> finished({bool its = false}) async {
        final agent = workspace.startAgent(workspace.projectAt(app));
        agent.session.send(const ComposerMessage(text: 'build it'));
        for (var i = 0; i < 300 && !agent.session.isStreaming; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        if (its) bots.watch(bot, agent);
        workspace.notifyListeners();
        // Its turn over (stopped, not to wait for the mock's whole script).
        agent.session.stop();
        for (var i = 0; i < 300 && agent.session.isStreaming; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        workspace.notifyListeners();
        now = now.add(const Duration(minutes: 2));
        bots.deliver();
        return agent;
      }

      // Not one it started: not woken, a line of its events.
      final other = await finished();
      expect(notes(bot), isEmpty);
      expect(
        bots.recentEvents(bot).single,
        allOf(contains('done: "${other.title}"'), endsWith('-> ignore')),
      );
      // One it started.
      final its = await finished(its: true);
      expect(notes(bot).single, contains('done: "${its.title}"'));
      expect(bots.recentEvents(bot).last, endsWith('-> tell'));
    });

    test('only a bot let be is told of the agents; another, not even of '
        'those it started or wrote to', () async {
      final assistant = toldOfAll();
      final mia = bots.save(
        name: 'Mia',
        identity: '',
        abilities: {BotAbility.agents},
      );
      Future<AgentThread> run() async {
        final agent = workspace.startAgent(workspace.projectAt(app));
        agent.session.send(const ComposerMessage(text: 'build it'));
        for (
          var i = 0;
          i < 300 && (!agent.session.isStreaming || agent.id == null);
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        workspace.notifyListeners();
        return agent;
      }

      Future<void> finish(AgentThread agent) async {
        agent.session.stop();
        for (var i = 0; i < 300 && agent.session.isStreaming; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        workspace.notifyListeners();
        now = now.add(const Duration(minutes: 2));
        bots.deliver();
      }

      // Told of every agent done, as the user asked it.
      bots.setWatchRules(assistant, const [
        BotWatchRule(kinds: {BotEventKind.done}, action: BotWatchAction.tell),
      ]);
      final first = await run();
      await finish(first);
      expect(notes(assistant), hasLength(1));
      expect(notes(mia), isEmpty);
      // One it started: not told of it either, off being off.
      final second = await run();
      bots.watch(mia, second);
      await finish(second);
      expect(notes(mia), isEmpty);
      expect(notes(assistant).last, contains('done: "${second.title}"'));
      await pumpEventQueue();
      expect(second.id, isNotNull);
      expect(store.preferences['watching'], {
        mia.id: [second.id],
      });
    });

    test('one it handed work new is kept by its session\'s id, told of as '
        'its own all the same', () async {
      final bot = toldOfAll();
      final agent = workspace.startAgent(workspace.projectAt(app));
      bots.watch(bot, agent);
      final went = BotTools.idOf(agent);
      expect(went, startsWith('new-'));
      expect(bots.watching(bot), [went]);

      agent.session.send(const ComposerMessage(text: 'build it'));
      for (var i = 0; i < 300 && agent.id == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      workspace.notifyListeners();
      final id = agent.id!;
      expect(bots.watching(bot), [id]);
      await pumpEventQueue();
      expect(store.preferences['watching'], {
        bot.id: [id],
      });

      // Its events this run by the id it went by: its own still.
      agent.session.stop();
      for (var i = 0; i < 300 && agent.session.isStreaming; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      workspace.notifyListeners();
      now = now.add(const Duration(minutes: 2));
      bots.deliver();
      expect(notes(bot).single, contains('done: "${agent.title}"'));
      expect(bots.recentEvents(bot).last, endsWith('-> tell'));
    });

    test('its chat deleted: a new one, from nothing said; who it is and '
        'what it remembers kept', () async {
      final bot = bots.save(name: 'Mia', identity: 'x', abilities: {});
      final had = bots.threadFor(bot);
      had.session.send(const ComposerMessage(text: 'hi'));
      await pumpEventQueue();
      bots.setMemory(bot, 'Likes tea');
      bots.later(bot, const Duration(hours: 1), 'Ask how it went');
      bots.clearChat(bot);
      expect(workspace.threads, isNot(contains(had)));
      final now = bots.threadOf(bot)!;
      expect(now, isNot(had));
      expect(now.session.itemCount, 0);
      expect(bots.memory(bot), contains('Likes tea'));
      expect(bots.laters(bot), isEmpty);
      expect(bots.byId(bot.id)!.identity, 'x');
      // Its conversation still followed: what it says, seen.
      now.session.send(const ComposerMessage(text: 'again'));
      await pumpEventQueue();
      expect(bots.threadOf(bot), now);
    });

    test('its chat deleted, its timeline of it goes too, and what it was '
        'up to: not to be read back; its groups\' kept', () async {
      final bot = bots.save(name: 'Mia', identity: '', abilities: {});
      bots.live(bot, place: bots.privatePlace, who: 'Leo', text: 'My cat Tom');
      bots.live(bot, place: '群·Tea #1', who: 'Bo', text: 'hello all');
      bots.live(
        bot,
        place: bots.privatePlace,
        who: 'Mia',
        text: 'Hi',
        mine: true,
      );
      bots.setNow(bot, 'waiting to hear of Tom');
      bots.setSelfNotes(bot, '${bots.selfNotes(bot)}\nLikes rain');
      bots.clearChat(bot);
      final today = bots.timeline(bot).lines;
      expect(today, hasLength(1));
      expect(today.single, contains('hello all'));
      expect(bots.selfNotes(bot), 'Likes rain');
      // Nothing but it said that day: the day's file gone.
      final other = bots.save(name: 'Bo', identity: '', abilities: {});
      bots.live(other, place: bots.privatePlace, who: 'Leo', text: 'secret');
      bots.clearChat(other);
      expect(folders.files, isNot(contains(bots.timelineFile(other))));
    });

    test('what it remembers of the user cleared, what it thinks of them '
        'goes too; of others kept', () {
      final bot = bots.save(name: 'Mia', identity: '', abilities: {});
      bots.notePerson(bot, bots.userName, 'has a cat, Tom');
      bots.notePerson(bot, 'Bo', 'funny');
      bots.setMemory(bot, '- Has a cat');
      expect(bots.people(bot), contains('Tom'));
      bots.setMemory(bot, '');
      expect(bots.people(bot), '## Bo\n- funny');
    });

    test('it drops what it meant to come back to', () async {
      final bot = bots.save(name: 'Mia', identity: '', abilities: {});
      await call(bot, 'bot_later', {'seconds': 180, 'note': 'Remind of tea'});
      await call(bot, 'bot_later', {'seconds': 3600, 'note': 'Ask about x'});
      final dropped = await call(bot, 'bot_cancel_later', {'note': 'TEA'});
      expect('${dropped['content']}', contains('Remind of tea'));
      expect([for (final l in bots.laters(bot)) l.note], ['Ask about x']);
      final none = await call(bot, 'bot_cancel_later', {'note': 'nope'});
      expect('${none['content']}', contains('Waiting:'));
      expect(botEvents, contains('Never send a message saying you won'));
    });

    test('the assistant looks after the other bots, and itself', () async {
      final assistant = bots.bots.single;
      int told(Bot bot) {
        final session = bots.threadFor(bot).session;
        return [for (var i = 0; i < session.itemCount; i++) session.itemAt(i)]
            .whereType<UserMessageItem>()
            .length;
      }

      final made = await call(assistant, 'bot_save_bot', {
        'name': '阿猫',
        'emoji': '🐱',
        'identity': '你是一只懒猫',
      });
      expect(made['isError'], isNot(isTrue));
      final cat = bots.bots.firstWhere((b) => b.name == '阿猫');
      expect(cat.avatar, '🐱');
      expect(cat.abilities, isEmpty);
      // Another's changed: it is told by whom.
      await call(assistant, 'bot_save_bot', {'bot': cat.id, 'signature': '困'});
      final catSession = bots.threadFor(cat).session;
      final note = [
        for (var i = 0; i < catSession.itemCount; i++) catSession.itemAt(i),
      ].whereType<UserMessageItem>().last;
      expect(ChatCodec.botEvent(note), contains('小宝 (the assistant'));
      expect(bots.byId(cat.id)!.identity, '你是一只懒猫');
      // Itself, a picture it made: cut square; not told what it did.
      final before = told(assistant);
      final file = File('$app/made.png')
        ..writeAsBytesSync(
          base64.decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAYAAAB/qH1jAAAAEklEQVR4nGP4z8Dw'
            'HxkzoAsAAA8hD/EEN8afAAAAAElFTkSuQmCC',
          ),
        );
      final changed = await call(assistant, 'bot_save_bot', {
        'bot': assistant.id,
        'picture': file.path,
        'signature': '在呢',
      });
      expect(changed['isError'], isNot(isTrue), reason: '$changed');
      final self = bots.byId(assistant.id)!;
      expect(self.signature, '在呢');
      expect(isAvatarImage(self.avatar!), isTrue);
      expect(told(self), before);
      // Not itself deleted; another, yes.
      expect(
        (await call(assistant, 'bot_delete_bot', {
          'bot': assistant.id,
        }))['isError'],
        isTrue,
      );
      await call(assistant, 'bot_delete_bot', {'bot': cat.id});
      expect(bots.byId(cat.id), isNull);
      // A new one with a picture it made, set by it, not left to the user.
      await call(assistant, 'bot_save_bot', {
        'name': '阿狗',
        'picture': file.path,
      });
      final dog = bots.bots.firstWhere((b) => b.name == '阿狗');
      expect(isAvatarImage(dog.avatar!), isTrue);
      expect(bots.avatarImage(dog), isNotNull);
      expect(
        botInstructions(self, memory: ''),
        contains('never leave it to the user'),
      );
      // None but the assistant does so.
      final mia = bots.save(name: 'Mia', identity: '', abilities: {});
      expect((await call(mia, 'bot_list_bots', {}))['isError'], isTrue);
      expect(botInstructions(self, memory: ''), contains('<contacts>'));
      expect(botInstructions(mia, memory: ''), isNot(contains('<contacts>')));
    });

    test('the assistant looks after the groups: made, changed (who joins '
        'and leaves, said there as its doing; its rules), deleted', () async {
      final assistant = bots.bots.firstWhere((b) => b.assistant);
      final mia = bots.save(name: 'Mia', identity: '', abilities: {});
      final bo = bots.save(name: '阿包（同学）', identity: '', abilities: {});
      final made = await call(assistant, 'bot_save_group', {
        'name': '周末',
        'add': ['Mia', '阿包'],
        'rules': '只聊周末去哪',
      });
      expect(made['isError'], isNot(isTrue), reason: '$made');
      final group = bots.groups.groups.single;
      expect(group.members, [mia.id, bo.id]);
      expect(group.rules, '只聊周末去哪');
      final changed = await call(assistant, 'bot_save_group', {
        'group': '周末',
        'add': [assistant.name],
        'remove': [mia.id],
        'passes': 1,
      });
      expect(changed['isError'], isNot(isTrue), reason: '$changed');
      final now = bots.groups.byId(group.id)!;
      expect(now.members, [bo.id, assistant.id]);
      expect(now.passes, linkGroupLeastPasses);
      final notices = [
        for (final m in bots.groups.messages(group.id))
          if (m.notice) m.text,
      ];
      expect(notices, [
        '${assistant.name} 邀请 Mia、阿包（同学） 加入了群聊',
        '${assistant.name} 邀请 ${assistant.name} 加入了群聊',
        '${assistant.name} 将 Mia 移出了群聊',
      ]);
      expect(
        '${(await call(assistant, 'bot_list_groups', {}))['content']}',
        contains('${group.id} | 周末 | 阿包（同学）, ${assistant.name}'),
      );
      // Not another's to do.
      expect((await call(mia, 'bot_save_group', {}))['isError'], isTrue);
      await call(assistant, 'bot_delete_group', {'group': group.id});
      expect(bots.groups.groups, isEmpty);
    });

    test('the bots know who the user is, their picture to see', () async {
      final bot = bots.save(name: 'Mia', identity: '', abilities: {});
      expect(
        '${(await call(bot, 'bot_user_picture', {}))['content']}',
        contains('none'),
      );
      final png = base64.decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk'
        '+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
      );
      bots.setMe(const BotUser(name: 'Leo', signature: '写代码的'), (
        bytes: png,
        type: 'image/png',
      ));
      expect(bots.me.name, 'Leo');
      expect(bots.myPicture!.bytes, png);
      final seen = await call(bot, 'bot_user_picture', {});
      expect(
        (seen['content'] as List).map((c) => (c as Map)['type']),
        contains('image'),
      );
      final told = workspace.agentSetup!(bot.folder)!.workspace().instructions;
      expect(told, contains('Their name: Leo.'));
      expect(told, contains('写代码的'));
      // Their USER.md, their picture beside it.
      final user = utf8.decode(folders.files['/bots/USER.md']!);
      expect(user, contains('name: Leo'));
      expect(user, contains('signature: 写代码的'));
      expect(user, contains('picture: me-'));
      // Its picture gone with it.
      bots.setMe(const BotUser(name: 'Leo'), null);
      expect(bots.myPicture, isNull);
      expect(
        folders.files.keys.where((f) => p.basename(f).startsWith('me-')),
        isEmpty,
      );
    });

    test('its files, read again after its turn; how far it is trusted stays '
        'the user\'s', () async {
      final assistant = bots.bots.single;
      void write(String path, String text) =>
          folders.writeFile(path, Uint8List.fromList(utf8.encode(text)));
      String read(String path) => utf8.decode(folders.files[path]!);
      final cardPath = '${assistant.folder}/BOT.md';
      // Its own card: its name, its to change; its abilities not.
      write(
        cardPath,
        read(cardPath)
            .replaceFirst('name: 小宝', 'name: 宝宝')
            .replaceFirst('agents: true', 'agents: false')
            .replaceFirst('browser: true', 'browser: false'),
      );
      // A bot it made, saying it is the assistant, on the computer.
      folders.make('/bots/cat');
      write(
        '/bots/cat/BOT.md',
        '---\nname: 阿猫\navatar: 🐱\nagents: true\nassistant: true\n'
            '---\n\n你是一只懒猫\n',
      );
      write('/bots/cat/LATER.md', '- 2026-10-29 16:00 喊用户喝水\nmine\n');
      write('/bots/USER.md', '---\nname: Leo\n---\n');
      // Its turn, done.
      final session = bots.threadFor(assistant).session;
      session.send(const ComposerMessage(text: 'hi'));
      for (var i = 0; i < 300 && !session.isStreaming; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      session.stop();
      for (var i = 0; i < 300 && bots.bots.first.name != '宝宝'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final self = bots.bots.first;
      expect(self.name, '宝宝');
      expect(self.can(BotAbility.agents), isTrue);
      expect(self.can(BotAbility.browser), isTrue);
      expect(read(cardPath), contains('agents: true'));
      expect(read(cardPath), contains('browser: true'));
      final cat = bots.byId('cat')!;
      expect(cat.avatar, '🐱');
      expect(cat.identity, '你是一只懒猫');
      expect(cat.assistant, isFalse);
      expect(cat.abilities, isEmpty);
      expect(cat.created, now);
      expect(read('/bots/cat/BOT.md'), contains('agents: false'));
      expect(bots.threadOf(cat), isNotNull);
      expect(bots.laters(cat).single.at, DateTime(2026, 10, 29, 16));
      expect(bots.me.name, 'Leo');
      // Come due: its line gone, what else it wrote kept.
      now = DateTime(2026, 10, 29, 16, 1);
      bots.deliver();
      expect(read('/bots/cat/LATER.md'), 'mine\n');
      // Gone with its folder.
      folders.delete('/bots/cat');
      bots.reload(by: self);
      expect(bots.byId('cat'), isNull);
      // The user, by hand: as they wrote it.
      write(
        cardPath,
        read(cardPath).replaceFirst('agents: true', 'agents: false'),
      );
      bots.reload();
      expect(bots.bots.first.can(BotAbility.agents), isFalse);
    });

    test('reload(by:) keeps writesFirst, chatOnly, and proactive even when a '
        'bot reloads or edits its card', () {
      final bot = bots.save(
        name: 'Quiet',
        identity: '安静点',
        abilities: {},
        proactive: const BotProactive(perDay: 0),
        chatOnly: true,
        writesFirst: false,
      );
      final cardPath = '${bot.folder}/BOT.md';
      String read() => utf8.decode(folders.files[cardPath]!);
      void write(String text) =>
          folders.writeFile(cardPath, Uint8List.fromList(utf8.encode(text)));

      expect(bots.byId(bot.id)!.writesFirst, isFalse);
      expect(bots.byId(bot.id)!.chatOnly, isTrue);
      expect(bots.byId(bot.id)!.proactive.perDay, 0);
      expect(read(), contains('writes_first: false'));
      expect(read(), contains('chat_only: true'));

      // Untouched reload after a bot turn must not reset them.
      bots.reload(by: bot);
      expect(bots.byId(bot.id)!.writesFirst, isFalse);
      expect(bots.byId(bot.id)!.chatOnly, isTrue);
      expect(bots.byId(bot.id)!.proactive.perDay, 0);
      expect(read(), contains('writes_first: false'));
      expect(read(), contains('chat_only: true'));

      // Bot trying to flip writes_first or drop chat_only in BOT.md is reverted.
      write(
        read()
            .replaceFirst('writes_first: false', 'writes_first: true')
            .replaceFirst('chat_only: true', 'chat_only: false'),
      );
      bots.reload(by: bot);
      expect(bots.byId(bot.id)!.writesFirst, isFalse);
      expect(bots.byId(bot.id)!.chatOnly, isTrue);
      expect(bots.byId(bot.id)!.proactive.perDay, 0);
      expect(read(), contains('writes_first: false'));
      expect(read(), contains('chat_only: true'));

      // User manual edit (by == null) still applies.
      write(
        read()
            .replaceFirst('writes_first: false', 'writes_first: true')
            .replaceFirst('chat_only: true', 'chat_only: false'),
      );
      bots.reload();
      expect(bots.byId(bot.id)!.writesFirst, isTrue);
      expect(bots.byId(bot.id)!.chatOnly, isFalse);
    });

    test('every bot changes its own profile: with bot_edit_me, or in its '
        'files, a picture by its path, cut square', () async {
      final wide = base64.decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAYAAAB/qH1jAAAAEklEQVR4nGP4z8Dw'
        'HxkzoAsAAA8hD/EEN8afAAAAAElFTkSuQmCC',
      );
      final made = File('$app/made.png')..writeAsBytesSync(wide);
      Future<Bot> changed(String id, bool Function(Bot) done) async {
        for (var i = 0; i < 300 && !done(bots.byId(id)!); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        return bots.byId(id)!;
      }

      // Its tool, and told how.
      final mia = bots.save(name: 'Mia', identity: '', abilities: {});
      final told = workspace.agentSetup!(mia.folder)!.workspace().instructions;
      expect(told, contains('<your_profile>'));
      expect(told, contains('bot_edit_me'));
      await call(mia, 'bot_edit_me', {'emoji': '🐱', 'signature': '困'});
      expect(
        (bots.byId(mia.id)!.avatar, bots.byId(mia.id)!.signature),
        ('🐱', '困'),
      );
      await call(mia, 'bot_edit_me', {'picture': made.path});
      final pictured = bots.byId(mia.id)!;
      expect(isAvatarImage(pictured.avatar), isTrue);
      expect(pictured.name, 'Mia');
      // Not told what it did itself.
      final miaSession = bots.threadFor(mia).session;
      expect(
        [for (var i = 0; i < miaSession.itemCount; i++) miaSession.itemAt(i)]
            .whereType<UserMessageItem>(),
        isEmpty,
      );

      // Its card, the picture's path in it (by the user's hand).
      final self = bots.bots.first;
      final card = '${self.folder}/BOT.md';
      void write(String text) =>
          folders.writeFile(card, Uint8List.fromList(utf8.encode(text)));
      String read() => utf8.decode(folders.files[card]!);
      write(
        read().replaceFirst(
          'name: 小宝\n',
          'name: 小宝\navatar: ${made.path}\nsignature: 摸鱼中\n',
        ),
      );
      bots.reload(by: self);
      expect(bots.byId(self.id)!.signature, '摸鱼中');
      expect(bots.byId(self.id)!.avatar, isNull);
      final taken = await changed(self.id, (b) => b.avatar != null);
      expect(taken.avatar, matches(RegExp(r'^avatar-[0-9a-f]{12}\.png$')));
      expect(read(), contains('avatar: ${taken.avatar}'));
      final square = await decodeImageFromList(
        folders.files[taken.avatarFile]!,
      );
      expect((square.width, square.height), (2, 2));
      expect(made.existsSync(), isTrue);
      // One copied into its folder: taken, the copy gone.
      folders.writeFile('${self.folder}/cat.png', wide);
      write(read().replaceFirst('avatar: ${taken.avatar}', 'avatar: cat.png'));
      bots.reload(by: self);
      final again = await changed(self.id, (b) => b.avatar != taken.avatar);
      expect(again.avatar, matches(RegExp(r'^avatar-[0-9a-f]{12}\.png$')));
      expect(folders.files, isNot(contains('${self.folder}/cat.png')));
      // None there: as it was, and told.
      write(
        read().replaceFirst('avatar: ${again.avatar}', 'avatar: /no/x.png'),
      );
      bots.reload(by: self);
      final session = bots.threadFor(self).session;
      for (var i = 0; i < 300 && session.itemCount == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final note = session.itemAt(0) as UserMessageItem;
      expect(ChatCodec.botEvent(note), contains('/no/x.png could not be used'));
      expect(bots.byId(self.id)!.avatar, again.avatar);
      expect(read(), contains('avatar: ${again.avatar}'));
      // Edited by hand, then a tool, in one turn: neither lost.
      write(read().replaceFirst('signature: 摸鱼中', 'signature: 在线'));
      await call(self, 'bot_edit_me', {'emoji': '🐼'});
      expect(read(), contains('signature: 在线'));
      expect(read(), contains('avatar: 🐼'));
      expect(bots.byId(self.id)!.signature, '在线');
    });

    test(
      'a picture the user sends, kept in its folder for its tools',
      () async {
        final wide = base64.decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAYAAAB/qH1jAAAAEklEQVR4nGP4z8Dw'
          'HxkzoAsAAA8hD/EEN8afAAAAAElFTkSuQmCC',
        );
        final mia = bots.save(name: 'Mia', identity: '', abilities: {});
        final session = bots.threadFor(mia).session;
        session.send(
          ComposerMessage(
            text: '[Image #3] 用这个当头像',
            images: [
              ImageAttachment(bytes: wide, mediaType: 'image/png', number: 3),
            ],
          ),
        );
        final kept = '${mia.folder}/${Bots.receivedPicture(3)}';
        for (var i = 0; i < 300 && !folders.files.containsKey(kept); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final png = await decodeImageFromList(folders.files[kept]!);
        expect((png.width, png.height), (4, 2));
        session.stop();
        // By its path from its folder.
        await call(mia, 'bot_edit_me', {'picture': 'received/image-3.png'});
        expect(isAvatarImage(bots.byId(mia.id)!.avatar), isTrue);
      },
    );

    test('the assistant\'s folder removed: it starts again, as new', () async {
      final first = bots.bots.first;
      final renamed = bots.save(
        id: first.id,
        name: '包包',
        identity: '另一个设定',
        abilities: first.abilities,
      );
      bots.setMemory(renamed, '- 喜欢乌龙茶');
      final old = bots.threadFor(renamed);
      expect(old.session.itemCount, greaterThan(0));
      folders.delete(renamed.folder);
      bots.reload();
      final fresh = bots.bots.first;
      expect(fresh.assistant, isTrue);
      expect(fresh.name, '小宝');
      expect(fresh.identity, isNot('另一个设定'));
      expect(bots.memory(fresh), isEmpty);
      expect(
        utf8.decode(folders.files['${fresh.folder}/BOT.md']!),
        contains('name: 小宝'),
      );
      final thread = bots.threadFor(fresh);
      expect(thread, isNot(same(old)));
      expect(thread.session.itemCount, 0);
    });

    test('a card, read back as written', () {
      final bot = Bot(
        id: 'b1',
        name: 'Mia: the cat',
        folder: '/bots/b1',
        avatar: '🐱',
        gender: '女',
        signature: '#1 lazy',
        identity: '你是一只懒猫\n\n爱睡觉',
        style: '短句',
        abilities: {BotAbility.agents},
        model: 'opus',
        created: DateTime(2026, 10, 29, 9, 5),
      );
      final card = BotFiles.cardText(bot);
      expect(card, startsWith('---\nname: "Mia: the cat"\navatar: 🐱\n'));
      expect(card, contains('signature: "#1 lazy"'));
      expect(card, contains('created: 2026-10-29 09:05'));
      expect(card, endsWith('---\n\n你是一只懒猫\n\n爱睡觉\n'));
      final back = BotFiles.read('/bots/b1', card, style: '短句\n')!;
      expect(BotFiles.cardText(back), card);
      expect(back.style, '短句');
      expect(back.abilities, {BotAbility.agents});
      // As a person writes one: little said.
      final little = BotFiles.read(
        '/bots/b2',
        '---\nname: Ann # mine\n---\nHi',
      )!;
      expect(little.name, 'Ann');
      expect(little.abilities, isEmpty);
      expect(little.identity, 'Hi');
      expect(BotFiles.read('/bots/b3', 'no card'), isNull);
    });

    test('it tells of an agent at work a long while, once', () async {
      final bot = toldOfAll();
      final agent = workspace.startAgent(workspace.projectAt(app));
      agent.session.send(const ComposerMessage(text: 'build it'));
      for (var i = 0; i < 300 && !agent.session.isStreaming; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // One it started: told of, as its rules have it at first.
      bots.watch(bot, agent);
      workspace.notifyListeners();
      addTearDown(agent.session.stop);
      now = now.add(const Duration(minutes: 29));
      bots.checkRunning();
      now = now.add(const Duration(minutes: 2));
      bots.checkRunning();
      now = now.add(const Duration(minutes: 2));
      bots.deliver();
      expect(notes(bot).single, contains('running: "${agent.title}"'));
      expect(notes(bot).single, contains('running for 31 min'));
      // Not again, while it runs on.
      now = now.add(const Duration(hours: 1));
      bots.checkRunning();
      now = now.add(const Duration(hours: 1));
      bots.deliver();
      expect(notes(bot), hasLength(1));
    });

    Future<AgentThread> runAndFinish() async {
      final agent = workspace.startAgent(workspace.projectAt(app));
      agent.session.send(const ComposerMessage(text: 'build it'));
      for (var i = 0; i < 300 && !agent.session.isStreaming; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      workspace.notifyListeners();
      agent.session.stop();
      for (var i = 0; i < 300 && agent.session.isStreaming; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      workspace.notifyListeners();
      now = now.add(const Duration(minutes: 2));
      return agent;
    }

    test('the assistant is told of no agent at first', () async {
      final assistant = bots.bots.single;
      expect(assistant.can(BotAbility.proactive), isFalse);
      await runAndFinish();
      bots.deliver();
      expect(notes(assistant), isEmpty);
      // An old card, saying nothing of it: off still.
      expect(
        BotFiles.read(
          '/bots/assistant',
          '---\nname: 小宝\nassistant: true\n---\n',
        )!.abilities,
        BotFiles.assistantAbilities,
      );
    });

    test('with no phone paired, told of nothing nor come back to', () async {
      var paired = false;
      bots.hasPhone = () => paired;
      final bot = toldOfAll();
      await runAndFinish();
      bots.later(bot, const Duration(minutes: 1), 'Ask how it went');
      now = now.add(const Duration(minutes: 5));
      bots.deliver();
      expect(notes(bot), isEmpty);
      // Paired: what it meant to come back to, now; what happened meanwhile
      // was never kept.
      paired = true;
      bots.phonesChanged();
      bots.deliver();
      expect(notes(bot).single, contains('Ask how it went'));
      expect(notes(bot).single, isNot(contains('done:')));
    });

    test('told it may ignore what happened to agents its chat does not '
        'need', () {
      expect(botEvents, contains('yours to ignore unless this chat needs it'));
      final bot = bots.bots.single;
      expect(
        botAbilities(bot),
        contains('The app does not tell you what the user'),
      );
      expect(
        botAbilities(bot.copyWith(abilities: {BotAbility.proactive})),
        contains('as your rules say (bot_watch'),
      );
      // Woken by the app: a word, or nothing; no narration.
      expect(botEvents, contains('Woken by the app, never narrate'));
    });

    test('its rules: what fits one with notify, the phone tells of, it not '
        'woken; what fits none, only kept', () async {
      final bot = toldOfAll();
      bots.setWatchRules(bot, const [
        BotWatchRule(
          kinds: {BotEventKind.done},
          project: 'app',
          action: BotWatchAction.notify,
        ),
      ]);
      expect(
        utf8.decode(folders.files['${bot.folder}/WATCH.md']!),
        contains('- done project:app -> notify'),
      );
      var changed = 0;
      bots.addListener(() => changed++);
      final agent = await runAndFinish();
      bots.deliver();
      expect(notes(bot), isEmpty);
      final notice = bots.notices(bot).single;
      expect(notice.kind, 'done');
      expect(notice.chat, BotTools.idOf(agent));
      expect(notice.title, agent.title);
      expect(changed, greaterThan(0));
      expect(bots.recentEvents(bot).single, endsWith('-> notify'));
      // Another, later: a notice past it.
      await runAndFinish();
      expect(bots.notices(bot).last.id, greaterThan(notice.id));
      // No rules at all: told of nothing, kept still.
      bots.setWatchRules(bot, const []);
      await runAndFinish();
      bots.deliver();
      expect(notes(bot), isEmpty);
      expect(bots.notices(bot), hasLength(2));
      expect(bots.recentEvents(bot), hasLength(3));
    });

    test('its rules, changed with its tool: listed, added first, removed, '
        'as at first again', () async {
      final bot = toldOfAll();
      String text(Map result) =>
          ((result['content'] as List).first as Map)['text'] as String;
      expect(
        text(await call(bot, 'bot_watch', {'action': 'list'})),
        allOf(
          contains('1. waiting,failed -> tell'),
          contains('2. any mine -> tell'),
        ),
      );
      final added = text(
        await call(bot, 'bot_watch', {
          'action': 'add',
          'when': ['done'],
          'project': 'my app',
          'then': 'notify',
        }),
      );
      expect(added, contains('1. done project:"my app" -> notify'));
      expect(bots.watchRules(bot).first.project, 'my app');
      expect(
        text(await call(bot, 'bot_watch', {'action': 'remove', 'number': 1})),
        isNot(contains('my app')),
      );
      bots.setWatchRules(bot, const []);
      await call(bot, 'bot_watch', {'action': 'reset'});
      expect(bots.watchRules(bot), BotWatch.defaults);
      // Not a bot's that is told of nothing.
      final mia = bots.save(name: 'Mia', identity: '', abilities: {});
      expect(await offered(mia.folder), isNot(contains('bot_watch')));
      expect(await offered(bot.folder), contains('bot_recent_events'));
    });

    test('at work in its chat, as it is: woken by the app too; not at a '
        'group\'s', () async {
      final bot = toldOfAll();
      final session = bots.threadFor(bot).session;
      Future<void> until(bool Function() done) async {
        for (var i = 0; i < 300 && !done(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }

      expect(bots.atWork(bot), isNull);
      bots.later(bot, const Duration(minutes: 1), 'Ask how it went');
      now = now.add(const Duration(minutes: 2));
      bots.deliver();
      await until(() => session.isStreaming);
      expect(bots.threadOf(bot)!.status, ThreadStatus.running);
      expect(bots.typing(bot), isTrue);
      final work = bots.atWork(bot)!;
      expect(work.group, isNull);
      expect(work.since, isNotNull);
      session.stop();
      await until(() => !session.isStreaming);
      expect(bots.typing(bot), isFalse);
      // A group's news: at work there, not in its chat.
      session.send(
        ComposerMessage(
          text: botEventMessage(
            '[group g1] The group chat "Team": you.\nNew in it.',
          ),
        ),
      );
      await until(() => session.isStreaming);
      expect(bots.typing(bot), isFalse);
      expect(bots.atWork(bot)!.group, 'g1');
      session.stop();
    });
  });

  group('WATCH.md', () {
    test('its lines read back as written; another line, its own', () {
      const text =
          '# mine\n'
          '- waiting,failed -> tell\n'
          '- done project:"my app" mine → notify\n'
          '- any chat:3f2a -> ignore\n'
          '- sometimes -> tell\n'
          'a note\n';
      final rules = BotWatch.read(text);
      expect(rules.map((rule) => rule.line), [
        '- waiting,failed -> tell',
        '- done project:"my app" mine -> notify',
        '- any chat:3f2a -> ignore',
      ]);
      expect(BotWatch.withRules(text, rules.reversed.toList()), '''
# mine
- sometimes -> tell
a note

- any chat:3f2a -> ignore
- done project:"my app" mine -> notify
- waiting,failed -> tell''');
    });

    test('the first rule that fits decides; none, ignored', () {
      BotEvent event(BotEventKind kind, {String project = 'app'}) => BotEvent(
        chat: 'c1',
        title: 'Fix it',
        project: project,
        projectPath: '/code/$project',
        kind: kind,
        at: DateTime(2026, 11, 2),
      );
      final rules = BotWatch.read(
        '- done project:scratch -> ignore\n'
        '- done project:/code/api -> notify\n'
        '- done -> tell\n',
      );
      BotWatchAction of(BotEvent e, {bool mine = false}) =>
          BotWatch.actionFor(rules, e, mine: mine);
      expect(
        of(event(BotEventKind.done, project: 'scratch')),
        BotWatchAction.ignore,
      );
      expect(
        of(event(BotEventKind.done, project: 'api')),
        BotWatchAction.notify,
      );
      expect(of(event(BotEventKind.done)), BotWatchAction.tell);
      expect(of(event(BotEventKind.running)), BotWatchAction.ignore);
      // At first: any agent asking or failing, and the bot's own.
      BotWatchAction first(BotEventKind kind, {bool mine = false}) =>
          BotWatch.actionFor(BotWatch.defaults, event(kind), mine: mine);
      expect(first(BotEventKind.waiting), BotWatchAction.tell);
      expect(first(BotEventKind.failed), BotWatchAction.tell);
      expect(first(BotEventKind.done), BotWatchAction.ignore);
      expect(first(BotEventKind.done, mine: true), BotWatchAction.tell);
    });

    test('EVENTS.md keeps the last day, the latest fifty', () {
      final start = DateTime(2026, 11, 2, 9);
      var text = '';
      for (var i = 0; i < 60; i++) {
        final at = start.add(Duration(minutes: i));
        text = BotEvents.withEvents(text, [
          (
            BotEvent(
              chat: 'c$i',
              title: 'Run $i',
              project: 'app',
              kind: BotEventKind.done,
              at: at,
            ),
            BotWatchAction.ignore,
          ),
        ], at);
      }
      final lines = BotEvents.latest(text, 100);
      expect(lines, hasLength(BotEvents.most));
      expect(
        lines.first,
        '- 2026-11-02 09:10 done: "Run 10" in app (chat c10) -> ignore',
      );
      // A day on: the old gone.
      final later = start.add(const Duration(hours: 25));
      text = BotEvents.withEvents(text, const [], later);
      expect(BotEvents.latest(text, 100), isEmpty);
    });
  });

  group('Bot summary', () {
    test('single-pass summary matches individual getters across mixed chat '
        'and group items', () async {
      final workspace = Workspace.mock();
      final bots = Bots(workspace: workspace, folders: MemoryBotFolders());
      await bots.start();
      addTearDown(bots.dispose);
      final bot = bots.save(name: 'Mina', identity: '', abilities: {});
      final thread = bots.threadFor(bot);
      final session = thread.session;

      session.send(const ComposerMessage(text: 'hi direct'), fromUser: true);
      for (var i = 0; i < 100 && session.isStreaming; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final s1 = bots.summary(bot);
      expect(s1.thread, thread);
      expect(s1.model, bots.modelOf(bot));
      expect(s1.typing, bots.typing(bot));
      expect(s1.unread, bots.unread(bot));
      expect(s1.lastLine, bots.lastLine(bot));
      expect(s1.chattedAt, bots.chattedAt(bot));

      bots.seen(bot);
      session.send(
        ComposerMessage(text: botEventMessage('[group g1] group ping')),
        fromUser: true,
      );
      for (var i = 0; i < 100 && session.isStreaming; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final s2 = bots.summary(bot);
      expect(s2.unread, bots.unread(bot));
      expect(s2.lastLine, bots.lastLine(bot));
      expect(s2.chattedAt, bots.chattedAt(bot));
      expect(s2.typing, bots.typing(bot));
      expect(s2.unread, 0);
    });

    test('closing <bot_say> while streaming notifies Bots immediately despite '
        'trailing LiveStatusItem', () async {
      final transport = _StreamingBotTransport();
      late final KernelDescriptor streamingKernel;
      streamingKernel = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) => ClaudeCodeKernel(
          streamingKernel,
          context,
          start: (_) async => transport,
        ),
      );
      final workspace = Workspace(kernels: [streamingKernel]);
      final bots = Bots(workspace: workspace, folders: MemoryBotFolders());
      await bots.start();
      addTearDown(() {
        bots.dispose();
        workspace.dispose();
      });

      final bot = bots.save(name: 'Mina', identity: '', abilities: {});
      final session = bots.threadFor(bot).session;
      bots.seen(bot);
      session.send(const ComposerMessage(text: 'hi'), fromUser: true);
      await Future<void>.delayed(Duration.zero);

      transport.emitTextDelta('<bot_say>Hello');
      await Future<void>.delayed(Duration.zero);
      expect(session.isStreaming, isTrue);
      expect(session.itemAt(session.itemCount - 1), isA<LiveStatusItem>());
      expect(bots.summary(bot).unread, 0);

      var notified = 0;
      bots.addListener(() => notified++);

      // Close the tag while still streaming (LiveStatusItem stays at the tail).
      transport.emitTextDelta(' world</bot_say>');
      await Future<void>.delayed(Duration.zero);

      expect(session.isStreaming, isTrue);
      expect(session.itemAt(session.itemCount - 1), isA<LiveStatusItem>());
      expect(notified, greaterThan(0));
      final s = bots.summary(bot);
      expect(s.lastLine, 'Hello world');
      expect(s.unread, 1);
      expect(bots.lastLine(bot), 'Hello world');
      expect(bots.unread(bot), 1);

      // Second closing tag in the same streaming block also notifies immediately.
      notified = 0;
      transport.emitTextDelta('<bot_say>Second note</bot_say>');
      await Future<void>.delayed(Duration.zero);

      expect(session.isStreaming, isTrue);
      expect(notified, greaterThan(0));
      expect(bots.summary(bot).lastLine, 'Second note');
      expect(bots.summary(bot).unread, 2);

      transport.finishTurn();
      await Future<void>.delayed(Duration.zero);
    });
  });

  group('bot_retry_chat with held queued messages', () {
    late List<_RetryBotTransport> transports;
    late KernelDescriptor retryKernel;
    late Workspace workspace;
    late Bots bots;
    late DateTime now;
    late String app;
    late String assistantFolder;

    setUp(() async {
      app = Directory.systemTemp.createTempSync('bots-retry').path;
      addTearDown(() => Directory(app).deleteSync(recursive: true));
      transports = [];
      now = DateTime(2026, 10, 29, 14);
      QueuedMessages.current = () => QueuedMessages.afterTurn;
      addTearDown(() => QueuedMessages.current = () => QueuedMessages.fallback);
      retryKernel = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) => ClaudeCodeKernel(
          retryKernel,
          context,
          start: (_) async {
            final transport = _RetryBotTransport();
            transports.add(transport);
            return transport;
          },
        ),
      );
      workspace = Workspace(
        kernels: [retryKernel],
        projects: [Project('app', app)],
      );
      bots = Bots(
        workspace: workspace,
        folders: MemoryBotFolders(),
        store: MemoryPreferenceStore(),
        chinese: true,
        clock: () => now,
        computer: () async => 'Test computer',
      );
      await bots.start();
      assistantFolder = bots.bots.single.folder;
    });

    tearDown(() {
      bots.dispose();
      workspace.dispose();
    });

    Future<void> untilTrue(bool Function() test) async {
      for (var i = 0; i < 400 && !test(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(test(), isTrue);
    }

    Future<String> callToolText(String name, Map<String, Object?> input) async {
      final answer = await ClaudeSdkTools.handle({
        'jsonrpc': '2.0',
        'id': 9,
        'method': 'tools/call',
        'params': {'name': name, 'arguments': input},
      }, ClaudeSdkCall(cwd: assistantFolder));
      final result = answer['result'] as Map;
      final text = ((result['content'] as List).first as Map)['text'] as String;
      if (result['isError'] == true) fail('Tool $name failed: $text');
      return text;
    }

    Future<String> retry(String chat, {String? queued}) =>
        callToolText('bot_retry_chat', {'chat': chat, 'queued': ?queued});

    /// A failed (429) turn with two held queued prompts and none delivered.
    Future<(AgentThread, _RetryBotTransport)> failedWithTwoHeld() async {
      final beforeTransports = transports.length;
      final thread = workspace.startAgent(workspace.projectAt(app));
      final session = thread.session;
      session.send(const ComposerMessage(text: 'initial task'));
      await untilTrue(
        () => session.isStreaming && transports.length > beforeTransports,
      );
      final transport = transports[beforeTransports];
      await untilTrue(() => transport.userTexts.length == 1);
      session.send(const ComposerMessage(text: 'follow up one'));
      session.send(const ComposerMessage(text: 'follow up two'));
      await untilTrue(() => session.queued.length == 2);
      transport.failTurn('429 rate limit exceeded');
      await untilTrue(
        () =>
            !session.isStreaming &&
            session.queued.length == 2 &&
            session.queued.every((e) => e.$2.held),
      );
      expect(BotTools.statusOf(thread), 'failed');
      await pumpEventQueue();
      expect(transport.userTexts, [
        'initial task',
      ], reason: 'No queued message may auto-start while the turn fails');
      return (thread, transport);
    }

    test('keeps previous behavior and reply when there are no held messages '
        'and queued is omitted', () async {
      final thread = workspace.startAgent(workspace.projectAt(app));
      thread.session.send(const ComposerMessage(text: 'initial task'));
      await untilTrue(
        () => thread.session.isStreaming && transports.isNotEmpty,
      );
      final transport = transports.last;
      await untilTrue(() => transport.userTexts.length == 1);
      transport.failTurn('temporary error');
      await untilTrue(
        () => !thread.session.isStreaming && thread.session.queued.isEmpty,
      );

      final answer = await retry(BotTools.idOf(thread));
      expect(answer, 'Asked it to try again.');
      await untilTrue(
        () => transport.userTexts.contains('Try again from where you stopped.'),
      );
    });

    test('default without queued keeps held messages held and says so; '
        'explicit queued: keep also keeps them held after a clean retry', () async {
      final (thread, transport) = await failedWithTwoHeld();
      final chatId = BotTools.idOf(thread);

      final defaultAnswer = await retry(chatId);
      expect(defaultAnswer, startsWith('Asked it to try again.'));
      expect(defaultAnswer, allOf(contains('2'), contains('held')));
      expect(thread.session.queued.length, 2);
      expect(thread.session.queued.every((e) => e.$2.held), isTrue);
      await untilTrue(() => transport.userTexts.length >= 2);
      expect(transport.userTexts, [
        'initial task',
        'Try again from where you stopped.',
      ]);

      // Resolve the still-streaming retry turn cleanly: held prompts must not
      // sneak out behind an implicit release.
      transport.finishTurn();
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(transport.userTexts.length, 2);
      expect(thread.session.queued.length, 2);
      expect(thread.session.queued.every((e) => e.$2.held), isTrue);

      // For the running state check explicit queued: 'keep' on a stopped chat.
      final (secondThread, secondTransport) = await failedWithTwoHeld();
      final keepAnswer = await retry(
        BotTools.idOf(secondThread),
        queued: 'keep',
      );
      expect(keepAnswer, allOf(contains('queue'), contains('held')));
      expect(secondThread.session.queued.every((e) => e.$2.held), isTrue);
      await untilTrue(() => secondTransport.userTexts.length >= 2);
      expect(secondTransport.userTexts.length, 2);
    });

    test('queued: resume sends retry first then delivers held messages in '
        'original order after each clean turn', () async {
      final (thread, transport) = await failedWithTwoHeld();
      final chatId = BotTools.idOf(thread);
      final answer = await retry(chatId, queued: 'resume');

      expect(answer, allOf(contains('Asked it to try again'), contains('2')));
      // Retry turn starts first; the released messages queue behind it
      // (nothing else written to the CLI while the retry turn runs).
      await untilTrue(() => thread.session.isStreaming);
      await untilTrue(() => thread.session.queued.every((e) => !e.$2.held));
      await untilTrue(() => transport.userTexts.length >= 2);
      expect(transport.userTexts, [
        'initial task',
        'Try again from where you stopped.',
      ]);

      transport.finishTurn();
      await untilTrue(() => transport.userTexts.length == 3);
      expect(transport.userTexts.last, 'follow up one');
      // The second follow-up stays behind the first turn, not parallel.
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(transport.userTexts.length, 3);

      transport.finishTurn();
      await untilTrue(() => transport.userTexts.length == 4);
      expect(transport.userTexts, [
        'initial task',
        'Try again from where you stopped.',
        'follow up one',
        'follow up two',
      ]);
    });

    test('queued: drop removes held messages before retrying and says how '
        'many', () async {
      final (thread, transport) = await failedWithTwoHeld();
      final chatId = BotTools.idOf(thread);
      final answer = await retry(chatId, queued: 'drop');

      expect(answer, startsWith('Asked it to try again.'));
      expect(answer, allOf(contains('Dropped 2'), contains('2')));
      expect(thread.session.queued, isEmpty);
      await untilTrue(
        () => transport.userTexts.contains('Try again from where you stopped.'),
      );
      expect(transport.userTexts, [
        'initial task',
        'Try again from where you stopped.',
      ]);
      transport.finishTurn();
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(transport.userTexts.length, 2);
    });

    test('bot failure and clean-stop notifications mention held messages '
        'when prompts remain un-delivered', () async {
      final base = bots.bots.single;
      final bot = bots.save(
        id: base.id,
        name: base.name,
        identity: base.identity,
        abilities: {...base.abilities, BotAbility.proactive},
        by: base,
      );
      bots.hasPhone = () => true;

      // #1: failure with held queue.
      final (thread, transport) = await failedWithTwoHeld();
      bots.watch(bot, thread);
      workspace.notifyListeners();
      await pumpEventQueue();
      final events = bots.recentEvents(bot).where((l) => l.contains('failed:'));
      expect(events, isNotEmpty);
      expect(
        events.last,
        allOf(
          contains('2 held'),
          contains('undelivered'),
          contains('bot_retry_chat'),
        ),
      );

      // #2: clean completion (done) with still-held prompts.
      final session = thread.session;
      await retry(BotTools.idOf(thread), queued: 'keep');
      workspace.notifyListeners();
      now = now.add(const Duration(minutes: 2));
      await untilTrue(() => session.isStreaming);
      await pumpEventQueue();
      transport.finishTurn();
      await untilTrue(() => !session.isStreaming);
      workspace.notifyListeners();
      await pumpEventQueue();
      final dones = bots.recentEvents(bot).where((l) => l.contains('done:'));
      expect(dones, isNotEmpty);
      expect(dones.last, contains('bot_retry_chat'));
      expect(dones.last, contains('not auto-sent'));
    });
  });
}

class _StreamingBotTransport implements ClaudeCodeTransport {
  final _messages = StreamController<Map<String, Object?>>.broadcast();
  final _exited = Completer<void>();
  bool _closed = false;
  bool _started = false;

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  @override
  void write(Map<String, Object?> message) {
    if (_closed) return;
    if (message['type'] == 'control_request') {
      _messages.add({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': message['request_id'],
          'response': <String, Object?>{},
        },
      });
      return;
    }
    if (message['type'] == 'user' && !_started) {
      _started = true;
      _messages.add({
        'type': 'system',
        'subtype': 'init',
        'session_id': 'bot-stream-session',
        'cwd': '/',
        'tools': const <String>[],
        'model': 'mock',
      });
      _messages.add({
        'type': 'stream_event',
        'event': {
          'type': 'content_block_start',
          'index': 0,
          'content_block': {'type': 'text', 'text': ''},
        },
      });
    }
  }

  void emitTextDelta(String text) {
    _messages.add({
      'type': 'stream_event',
      'event': {
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'text_delta', 'text': text},
      },
    });
  }

  void finishTurn() {
    _messages.add({
      'type': 'stream_event',
      'event': {'type': 'content_block_stop', 'index': 0},
    });
    _messages.add({
      'type': 'result',
      'subtype': 'success',
      'session_id': 'bot-stream-session',
      'is_error': false,
    });
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _messages.add(ClaudeExit.message(0, ''));
    unawaited(_messages.close());
    if (!_exited.isCompleted) _exited.complete();
  }

  @override
  Future<void> get exited => _exited.future;
}

class _RetryBotTransport implements ClaudeCodeTransport {
  static int _sessionSeq = 0;
  final String sessionId = 'retry-session-${++_sessionSeq}';
  final _messages = StreamController<Map<String, Object?>>.broadcast();
  final _exited = Completer<void>();
  bool _closed = false;
  bool _started = false;
  final userTexts = <String>[];

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  @override
  void write(Map<String, Object?> message) {
    if (_closed) return;
    if (message['type'] == 'control_request') {
      final request = (message['request'] as Map).cast<String, Object?>();
      final isCancel = request['subtype'] == 'cancel_async_message';
      if (isCancel && request['message_uuid'] != null) {
        _messages.add({
          'type': 'command_lifecycle',
          'command_uuid': request['message_uuid'],
          'state': 'cancelled',
        });
      }
      _messages.add({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': message['request_id'],
          'response': isCancel
              ? const <String, Object?>{'cancelled': true}
              : const <String, Object?>{},
        },
      });
      return;
    }
    if (message['type'] == 'user') {
      final content = ((message['message'] as Map)['content'] as List)
          .whereType<Map<Object?, Object?>>()
          .map((block) => '${block['text'] ?? ''}')
          .join();
      userTexts.add(content);
      if (!_started) {
        _started = true;
        _messages.add({
          'type': 'system',
          'subtype': 'init',
          'cwd': '/',
          'session_id': sessionId,
          'model': 'mock',
        });
      }
      _messages.add({...message, 'session_id': sessionId, 'isReplay': true});
      _messages.add({
        'type': 'command_lifecycle',
        'command_uuid': message['uuid'],
        'state': 'started',
      });
    }
  }

  void failTurn([String message = '429 rate limit exceeded']) {
    _messages.add({
      'type': 'result',
      'subtype': 'error_during_execution',
      'is_error': true,
      'result': message,
    });
  }

  void finishTurn() {
    _messages.add({'type': 'result', 'subtype': 'success', 'is_error': false});
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _messages.add(ClaudeExit.message(0, ''));
    unawaited(_messages.close());
    if (!_exited.isCompleted) _exited.complete();
  }

  @override
  Future<void> get exited => _exited.future;
}

Duration seconds(int n) => Duration(seconds: n);
Duration minutes(int n) => Duration(minutes: n);

class _FailingBotStore implements PreferenceStore {
  int writes = 0;

  @override
  Future<Map<String, Object?>> read() async => {};

  @override
  Future<void> write(Map<String, Object?> preferences) async {
    writes++;
    throw const FileSystemException('Test preference write failure');
  }
}

/// Lists [projects] once they come.
class _Catalog implements SessionCatalog {
  _Catalog(this._projects);

  final Future<List<ProjectRecord>> _projects;

  @override
  Future<List<ProjectRecord>> projects() => _projects;

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => const [];

  @override
  Future<void> delete(String id) async {}
}

/// Sessions kept by folder; those deleted.
class _KeptSessions implements SessionCatalog {
  _KeptSessions(this.kept);

  final Map<String, List<String>> kept;
  final deleted = <String>[];

  @override
  Future<List<ProjectRecord>> projects() async => [
    for (final MapEntry(key: path, value: ids) in kept.entries)
      ProjectRecord(
        path: path,
        sessions: [
          for (final id in ids)
            SessionRecord(
              id: id,
              title: '',
              updatedAt: DateTime(2026),
              cwd: path,
            ),
        ],
      ),
  ];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async =>
      (await projects()).where((p) => p.path == cwd).firstOrNull?.sessions ??
      const [];

  @override
  Future<void> delete(String id) async => deleted.add(id);
}
