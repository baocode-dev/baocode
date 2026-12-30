import 'dart:async';
import 'dart:io';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/panels/activity_strip.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_tools.dart';
import 'package:baocode/workspace/session_links_host.dart';
import 'package:baocode/workspace/session_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  final launches = <ClaudeLaunch>[];
  final sessions = <_OwnSession>[];
  late KernelDescriptor kernel;
  final written = <Map<String, Object?>>[];
  kernel = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.auto_awesome_rounded,
    description: '',
    create: (context) => ClaudeCodeKernel(
      kernel,
      context,
      start: (launch) async {
        launches.add(launch);
        final transport = _OwnSession(
          await MockClaudeCodeTransport.start(launch),
          launch.resume ?? 'session-${launches.length}',
          written: written,
        );
        sessions.add(transport);
        return transport;
      },
    ),
  );
  late Workspace workspace;
  late String app;
  var on = true;

  setUp(() {
    launches.clear();
    sessions.clear();
    written.clear();
    on = true;
    SessionToolsSetting.current = () => on;
    // As Git spells it (macOS's temp folder is a link).
    app = Directory.systemTemp
        .createTempSync('session-tools')
        .resolveSymbolicLinksSync();
    workspace = Workspace(kernels: [kernel], projects: [Project('app', app)]);
    SessionTools.register(workspace);
  });

  tearDown(() {
    SessionTools.unregister();
    SessionToolsSetting.current = () => false;
    workspace.dispose();
    Directory(app).deleteSync(recursive: true);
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

  Future<String> call(
    String tool,
    Map<String, Object?> arguments, {
    String? from,
  }) async {
    final answer = await ClaudeSdkTools.handle({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': {'name': tool, 'arguments': arguments},
    }, ClaudeSdkCall(cwd: app, sessionId: from));
    final result = answer['result'] as Map;
    return ((result['content'] as List).single as Map)['text'] as String;
  }

  /// [thread] started (its session known) and its turn stopped: the
  /// mock's own runs long.
  Future<void> settle(AgentThread thread) async {
    for (var i = 0; i < 500 && thread.session.sessionId == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    thread.session.stop();
    for (var i = 0; i < 500 && thread.session.isStreaming; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test(
    'only with the setting on, and not to the app\'s own agents (#934)',
    () async {
      expect(await offered(app), containsAll(SessionTools.names));
      workspace.appFolderRoot = p.join(app, 'bots');
      expect(
        await offered(p.join(app, 'bots', 'mia')),
        isNot(contains('session_list')),
      );
      on = false;
      expect(await offered(app), isNot(contains('session_list')));
      // On unless turned off.
      expect(SessionToolsSetting.enabled(null), isTrue);
      expect(SessionToolsSetting.enabled(SessionToolsSetting.off), isFalse);
    },
  );

  test('an agent lists and reads the others, not itself; hands one work '
      'once, said so', () async {
    final lead = workspace.startAgent(workspace.projectAt(app));
    lead.session.send(const ComposerMessage(text: 'coordinate'));
    await settle(lead);
    final tests = workspace.startAgent(workspace.projectAt(app));
    workspace.rename(tests, 'Tests');
    tests.session.send(const ComposerMessage(text: 'run the tests'));
    await settle(tests);
    final leadId = lead.id!;
    final testsId = SessionTools.idOf(tests);

    final listed = await call('session_list', {}, from: leadId);
    expect(listed, contains('$testsId | app | Tests | idle'));
    expect(listed, isNot(contains(SessionTools.idOf(lead))));

    final started = launches.length;
    final read = await call('session_read', {'session': testsId}, from: leadId);
    expect(read, startsWith('"Tests" in app'));
    expect(read, contains('User: run the tests'));
    // Read, not woken.
    expect(launches, hasLength(started));

    expect(
      await call('session_send', {
        'session': testsId,
        'text': 'and lint',
      }, from: leadId),
      startsWith('Sent: it is on it'),
    );
    await settle(tests);
    final sent = [
      for (var i = 0; i < tests.session.itemCount; i++)
        if (tests.session.itemAt(i) case UserMessageItem(:final text)) text,
    ];
    expect(sent, contains('and lint'));
    expect(
      await call('session_send', {
        'session': testsId,
        'text': 'and lint',
      }, from: leadId),
      startsWith('Not delivered: the same message'),
    );
    expect(
      await call('session_send', {
        'session': SessionTools.idOf(lead),
        'text': 'x',
      }, from: leadId),
      endsWith('That is this conversation.'),
    );

    expect(
      await call('session_wait', {
        'session': testsId,
        'seconds': 10,
      }, from: leadId),
      startsWith('$testsId ("Tests") is done.'),
    );

    // At work: queued behind its turn, not cutting it short.
    tests.session.send(const ComposerMessage(text: 'and the docs'));
    for (var i = 0; i < 500 && !tests.session.isStreaming; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(
      await call('session_send', {
        'session': testsId,
        'text': 'then the changelog',
      }, from: leadId),
      startsWith('Queued'),
    );
    expect(tests.session.isStreaming, isTrue);
    expect(
      [for (final (_, message) in tests.session.queued) message.text],
      ['then the changelog'],
    );
    tests.session.stop();
  });

  /// [test] true, in time.
  Future<void> until(bool Function() test, {int seconds = 15}) async {
    for (var i = 0; i < seconds * 50 && !test(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(test(), isTrue);
  }

  /// The messages another agent sent [thread], by who sent them.
  List<(String, String)> fromAgents(AgentThread thread) => [
    for (var i = 0; i < thread.session.itemCount; i++)
      if (thread.session.itemAt(i) case UserMessageItem(
        :final text,
        fromAgent: final from?,
      ))
        (from, text),
  ];

  /// A lead agent, started and stopped: its approvals [permission].
  Future<AgentThread> lead({String permission = 'dontAsk'}) async {
    final lead = workspace.startAgent(workspace.projectAt(app));
    workspace.rename(lead, 'Lead');
    final permissions = lead.session.permissions!;
    permissions.onSelected(
      permissions.options.firstWhere((option) => option.id == permission),
    );
    lead.session.send(const ComposerMessage(text: 'coordinate'));
    await settle(lead);
    return lead;
  }

  AgentThread started(String answer) {
    final id = RegExp(r'Started: (\S+) in').firstMatch(answer)![1];
    return SessionTools.threadOf(workspace, id!)!;
  }

  test('a conversation started reports back by itself, its reply whole, '
      'as its card: once', () async {
    final boss = await lead();
    final answer = await call('session_new', {
      'text': 'look at the tests (quick)',
      'title': 'Tests',
    }, from: boss.id);
    expect(answer, startsWith('Started: '));
    final tests = started(answer);
    expect(tests.title, 'Tests');
    // As the lead's, its approvals; as its card, the message.
    expect(tests.session.selected(KernelChoiceKind.permission), 'dontAsk');
    await until(() => fromAgents(tests).isNotEmpty);
    expect(fromAgents(tests).single, ('Lead', 'look at the tests (quick)'));
    expect(
      await call('session_list', {'mine': true}, from: boss.id),
      allOf(contains('| Tests |'), endsWith('| yours')),
    );

    // Done: told the lead, with all it said.
    await until(() => fromAgents(boss).isNotEmpty);
    final (from, report) = fromAgents(boss).single;
    expect(from, 'Tests');
    // As the user reads it: what it said, whole.
    expect(report, _quickReply);
    // Each card names the conversation it came from; the lead's steps and
    // cards, the one it handed work to.
    UserMessageItem card(AgentThread thread) => [
      for (var i = 0; i < thread.session.itemCount; i++)
        if (thread.session.itemAt(i) case final UserMessageItem item
            when item.fromAgent != null)
          item,
    ].first;
    expect(card(tests).fromSession, boss.id);
    expect(card(boss).fromSession, tests.id);
    expect(SessionTools.handedFrom(boss.session, workspace), [tests]);
    await settle(boss);

    // Waited on: said by the wait, not told again.
    expect(
      await call('session_send', {
        'session': SessionTools.idOf(tests),
        'text': 'and the docs (quick)',
      }, from: boss.id),
      startsWith('Sent'),
    );
    final waited = await call('session_wait', {
      'sessions': [SessionTools.idOf(tests)],
      'seconds': 10,
    }, from: boss.id);
    expect(
      waited,
      '${SessionTools.idOf(tests)} ("Tests") is done.\nIts reply:\n\n'
      '$_quickReply',
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(fromAgents(boss), hasLength(1));

    expect(
      await call('session_changes', {
        'session': SessionTools.idOf(tests),
      }, from: boss.id),
      'It edited no files.',
    );
  });

  test('one waiting on the user says what for; not written to then; '
      'stopped by the lead, not reported', () async {
    final boss = await lead(permission: 'default');
    final tests = started(
      await call('session_new', {
        'text': 'fix the input (ask)',
        'title': 'Input',
      }, from: boss.id),
    );
    // It asks the user: told the lead.
    await until(() => fromAgents(boss).isNotEmpty);
    final (_, report) = fromAgents(boss).single;
    expect(report, 'Which one?\n- This\n- That');
    await settle(boss);
    // Answering it is the user's.
    expect(tests.session.pendingInteraction, isNotNull);
    expect(
      await call('session_send', {
        'session': SessionTools.idOf(tests),
        'text': 'pick the first',
      }, from: boss.id),
      startsWith('Not delivered: it waits on the user. It asks them'),
    );
    final read = await call('session_read', {
      'session': SessionTools.idOf(tests),
      'full': true,
    }, from: boss.id);
    expect(read, contains('Only the user can answer it.'));
    expect(read, contains('From "Lead": fix the input (ask)'));
    expect(
      await call('session_read', {
        'session': SessionTools.idOf(tests),
        'skip': 1,
      }, from: boss.id),
      endsWith('From "Lead": fix the input (ask)'),
    );

    expect(
      await call('session_stop', {
        'session': SessionTools.idOf(tests),
      }, from: boss.id),
      'Stopped.',
    );
    await until(() => !tests.session.isStreaming);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(fromAgents(boss), hasLength(1));
  });

  test('a model picked by its id, another refused with those there are; '
      'a worktree on a branch of its own', () async {
    final boss = await lead();
    expect(
      await call('session_new', {'text': 'x', 'model': 'gpt-0'}, from: boss.id),
      allOf(contains('No model "gpt-0"'), contains('sonnet')),
    );
    final quick = started(
      await call('session_new', {
        'text': 'a look (quick)',
        'model': 'sonnet',
      }, from: boss.id),
    );
    expect(quick.session.selected(KernelChoiceKind.model), 'sonnet');
    // Those there are, as the user picks them; it says which it is on.
    expect(
      await call('session_models', const {}, from: boss.id),
      allOf(contains('sonnet | Sonnet 5'), contains('haiku | Haiku 4.5')),
    );
    expect(
      await call('session_list', const {}, from: boss.id),
      contains('Sonnet 5 (sonnet)'),
    );
    // Moved to another with what it is sent.
    await until(() => fromAgents(boss).isNotEmpty);
    await settle(quick);
    expect(
      await call('session_send', {
        'session': SessionTools.idOf(quick),
        'text': 'another look (quick)',
        'model': 'haiku',
      }, from: boss.id),
      startsWith('Sent'),
    );
    expect(quick.session.selected(KernelChoiceKind.model), 'haiku');

    Future<void> git(List<String> arguments) async {
      final result = await Process.run('git', arguments, workingDirectory: app);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }

    await git(['init', '-q']);
    await git([
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@t',
      'commit',
      '-q',
      '--allow-empty',
      '-m',
      'first',
    ]);
    final worktree = '$app-fix-login';
    addTearDown(() {
      if (Directory(worktree).existsSync()) {
        Directory(worktree).deleteSync(recursive: true);
      }
    });
    final answer = await call('session_new', {
      'text': 'fix the login (quick)',
      'worktree': 'fix/login',
    }, from: boss.id);
    expect(
      answer,
      contains('It works in $worktree, on the new branch fix/login.'),
    );
    expect(Directory(worktree).existsSync(), isTrue);
    final fixing = started(answer);
    await until(() => fromAgents(fixing).isNotEmpty);
    expect(
      fromAgents(fixing).single.$2,
      startsWith('Work in $worktree (branch fix/login'),
    );
  });

  test('turned off, an agent at work can no longer act on the others, '
      'and those it handed work report nothing', () async {
    final boss = await lead();
    final tests = started(
      await call('session_new', {'text': 'fix the input'}, from: boss.id),
    );
    await until(() => tests.session.isStreaming);
    on = false;
    expect(
      await call('session_list', const {}, from: boss.id),
      'No tool session_list.',
    );
    // Its turn over: not told.
    await settle(tests);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(fromAgents(boss), isEmpty);
  });

  test('session_rename updates another conversation without waking or interrupting it', () async {
    final boss = await lead();
    final worker = started(
      await call('session_new', {
        'title': 'Initial Name',
        'text': 'long running task',
      }, from: boss.id),
    );
    await until(
      () => worker.session.sessionId != null && worker.session.isStreaming,
    );
    final workerId = SessionTools.idOf(worker);
    final launchesBefore = launches.length;

    // Rename while running: does not stop or queue a message.
    final renamed = await call('session_rename', {
      'session': workerId,
      'title': '  Auth Refactor  ',
    }, from: boss.id);
    expect(
      renamed,
      'Renamed $workerId from "Initial Name" to "Auth Refactor".',
    );
    expect(worker.title, 'Auth Refactor');
    expect(worker.session.isStreaming, isTrue);
    expect(worker.session.queued, isEmpty);
    expect(launches, hasLength(launchesBefore));

    // Reflected in session_list right away.
    final listed = await call('session_list', const {}, from: boss.id);
    expect(listed, contains('$workerId | app | Auth Refactor | running'));

    // Same name again is a clean no-op.
    expect(
      await call('session_rename', {
        'session': workerId,
        'title': 'Auth Refactor',
      }, from: boss.id),
      'Already named "Auth Refactor".',
    );

    // Idle conversation can be renamed without waking it.
    await settle(worker);
    final afterSettle = launches.length;
    expect(
      await call('session_rename', {
        'session': workerId,
        'title': 'Auth Refactor Done',
      }, from: boss.id),
      'Renamed $workerId from "Auth Refactor" to "Auth Refactor Done".',
    );
    expect(worker.title, 'Auth Refactor Done');
    expect(launches, hasLength(afterSettle));

    // Empty title and self-rename are rejected.
    expect(
      await call('session_rename', {
        'session': workerId,
        'title': '   ',
      }, from: boss.id),
      contains('title is empty'),
    );
    expect(
      await call('session_rename', {
        'session': SessionTools.idOf(boss),
        'title': 'Nope',
      }, from: boss.id),
      contains('That is this conversation.'),
    );
  });

  test('session_new nests child under caller (same or cross-project, one level '
      'deep) and persists once its id arrives', () async {
    final otherRoot = Directory.systemTemp
        .createTempSync('session-tools-other')
        .resolveSymbolicLinksSync();
    addTearDown(() => Directory(otherRoot).deleteSync(recursive: true));
    final otherDir = p.join(otherRoot, 'other');
    Directory(otherDir).createSync();
    await workspace.openFolder(otherDir);
    final other = workspace.projectAt(otherDir);

    final boss = await lead();
    final childAnswer = await call('session_new', {
      'text': 'child task (quick)',
      'title': 'Child',
    }, from: boss.id);
    final child = started(childAnswer);
    // Nested immediately, even before its session id is assigned.
    expect(workspace.parentOf(child), same(boss));
    expect(workspace.asidesOf(boss), contains(same(child)));
    expect(workspace.asidesAt(boss), isEmpty);

    await until(() => child.id != null);
    expect(workspace.parentOf(child), same(boss));
    expect(workspace.asidesByParent[boss], contains(same(child)));

    // Cross-project child also nests under the same parent.
    final crossAnswer = await call('session_new', {
      'text': 'cross project task (quick)',
      'project': 'other',
      'title': 'Cross',
    }, from: boss.id);
    final cross = started(crossAnswer);
    expect(cross.project, other);
    expect(workspace.parentOf(cross), same(boss));

    // Child started by a child stays one level deep under the root parent.
    final grandAnswer = await call('session_new', {
      'text': 'grandchild task (quick)',
      'title': 'Grand',
    }, from: child.id);
    final grand = started(grandAnswer);
    expect(workspace.parentOf(grand), same(boss));
    expect(workspace.asidesOf(boss), [same(child), same(cross), same(grand)]);

    // Detaching promotes it back to a top-level conversation.
    workspace.detach(cross);
    expect(workspace.parentOf(cross), isNull);
    expect(workspace.asidesOf(boss), [same(child), same(grand)]);
  });

  test('plain non-orchestrator mode keeps default auto-report SessionTools instructions', () async {
    final init = await ClaudeSdkTools.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': const <String, Object?>{},
    }, ClaudeSdkCall(cwd: app));
    final instructions = (init['result'] as Map)['instructions'] as String;
    expect(instructions, contains('reports back by itself'));
    expect(
      instructions,
      isNot(contains('BaoCode Orchestrator Mode is active')),
    );
  });

  test('session_send accepts optional effort with or without model', () async {
    final boss = await lead();
    final worker = started(
      await call('session_new', {
        'text': 'a look (quick)',
        'model': 'sonnet',
        'effort': 'high',
      }, from: boss.id),
    );
    await until(() => fromAgents(boss).isNotEmpty);
    await settle(worker);
    expect(
      worker.session
          .modelSettings('sonnet')
          .firstWhere((s) => s.kind == KernelChoiceKind.effort)
          .selected
          ?.id,
      'high',
    );

    // Effort only (keeps current model).
    expect(
      await call('session_send', {
        'session': SessionTools.idOf(worker),
        'text': 'quick check (quick)',
        'effort': 'low',
      }, from: boss.id),
      startsWith('Sent'),
    );
    expect(worker.session.selected(KernelChoiceKind.model), 'sonnet');
    expect(
      worker.session
          .modelSettings('sonnet')
          .firstWhere((s) => s.kind == KernelChoiceKind.effort)
          .selected
          ?.id,
      'low',
    );

    // Model + effort together.
    await until(() => fromAgents(boss).length >= 2);
    await settle(worker);
    expect(
      await call('session_send', {
        'session': SessionTools.idOf(worker),
        'text': 'deep check (quick)',
        'model': 'opus',
        'effort': 'xhigh',
      }, from: boss.id),
      startsWith('Sent'),
    );
    expect(worker.session.selected(KernelChoiceKind.model), 'opus');
    expect(
      worker.session
          .modelSettings('opus')
          .firstWhere((s) => s.kind == KernelChoiceKind.effort)
          .selected
          ?.id,
      'xhigh',
    );
  });

  test('session_new and session_send forward /goal unwrapped while keeping attribution in notes', () async {
    final boss = await lead();

    List<Map<String, Object?>> lastUserBlocks(String sessionId) {
      final msg = written.lastWhere(
        (m) => m['type'] == 'user' && m['session_id'] == sessionId,
      );
      return ((msg['message'] as Map)['content'] as List)
          .cast<Map<String, Object?>>();
    }

    // session_new with /goal.
    final createdAnswer = await call('session_new', {
      'text': '/goal all unit tests pass (quick)',
      'title': 'GoalWorker',
    }, from: boss.id);
    expect(createdAnswer, contains('Forwarded /goal directly'));
    final worker = started(createdAnswer);
    await until(() => worker.session.sessionId != null);
    final workerId = worker.session.sessionId!;
    await until(
      () => written.any(
        (m) => m['type'] == 'user' && m['session_id'] == workerId,
      ),
    );
    final firstBlocks = lastUserBlocks(workerId);
    expect(firstBlocks.last['text'], '/goal all unit tests pass (quick)');
    expect(
      firstBlocks.any(
        (b) =>
            '${b['text']}'.contains('<system-reminder>') &&
            '${b['text']}'.contains('Lead'),
      ),
      isTrue,
    );
    await settle(worker);

    // session_send with /goal clear.
    final sendGoalAnswer = await call('session_send', {
      'session': SessionTools.idOf(worker),
      'text': '/goal clear (quick)',
    }, from: boss.id);
    expect(sendGoalAnswer, contains('Forwarded /goal directly'));
    await until(
      () =>
          written
              .where((m) => m['type'] == 'user' && m['session_id'] == workerId)
              .length >=
          2,
    );
    final secondBlocks = lastUserBlocks(workerId);
    expect(secondBlocks.last['text'], '/goal clear (quick)');
    await settle(worker);

    // Non-/goal slash-prefixed text remains wrapped in <agent-message>.
    final normalAnswer = await call('session_send', {
      'session': SessionTools.idOf(worker),
      'text': '/goals list (quick)',
    }, from: boss.id);
    expect(normalAnswer, isNot(contains('Forwarded /goal directly')));
    await until(
      () =>
          written
              .where((m) => m['type'] == 'user' && m['session_id'] == workerId)
              .length >=
          3,
    );
    final thirdBlocks = lastUserBlocks(workerId);
    expect(
      thirdBlocks.last['text'],
      allOf(
        startsWith('<agent-message'),
        endsWith('/goals list (quick)</agent-message>'),
      ),
    );
    await settle(worker);

    // session_new with worktree + /goal keeps /goal as last block and moves worktree note to notes.
    Future<void> git(List<String> arguments) async {
      final result = await Process.run('git', arguments, workingDirectory: app);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }

    await git(['init', '-q']);
    await git([
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@t',
      'commit',
      '-q',
      '--allow-empty',
      '-m',
      'first',
    ]);
    final worktree = '$app-feat-goal';
    addTearDown(() {
      if (Directory(worktree).existsSync()) {
        Directory(worktree).deleteSync(recursive: true);
      }
    });
    final wtAnswer = await call('session_new', {
      'text': '/goal ship feature (quick)',
      'worktree': 'feat/goal',
    }, from: boss.id);
    expect(wtAnswer, contains('Forwarded /goal directly'));
    final wtWorker = started(wtAnswer);
    await until(() => wtWorker.session.sessionId != null);
    final wtWorkerId = wtWorker.session.sessionId!;
    await until(
      () => written.any(
        (m) => m['type'] == 'user' && m['session_id'] == wtWorkerId,
      ),
    );
    final wtBlocks = lastUserBlocks(wtWorkerId);
    expect(wtBlocks.last['text'], '/goal ship feature (quick)');
    expect(
      wtBlocks.any((b) => '${b['text']}'.contains('Work in $worktree')),
      isTrue,
    );
  });

  test('WorkspaceSessionLinks filters archived children, prioritizes '
      'waiting/running, and reuses workspace archive and delete', () async {
    final opened = <AgentThread>[];
    final deleted = <AgentThread>[];
    final links = WorkspaceSessionLinks(
      workspace,
      onOpen: opened.add,
      onDelete: deleted.add,
    );
    addTearDown(links.dispose);

    final boss = await lead(permission: 'default');
    final handed = links.handedFrom(boss.session);

    // 1. Done child created first.
    final doneChild = started(
      await call('session_new', {
        'text': 'finish fast (quick)',
        'title': 'DoneChild',
      }, from: boss.id),
    );
    await until(() => fromAgents(boss).length == 1);
    await settle(doneChild);
    await settle(boss);

    // 2. Running child created second: finishes an initial turn so boss sees
    // it in its feed, then starts a second turn that stays running.
    final runningChild = started(
      await call('session_new', {
        'text': 'first step (quick)',
        'title': 'RunningChild',
      }, from: boss.id),
    );
    await until(() => fromAgents(boss).length == 2);
    await settle(runningChild);
    await settle(boss);
    await call('session_send', {
      'session': SessionTools.idOf(runningChild),
      'text': 'keep working',
    }, from: boss.id);
    await until(() => runningChild.status == ThreadStatus.running);

    // 3. Waiting child created third.
    final waitingChild = started(
      await call('session_new', {
        'text': 'need answer (ask)',
        'title': 'WaitingChild',
      }, from: boss.id),
    );
    await until(() => fromAgents(boss).length == 3);
    await until(() => waitingChild.status == ThreadStatus.needsInput);
    await settle(boss);

    // Waiting comes first, then running, then done/failed.
    await until(() => handed.value.length == 3);
    expect(handed.value.map((c) => (c.title, c.status)), [
      ('WaitingChild', HandedStatus.waiting),
      ('RunningChild', HandedStatus.running),
      ('DoneChild', HandedStatus.done),
    ]);

    // Archiving reuses thread.archived and removes it from the strip, while
    // links in the conversation feed still resolve and open it.
    final doneId = SessionTools.idOf(doneChild);
    links.archive(doneId);
    expect(doneChild.archived, isTrue);
    expect(handed.value.map((c) => c.title), ['WaitingChild', 'RunningChild']);
    expect(links.titleOf(doneId), 'DoneChild');
    links.open(doneId);
    expect(opened.last, same(doneChild));

    // Unarchiving brings it back in priority order.
    workspace.setArchived(doneChild, false);
    expect(handed.value.map((c) => c.title), [
      'WaitingChild',
      'RunningChild',
      'DoneChild',
    ]);

    // Archiving all active (waiting/running) children hides the strip at once
    // even if a finished child remains unarchived.
    final waitingId = SessionTools.idOf(waitingChild);
    final runningId = SessionTools.idOf(runningChild);
    links.archiveAll([waitingId, runningId]);
    expect(handed.value.map((c) => c.title), ['DoneChild']);
    expect(ActivityStrip.showsHanded(handed.value), isFalse);
    expect(
      ActivityStrip.hasContent(const [], const [], handed: handed.value),
      isFalse,
    );
    workspace.setArchivedAll([waitingChild, runningChild], false);
    expect(ActivityStrip.showsHanded(handed.value), isTrue);

    // Batch archiving archives multiple threads together via workspace.
    links.archiveAll([doneId, runningId]);
    expect(doneChild.archived, isTrue);
    expect(runningChild.archived, isTrue);
    expect(handed.value.map((c) => c.title), ['WaitingChild']);

    // deleteLater hides the child immediately; undo restores it in priority order.
    final undoDelete = workspace.deleteLater([waitingChild]);
    expect(handed.value, isEmpty);
    undoDelete();
    expect(handed.value.map((c) => c.title), ['WaitingChild']);

    // Delete delegates to onDelete when supplied, or deletes directly when null.
    links.delete(waitingId);
    expect(deleted, [same(waitingChild)]);

    final directLinks = WorkspaceSessionLinks(workspace, onOpen: (_) {});
    addTearDown(directLinks.dispose);
    directLinks.delete(waitingId);
    expect(workspace.threads, isNot(contains(waitingChild)));
    expect(handed.value, isEmpty);

    await settle(runningChild);
  });

  test('non-orchestrator session_new background thread auto-releases when idle '
      'without a UI view, and skips release while viewed or waiting', () async {
    final previousDelay = SessionTools.backgroundIdleReleaseDelay;
    SessionTools.backgroundIdleReleaseDelay = const Duration(milliseconds: 50);
    addTearDown(() {
      SessionTools.backgroundIdleReleaseDelay = previousDelay;
    });

    final lead = workspace.startAgent(workspace.projectAt(app));
    lead.session.attach();
    addTearDown(lead.session.detach);
    lead.session.send(const ComposerMessage(text: 'coordinate (quick)'));
    await Future<void>.delayed(const Duration(milliseconds: 160));
    final leadId = lead.id!;

    Future<_OwnSession> waitNextSession(int before) async {
      for (var i = 0; i < 100 && sessions.length <= before; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(sessions.length, greaterThan(before));
      return sessions.last;
    }

    // 1. Unviewed background child finishes -> auto-released after idle delay.
    var beforeSessions = sessions.length;
    expect(
      await call('session_new', {'text': 'auto cleanup (quick)'}, from: leadId),
      startsWith('Started:'),
    );
    final autoTransport = await waitNextSession(beforeSessions);
    await Future<void>.delayed(const Duration(milliseconds: 260));
    expect(autoTransport.closed, isTrue);

    // 2. Viewed background child finishes -> kept alive while attached.
    beforeSessions = sessions.length;
    expect(
      await call('session_new', {'text': 'keep viewed (quick)'}, from: leadId),
      startsWith('Started:'),
    );
    final viewedThread = workspace.threads.last;
    viewedThread.session.attach();
    addTearDown(viewedThread.session.detach);
    final viewedTransport = await waitNextSession(beforeSessions);
    await Future<void>.delayed(const Duration(milliseconds: 260));
    expect(viewedTransport.closed, isFalse);

    // 3. Background child waiting for user interaction -> kept alive.
    beforeSessions = sessions.length;
    expect(
      await call('session_new', {'text': 'ask user (ask)'}, from: leadId),
      startsWith('Started:'),
    );
    final waitingTransport = await waitNextSession(beforeSessions);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(waitingTransport.closed, isFalse);
  });

  test(
    'orchestrator coordinator gets cross-project read-only access to '
    'external sessions; writes and worker access are strictly blocked',
    () async {
      final otherDir = Directory.systemTemp
          .createTempSync('session-tools-other')
          .resolveSymbolicLinksSync();
      addTearDown(() {
        if (Directory(otherDir).existsSync()) {
          Directory(otherDir).deleteSync(recursive: true);
        }
      });
      await workspace.openFolder(otherDir);
      final otherProject = workspace.projectAt(otherDir);

      // Start coordinator + team worker in main project.
      final coordThread = workspace.startAgent(workspace.projectAt(app));
      coordThread.session.send(
        const ComposerMessage(text: 'coord start (quick)'),
      );
      await settle(coordThread);
      final coordId = coordThread.id!;

      final workerThread = workspace.startAgent(
        workspace.projectAt(app),
        hideFromSidebar: true,
        parentSessionId: coordId,
        workerName: 'backend',
      );
      workerThread.session.send(
        const ComposerMessage(text: 'worker start (quick)'),
      );
      await settle(workerThread);
      final workerId = workerThread.id!;

      // Start external sidebar conversation in ANOTHER project.
      final extThread = workspace.startAgent(otherProject);
      extThread.session.send(
        const ComposerMessage(text: 'external task (quick)'),
      );
      await settle(extThread);
      workspace.rename(extThread, 'External Alpha');
      final extId = extThread.id!;

      // Start archived external conversation (must remain hidden & unreadable).
      final archThread = workspace.startAgent(otherProject);
      archThread.session.send(
        const ComposerMessage(text: 'archived task (quick)'),
      );
      await settle(archThread);
      workspace.rename(archThread, 'Archived Beta');
      workspace.setArchived(archThread, true);
      final archId = archThread.id!;

      // Start a separate orchestration's hidden worker (must remain hidden & unreadable).
      final otherOrchWorker = workspace.startAgent(
        otherProject,
        hideFromSidebar: true,
        parentSessionId: 'other-coord',
        workerName: 'secret-worker',
      );
      otherOrchWorker.session.send(
        const ComposerMessage(text: 'secret (quick)'),
      );
      await settle(otherOrchWorker);
      final otherWorkerId = otherOrchWorker.id!;

      // Start a separate orchestration (coordinator + adopted member) — both must remain hidden & unreadable.
      final otherCoordThread = workspace.startAgent(otherProject);
      otherCoordThread.session.send(
        const ComposerMessage(text: 'other coord (quick)'),
      );
      await settle(otherCoordThread);
      workspace.rename(otherCoordThread, 'Other Coord');
      final otherCoordId = otherCoordThread.id!;

      final otherAdoptedThread = workspace.startAgent(otherProject);
      otherAdoptedThread.session.send(
        const ComposerMessage(text: 'other adopted (quick)'),
      );
      await settle(otherAdoptedThread);
      workspace.rename(otherAdoptedThread, 'Other Adopted');
      final otherAdoptedId = otherAdoptedThread.id!;

      final otherRuntime = OrchestratorRuntime(
        host: NoopOrchestratorHostDelegate(),
        boardStore: OrchestratorBoardStore(
          storage: MemoryOrchestratorBoardStorage(),
        ),
        sessionId: otherCoordId,
        cwd: otherDir,
      );
      addTearDown(() {
        otherRuntime.dispose();
        OrchestratorRuntimeRegistry.clear();
      });
      otherRuntime.enter();
      await otherRuntime.recordSpawn(
        name: 'Other-Adopted',
        sessionId: otherAdoptedId,
        agent: 'claude-code',
        model: 'claude-sonnet-4-6',
        brief: 'Adopted in other team',
        adopted: true,
      );

      // AppFolder (bot) conversation must remain hidden & unreadable.
      workspace.appFolderRoot = p.join(app, 'bots');
      final botThread = workspace.startAgent(
        workspace.projectAt(p.join(app, 'bots', 'mia')),
      );
      botThread.session.send(const ComposerMessage(text: 'bot hi (quick)'));
      await settle(botThread);
      final botId = botThread.id!;

      final runtime = OrchestratorRuntime(
        host: NoopOrchestratorHostDelegate(),
        boardStore: OrchestratorBoardStore(
          storage: MemoryOrchestratorBoardStorage(),
        ),
        sessionId: coordId,
        cwd: app,
      );
      addTearDown(() {
        runtime.dispose();
        OrchestratorRuntimeRegistry.clear();
      });
      runtime.enter();
      await runtime.recordSpawn(
        name: 'backend',
        sessionId: workerId,
        agent: 'claude-code',
        model: 'claude-sonnet-4-6',
        brief: 'Backend task',
      );

      final prevBridge = SessionTools.orchestratorBridge;
      SessionTools.orchestratorBridge = RuntimeOrchestratorSessionBridge(
        workspace: workspace,
        runtimeResolver: (sid, cwd) {
          if (sid == coordId || sid == workerId) return runtime;
          if (sid == otherCoordId || sid == otherAdoptedId) return otherRuntime;
          if (cwd == app) return runtime;
          if (cwd == otherDir) return otherRuntime;
          return null;
        },
      );
      addTearDown(() => SessionTools.orchestratorBridge = prevBridge);

      Future<Map<String, Object?>> callRaw(
        String tool,
        Map<String, Object?> arguments, {
        String? from,
      }) async {
        final answer = await ClaudeSdkTools.handle({
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'tools/call',
          'params': {'name': tool, 'arguments': arguments},
        }, ClaudeSdkCall(cwd: app, sessionId: from));
        return answer['result'] as Map<String, Object?>;
      }

      String textOf(Map<String, Object?> result) =>
          ((result['content'] as List).single as Map)['text'] as String;

      // 1. Default session_list stays strictly team-scoped.
      final teamOnlyList = await call('session_list', {}, from: coordId);
      expect(teamOnlyList, contains('backend'));
      expect(teamOnlyList, isNot(contains('External Alpha')));
      expect(teamOnlyList, isNot(contains('Archived Beta')));
      expect(teamOnlyList, isNot(contains('secret-worker')));

      // 2. Coordinator session_list(include_external: true) shows external unarchived
      //    sidebar conversations across projects labeled `| external (read-only)`.
      final extList = await call('session_list', {
        'include_external': true,
      }, from: coordId);
      final extLines = extList.split('\n');
      final backendLine = extLines.firstWhere((l) => l.startsWith('backend |'));
      final externalLine = extLines.firstWhere(
        (l) => l.contains('External Alpha'),
      );
      expect(backendLine, isNot(contains('external (read-only)')));
      expect(externalLine, endsWith('| external (read-only)'));
      expect(extList, isNot(contains('Archived Beta')));
      expect(extList, isNot(contains(otherWorkerId)));
      expect(extList, isNot(contains('secret-worker')));
      expect(extList, isNot(contains('Other Coord')));
      expect(extList, isNot(contains('Other Adopted')));
      expect(extList, isNot(contains(botId)));

      // 3. Coordinator session_read & session_changes succeed on external unarchived conversation.
      final readRes = await callRaw('session_read', {
        'session': extId,
      }, from: coordId);
      expect(readRes['isError'], isNot(true));
      expect(textOf(readRes), contains('External Alpha'));

      final changesRes = await callRaw('session_changes', {
        'session': extId,
      }, from: coordId);
      expect(changesRes['isError'], isNot(true));
      expect(textOf(changesRes), isNotEmpty);

      // 4. Coordinator cannot read archived, appFolder, or any other orchestration's
      //    hidden worker, adopted member, or coordinator.
      for (final blockedId in [
        archId,
        otherWorkerId,
        otherCoordId,
        otherAdoptedId,
        botId,
      ]) {
        final readBlocked = await callRaw('session_read', {
          'session': blockedId,
        }, from: coordId);
        expect(
          readBlocked['isError'],
          isTrue,
          reason: 'must block read of $blockedId',
        );
      }

      // 4b. When the other orchestration's adopted session upgraded from a
      //     synthetic `new-*` ID to a real UUID and then exited, neither the
      //     real UUID nor the historical synthetic ID blocks external read-only
      //     inspection by this coordinator.
      final exitedThread = workspace.startAgent(otherProject);
      exitedThread.session.send(const ComposerMessage(text: 'exited (quick)'));
      await settle(exitedThread);
      workspace.rename(exitedThread, 'Exited Adopted');
      final exitedRealId = exitedThread.id!;
      final exitedRuntime = OrchestratorRuntime(
        host: NoopOrchestratorHostDelegate(),
        boardStore: OrchestratorBoardStore(
          storage: MemoryOrchestratorBoardStorage(),
        ),
        sessionId: 'other-coord-exited',
        cwd: otherDir,
      );
      addTearDown(() {
        exitedRuntime.dispose();
        OrchestratorRuntimeRegistry.clear();
      });
      exitedRuntime.enter();
      await exitedRuntime.recordSpawn(
        name: 'Exited-Adopted',
        sessionId: 'new-exited-synth-1',
        agent: 'claude-code',
        model: 'claude-sonnet-4-6',
        brief: 'Temporarily adopted',
        adopted: true,
      );
      exitedRuntime.updateMemberSessionId('Exited-Adopted', exitedRealId);
      await exitedRuntime.flushPendingWrites();
      exitedRuntime.exit();
      expect(exitedRuntime.isWorkerSessionId('new-exited-synth-1'), isFalse);
      expect(exitedRuntime.isWorkerSessionId(exitedRealId), isFalse);

      final extAfterExit = await call('session_list', {
        'include_external': true,
      }, from: coordId);
      expect(extAfterExit, contains('Exited Adopted'));
      final readAfterExit = await callRaw('session_read', {
        'session': exitedRealId,
      }, from: coordId);
      expect(readAfterExit['isError'], isNot(true));

      // 5. Coordinator write/control tools (including session_wait, prefix, and title lookups)
      //    are strictly rejected on external conversation.
      final extPrefix = extId.length >= SessionTools.minShortPrefixLength
          ? extId.substring(0, SessionTools.minShortPrefixLength)
          : extId;
      for (final writeCall in [
        ('session_send', {'session': extId, 'text': 'hijack'}),
        ('session_send', {'session': 'External Alpha', 'text': 'hijack title'}),
        ('session_send', {'session': extPrefix, 'text': 'hijack prefix'}),
        ('session_wait', {'session': extId, 'seconds': 10}),
        ('session_stop', {'session': extId}),
        ('session_rename', {'session': extId, 'title': 'Renamed Externally'}),
        ('session_rename', {'session': 'External Alpha', 'title': 'By Title'}),
        ('session_merge', {'session': extId}),
      ]) {
        final res = await callRaw(writeCall.$1, writeCall.$2, from: coordId);
        expect(
          res['isError'],
          isTrue,
          reason: '${writeCall.$1} ${writeCall.$2} must be blocked',
        );
      }
      expect(extThread.title, 'External Alpha');

      // 6. Worker is strictly blocked from listing or reading any external conversation.
      final workerListExt = await callRaw('session_list', {
        'include_external': true,
      }, from: workerId);
      expect(workerListExt['isError'], isTrue);
      for (final workerAttempt in [
        ('session_read', {'session': extId}),
        ('session_changes', {'session': extId}),
        ('session_send', {'session': extId, 'text': 'poke'}),
        ('session_stop', {'session': extId}),
        ('session_rename', {'session': extId, 'title': 'hack'}),
        ('session_merge', {'session': extId}),
      ]) {
        final res = await callRaw(
          workerAttempt.$1,
          workerAttempt.$2,
          from: workerId,
        );
        expect(
          res['isError'],
          isTrue,
          reason:
              'worker ${workerAttempt.$1} must be blocked on external session',
        );
      }
    },
  );
}

/// The mock's, each launch under a session id of its own. A message with
/// "(quick)" in it is answered at once, [_quickReply]; one with "(ask)",
/// with a question for the user at once: not the mock's long run.
class _OwnSession implements ClaudeCodeTransport {
  _OwnSession(this._inner, this._id, {this.written}) {
    _inner.messages.listen(_out.add, onDone: _out.close);
  }

  final ClaudeCodeTransport _inner;
  final String _id;
  final List<Map<String, Object?>>? written;
  final _out = StreamController<Map<String, Object?>>.broadcast();

  /// A quick turn under way.
  bool _running = false;
  int _count = 0;

  @override
  Stream<Map<String, Object?>> get messages => _out.stream.map(
    (message) => message.containsKey('session_id')
        ? {...message, 'session_id': _id}
        : message,
  );

  void _emit(Map<String, Object?> message) {
    if (!_out.isClosed) _out.add({...message, 'session_id': _id});
  }

  @override
  void write(Map<String, Object?> message) {
    written?.add({...message, 'session_id': _id});
    final text = switch (message) {
      {'type': 'user', 'message': {'content': final List<Object?> content}} =>
        content.whereType<Map<Object?, Object?>>().map((b) => b['text']).join(),
      _ => '',
    };
    if (text.contains('(quick)') || text.contains('(ask)')) {
      final uuid = message['uuid'] as String;
      _running = true;
      _emit({'type': 'system', 'subtype': 'init', 'model': 'claude-opus-5-5'});
      _emit({...message, 'isReplay': true});
      _emit({
        'type': 'command_lifecycle',
        'command_uuid': uuid,
        'state': 'started',
      });
      if (text.contains('(ask)')) {
        final id = 'toolu_q${++_count}';
        final input = {
          'questions': [
            {
              'question': 'Which one?',
              'header': 'Pick',
              'options': [
                {'label': 'This', 'description': ''},
                {'label': 'That', 'description': ''},
              ],
              'multiSelect': false,
            },
          ],
        };
        _emit({
          'type': 'assistant',
          'message': {
            'id': 'msg_q$_count',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': id,
                'name': 'AskUserQuestion',
                'input': input,
              },
            ],
          },
          'parent_tool_use_id': null,
        });
        _emit({
          'type': 'control_request',
          'request_id': 'perm_q$_count',
          'request': {
            'subtype': 'can_use_tool',
            'tool_name': 'AskUserQuestion',
            'input': input,
            'tool_use_id': id,
            'requires_user_interaction': true,
          },
        });
        return;
      }
      Timer(const Duration(milliseconds: 100), () {
        if (!_running) return;
        _running = false;
        _emit({
          'type': 'assistant',
          'message': {
            'id': 'msg_q${++_count}',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': _quickReply},
            ],
          },
          'parent_tool_use_id': null,
        });
        _result();
      });
      return;
    }
    if (message
        case {
          'type': 'control_request',
          'request_id': final String id,
          'request': {'subtype': 'interrupt'},
        }
        when _running) {
      _running = false;
      _emit({
        'type': 'control_response',
        'response': {'subtype': 'success', 'request_id': id, 'response': {}},
      });
      _result(error: true);
      return;
    }
    _inner.write(message);
  }

  void _result({bool error = false}) => _emit({
    'type': 'result',
    'subtype': error ? 'error_during_execution' : 'success',
    'is_error': false,
    'total_cost_usd': 0.01,
    'usage': {'input_tokens': 10, 'output_tokens': 10},
  });

  bool closed = false;

  @override
  void close() {
    closed = true;
    _inner.close();
  }

  @override
  Future<void> get exited => _inner.exited;
}

const _quickReply = 'All looked at.\n\nThe tests pass, and the docs are fine.';
