import 'dart:io';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/side_panel/side_panel_pages.dart';
import 'package:baocode/feature_plugins.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_launch_additions.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/swarm/swarm_board.dart';
import 'package:baocode/swarm/swarm_feature.dart';
import 'package:baocode/swarm/swarm_files.dart';
import 'package:baocode/swarm/swarm_panel.dart';
import 'package:baocode/swarm/swarm_runtime.dart';
import 'package:baocode/swarm/swarm_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('swarm-feature'));
  tearDown(() => folder.deleteSync(recursive: true));

  test(
    'the first post survives a shutdown before the first members snapshot',
    () async {
      final files = SwarmFiles(folder.path);
      final board = SwarmBoard();
      board.members['coordinator'] = SwarmBoardMember('coordinator');
      files.append('lead', board.post('coordinator', 'hello').post);
      await files.written;
      final restored = (await files.load())['lead']!;
      expect(restored.posts.single.text, 'hello');
      expect(restored.members['coordinator']!.conversation, 'lead');
      expect(restored.members['coordinator']!.asleep, isTrue);
    },
  );

  test('a truncated multilingual post does not hide the saved swarm', () async {
    final files = SwarmFiles(folder.path);
    final board = SwarmBoard(title: 'test');
    board.members['coordinator'] = SwarmBoardMember('coordinator');
    final entry = board.post('coordinator', '第一条').post;
    files
      ..append('lead', entry)
      ..keep('lead', board);
    await files.written;
    final log = File(p.join(folder.path, 'boards', 'lead', 'board.jsonl'));
    await log.writeAsBytes([123, 34, 0xe4, 0xb8], mode: FileMode.append);
    final restored = (await files.load())['lead']!;
    expect(restored.posts.single.text, '第一条');
    files.append('lead', restored.post('coordinator', '第二条').post);
    await files.written;
    expect((await files.load())['lead']!.posts.map((p) => p.text), [
      '第一条',
      '第二条',
    ]);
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

  test(
    'off until the user turns it on; then its command, its tools and its '
    'page of each conversation\'s side panel; off again, none of them',
    () async {
      final workspace = Workspace.mock();
      addTearDown(workspace.dispose);
      final files = SwarmFiles(folder.path);
      final on = <List<String>>[];
      FeaturePlugins.restore(const [], (_) {}, keepOn: on.add);
      addTearDown(() => FeaturePlugins.unregister('swarm'));
      ClaudeLaunch launch() => ClaudeLaunchAdditions.snapshot().told(
        const ClaudeLaunch(cwd: '/app', instructions: 'Its own.'),
      );
      final chat = ChatSession(
        historyCount: 0,
        kernelContext: const KernelContext(cwd: '/app'),
      );
      addTearDown(chat.dispose);
      final remote = ChatSession(
        historyCount: 0,
        kernelContext: const KernelContext(cwd: 'ssh://box/app'),
      );
      addTearDown(remote.dispose);
      List<String> pages(ChatSession of) => [
        for (final page in SidePanelPages.of(of)) page.id,
      ];
      Future<void> written() async {
        for (var i = 0; i < 100 && launch().skillsDirectory == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }

      Future<void> expectNone() async {
        expect(pages(chat), isEmpty);
        expect(await offered('/app'), isNot(contains('swarm')));
        expect(launch().skillsDirectory, isNull);
        expect(workspace.conversationSetup, isNull);
      }

      FeaturePlugins.register(swarmFeature(workspace, files: files));
      expect(FeaturePlugins.isOn('swarm'), isFalse);
      await expectNone();

      FeaturePlugins.setOn('swarm', true);
      expect(on.last, ['swarm']);
      expect(pages(chat), ['swarm']);
      expect(await offered('/app'), containsAll(SwarmTools.names));
      // Not where there is no /swarm: on another machine.
      expect(pages(remote), isEmpty);
      expect(await offered('ssh://box/app'), isNot(contains('swarm')));
      await written();
      final skills = launch().skillsDirectory!;
      expect(launch().instructions, 'Its own.');
      expect(launch().arguments, containsAllInOrder(['--add-dir', skills]));
      // As any command of a project's, and none of the user's own touched.
      expect(p.isWithin(folder.path, skills), isTrue);
      expect(
        File(p.join(skills, '.claude', 'skills', 'swarm', 'SKILL.md'))
            .readAsStringSync(),
        contains('# You lead a swarm'),
      );

      FeaturePlugins.setOn('swarm', false);
      await expectNone();
      // And once more, as the first time.
      FeaturePlugins.setOn('swarm', true);
      expect(pages(chat), ['swarm']);
      await written();
      FeaturePlugins.setOn('swarm', false);
      await expectNone();
    },
  );

  group('the panel', () {
    late Workspace workspace;
    late SwarmRuntime runtime;
    setUp(() {
      workspace = Workspace.mock();
      runtime = SwarmRuntime(workspace);
    });
    tearDown(() {
      runtime.dispose();
      workspace.dispose();
    });

    /// Beside the conversation of [id].
    Future<void> show(WidgetTester tester, String id) async {
      tester.view
        ..physicalSize = const Size(520, 700)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final session = _Named(id);
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SwarmPanel(
              runtime: runtime,
              host: SidePanelPageHost(session: session, showBeside: (_) {}),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    /// One led by [id], whose conversations are gone.
    Swarm add(String id, String title, {List<String> workers = const []}) {
      final board = SwarmBoard(title: title);
      board.members[SwarmBoard.coordinator] = SwarmBoardMember(
        SwarmBoard.coordinator,
        conversation: id,
      );
      if (workers.isNotEmpty) {
        board.add(SwarmBoard.coordinator, [
          for (final name in workers)
            (
              member: SwarmBoardMember(
                name,
                conversation: '$id-$name',
                model: 'DeepSeek · routing group',
              ),
              brief: 'your part',
            ),
        ]);
      }
      return runtime.swarms[id] = Swarm(id, board);
    }

    testWidgets('says how to start one where there is none', (tester) async {
      add('other', 'Not its own', workers: ['parser']);
      await show(tester, 'chat');
      expect(find.textContaining('Type /swarm'), findsOneWidget);
      expect(find.text('Not its own'), findsNothing);
      // One named but never manned is none.
      add('chat', 'Nothing');
      await show(tester, 'chat');
      expect(find.textContaining('Type /swarm'), findsOneWidget);
    });

    testWidgets('has the swarm the conversation is in, its lead\'s or a '
        'worker\'s, whose others may be gone', (tester) async {
      final swarm = add('a', 'The parser', workers: ['parser', 'old']);
      swarm.board
        ..post('parser', '@coordinator [done] it **works**')
        ..kill('old');
      add('b', 'Another', workers: ['docs']);
      for (final (id, here) in [('a', 'coordinator'), ('a-parser', 'parser')]) {
        await show(tester, id);
        expect(find.text('The parser'), findsOneWidget);
        expect(find.text('Another'), findsNothing);
        expect(find.text('$here  this conversation'), findsOneWidget);
        expect(find.text('Its conversation is gone · Lead'), findsOneWidget);
        expect(
          find.text('Its conversation is gone · DeepSeek'),
          findsOneWidget,
        );
        expect(find.text('Ended · DeepSeek'), findsOneWidget);
        expect(
          find.textContaining('#3  parser  → coordinator'),
          findsOneWidget,
        );
      }
    });
  });
}

class _Named extends ChatSession {
  _Named(this._id) : super(historyCount: 0);

  final String _id;

  @override
  String? get sessionId => _id;
}
