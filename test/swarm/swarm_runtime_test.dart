import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/claude.dart' show ClaudeHistoryPage;
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/chat/side_panel/side_panel_pages.dart';
import 'package:baocode/chat/turn_notes.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/kernel/extension_switches.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/swarm/swarm_board.dart';
import 'package:baocode/swarm/swarm_files.dart';
import 'package:baocode/swarm/swarm_panel.dart';
import 'package:baocode/swarm/swarm_policy.dart';
import 'package:baocode/swarm/swarm_runtime.dart';
import 'package:baocode/swarm/swarm_texts.dart';
import 'package:baocode/swarm/swarm_tools.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/workspace/session_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late KernelDescriptor kernel;
  kernel = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.auto_awesome_rounded,
    description: '',
    create: (context) => ClaudeCodeKernel(
      kernel,
      context,
      start: (launch) async => _Agent(
        await MockClaudeCodeTransport.start(launch),
        launch,
        launch.resume ?? 'session${_Agent.started.length}',
      ),
    ),
  );
  late Workspace workspace;
  late SwarmRuntime runtime;
  late String folder;
  late SwarmPolicy policy;

  Future<void> begin({
    bool persist = true,
    bool confirmBeforeLaunch = false,
    Set<String>? skills,
  }) async {
    runtime = SwarmRuntime(
      workspace,
      files: persist ? SwarmFiles(p.join(folder, 'swarm')) : null,
      policy: () => policy,
      supportSkills: skills == null ? null : (_) => skills,
      confirmBeforeLaunch: confirmBeforeLaunch,
    );
    SwarmTools.register(runtime);
    await runtime.start();
  }

  setUp(() async {
    _Agent.started.clear();
    policy = const SwarmPolicy(worker: 'You are {name}, for {boss}.{copy}');
    folder = Directory.systemTemp
        .createTempSync('swarm')
        .resolveSymbolicLinksSync();
    workspace = Workspace(
      kernels: [kernel],
      projects: [Project('app', folder)],
    );
    SessionTools.register(workspace);
    await begin();
  });

  tearDown(() async {
    runtime.dispose();
    SwarmTools.unregister();
    SessionTools.unregister();
    workspace.dispose();
    await runtime.files?.written;
    Directory(folder).deleteSync(recursive: true);
  });

  Future<void> until(bool Function() test, [String? what]) async {
    for (var i = 0; i < 500 && !test(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(test(), isTrue, reason: what);
  }

  /// Long enough for what is not to happen to have happened.
  Future<void> while_() =>
      Future<void>.delayed(const Duration(milliseconds: 150));

  Future<String> call(
    String? from,
    String tool, [
    Map<String, Object?> input = const {},
  ]) async {
    final answer = await ClaudeSdkTools.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {'name': tool, 'arguments': input},
    }, ClaudeSdkCall(cwd: folder, sessionId: from));
    final result = answer['result'] as Map;
    return ((result['content'] as List).single as Map)['text'] as String;
  }

  Future<String> swarm(String? from, Map<String, Object?> input) =>
      call(from, 'swarm', input);
  Future<String> post(String? from, String text) =>
      call(from, 'post_message', {'text': text});

  void pick(KernelChoice? choice, String id) =>
      choice!.onSelected(choice.options.firstWhere((o) => o.id == id));

  /// A conversation in a turn on what the user typed, on [model].
  Future<AgentThread> asked(String text, {String model = 'sonnet'}) async {
    final thread = workspace.startAgent(
      workspace.projectAt(folder),
      reuseEmpty: false,
    );
    pick(thread.session.permissions, 'acceptEdits');
    thread.session.send(ComposerMessage(text: text));
    await until(() => thread.id != null && thread.session.isStreaming, text);
    // The CLI says which there are, once it runs.
    await until(() => thread.session.models!.options.length > 1, 'models');
    pick(thread.session.models, model);
    await until(
      () => thread.session.selected(KernelChoiceKind.model) == model,
      model,
    );
    return thread;
  }

  _Agent agentOf(AgentThread thread) =>
      _Agent.started.lastWhere((agent) => agent.id == thread.id);

  /// A swarm of [names], each at its part, their lead at rest.
  Future<(AgentThread, List<AgentThread>)> swarmOf(List<String> names) async {
    final lead = await asked('/swarm rewrite the parser');
    for (final name in names) {
      expect(
        await swarm(lead.id, {'action': 'add', 'name': name, 'brief': 'do it'}),
        startsWith('Added @$name on '),
      );
    }
    final workers = [
      for (final name in names)
        runtime.threadOf(runtime.swarms[lead.id]!, name)!,
    ];
    for (final worker in workers) {
      await until(() => worker.id != null && worker.session.isStreaming);
    }
    agentOf(lead).reply('They are on it.');
    await until(() => !lead.session.isStreaming);
    return (lead, workers);
  }

  group('Swarm launch and addressing regressions', () {
    test('skip next time leaves a sent-back roster pending', () async {
      runtime.dispose();
      await begin(confirmBeforeLaunch: true);
      final lead = await asked('/swarm audit');
      Future<String> propose(String name) => swarm(lead.id, {
        'action': 'propose',
        'workers': [
          {'name': name, 'brief': 'review $name'},
        ],
      });
      expect(await propose('parser'), contains('Proposed draft'));
      final it = runtime.swarms[lead.id]!;
      runtime.setAutoLaunch(true);
      agentOf(lead).reply('Please confirm');
      await until(() => !lead.session.isStreaming);
      runtime.sendBackDraft(it, 'Review only the lexer');
      await until(() => agentOf(lead).heard.length == 2);
      final response = await propose('lexer');
      expect(it.board.liveWorkers, isEmpty, reason: response);
      expect(it.draft!.round, 2);
      expect(it.draft!.activeWorkers.single.name, 'lexer');
      final more = await swarm(lead.id, {
        'action': 'add',
        'name': 'checker',
        'brief': 'check lexer',
      });
      expect(more, startsWith('Staged @checker'));
      expect(it.draft!.activeWorkers.length, 2);
      expect(_Agent.started, hasLength(1));

      // A separate swarm does use the newly saved preference.
      final next = await asked('/swarm another task');
      expect(
        await swarm(next.id, {
          'action': 'propose',
          'workers': [
            {'name': 'reader', 'brief': 'review'},
          ],
        }),
        startsWith('Auto-launched'),
      );
      expect(runtime.swarms[next.id]!.board.liveWorkers.single.name, 'reader');
      expect(it.board.liveWorkers, isEmpty);
    });

    test('an unknown mention never becomes a broadcast', () async {
      final (lead, workers) = await swarmOf(['parser', 'docs']);
      final it = runtime.swarms[lead.id]!;
      for (final worker in workers) {
        agentOf(worker).reply('Waiting.');
        await until(() => !worker.session.isStreaming);
      }
      await while_();
      final before = [
        for (final worker in workers) agentOf(worker).heard.length,
      ];
      final head = it.board.head;
      expect(
        () => runtime.postFromUser(it, '@parsr please recheck'),
        throwsA(isA<SwarmRefusal>()),
      );
      await while_();
      expect(it.board.head, head);
      expect([
        for (final worker in workers) agentOf(worker).heard.length,
      ], before);
    });

    test('a missing model requires a new choice before launch', () async {
      runtime.dispose();
      await begin(confirmBeforeLaunch: true);
      final lead = await asked('/swarm check');
      final response = await swarm(lead.id, {
        'action': 'propose',
        'workers': [
          {'name': 'parser', 'brief': 'check'},
        ],
      });
      expect(response, contains('Proposed draft'));
      final it = runtime.swarms[lead.id]!;
      // Simulate a previously selected model going away before confirmation.
      runtime.updateDraft(it, (draft) {
        draft.workers.single
          ..modelId = 'unavailable'
          ..modelLabel = 'Gone';
      });
      await runtime.launchDraft(it);
      expect(
        it.draft!.launched,
        isFalse,
        reason: '${it.draft!.launchedSummary}',
      );
      expect(it.board.liveWorkers, isEmpty);
      expect(it.draft!.error, contains('Gone'));
      expect(_Agent.started, hasLength(1));
      runtime.updateDraft(it, (draft) {
        draft.workers.single
          ..modelId = 'haiku'
          ..modelLabel = 'Haiku';
      });
      await runtime.launchDraft(it);
      expect(it.draft!.launched, isTrue);
      expect(it.draft!.error, isNull);
      expect(
        runtime
            .threadOf(it, 'parser')!
            .session
            .selected(KernelChoiceKind.model),
        'haiku',
      );
    });

    test(
      'a roster can exceed eight workers but keeps the per-call guard',
      () async {
        runtime.dispose();
        await begin(confirmBeforeLaunch: true);
        final lead = await asked('/swarm review');
        Future<String> propose(int count) => swarm(lead.id, {
          'action': 'propose',
          'workers': [
            for (var i = 0; i < count; i++)
              {'name': 'reader-$i', 'brief': 'read'},
          ],
        });
        expect(await propose(9), startsWith('Proposed draft'));
        expect(await propose(601), contains('At most 600'));
        expect(runtime.swarms[lead.id]!.draft!.activeWorkers, hasLength(9));
        expect(_Agent.started, hasLength(1));
      },
    );
  });

  group('Swarm support roles', () {
    Future<(AgentThread, Swarm)> roster(
      Set<String> skills, {
      bool confirm = true,
    }) async {
      runtime.dispose();
      await begin(confirmBeforeLaunch: confirm, skills: skills);
      final lead = await asked('/swarm inspect');
      final result = await swarm(lead.id, {
        'action': 'propose',
        'workers': [
          {'name': 'reader', 'brief': 'review', 'model': 'haiku'},
        ],
      });
      expect(result, startsWith(confirm ? 'Proposed draft' : 'Auto-launched'));
      final it = runtime.swarms[lead.id]!;
      agentOf(lead).reply('Proposed');
      await until(() => !lead.session.isStreaming);
      return (lead, it);
    }

    Future<AgentThread> running(Swarm it, String name) async {
      final thread = runtime.threadOf(it, name)!;
      await until(() => thread.id != null && thread.session.isStreaming);
      return thread;
    }

    Future<void> finish(AgentThread thread) async {
      agentOf(thread).reply('Waiting.');
      await until(() => !thread.session.isStreaming);
    }

    test('absent skills cost nothing, explicit opt-in and removal survive confirmation', () async {
      final (_, it) = await roster({});
      expect(it.draft!.workers.single.name, 'reader');
      runtime.selectSupport(it, SwarmSupport.monitor, true);
      runtime.selectSupport(it, SwarmSupport.narrator, true);
      runtime.selectSupport(it, SwarmSupport.monitor, false);
      expect(it.draft!.workers.map((w) => w.name), ['reader', 'narrator']);
      expect(_Agent.started, hasLength(1));
      await runtime.launchDraft(it);
      expect(it.draft!.error, isNull);
      final narrator = await running(it, 'narrator');
      expect(narrator.session.selected(KernelChoiceKind.model), 'sonnet');
      expect(it.board.supportMember(SwarmSupport.monitor), isNull);
      expect(it.board.authors.single.name, 'reader');
    });

    test(
      'disabled support skills stay off, including on auto-launch',
      () async {
        final original = ExtensionSwitches.current;
        addTearDown(() => ExtensionSwitches.current = original);
        ExtensionSwitches.current = () => const ExtensionSwitches(
          disabledSkills: {'swarm_monitor', 'swarm_narrator'},
        );
        final (_, it) = await roster({
          'swarm_monitor',
          'swarm_narrator',
        }, confirm: false);
        expect(it.board.liveWorkers.single.name, 'reader');
        expect(runtime.availableSupport(it), isEmpty);
        expect(runtime.canEnable(it, SwarmSupport.monitor), isFalse);
      },
    );

    test('monitor failure restores the built-in alert and a silent narrator does not trigger one', () async {
      final (lead, it) = await roster({
        'swarm_monitor',
        'swarm_narrator',
      }, confirm: false);
      final reader = await running(it, 'reader');
      final monitor = await running(it, 'monitor');
      final narrator = await running(it, 'narrator');
      await finish(narrator);
      agentOf(monitor).fail('API error');
      await until(() => !monitor.session.isStreaming);
      expect(agentOf(lead).heard, hasLength(1));
      await finish(reader);
      await until(() => agentOf(lead).heard.length == 2);
      expect(agentOf(lead).given.single, contains('@reader ended'));
      expect(agentOf(lead).given.single, isNot(contains('@narrator ended')));
      runtime.checkMonitor(it);
      expect(agentOf(monitor).heard, hasLength(1));
    });

    test('the monitor respects a worker paused on its own', () async {
      final (_, it) = await roster({'swarm_monitor'}, confirm: false);
      final reader = await running(it, 'reader');
      final monitor = await running(it, 'monitor');
      await finish(monitor);
      runtime.pause(it, 'reader');
      await until(() => !reader.session.isStreaming);
      runtime.checkMonitor(it);
      await while_();
      expect(agentOf(monitor).heard, hasLength(1));
      expect(it.board.readyForMonitor, isFalse);
      runtime.goOn(it, only: 'reader');
      await until(() => agentOf(reader).heard.length == 2);
      await finish(reader);
      runtime.checkMonitor(it);
      await until(() => agentOf(monitor).heard.length == 2);
    });

    test('the monitor can re-ping one worker and caps checks on an unchanged board', () async {
      final (lead, it) = await roster({'swarm_monitor'}, confirm: false);
      final reader = await running(it, 'reader');
      final monitor = await running(it, 'monitor');
      await finish(monitor);
      await finish(reader);
      runtime.checkMonitor(it);
      await until(() => agentOf(monitor).heard.length == 2);
      expect(
        await post(monitor.id, '@reader [stall] #999'),
        contains('Only during'),
      );
      expect(
        await post(monitor.id, '@reader [stall] #1 please report'),
        contains('Posted'),
      );
      await until(() => agentOf(reader).heard.length == 2);
      await call(reader.id, 'read_board');
      await finish(reader);
      await finish(monitor);
      expect(agentOf(lead).heard, hasLength(1));
      for (var cycle = 0; cycle < 2; cycle++) {
        for (var tick = 0; tick < 3; tick++) {
          runtime.checkMonitor(it);
        }
        await until(() => agentOf(monitor).heard.length == cycle + 3);
        await finish(monitor);
      }
      for (var i = 0; i < 12; i++) {
        runtime.checkMonitor(it);
      }
      await while_();
      expect(agentOf(monitor).heard, hasLength(4));
      runtime.kill(it, 'monitor');
      expect(it.board.supportMember(SwarmSupport.monitor), isNull);
    });

    test('enabled roles stage once, and the narrator publishes without ringing the lead', () async {
      final (lead, it) = await roster({'swarm_narrator', 'swarm_monitor'});
      expect(it.draft!.workers, hasLength(3));
      await swarm(lead.id, {
        'action': 'add',
        'name': 'second',
        'brief': 'cross check',
      });
      expect(it.draft!.workers, hasLength(4));
      expect(_Agent.started, hasLength(1));
      await runtime.launchDraft(it);
      expect(it.draft!.error, isNull);
      final reader = await running(it, 'reader');
      final narrator = await running(it, 'narrator');
      final monitor = await running(it, 'monitor');
      expect(agentOf(narrator).launch.instructions, contains('swarm narrator'));
      expect(agentOf(monitor).launch.instructions, contains('swarm monitor'));
      expect(
        await post(narrator.id, '@coordinator test'),
        contains('Narrators do not post'),
      );
      expect(
        await swarm(monitor.id, {
          'action': 'add',
          'name': 'fake',
          'brief': 'oops',
        }),
        contains('cannot delegate'),
      );
      expect(
        await post(monitor.id, '@reader [stall] #1'),
        contains('Only during'),
      );
      final head = it.board.head;
      final overview = {
        'action': 'overview',
        'headline': 'Checking #1',
        'as_of_seq': head,
      };
      expect(await swarm(reader.id, overview), contains('Only the narrator'));
      expect(await swarm(narrator.id, overview), 'Overview updated.');
      expect(it.board.head, head);
      await finish(narrator);
      expect(it.board.members['narrator']!.wake, SwarmWake.anything);
      await post(reader.id, 'partial progress');
      await until(() => agentOf(narrator).heard.length == 2);
      expect(agentOf(lead).heard, hasLength(1));
      expect(
        await swarm(narrator.id, {...overview, 'as_of_seq': head + 1}),
        contains('current board cursor'),
      );
      await call(narrator.id, 'read_board');
      expect(
        await swarm(narrator.id, {...overview, 'as_of_seq': head + 1}),
        contains('updated'),
      );
      await runtime.files!.written;
      final restored = (await runtime.files!.load())[it.id]!;
      expect(restored.supportMember(SwarmSupport.narrator)!.name, 'narrator');
      expect(restored.overview, 'Checking #1');
      expect(restored.overviewSeq, head + 1);
      final file = File(p.join(folder, 'swarm', 'boards', it.id, 'view.json'));
      expect(jsonDecode(file.readAsStringSync())['as_of_seq'], head + 1);
    });

    test('monitor waits out busy turns, throttles alerts and goes dormant after done', () async {
      final (lead, it) = await roster({'swarm_monitor'}, confirm: false);
      final monitor = await running(it, 'monitor');
      final reader = await running(it, 'reader');
      await finish(monitor);
      runtime.checkMonitor(it);
      expect(agentOf(monitor).heard, hasLength(1));
      await finish(reader);
      expect(agentOf(lead).heard, hasLength(1));
      runtime.checkMonitor(it);
      await until(() => agentOf(monitor).heard.length == 2);
      expect(agentOf(monitor).heard.last, contains('[monitor]'));
      expect(
        await call(monitor.id, 'read_board', {'status': true}),
        contains('@reader'),
      );
      expect(
        await post(monitor.id, '@all [stall] #1'),
        contains('Only during'),
      );
      expect(
        await post(monitor.id, '@reader [stall] #1 @coordinator'),
        contains('Only during'),
      );
      expect(
        await post(monitor.id, '@coordinator [stall] #1 has no report'),
        contains('Posted'),
      );
      await until(() => agentOf(lead).heard.length == 2);
      await call(lead.id, 'read_board');
      await finish(monitor);
      await finish(lead);
      runtime.checkMonitor(it);
      runtime.checkMonitor(it);
      expect(agentOf(monitor).heard, hasLength(2));
      runtime.stopAll(it);
      runtime.checkMonitor(it);
      expect(agentOf(monitor).heard, hasLength(2));
      runtime.goOn(it);
      await post(lead.id, '[done] complete');
      for (var i = 0; i < 9; i++) {
        runtime.checkMonitor(it);
      }
      expect(agentOf(monitor).heard, hasLength(2));
    });

    test('a worker adds a helper with the same MCP access but cannot manage siblings', () async {
      final (lead, [parent, sibling]) = await swarmOf(['parent', 'sibling']);
      expect(
        await swarm(parent.id, {
          'action': 'add',
          'name': 'check',
          'brief': 'verify',
        }),
        contains('Added @check'),
      );
      final helper = await running(runtime.swarms[lead.id]!, 'check');
      expect(agentOf(helper).launch.userServers, isTrue);
      expect(agentOf(helper).launch.tools, isNot(contains('Agent')));
      await finish(helper);
      expect(
        await swarm(parent.id, {
          'action': 'model',
          'name': 'check',
          'model': 'haiku',
        }),
        startsWith('@check is on'),
      );
      expect(helper.session.selected(KernelChoiceKind.model), 'haiku');
      expect(
        await swarm(sibling.id, {'action': 'kill', 'name': 'check'}),
        contains('only the workers you added'),
      );
      expect(
        await swarm(parent.id, {'action': 'kill', 'name': 'check'}),
        startsWith('Ended @check'),
      );
    });
  });

  for (final confirmAfterReply in [true, false]) {
    test(
      'coordinator wakes on a report when confirmation follows its reply: $confirmAfterReply',
      () async {
        runtime.dispose();
        await begin(persist: false, confirmBeforeLaunch: true);
        final lead = await asked('/swarm review');
        expect(
          await swarm(lead.id, {
            'action': 'propose',
            'workers': [
              {'name': 'reader', 'brief': 'review'},
            ],
          }),
          startsWith('Proposed draft'),
        );
        final it = runtime.swarms[lead.id]!;
        Future<void> reply() async {
          agentOf(lead).reply('Waiting for approval');
          await until(() => !lead.session.isStreaming);
          await while_();
        }

        if (confirmAfterReply) await reply();
        await runtime.launchDraft(it);
        final reader = runtime.threadOf(it, 'reader')!;
        await until(() => reader.id != null && reader.session.isStreaming);
        if (!confirmAfterReply) await reply();
        await post(reader.id, '@coordinator [done] review complete');
        agentOf(reader).reply('Report sent.');
        await until(() => !reader.session.isStreaming);
        await until(
          () => agentOf(lead).heard.length == 2,
          "The first worker report should wake the coordinator.",
        );
        expect(agentOf(lead).heard.last, contains('new board message #2'));
      },
    );
  }

  test('a shared worker starts inside its own worktree', () async {
    Future<void> git(List<String> args) async {
      final result = await Process.run('git', args, workingDirectory: folder);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }

    await git(['init', '-q']);
    await git([
      '-c',
      'user.name=Test',
      '-c',
      'user.email=test@example.com',
      'commit',
      '--allow-empty',
      '-m',
      'init',
    ]);
    final lead = await asked('/swarm test');
    final result = await swarm(lead.id, {
      'action': 'add',
      'name': 'writer',
      'brief': 'write',
      'workspace': 'share',
    });
    expect(result, startsWith('Added @writer'));
    final it = runtime.swarms[lead.id]!;
    final worker = runtime.threadOf(it, 'writer')!;
    final copy = it.board.members['writer']!.folder!;
    addTearDown(() async {
      if (Directory(copy).existsSync()) await git(['worktree', 'remove', copy]);
    });
    await until(() => worker.id != null && worker.session.isStreaming);
    expect(agentOf(worker).launch.cwd, copy);
    expect(agentOf(worker).launch.directories, isNot(contains(folder)));
    expect(workspace.parentOf(worker), same(lead));
    expect(await agentOf(worker).edit('README'), isNull);
    expect(await agentOf(lead).edit(p.join(folder, 'README')), isNull);
    expect(
      await agentOf(lead).edit(p.join(copy, 'README')),
      contains('@writer'),
    );
  });

  test('relative paths and symlinks use the same file lock', () async {
    final (_, [parser, docs]) = await swarmOf(['parser', 'docs']);
    final file = File(p.join(folder, 'notes'))..writeAsStringSync('notes');
    expect(await agentOf(parser).edit(file.path), isNull);
    expect(await agentOf(docs).edit('notes'), contains('@parser'));
    if (!Platform.isWindows) {
      final link = Link(p.join(folder, 'alias'))..createSync(file.path);
      expect(await agentOf(docs).edit(link.path), contains('@parser'));
    }
  });

  test('only an exact command starts a swarm', () {
    expect(SwarmRuntime.asks('/swarm-next task'), isFalse);
    expect(SwarmRuntime.asks('/swarm.txt'), isFalse);
    expect(SwarmRuntime.asks(' /swarm task'), isTrue);
  });

  test(
    'invalid counts cannot start a worker or allocate an oversized batch',
    () async {
      final lead = await asked('/swarm task');
      for (final n in [0, -1, 1.5, 1000]) {
        expect(
          await swarm(lead.id, {
            'action': 'add',
            'name': 'fix',
            'brief': 'task',
            'n': n,
          }),
          contains('between 1 and 600'),
        );
      }
      expect(runtime.swarms, isEmpty);
    },
  );

  test(
    'stopping all blocks new workers and model changes until resumed',
    () async {
      final (lead, [parser]) = await swarmOf(['parser']);
      final it = runtime.swarms[lead.id]!;
      runtime.stopAll(it);
      await until(() => !parser.session.isStreaming);
      expect(
        await swarm(lead.id, {
          'action': 'add',
          'name': 'more',
          'brief': 'task',
        }),
        contains('stopped'),
      );
      expect(
        await swarm(lead.id, {
          'action': 'model',
          'name': 'parser',
          'model': 'sonnet',
        }),
        contains('stopped'),
      );
      expect(it.board.liveWorkers, hasLength(1));
      expect(parser.session.isStreaming, isFalse);
    },
  );

  test('board tools are hidden in ordinary chats and kept on resume', () async {
    final (lead, [worker]) = await swarmOf(['parser']);
    Set<String> hidden(String? id, [Set<String> commands = const {}]) =>
        ClaudeSdkTools.hiddenTools(folder, id, commands).toSet();
    expect(hidden('ordinary'), containsAll(SwarmTools.names));
    expect(hidden(null), containsAll(SwarmTools.names));
    expect(hidden(null, {'/swarm'}), isEmpty);
    expect(hidden(lead.id), isEmpty);
    expect(hidden(worker.id), isEmpty);
    final setup = workspace.conversationSetup!(worker.id!, null)!;
    expect(hidden(null, setup.activeCommands), isEmpty);
    expect(setup.refuseShellCommand!('find ~'), isNotNull);
  });

  test('only the user starts one: they typed /swarm', () async {
    final chat = await asked('please use a swarm for this');
    expect(
      await swarm(chat.id, {'action': 'add', 'name': 'x', 'brief': 'y'}),
      startsWith('Only the user starts a swarm'),
    );
    expect(
      await swarm(chat.id, {'action': 'title', 'title': 'y'}),
      startsWith('Only the user starts a swarm'),
    );
    expect(await post(chat.id, 'hi'), startsWith('There is no swarm here.'));
    expect(runtime.swarms, isEmpty);
  });

  test('an agent without the command is told what it says, as the user types '
      'it', () async {
    final session = _OnPlugin();
    addTearDown(session.dispose);
    expect(
      TurnNotes.of(session, '/swarm rewrite the parser').single,
      allOf(startsWith('<system-reminder># You lead a swarm'), contains('add')),
    );
    expect(TurnNotes.of(session, 'about /swarm'), isEmpty);
    // Claude Code has it: its own skill.
    final chat = ChatSession(historyCount: 0);
    addTearDown(chat.dispose);
    expect(TurnNotes.of(chat, '/swarm rewrite the parser'), isEmpty);
  });

  test('a worker is a conversation beside its lead\'s, briefed, with what is a '
      'worker\'s; the user\'s own picks are left alone', () async {
    final lead = await asked('/swarm rewrite the parser');
    expect(
      await swarm(lead.id, {'action': 'title', 'title': 'The parser'}),
      'The swarm is "The parser".',
    );
    final picked = workspace.newAgentModel;
    final answer = await swarm(lead.id, {
      'action': 'add',
      'name': 'parser',
      'brief': 'You own reader.go.',
      'model': 'haiku',
    });
    expect(answer, contains('1 alive'));
    expect(answer, contains('The brief is #1 on the board.'));
    final worker = runtime.threadOf(runtime.swarms[lead.id]!, 'parser')!;
    await until(() => worker.id != null && worker.session.isStreaming);
    expect(worker.title, 'parser');
    expect(workspace.parentOf(worker), same(lead));
    expect(worker.session.selected(KernelChoiceKind.model), 'haiku');
    expect(worker.session.selected(KernelChoiceKind.permission), 'acceptEdits');
    expect(workspace.newAgentModel, picked);

    final agent = agentOf(worker);
    expect(agent.launch.tools, isNot(contains('Agent')));
    expect(agent.launch.tools, containsAll(['Bash', 'Skill']));
    expect(agent.launch.userServers, isTrue);
    expect(agent.launch.arguments, isNot(contains('--strict-mcp-config')));
    expect(agent.launch.arguments, contains('--mcp-config'));
    expect(workspace.conversationSetup!(worker.id!, null)!.userServers, isTrue);
    expect(
      agent.launch.instructions,
      '${SwarmTexts.searchScope}\n\nYou are parser, for coordinator.',
    );
    // What the lead says is not the user's: no hook on theirs hears it.
    expect(agent.given.single, contains('#1 on the board:\n\nYou own reader'));
    expect(
      agent.heard.single,
      allOf(contains('start on your part, #1'), isNot(contains('reader'))),
    );
    // The lead has all it had.
    expect(agentOf(lead).launch.tools, isNull);

    // It has the board to talk on, and nobody else.
    expect(
      await call(worker.id, 'session_send', {'session': lead.id, 'text': 'x'}),
      startsWith('Not for a worker of a swarm'),
    );
    expect(await call(lead.id, 'session_list'), contains('| parser |'));
  });

  test('what the lead may do unasked its workers may, as it is now: one that '
      'waited on the user goes on; one the user set apart stays so', () async {
    final (lead, [parser, docs]) = await swarmOf(['parser', 'docs']);
    await swarm(parser.id, {'action': 'add', 'name': 'lexer', 'brief': 'x'});
    final lexer = runtime.threadOf(runtime.swarms[lead.id]!, 'lexer')!;
    await until(() => lexer.id != null && lexer.session.isStreaming);
    String? of(AgentThread thread) =>
        thread.session.selected(KernelChoiceKind.permission);
    expect([of(parser), of(docs), of(lexer)], List.filled(3, 'acceptEdits'));

    agentOf(parser).ask();
    await until(() => parser.session.pendingInteraction != null);
    pick(docs.session.permissions, 'default');
    pick(lead.session.permissions, 'bypassPermissions');
    await until(() => of(parser) == 'bypassPermissions');
    // Its request was let go, not left on the user.
    await until(() => parser.session.pendingInteraction == null);
    expect(agentOf(parser).allowed, 1);
    // And its helper's with it, by who added it.
    await until(() => of(lexer) == 'bypassPermissions');
    expect(of(docs), 'default');
    // Nothing is asked from then on.
    agentOf(lexer).ask();
    await until(() => agentOf(lexer).allowed == 1);
    expect(lexer.session.pendingInteraction, isNull);
    // One added now is on them from its start; the user's own are theirs.
    await swarm(lead.id, {'action': 'add', 'name': 'late', 'brief': 'x'});
    final late_ = runtime.threadOf(runtime.swarms[lead.id]!, 'late')!;
    expect(of(late_), 'bypassPermissions');

    // Back again, they follow too.
    pick(lead.session.permissions, 'default');
    await until(() => of(parser) == 'default' && of(lexer) == 'default');

    // Left to Claude's judgement, which only some models can: the others are
    // on the nearest that lets them do no more.
    pick(lead.session.models, 'opus');
    await until(
      () => lead.session.permissions!.options.any((o) => o.id == 'auto'),
    );
    pick(lead.session.permissions, 'auto');
    await until(
      () => of(parser) == 'acceptEdits' && of(lexer) == 'acceptEdits',
    );
    // Its CLI answers one switch before the next.
    await while_();
    pick(lead.session.permissions, 'bypassPermissions');
    await until(() => of(parser) == 'bypassPermissions');
    expect(of(docs), 'default');
  });

  test('a file is the first one\'s who writes it, until their turn ends: '
      'another\'s edit is turned down, and they are told by whom', () async {
    final (lead, [parser, docs]) = await swarmOf(['parser', 'docs']);
    final file = p.join(folder, 'reader.go');
    expect(await agentOf(parser).edit(file), isNull);
    expect(await agentOf(parser).edit(file), isNull, reason: 'its own');
    expect(
      await agentOf(docs).edit(p.join(folder, 'lib', '..', 'reader.go')),
      startsWith('Not written: @parser is changing'),
    );
    expect(await agentOf(docs).edit(p.join(folder, 'README.md')), isNull);
    // The lead's as well, once it is in a turn of its own.
    lead.session.send(const ComposerMessage(text: 'and the README?'));
    await until(() => lead.session.isStreaming);
    expect(
      await agentOf(lead).edit(p.join(folder, 'README.md')),
      startsWith('Not written: @docs'),
    );
    // One of no swarm is none of its business.
    final other = await asked('fix reader.go');
    expect(await agentOf(other).edit(file), isNull);

    agentOf(parser).reply('Done.');
    await until(() => !parser.session.isStreaming);
    expect(await agentOf(docs).edit(file), isNull);
    // Ended in the middle of it, it has it no more either.
    await swarm(lead.id, {'action': 'kill', 'name': 'docs'});
    expect(await agentOf(lead).edit(file), isNull);
  });

  test('a post wakes the one asleep it calls on, with its number alone; one in '
      'a turn once that is over', () async {
    final (lead, [parser, docs]) = await swarmOf(['parser', 'docs']);
    expect(
      await post(parser.id, '@coordinator [done] secret'),
      'Posted as #3. @coordinator will read it.',
    );
    await until(() => agentOf(lead).heard.length == 2);
    final ring = agentOf(lead).heard.last;
    expect(ring, contains('[swarm] new board message #3'));
    expect(ring, contains('board is at #3, and you have read up to #2'));
    expect(ring, isNot(contains('secret')));
    // It shows as the worker's, to open it by.
    final shown = [
      for (var i = 0; i < lead.session.itemCount; i++)
        if (lead.session.itemAt(i) case final UserMessageItem item) item,
    ].last;
    expect(shown.fromSession, parser.id);
    expect(SessionTools.handedFrom(lead.session, workspace), [parser]);

    // In a turn: not cut short, nor queued behind it.
    await post(docs.id, '@coordinator what about the README?');
    await while_();
    expect(agentOf(lead).heard, hasLength(2));
    expect(lead.session.queued, isEmpty);
    expect(
      await call(lead.id, 'read_board'),
      allOf(contains('#3 @parser'), contains('#4 @docs'), contains('at #4')),
    );
    agentOf(lead).reply('Both read.');
    await until(() => !lead.session.isStreaming);
    await while_();
    expect(agentOf(lead).heard, hasLength(2), reason: 'it had read all');

    // Left unread as its turn ends: rung at once, and only once, for what
    // called on it and by whom, not for the last there is.
    await post(parser.id, '@docs the API is in reader.go:40');
    await post(docs.id, 'the README is next');
    agentOf(docs).reply('Bye.');
    await until(() => agentOf(docs).heard.length == 2);
    expect(
      agentOf(docs).heard.last,
      allOf(contains('new board message #5'), contains('from="parser"')),
    );
    agentOf(docs).reply('Bye again.');
    await until(() => !docs.session.isStreaming);
    await while_();
    expect(agentOf(docs).heard, hasLength(2));
  });

  test('one that wants to sleep is told what came first; asleep, it may wait '
      'for anything', () async {
    final (_, [parser, docs]) = await swarmOf(['parser', 'docs']);
    await post(docs.id, '@parser look');
    expect(
      await call(parser.id, 'swarm_wait'),
      'Not yet: #3 came for you. read_board first.',
    );
    await call(parser.id, 'read_board');
    expect(
      await call(parser.id, 'swarm_wait', {'mentions_only': false}),
      'You sleep once this turn ends: end it now, and call nothing more. '
      'You are woken when anything is posted.',
    );
    agentOf(parser).reply('Asleep.');
    await until(() => !parser.session.isStreaming);
    expect(
      await post(docs.id, 'for whoever reads'),
      endsWith('It calls on nobody, so nobody is woken for it.'),
    );
    await until(() => agentOf(parser).heard.length == 2);
  });

  test('the user writes to a worker: told of the board with it', () async {
    final (_, [parser, docs]) = await swarmOf(['parser', 'docs']);
    agentOf(parser).reply('Posted nothing.');
    await until(() => !parser.session.isStreaming);
    await post(docs.id, 'for whoever reads');
    parser.session.send(const ComposerMessage(text: 'and the tests too'));
    await until(() => agentOf(parser).heard.length == 2);
    expect(
      agentOf(parser).heard.last,
      allOf(contains('and the tests too'), contains('board is at #3')),
    );
  });

  test('all asleep and not done: the lead is woken once, told why', () async {
    final (lead, [parser, docs]) = await swarmOf(['parser', 'docs']);
    agentOf(docs).reply('I am finished, all good.');
    await until(() => !docs.session.isStreaming);
    await while_();
    expect(agentOf(lead).heard, hasLength(1), reason: 'parser is at work');
    agentOf(parser).fail('API Error: 529 overloaded');
    await until(() => agentOf(lead).heard.length == 2);
    expect(
      agentOf(lead).given.single,
      allOf(
        contains('everyone is asleep'),
        contains('@parser stopped on an error: API Error: 529 overloaded'),
        contains('@docs ended its turn without posting. It said: I am fini'),
      ),
    );
    expect(
      agentOf(lead).heard.last,
      allOf(contains('everyone is asleep'), isNot(contains('I am fini'))),
    );
    // Its own briefs are the lead's posts; of the others there are none.
    expect(
      await swarm(lead.id, {'action': 'status'}),
      allOf(
        contains(RegExp(r'@coordinator \(you\) \| works \| #2, \d\d:\d\d \|')),
        contains('@parser | asleep, stopped on an error: API Error: 529'),
        contains('@docs | asleep | none | #2 | '),
      ),
    );
    agentOf(lead).reply('Never mind.');
    await until(() => !lead.session.isStreaming);
    await while_();
    expect(agentOf(lead).heard, hasLength(2), reason: 'told once');
  });

  test('a stop is the user\'s: nobody goes on until they have them', () async {
    final (lead, [parser, docs]) = await swarmOf(['parser', 'docs']);
    agentOf(docs).reply('Later.');
    await until(() => !docs.session.isStreaming);
    final it = runtime.swarms[lead.id]!;
    runtime.stopAll(it);
    await until(() => !parser.session.isStreaming);
    await post(parser.id, '@docs @coordinator hello');
    await while_();
    expect(agentOf(docs).heard, hasLength(1));
    expect(agentOf(lead).heard, hasLength(1));

    runtime.goOn(it);
    await until(() => agentOf(parser).heard.length == 2);
    expect(agentOf(parser).heard.last, contains('from where you left off'));
    await until(() => agentOf(docs).heard.length == 2);
    expect(agentOf(docs).heard.last, contains('new board message #3'));
    await until(() => agentOf(lead).heard.length == 2);
  });

  test('one paused alone: the others go on and are told so, nothing wakes it; '
      'it goes on as the user has it, or writes to it', () async {
    final (lead, [parser, docs]) = await swarmOf(['parser', 'docs']);
    final it = runtime.swarms[lead.id]!;
    final member = it.board.members['parser']!;
    runtime.pause(it, 'parser');
    await until(() => !parser.session.isStreaming);
    expect(docs.session.isStreaming, isTrue);
    expect(
      await post(docs.id, '@parser @coordinator look'),
      'Posted as #3. @coordinator will read it. @parser will not read it '
      'until the user, who paused them, has them go on: do not wait for it.',
    );
    expect(
      await swarm(docs.id, {'action': 'status'}),
      contains('@parser | paused by the user |'),
    );
    // On another model meanwhile, it stays paused.
    runtime.switchWorkerModel(
      it,
      'parser',
      parser.session.models!.options.firstWhere((o) => o.id == 'haiku'),
    );
    await while_();
    expect(agentOf(parser).heard, hasLength(1));
    expect(parser.session.selected(KernelChoiceKind.model), 'haiku');

    runtime.goOn(it, only: 'parser');
    await until(() => agentOf(parser).heard.length == 2);
    expect(
      agentOf(parser).heard.last,
      allOf(contains('from where you left off'), contains('board is at #3')),
    );

    runtime.pause(it, 'parser');
    await until(() => !parser.session.isStreaming);
    expect(member.held, isTrue);
    // Its CLI has said that it stopped.
    await while_();
    parser.session.send(const ComposerMessage(text: 'only the lexer'));
    await until(() => agentOf(parser).heard.length == 3);
    expect(member.held, isFalse);
  });

  test('one stopped does not go on by itself, as a command it left running is '
      'over', () async {
    final (lead, [parser, docs]) = await swarmOf(['parser', 'docs']);
    final it = runtime.swarms[lead.id]!;
    for (final (stop, worker) in [
      (() => runtime.pause(it, 'parser'), parser),
      (() => runtime.stopAll(it), docs),
    ]) {
      stop();
      await until(() => !worker.session.isStreaming);
      final stopped = agentOf(worker).interrupted;
      agentOf(worker).wakesItself();
      await until(() => agentOf(worker).interrupted == stopped + 1);
      await until(() => !worker.session.isStreaming);
      expect(agentOf(worker).heard, hasLength(1));
    }
    expect(it.board.members['parser']!.held, isTrue);
  });

  test('what its workers take is counted with the lead\'s, those ended or '
      'deleted since too', () async {
    final (lead, [parser, docs]) = await swarmOf(['parser', 'docs']);
    expect(UsageLedger.withWorkers(lead.id!), {lead.id, parser.id, docs.id});
    expect(UsageLedger.withWorkers(parser.id!), {parser.id});
    final gone = docs.id;
    await swarm(lead.id, {'action': 'kill', 'name': 'docs'});
    workspace.delete(docs);
    expect(UsageLedger.withWorkers(lead.id!), contains(gone));
    runtime.dispose();
    expect(UsageLedger.withWorkers(lead.id!), {lead.id});
    await begin();
  });

  test('ended: its turn stopped, not written to again; its helpers are the '
      'others\' to see', () async {
    final (lead, [parser, docs]) = await swarmOf(['parser', 'docs']);
    await swarm(parser.id, {'action': 'add', 'name': 'lexer', 'brief': 'x'});
    final lexer = runtime.threadOf(runtime.swarms[lead.id]!, 'lexer')!;
    await until(() => lexer.id != null && lexer.session.isStreaming);
    expect(workspace.parentOf(lexer), same(lead));
    expect(agentOf(lexer).launch.instructions, contains('for parser.'));
    expect(
      await swarm(docs.id, {'action': 'kill', 'name': 'lexer'}),
      'You may end only the workers you added, not @lexer: ask @parser on '
      'the board.',
    );
    expect(
      await swarm(lead.id, {'action': 'kill', 'name': 'parser'}),
      'Ended @parser. The helpers it added are still alive: @lexer.',
    );
    await until(() => !parser.session.isStreaming);
    expect(
      await post(docs.id, '@parser hello'),
      contains('@parser was ended: it reads nothing any more.'),
    );
    await while_();
    expect(agentOf(parser).heard, hasLength(1));
    expect(await post(parser.id, 'hi'), contains('was ended'));
  });

  test('the roster and launch use every model in the picker, even with legacy rules', () async {
    runtime.dispose();
    policy = SwarmPolicy.of({
      'api': SwarmPolicy.api,
      'denyModels': ['opus'],
    });
    await begin(confirmBeforeLaunch: true);
    final lead = await asked('/swarm audit');
    final result = await swarm(lead.id, {
      'action': 'propose',
      'workers': [
        {'name': 'reader', 'brief': 'review', 'model': 'opus'},
      ],
    });
    expect(result, startsWith('Proposed draft'));
    final it = runtime.swarms[lead.id]!;
    expect(runtime.workerModelOptions(it), lead.session.models!.options);
    expect(it.draft!.workers.single.modelId, 'opus');
    expect(_Agent.started, hasLength(1));
    await runtime.launchDraft(it);
    expect(it.draft!.error, isNull);
    final worker = runtime.threadOf(it, 'reader')!;
    expect(worker.session.selected(KernelChoiceKind.model), 'opus');
    await until(() => worker.id != null && worker.session.isStreaming);
    final models = lead.session.models!.options;
    runtime.switchWorkerModel(
      it,
      'reader',
      models.firstWhere((m) => m.id == 'sonnet'),
    );
    expect(worker.session.selected(KernelChoiceKind.model), 'sonnet');
  });

  test('add inherits the chosen model and accepts explicit changes', () async {
    final lead = await asked('/swarm x', model: 'opus');
    Future<String> add(String name, [String? model]) => swarm(lead.id, {
      'action': 'add',
      'name': name,
      'brief': 'x',
      'model': ?model,
    });
    expect(await add('a', 'nonsense'), startsWith('There is no model'));
    expect(await add('a', 'gpt-9'), startsWith('There is no model'));
    expect(runtime.swarms[lead.id]?.board.head ?? 0, 0);
    expect(workspace.asidesOf(lead), isEmpty);
    final previousDefault = workspace.newAgentModel;
    expect(await add('inherited'), startsWith('Added @inherited on '));
    final inherited = runtime.threadOf(runtime.swarms[lead.id]!, 'inherited')!;
    expect(inherited.session.selected(KernelChoiceKind.model), 'opus');
    expect(await add('explicit', 'opus'), startsWith('Added @explicit on '));
    expect(await add('a', 'sonnet'), startsWith('Added @a on '));
    final a = runtime.threadOf(runtime.swarms[lead.id]!, 'a')!;
    await until(() => a.id != null && a.session.isStreaming);
    // Another model once it sleeps, and then it goes on if it had to stop.
    expect(
      await swarm(lead.id, {'action': 'model', 'name': 'a', 'model': 'haiku'}),
      contains('is in a turn'),
    );
    agentOf(lead).reply('Waiting.');
    agentOf(a).fail('API Error: 429');
    await until(() => !a.session.isStreaming);
    expect(
      await swarm(lead.id, {'action': 'model', 'name': 'a', 'model': 'opus'}),
      startsWith('@a is on '),
    );
    expect(a.session.selected(KernelChoiceKind.model), 'opus');
    await until(() => agentOf(a).heard.length == 2);
    expect(agentOf(a).heard.last, contains('go on from where you left off'));
    // The user's own were not changed by it.
    expect(workspace.newAgentModel, previousDefault);
  });

  test('several of a kind, as many as there are parts, and none while '
      'planning', () async {
    final lead = await asked('/swarm x');
    expect(
      await swarm(lead.id, {
        'action': 'add',
        'name': 'fix',
        'brief': 'Fix these.',
        'tasks': ['a.dart', 'b.dart'],
      }),
      startsWith('Added @fix-1, @fix-2 on '),
    );
    final board = runtime.swarms[lead.id]!.board;
    expect(board.posts.last.text, '@fix-2 Fix these.\n\nb.dart');
    expect(
      await swarm(lead.id, {
        'action': 'add',
        'name': 'more',
        'brief': 'x',
        'n': 7,
      }),
      contains(': 9 alive.'),
    );
    expect(
      await swarm(lead.id, {'action': 'add', 'name': 'x'}),
      startsWith('A worker knows only its brief'),
    );
    for (final mode in ['ask', 'plan']) {
      pick(lead.session.modes, mode);
      await until(() => lead.session.selected(KernelChoiceKind.mode) == mode);
      expect(
        await swarm(lead.id, {'action': 'add', 'name': 'x', 'brief': 'y'}),
        startsWith('You are in $mode mode'),
      );
    }
  });

  test('kept from run to run: nobody starts by itself; off, all of it is '
      'gone but what was said', () async {
    final (lead, [parser]) = await swarmOf(['parser']);
    await post(parser.id, '@coordinator [done] it');
    await until(() => agentOf(lead).heard.length == 2);
    runtime.dispose();
    await until(() => !parser.session.isStreaming, 'stopped with the feature');
    await runtime.files!.written;
    expect(workspace.conversationSetup, isNull);
    expect(
      await call(parser.id, 'session_list'),
      isNot(startsWith('Not for a worker')),
    );
    agentOf(lead).reply('ok');
    await until(() => !lead.session.isStreaming);
    final heard = [agentOf(lead).heard.length, agentOf(parser).heard.length];

    await begin();
    final again = runtime.swarms[lead.id]!.board;
    expect([for (final post in again.posts) post.seq], [1, 2]);
    expect(again.members['parser']!.conversation, parser.id);
    expect(again.live.every((member) => member.asleep), isTrue);
    await while_();
    expect([agentOf(lead).heard.length, agentOf(parser).heard.length], heard);
    // As a worker, when its conversation is started again.
    expect(
      workspace.conversationSetup!(parser.id!, null)!.instructions,
      '${SwarmTexts.searchScope}\n\nYou are parser, for coordinator.',
    );
    expect(workspace.conversationSetup!(lead.id!, null), isNull);
    expect(
      await post(lead.id, '@parser one more'),
      'Posted as #3. @parser will read it.',
    );
    await until(() => agentOf(parser).heard.length == heard.last + 1);
  });

  test('the user is told once it is all done, not of each turn: but of what '
      'they asked for themselves', () async {
    final (lead, [parser, docs]) = await swarmOf(['parser', 'docs']);
    bool quiet(AgentThread thread) => workspace.endsQuietly!(thread);
    // Their own words got it to work, and the others are at it.
    expect(quiet(lead), isFalse);

    await post(parser.id, '@coordinator [done] it');
    agentOf(parser).reply('Done.');
    await until(() => !parser.session.isStreaming, 'parser is done');
    expect(quiet(parser), isTrue);
    expect(parser.status, ThreadStatus.idle, reason: 'not unread');
    await until(() => agentOf(lead).heard.length == 2, 'the lead is woken');
    await call(lead.id, 'read_board');
    agentOf(lead).reply('One of two.');
    await until(() => !lead.session.isStreaming, 'the lead waits');
    expect(quiet(lead), isTrue, reason: 'docs is at it');

    // Written to by the user, whom it answers.
    parser.session.send(const ComposerMessage(text: 'what did you change?'));
    await until(() => parser.session.isStreaming, 'parser is asked');
    agentOf(parser).reply('reader.go.');
    await until(() => !parser.session.isStreaming, 'parser answers');
    expect(quiet(parser), isFalse);
    expect(parser.status, ThreadStatus.unread);

    await post(docs.id, '@coordinator [done] too');
    agentOf(docs).reply('Done.');
    await until(
      () => agentOf(lead).heard.length == 3,
      'the lead is woken again',
    );
    await call(lead.id, 'read_board');
    agentOf(lead).reply('All of it is done.');
    await until(
      () => !lead.session.isStreaming && !docs.session.isStreaming,
      'all at rest',
    );
    expect(quiet(lead), isFalse);
    expect(lead.status, ThreadStatus.unread);
    // Nor is the lead woken for what the parser told the user, not the board.
    await while_();
    expect(agentOf(lead).heard, hasLength(3));
  });

  test('one asleep is on call, not finished, until it is ended or the lead '
      'says all is done', () async {
    final (lead, [parser, docs]) = await swarmOf(['parser', 'docs']);
    bool onCall(AgentThread thread) => workspace.onCall!(thread);
    await post(parser.id, '@coordinator [done] it');
    agentOf(parser).reply('Done.');
    await until(() => !parser.session.isStreaming, 'parser is done');
    expect(onCall(parser), isTrue);

    await swarm(lead.id, {'action': 'kill', 'name': 'parser'});
    expect(onCall(parser), isFalse);
    expect(onCall(docs), isTrue);

    await call(lead.id, 'read_board');
    await post(lead.id, '[done] all of it');
    expect(onCall(docs), isFalse);
    expect(onCall(await asked('something else')), isFalse);
  });

  test('its workers ended, the lead rests once its turn is over', () async {
    final (lead, [parser]) = await swarmOf(['parser']);
    await post(parser.id, '@coordinator [done] it');
    await until(() => agentOf(lead).heard.length == 2);
    await call(lead.id, 'read_board');
    await swarm(lead.id, {'action': 'kill', 'name': 'parser'});
    await post(lead.id, '[done] all of it');
    final board = runtime.swarms[lead.id]!.board;
    expect(board.members[SwarmBoard.coordinator]!.asleep, isFalse);
    agentOf(lead).reply('It is done.');
    await until(() => !lead.session.isStreaming);
    expect(board.members[SwarmBoard.coordinator]!.asleep, isTrue);
    expect(board.finished, isTrue);
  });

  test('the app started again in the middle of it: the user has them go on, '
      'each told once its conversation is read', () async {
    final files = SwarmFiles(p.join(folder, 'kept'));
    addTearDown(() => files.written);
    final board = SwarmBoard(title: 'The parser');
    board.members[SwarmBoard.coordinator] = SwarmBoardMember(
      SwarmBoard.coordinator,
      conversation: 'lead',
    );
    final briefs = board.add(SwarmBoard.coordinator, [
      (
        member: SwarmBoardMember(
          'parser',
          conversation: 'worker',
          addedBy: SwarmBoard.coordinator,
          permission: 'default',
        ),
        brief: 'do it',
      ),
    ]);
    board.turnEnded(SwarmBoard.coordinator, SwarmTurnEnd.replied);
    for (final brief in briefs) {
      files.append('lead', brief);
    }
    files.keep('lead', board);
    await files.written;

    final read = Completer<void>();
    late final KernelDescriptor reads;
    reads = KernelDescriptor(
      id: kernel.id,
      label: kernel.label,
      icon: kernel.icon,
      description: '',
      catalog: _Kept([
        for (final id in ['lead', 'worker'])
          SessionRecord(
            id: id,
            title: id,
            updatedAt: DateTime(2026),
            cwd: '/app',
          ),
      ]),
      create: (context) => ClaudeCodeKernel(
        reads,
        context,
        start: (launch) async => _Agent(
          await MockClaudeCodeTransport.start(launch),
          launch,
          launch.resume!,
        ),
        readHistoryPage: (session, {required turns, before}) async {
          await read.future;
          return const ClaudeHistoryPage([]);
        },
      ),
    );
    final again = Workspace(
      kernels: [reads],
      projects: [Project('app', '/app')],
    )..load();
    addTearDown(again.dispose);
    final later = SwarmRuntime(again, files: files);
    addTearDown(later.dispose);
    await later.start();
    await until(() => again.threads.any((t) => t.id == 'worker'), 'listed');
    final it = later.swarms['lead']!;
    expect(it.board.paused, isTrue);
    // Given its lead first, whose approvals it follows as it is woken.
    final its = later.threadOf(it, SwarmBoard.coordinator)!.session;
    pick(its.permissions, 'bypassPermissions');
    later.goOn(it);
    final session = later.threadOf(it, 'parser')!.session;
    await while_();
    expect(session.loadingHistory, isTrue);
    expect(session.isStreaming, isFalse);

    read.complete();
    await until(() => session.isStreaming, 'told once it is read');
    expect(session.selected(KernelChoiceKind.permission), 'bypassPermissions');
    expect(
      _Agent.started.lastWhere((agent) => agent.id == 'worker').heard.single,
      contains('from where you left off'),
    );
  });

  test('a conversation deleted under it does not hold up the rest', () async {
    final (lead, [parser]) = await swarmOf(['parser']);
    workspace.delete(parser);
    await until(() => agentOf(lead).heard.length == 2);
    expect(
      agentOf(lead).given.last,
      contains('@parser stopped on its conversation being deleted'),
    );
    expect(
      runtime.swarms[lead.id]!.board.members['parser']!.wake,
      SwarmWake.mentions,
    );
  });

  testWidgets('the panel has what each does, stops them, has them go on and '
      'opens one', (tester) async {
    tester.view
      ..physicalSize = const Size(1100, 700)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // The widget clock cannot flush queued disk writes after a tap.
    // Persistence and restart are exercised with real files above.
    runtime.dispose();
    await tester.runAsync(() => begin(persist: false));
    final (lead, [parser, docs, lexer, old]) = (await tester.runAsync(
      () => swarmOf(['parser', 'docs', 'lexer', 'old']),
    ))!;
    final it = runtime.swarms[lead.id]!;
    final opened = _Opened();
    final beside = <ChatSession>[];
    await tester.runAsync(() async {
      await post(docs.id, 'for whoever reads');
      agentOf(docs).fail('API Error: 529 overloaded');
      agentOf(lexer).ask();
      runtime.kill(it, 'old');
      await until(() => !docs.session.isStreaming && !old.session.isStreaming);
      await until(() => runtime.waitsOnUser(it, 'lexer'));
    });
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SessionLinks(
          host: opened,
          child: Scaffold(
            body: SwarmPanel(
              runtime: runtime,
              host: SidePanelPageHost(
                session: lead.session,
                showBeside: beside.add,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final model = parser.session.models!.options
        .firstWhere((option) => option.id == 'sonnet')
        .label;
    expect(find.text('3 workers, 2 working'), findsOneWidget);
    expect(find.text('Asleep · Lead'), findsOneWidget);
    expect(find.text('Working · $model'), findsOneWidget);
    expect(find.text('Stopped on an error · $model'), findsOneWidget);
    expect(find.text('Waits on you · $model'), findsOneWidget);
    expect(find.text('Ended (1)'), findsOneWidget);
    // The lead's, the two at work's.
    expect(find.text('1 unread'), findsNWidgets(3));
    // Its own has no jump button: it is here.
    expect(find.byKey(const ValueKey('swarm-open-coordinator')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('swarm-open-lexer')));
    expect(opened.ids, [lexer.id]);
    expect(beside, [lexer.session]);

    await tester.tap(find.text('Stop all'));
    await tester.runAsync(
      () => until(
        () => !parser.session.isStreaming && !lexer.session.isStreaming,
      ),
    );
    await tester.pump();
    expect(find.textContaining('All stopped'), findsOneWidget);
    expect(find.text('Stopped before it was done · $model'), findsNWidgets(2));
    await tester.tap(find.text('Go on'));
    await tester.runAsync(
      () =>
          until(() => parser.session.isStreaming && lexer.session.isStreaming),
    );
    await tester.pump();
    expect(find.text('Working · $model'), findsNWidgets(2));

    // One alone, from its own menu.
    await tester.tap(find.byKey(const ValueKey('swarm-menu-parser')));
    await tester.pump();
    final pause = find.byKey(const ValueKey('swarm-pause-parser'));
    await tester.tap(pause);
    await tester.runAsync(() => until(() => !parser.session.isStreaming));
    await tester.pump();
    expect(find.text('Paused · $model'), findsOneWidget);
    expect(find.text('Working · $model'), findsOneWidget);
    expect(find.text('1 paused'), findsOneWidget);
    expect(find.text('Stop all'), findsOneWidget);
    await tester.tap(find.descendant(of: pause, matching: find.text('Go on')));
    await tester.runAsync(() => until(() => parser.session.isStreaming));
    await tester.pump();
    expect(find.text('1 paused'), findsNothing);
    expect(find.text('Working · $model'), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'confirmBeforeLaunch stages propose/add, launches user-edited models & '
    'briefs, supports send-back, user board posts, and mid-flight model switch',
    () async {
      runtime.dispose();
      await begin(confirmBeforeLaunch: true);

      final lead = await asked('/swarm audit three platforms');
      final proposed = await swarm(lead.id, {
        'action': 'propose',
        'title': 'Platform audit',
        'workers': [
          {'name': 'bili', 'role': 'B站', 'brief': 'check bili'},
          {'name': 'xhs', 'role': '小红书', 'brief': 'check xhs'},
        ],
      });
      expect(proposed, contains('Proposed draft roster (round 1)'));
      // No worker conversation has started yet.
      expect(_Agent.started.length, 1);

      final it = runtime.swarms[lead.id]!;
      expect(runtime.draftOf(lead.id)?.$2.workers.length, 2);

      // Send back round 1 -> coordinator is woken with user feedback.
      agentOf(lead).reply('Waiting for your confirmation.');
      await until(() => !lead.session.isStreaming);
      runtime.sendBackDraft(it, 'Just keep bili');
      await until(() => agentOf(lead).heard.length == 2);
      expect(agentOf(lead).heard.last, contains('Just keep bili'));
      expect(it.draft!.round, 2);
      expect(it.draft!.sentBack.single.round, 1);

      // Round 2: coordinator uses plain `add` calls — still staged while unlaunched.
      final staged = await swarm(lead.id, {
        'action': 'add',
        'name': 'bili',
        'brief': 'check bili v2',
      });
      expect(staged, contains('Staged @bili'));
      expect(_Agent.started.length, 1);

      // User customizes model to haiku and edits brief, then launches.
      final haiku = lead.session.models!.options.firstWhere(
        (o) => o.id == 'haiku',
      );
      runtime.updateDraft(it, (draft) {
        draft.workers.single
          ..modelId = haiku.id
          ..modelLabel = haiku.label
          ..brief = 'check bili with user redline';
      });
      await runtime.launchDraft(it);
      expect(it.draft!.launched, isTrue);
      final bili = runtime.threadOf(it, 'bili')!;
      expect(bili.session.selected(KernelChoiceKind.model), 'haiku');
      await until(
        () => _Agent.started.length == 2 && agentOf(bili).heard.isNotEmpty,
      );
      expect(
        agentOf(bili).given.single,
        contains('check bili with user redline'),
      );
      expect(
        agentOf(bili).heard.single,
        contains('[swarm] start on your part'),
      );
      expect(
        agentOf(bili).heard.single,
        isNot(contains('check bili with user redline')),
      );

      // User posts directly to the board without @ -> auto-prefixes @all and wakes.
      agentOf(bili).reply('Standing by.');
      await until(() => !bili.session.isStreaming);
      final userPost = runtime.postFromUser(it, 'focus on intro pacing');
      expect(userPost.agent, SwarmBoard.user);
      expect(userPost.text, '@all focus on intro pacing');
      await until(() => agentOf(bili).heard.length == 2);
      expect(agentOf(bili).heard.last, contains('#${userPost.seq}'));

      // User switches bili's model mid-flight while streaming.
      final sonnet = lead.session.models!.options.firstWhere(
        (o) => o.id == 'sonnet',
      );
      runtime.switchWorkerModel(it, 'bili', sonnet);
      expect(bili.session.selected(KernelChoiceKind.model), 'sonnet');
      expect(it.board.members['bili']!.model, sonnet.label);

      // Persisting autoLaunch skips confirmation on restart.
      runtime.setAutoLaunch(true);
      await runtime.files?.written;
      runtime.dispose();
      await begin(confirmBeforeLaunch: true);
      expect(runtime.autoLaunch, isTrue);
      expect(runtime.confirmBeforeLaunch, isFalse);
    },
  );
}

/// An agent whose turns the test ends: it begins one for each message, and
/// says nothing until told to.
class _Agent implements ClaudeCodeTransport {
  _Agent(this._mock, this.launch, this.id) {
    started.add(this);
    _mock.messages.listen(_out.add, onDone: _out.close);
  }

  static final List<_Agent> started = [];

  final ClaudeCodeTransport _mock;
  final ClaudeLaunch launch;
  final String id;

  /// Each message it was sent, with the notes that came with it.
  final List<String> heard = [];

  /// What it was given to read ahead of one, as not the user's.
  final List<String> given = [];

  /// How many of what it asked ([ask]) it was let do.
  int allowed = 0;

  /// How many of its turns it was made to stop.
  int interrupted = 0;

  final _out = StreamController<Map<String, Object?>>.broadcast();
  bool _running = false;
  int _count = 0;

  @override
  Stream<Map<String, Object?>> get messages => _out.stream.map(
    (message) => message.containsKey('session_id')
        ? {...message, 'session_id': id}
        : message,
  );

  void _emit(Map<String, Object?> message) {
    if (!_out.isClosed) _out.add({...message, 'session_id': id});
  }

  @override
  void write(Map<String, Object?> message) {
    switch (message) {
      // As the CLI: read back, and done with, in no turn.
      case {
        'type': 'user',
        'shouldQuery': false,
        'uuid': final String uuid,
        'message': {'content': [{'text': final String text}]},
      }:
        given.add(text);
        _emit({...message, 'isReplay': true});
        _emit({
          'type': 'result',
          'subtype': 'success',
          'is_error': false,
          'num_turns': 0,
          'user_message_uuid': uuid,
        });
      case {
        'type': 'user',
        'uuid': final String uuid,
        'message': {'content': final List<Object?> content},
      }:
        heard.add(
          content
              .whereType<Map<Object?, Object?>>()
              .map((block) => block['text'])
              .join('\n'),
        );
        _running = true;
        _emit({'type': 'system', 'subtype': 'init', 'model': 'claude'});
        _emit({...message, 'isReplay': true});
        _emit({
          'type': 'command_lifecycle',
          'command_uuid': uuid,
          'state': 'started',
        });
      case {
            'type': 'control_request',
            'request_id': final String request,
            'request': {'subtype': 'interrupt'},
          }
          when _running:
        _running = false;
        interrupted++;
        _emit({
          'type': 'control_response',
          'response': {
            'subtype': 'success',
            'request_id': request,
            'response': {},
          },
        });
        _result('error_during_execution');
      case {
            'type': 'control_response',
            'response': {
              'request_id': final String id,
              'response': {'behavior': 'allow'},
            },
          }
          when id.startsWith('leave'):
        allowed++;
      case {
            'type': 'control_response',
            'response': {
              'request_id': final String id,
              'response': final Map<Object?, Object?> answer,
            },
          }
          when _edits.containsKey(id):
        _edits.remove(id)!.complete(switch (answer) {
          {
            'hookSpecificOutput': {
              'permissionDecision': 'deny',
              'permissionDecisionReason': final String why,
            },
          } =>
            why,
          _ => null,
        });
      default:
        _mock.write(message);
    }
  }

  /// Begins a turn nobody gave it: a command it had left running is over.
  void wakesItself() {
    _running = true;
    _emit({'type': 'system', 'subtype': 'status', 'status': 'requesting'});
  }

  /// Ends its turn with [text].
  void reply(String text) {
    _running = false;
    _emit({
      'type': 'assistant',
      'message': {
        'id': 'msg${++_count}',
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
      'parent_tool_use_id': null,
    });
    _result('success');
  }

  /// Waits on the user, for leave to run something.
  void ask() => _emit({
    'type': 'control_request',
    'request_id': 'leave${++_count}',
    'request': {
      'subtype': 'can_use_tool',
      'tool_name': 'Bash',
      'input': {'command': 'make test'},
      'tool_use_id': 'tool$_count',
    },
  });

  final Map<String, Completer<String?>> _edits = {};

  /// Writes [path], as far as it is let: why it is not; null when it is.
  Future<String?> edit(String path) {
    final id = 'edit${++_count}';
    _emit({
      'type': 'control_request',
      'request_id': id,
      'request': {
        'subtype': 'hook_callback',
        'callback_id': 'baocode-before-edit',
        'input': {
          'tool_name': 'Edit',
          'tool_input': {'file_path': path},
        },
      },
    });
    return (_edits[id] = Completer()).future;
  }

  /// Ends its turn on [error].
  void fail(String error) {
    _running = false;
    _result('success', error: error);
  }

  void _result(String subtype, {String? error}) => _emit({
    'type': 'result',
    'subtype': subtype,
    'is_error': error != null,
    'result': ?error,
    'total_cost_usd': 0.01,
    'usage': {'input_tokens': 10, 'output_tokens': 10},
  });

  @override
  void close() => _mock.close();

  @override
  Future<void> get exited => _mock.exited;
}

/// A conversation on a plugin's agent.
class _OnPlugin extends ChatSession {
  _OnPlugin() : super(historyCount: 0);

  @override
  String? selected(KernelChoiceKind kind) => switch (kind) {
    KernelChoiceKind.model => '@plugin:opencode/opencode/big-pickle',
    _ => super.selected(kind),
  };
}

class _Opened implements SessionLinkHost {
  final List<String> ids = [];

  @override
  void open(String id) => ids.add(id);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// The conversations kept from another run.
class _Kept implements SessionCatalog {
  _Kept(this._sessions);

  final List<SessionRecord> _sessions;

  @override
  Future<List<ProjectRecord>> projects() async => [
    ProjectRecord(path: _sessions.first.cwd, sessions: _sessions),
  ];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => _sessions;

  @override
  Future<void> delete(String id) async {}
}
