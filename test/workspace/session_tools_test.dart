import 'dart:async';
import 'dart:io';

import 'package:bao_remote/server.dart' show ServerClaude;
import 'package:baocode/bots/bot_tools.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/panels/activity_strip.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/kernel/kernel_types.dart'
    show KernelHealthStatus, KernelOption;
import 'package:baocode/orchestrator/orchestrator_host.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_tools.dart';
import 'package:baocode/platform/memory_pressure.dart';
import 'package:baocode/remote/remote_location.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/workspace/orchestrator_session_bridge.dart';
import 'package:baocode/workspace/session_links_host.dart';
import 'package:baocode/workspace/session_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../remote/remote_harness.dart';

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

  /// Runs a turn that fails with 429 while two follow-ups are queued, leaving
  /// both held (not auto-sent) and the conversation in `failed`.
  Future<String> failedWithTwoHeld(String title) async {
    final target = workspace.startAgent(workspace.projectAt(app));
    workspace.rename(target, title);
    target.session.send(
      const ComposerMessage(text: 'refactor everything (delayed rate-limit)'),
    );
    await until(() => target.session.isStreaming && target.id != null);
    target.session.send(const ComposerMessage(text: 'apply migration one'));
    target.session.send(const ComposerMessage(text: 'apply migration two'));
    await until(() => target.session.queued.length == 2);
    await until(
      () =>
          !target.session.isStreaming &&
          target.session.queued.length == 2 &&
          target.session.queued.every((e) => e.$2.held),
    );
    expect(BotTools.statusOf(target), 'failed');
    return SessionTools.idOf(target);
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
    expect(instructions, contains('report back automatically'));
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

  test('plain-mode session_new infers cross-plugin agent and calls '
      'selectModelForAgent; session_send supports optional agent', () async {
    final prevBridge = SessionTools.orchestratorBridge;
    final bridge = _FakeModelBridge(
      catalog: const [
        OrchestratorAgentModels(
          agentId: 'claude-code',
          agentLabel: 'Claude Code',
          models: [
            OrchestratorModelEntry(
              id: 'sonnet',
              label: 'Sonnet 5',
              efforts: ['low', 'medium', 'high'],
            ),
          ],
        ),
        OrchestratorAgentModels(
          agentId: 'codex',
          agentLabel: 'Codex',
          source: 'plugin',
          models: [
            OrchestratorModelEntry(
              id: '@plugin:codex/gpt-5.4-codex',
              label: 'GPT-5.4 Codex',
              efforts: ['medium', 'high'],
            ),
          ],
        ),
      ],
    );
    SessionTools.orchestratorBridge = bridge;
    addTearDown(() => SessionTools.orchestratorBridge = prevBridge);

    final boss = await lead();
    // Explicit plugin model ref without agent -> infers codex + strips model id.
    final child = started(
      await call('session_new', {
        'text': 'codex slice (quick)',
        'model': '@plugin:codex/gpt-5.4-codex',
        'effort': 'high',
      }, from: boss.id),
    );
    expect(bridge.selections, isNotEmpty);
    expect(bridge.selections.last.agentId, 'codex');
    expect(bridge.selections.last.modelId, 'gpt-5.4-codex');
    expect(bridge.selections.last.effort, 'high');

    // Also infers from bare short model name in catalog.
    bridge.selections.clear();
    started(
      await call('session_new', {
        'text': 'codex short (quick)',
        'model': 'gpt-5.4-codex',
      }, from: boss.id),
    );
    expect(bridge.selections.last.agentId, 'codex');

    await until(() => fromAgents(boss).isNotEmpty);
    await settle(child);

    // Switching to an unsupported native kernel without @plugin options fails clearly.
    expect(
      await call('session_send', {
        'session': SessionTools.idOf(child),
        'text': 'switch to codex',
        'agent': 'codex',
      }, from: boss.id),
      allOf(
        contains('Cannot switch live session'),
        contains('session_new(agent: "codex")'),
      ),
    );

    // Sending with matching agent delegates to selectModelForAgent.
    bridge.selections.clear();
    expect(
      await call('session_send', {
        'session': SessionTools.idOf(child),
        'text': 'stay on claude (quick)',
        'agent': 'claude-code',
        'model': 'sonnet',
        'effort': 'low',
      }, from: boss.id),
      startsWith('Sent'),
    );
    expect(bridge.selections.last.agentId, 'claude-code');
    expect(bridge.selections.last.modelId, 'sonnet');
    expect(bridge.selections.last.effort, 'low');
  });

  test('plain-mode files_owned enforces conflict checks, validateFileEdit, '
      'and auto-releases on done, session_stop, archive, and delete', () async {
    final prevBridge = SessionTools.orchestratorBridge;
    final bridge = _FakeModelBridge(
      ownershipConflict: (cwd, files) =>
          files.any((f) => f.contains('orch_locked.dart'))
          ? 'Cannot claim files_owned "lib/orch_locked.dart": overlaps lock '
                'held by active orchestrator worker "后端".'
          : null,
    );
    SessionTools.orchestratorBridge = bridge;
    addTearDown(() => SessionTools.orchestratorBridge = prevBridge);

    final boss = await lead();

    // Cross-boundary orchestrator lock check blocks plain claim & edit.
    expect(
      await call('session_new', {
        'text': 'conflict with orch',
        'files_owned': ['lib/orch_locked.dart'],
      }, from: boss.id),
      contains('active orchestrator worker "后端"'),
    );
    expect(
      SessionTools.validateFileEdit(
        sessionId: 'plain-editor',
        filePath: p.join(app, 'lib/orch_locked.dart'),
        cwd: app,
      ),
      contains('active orchestrator worker "后端"'),
    );

    // Plain lock acquired on session_new.
    final workerA = started(
      await call('session_new', {
        'text': 'work on api (slow)',
        'title': 'API',
        'files_owned': ['lib/api/'],
      }, from: boss.id),
    );
    await until(() => workerA.id != null);

    // Overlapping plain claim is rejected with owner + path.
    expect(
      await call('session_new', {
        'text': 'overlapping work',
        'files_owned': ['lib/api/routes.dart'],
      }, from: boss.id),
      allOf(contains(workerA.id!), contains('lib/api')),
    );

    // Unified SessionTools.validateFileEdit denies another session, allows owner.
    expect(
      SessionTools.validateFileEdit(
        sessionId: 'other-session',
        filePath: p.join(app, 'lib/api/routes.dart'),
        cwd: app,
      ),
      allOf(contains('Blocked edit'), contains(workerA.id!)),
    );
    expect(
      SessionTools.validateFileEdit(
        sessionId: workerA.id!,
        filePath: p.join(app, 'lib/api/routes.dart'),
        cwd: app,
      ),
      isNull,
    );

    // session_stop releases lock immediately.
    await call('session_stop', {'session': workerA.id!}, from: boss.id);
    expect(SessionTools.fileLocksForTesting.lockOf(workerA), isNull);

    // Lock auto-releases on done transition.
    final workerB = started(
      await call('session_new', {
        'text': 'quick api (quick)',
        'files_owned': ['lib/api/'],
      }, from: boss.id),
    );
    await until(() => workerB.id != null && !workerB.session.isStreaming);
    expect(SessionTools.fileLocksForTesting.lockOf(workerB), isNull);

    // Lock auto-releases on archive.
    final workerC = started(
      await call('session_new', {
        'text': 'archive me (slow)',
        'files_owned': ['lib/ui/'],
      }, from: boss.id),
    );
    await until(() => workerC.id != null);
    workspace.setArchived(workerC, true);
    expect(SessionTools.fileLocksForTesting.lockOf(workerC), isNull);

    // Lock auto-releases on delete.
    final workerD = started(
      await call('session_new', {
        'text': 'delete me (slow)',
        'files_owned': ['lib/store/'],
      }, from: boss.id),
    );
    await until(() => workerD.id != null);
    workspace.delete(workerD);
    expect(SessionTools.fileLocksForTesting.lockOf(workerD), isNull);
  });

  test('session_stop(pause: true) freezes queued messages and session_send '
      'resumes only paused ones', () async {
    final boss = await lead();
    final worker = started(
      await call('session_new', {
        'text': 'first slow task (slow)',
      }, from: boss.id),
    );
    await until(() => worker.id != null && worker.session.isStreaming);

    // Manually held prompt must stay held after session_send resumes pause.
    worker.session.send(const ComposerMessage(text: 'manual todo'));
    worker.session.send(const ComposerMessage(text: 'auto queued'));
    await until(() => worker.session.queued.length == 2);
    final manualId = worker.session.queued.first.$1;
    final heldManual = await worker.session.setQueuedHeld(manualId, held: true);
    expect(heldManual, isNotNull);

    final pauseReply = await call('session_stop', {
      'session': worker.id!,
      'pause': true,
    }, from: boss.id);
    expect(pauseReply, allOf(contains('Paused'), contains('froze 1 queued')));
    expect(worker.session.queued.every((e) => e.$2.held), isTrue);

    await until(() => !worker.session.isStreaming);
    // Allow MockClaudeCodeTransport to deliver the interrupt result before
    // starting the next turn so the stale error result doesn't abort it.
    await Future<void>.delayed(const Duration(milliseconds: 80));
    // Nothing auto-drained while paused.
    expect(worker.session.queued.length, 2);
    int userWritesContaining(String needle) => written
        .where(
          (m) =>
              m['session_id'] == worker.id &&
              m['type'] == 'user' &&
              m.toString().contains(needle),
        )
        .length;
    final autoBefore = userWritesContaining('auto queued');
    final manualBefore = userWritesContaining('manual todo');

    final sendReply = await call('session_send', {
      'session': worker.id!,
      'text': 'resume work (slow)',
    }, from: boss.id);
    expect(
      sendReply,
      allOf(
        contains('Sent'),
        contains('Unfroze 1 previously paused queued message'),
      ),
    );
    // Manual todo remains held and untouched; paused message was re-dispatched.
    final manualStillHeld = worker.session.queued.any(
      (e) => e.$1 == manualId && e.$2.held,
    );
    expect(manualStillHeld, isTrue);
    expect(userWritesContaining('manual todo'), manualBefore);
    await until(() => userWritesContaining('auto queued') > autoBefore);
    await settle(worker);
  });

  test('session_list, session_read and session_wait surface undelivered held '
      'messages after a rate-limit failure', () async {
    final boss = await lead();
    final id = await failedWithTwoHeld('Held after 429');

    final listed = await call('session_list', {}, from: boss.id);
    final row = listed
        .split('\n')
        .firstWhere((line) => line.startsWith('$id |'));
    expect(row, contains('| failed |'));
    expect(row, contains('2 held (not auto-sent)'));

    final read = await call('session_read', {
      'session': id,
      'count': 2,
    }, from: boss.id);
    expect(read, contains('failed'));
    expect(
      read,
      allOf(contains('2'), contains('held'), contains('undelivered')),
    );
    // Per-message held lines stay intact alongside the summary.
    expect(read, contains('Held (not auto-sent): apply migration one'));
    expect(read, contains('Held (not auto-sent): apply migration two'));

    final waited = await call('session_wait', {
      'session': id,
      'seconds': 10,
    }, from: boss.id);
    expect(waited, contains('stopped on an error'));
    expect(
      waited,
      allOf(contains('2'), contains('held'), contains('undelivered')),
    );
    expect(waited, contains('apply migration one'));
  });

  test('session_list, session_read and session_wait surface held queue on '
      'an idle/stopped session (not only failed ones)', () async {
    final boss = await lead();
    final target = workspace.startAgent(workspace.projectAt(app));
    workspace.rename(target, 'Stopped with todo');
    target.session.send(const ComposerMessage(text: 'first pass (quick)'));
    await until(() => target.session.isStreaming);
    target.session.send(const ComposerMessage(text: 'todo never sent'));
    await until(() => target.session.queued.length == 1);
    final todoId = target.session.queued.single.$1;
    expect(await target.session.setQueuedHeld(todoId, held: true), isNotNull);
    await call('session_stop', {
      'session': SessionTools.idOf(target),
    }, from: boss.id);
    await until(() => !target.session.isStreaming);
    expect(BotTools.statusOf(target), isNot('running'));

    final id = SessionTools.idOf(target);
    final listed = await call('session_list', {}, from: boss.id);
    final row = listed
        .split('\n')
        .firstWhere((line) => line.startsWith('$id |'));
    expect(row, contains('1 held (not auto-sent)'));

    final read = await call('session_read', {
      'session': id,
      'count': 3,
    }, from: boss.id);
    expect(read, contains('todo never sent'));
    expect(read, contains('1 held queued message'));

    final waited = await call('session_wait', {
      'session': id,
      'seconds': 10,
    }, from: boss.id);
    expect(waited, contains('1 held queued message'));
    expect(waited, allOf(contains('undelivered'), contains('not auto-sent')));
  });

  test('plain-mode rate-limit failure report includes actionable fallback '
      'model suggestion', () async {
    final prevBridge = SessionTools.orchestratorBridge;
    SessionTools.orchestratorBridge = _FakeModelBridge(
      rateLimitHint: 'codex/gpt-5.4-codex',
    );
    addTearDown(() => SessionTools.orchestratorBridge = prevBridge);

    final boss = await lead();
    final worker = started(
      await call('session_new', {
        'text': 'trigger quota (rate-limit)',
      }, from: boss.id),
    );
    await until(() => !worker.session.isStreaming);
    await until(() => fromAgents(boss).isNotEmpty);
    // Check the sent message delivered to boss's transport includes the hint.
    final delivered = written
        .where((m) => m['session_id'] == boss.id)
        .map((m) => m.toString())
        .join('\n');
    expect(
      delivered,
      allOf(
        contains('rate-limit/quota error'),
        contains('codex/gpt-5.4-codex'),
        contains('session_models'),
      ),
    );
  });

  test('plain-mode session_new attaches child for UsageLedger, hides delegated '
      'sub-conversation from sidebar, and keeps /btw visible and unrolled', () async {
    final ws = Workspace(kernels: [kernel], projects: [Project('app', app)]);
    SessionTools.unregister();
    SessionTools.register(ws);
    addTearDown(() {
      SessionTools.unregister();
      ws.dispose();
    });

    final boss = ws.startAgent(ws.projectAt(app));
    boss.session.send(const ComposerMessage(text: 'lead (quick)'));
    await until(() => boss.id != null && !boss.session.isStreaming);

    final sibling = ws.startAgent(ws.projectAt(app));
    sibling.session.send(const ComposerMessage(text: 'sibling (quick)'));
    await until(() => sibling.id != null && !sibling.session.isStreaming);

    final answer = await call('session_new', {
      'text': 'child task (quick)',
      'title': 'Delegated Child',
    }, from: boss.id);
    final childId = RegExp(r'^Started: (\S+)').firstMatch(answer)![1]!;
    final child = ws.threads.firstWhere((t) => SessionTools.idOf(t) == childId);
    await until(() => child.id != null);

    // UsageLedger sees the AI-delegated attachChild (`at == null`) link.
    expect(UsageLedger.resolveParentSession(child.id!), boss.id);
    expect(UsageLedger.resolveChildSessions(boss.id!), contains(child.id!));

    // Delegated child exits sidebar while remaining a non-orchestrator thread.
    expect(ws.isOrchestratorWorkerThread(child), isFalse);
    expect(ws.isDelegatedSubConversation(child), isTrue);
    expect(ws.listsInSidebar(child), isFalse);
    expect(ws.orchestratorParentSessionIdOfThread(child), isNull);
    expect(ws.orchestratorParentSessionIdOf(child.id!), isNull);

    // Caller still sees its own delegated child; unrelated sibling does NOT.
    expect(
      await call('session_list', const {}, from: boss.id),
      contains(child.id!),
    );
    expect(
      await call('session_list', const {}, from: sibling.id),
      isNot(contains(child.id!)),
    );
    expect(
      await call('session_read', {'session': child.id!}, from: sibling.id),
      contains('No session'),
    );

    // User-opened /btw (`at != null`) stays in sidebar and out of UsageLedger roll-up.
    final btw = ws.startAgent(ws.projectAt(app));
    btw.session.send(const ComposerMessage(text: 'side question (quick)'));
    await until(() => btw.id != null && !btw.session.isStreaming);
    ws.attachSideForTesting(btw, boss, at: 'item-1');
    expect(ws.isDelegatedSubConversation(btw), isFalse);
    expect(ws.listsInSidebar(btw), isTrue);
    expect(UsageLedger.resolveParentSession(btw.id!), isNull);
    expect(
      UsageLedger.resolveChildSessions(boss.id!),
      isNot(contains(btw.id!)),
    );
  });

  test(
    'fail-fast validates unknown agent and @plugin before creating worktree, '
    'calls selectModelForAgent when only agent is given, and blocks unsupported '
    'plugin switch in session_send',
    () async {
      final prevBridge = SessionTools.orchestratorBridge;
      final bridge = _FakeModelBridge(
        catalog: const [
          OrchestratorAgentModels(
            agentId: 'claude-code',
            agentLabel: 'Claude Code',
            models: [OrchestratorModelEntry(id: 'sonnet', label: 'Sonnet 5')],
          ),
          OrchestratorAgentModels(
            agentId: 'codex',
            agentLabel: 'Codex',
            source: 'plugin',
            models: [
              OrchestratorModelEntry(
                id: '@plugin:codex/gpt-5.4-codex',
                label: 'GPT-5.4 Codex',
              ),
            ],
          ),
        ],
      );
      SessionTools.orchestratorBridge = bridge;
      addTearDown(() => SessionTools.orchestratorBridge = prevBridge);

      final boss = await lead();
      final badWt = '$app-should-not-exist';
      expect(
        await call('session_new', {
          'text': 'bad agent',
          'agent': 'nonexistent',
          'worktree': 'should-not-exist',
        }, from: boss.id),
        contains('Unknown or unavailable agent "nonexistent"'),
      );
      expect(Directory(badWt).existsSync(), isFalse);

      expect(
        await call('session_new', {
          'text': 'bad plugin model',
          'model': '@plugin:codex/missing-model',
          'worktree': 'should-not-exist',
        }, from: boss.id),
        contains('No model "@plugin:codex/missing-model"'),
      );
      expect(Directory(badWt).existsSync(), isFalse);

      // Agent-only spawn still invokes selectModelForAgent.
      bridge.selections.clear();
      final agentOnly = started(
        await call('session_new', {
          'text': 'codex default (quick)',
          'agent': 'codex',
        }, from: boss.id),
      );
      expect(bridge.selections.last.agentId, 'codex');
      expect(bridge.selections.last.modelId, isNull);
      await settle(agentOnly);

      // session_send rejects @plugin switch without native/plugin support even when running.
      expect(
        await call('session_send', {
          'session': SessionTools.idOf(agentOnly),
          'text': 'switch plugin',
          'model': '@plugin:codex/gpt-5.4-codex',
        }, from: boss.id),
        allOf(
          contains('Cannot switch live session'),
          contains('session_new(agent: "codex", model: "gpt-5.4-codex")'),
        ),
      );
    },
  );

  test('session_stop keeps write lock while paused or queued; throwing '
      'rateLimitSuggestionFor does not kill failure report; session_wait '
      'includes rate-limit hint', () async {
    final prevBridge = SessionTools.orchestratorBridge;
    SessionTools.orchestratorBridge = _FakeModelBridge(
      rateLimitHintThrows: true,
    );
    addTearDown(() => SessionTools.orchestratorBridge = prevBridge);

    final boss = await lead();
    final locked = started(
      await call('session_new', {
        'text': 'slow locked (slow)',
        'files_owned': ['lib/lock_keep/'],
      }, from: boss.id),
    );
    await until(() => locked.id != null && locked.session.isStreaming);
    locked.session.send(const ComposerMessage(text: 'queued next'));
    await until(() => locked.session.queued.length == 1);

    // pause=true keeps the write lock intact.
    await call('session_stop', {
      'session': locked.id!,
      'pause': true,
    }, from: boss.id);
    expect(SessionTools.fileLocksForTesting.lockOf(locked), isNotNull);

    // Explicit stop once all queued are held releases the write lock.
    await call('session_stop', {'session': locked.id!}, from: boss.id);
    expect(SessionTools.fileLocksForTesting.lockOf(locked), isNull);

    // Paused thread archived releases its write lock on sync.
    final pausedClose = started(
      await call('session_new', {
        'text': 'slow close (slow)',
        'files_owned': ['lib/lock_close/'],
      }, from: boss.id),
    );
    await until(
      () => pausedClose.id != null && pausedClose.session.isStreaming,
    );
    pausedClose.session.send(const ComposerMessage(text: 'queued close'));
    await until(() => pausedClose.session.queued.length == 1);
    await call('session_stop', {
      'session': pausedClose.id!,
      'pause': true,
    }, from: boss.id);
    expect(SessionTools.fileLocksForTesting.lockOf(pausedClose), isNotNull);
    workspace.setArchived(pausedClose, true);
    await Future<void>.delayed(Duration.zero);
    expect(SessionTools.fileLocksForTesting.lockOf(pausedClose), isNull);

    // Throwing rateLimitSuggestionFor still delivers failure report cleanly.
    final rl = started(
      await call('session_new', {
        'text': 'quota hit (rate-limit)',
      }, from: boss.id),
    );
    await until(() => !rl.session.isStreaming);
    await until(() => fromAgents(boss).isNotEmpty);
    final waitText = await call('session_wait', {
      'session': rl.id!,
    }, from: boss.id);
    expect(waitText, contains('rate-limit/quota error'));
  });

  test('plain-mode session_new implicitly activates shared board without '
      'hijacking sibling chats, keeping sidebar access for coordinator and '
      'strictly isolating workers', () async {
    final prevHostBuilder = OrchestratorRuntime.defaultHostBuilder;
    final prevBridge = SessionTools.orchestratorBridge;
    OrchestratorRuntimeRegistry.clear();
    OrchestratorRuntime.defaultHostBuilder = ({sessionId, cwd}) =>
        WorkspaceOrchestratorHost(
          workspace: workspace,
          coordinatorSessionId: sessionId,
          cwd: cwd,
        );
    OrchestratorTools.register(workspace: workspace);
    addTearDown(() {
      OrchestratorTools.unregister();
      OrchestratorRuntimeRegistry.clear();
      OrchestratorRuntime.defaultHostBuilder = prevHostBuilder;
      SessionTools.orchestratorBridge = prevBridge;
    });

    final coord = await lead();
    final external = workspace.startAgent(workspace.projectAt(app));
    external.session.send(const ComposerMessage(text: 'external chat (quick)'));
    await until(() => external.id != null && !external.session.isStreaming);

    final sibling = workspace.startAgent(workspace.projectAt(app));
    sibling.session.send(const ComposerMessage(text: 'sibling chat (quick)'));
    await until(() => sibling.id != null && !sibling.session.isStreaming);

    // Before session_new, plain chat has no active board.
    expect(coord.session.isOrchestratorMode, isFalse);
    expect(coord.session.orchestratorOrNull?.hasActivity ?? false, isFalse);

    // Calling session_new activates implicit board on coord ONLY.
    final spawnOut = await call('session_new', {
      'text': 'implement slice (quick)',
      'name': '后端',
      'files_owned': ['lib/backend/'],
    }, from: coord.id);
    expect(spawnOut, contains('Started: 后端'));
    expect(spawnOut, contains('board_post'));

    final rt = coord.session.orchestratorOrNull!;
    expect(rt.isEnabled, isFalse);
    expect(rt.isImplicitBoardActive, isTrue);
    expect(rt.hasActivity, isTrue);
    expect(coord.session.isOrchestratorMode, isFalse);
    expect(
      await rt.boardStore.readSessionMode(coord.id!),
      isNot(orchestratorModeId),
    );

    // Sibling plain chat in the same folder is NOT hijacked.
    expect(OrchestratorRuntimeRegistry.resolveByCwd(app), isNull);
    expect(OrchestratorRuntimeRegistry.hasActiveInCwd(app), isFalse);
    expect(
      SessionTools.orchestratorBridge!.isOrchestratorActiveInCwd(app),
      isFalse,
    );
    expect(
      sibling.session.orchestratorOrNull?.isImplicitBoardActive ?? false,
      isFalse,
    );

    // Implicit coordinator retains visibility of existing sidebar chats.
    final coordList = await call('session_list', const {}, from: coord.id);
    expect(coordList, contains('后端'));
    expect(coordList, contains(external.id!));
    expect(
      await call('session_read', {'session': external.id!}, from: coord.id),
      contains(external.project.name),
    );

    // Implicit worker is strictly isolated (cannot read external sidebar chat).
    final workerId = rt.snapshot.memberByNameOrSession('后端')!.sessionId!;
    final workerList = await call('session_list', const {}, from: workerId);
    expect(workerList, isNot(contains(external.id!)));
    expect(
      await call('session_read', {'session': external.id!}, from: workerId),
      contains('outside this orchestration'),
    );

    // Bidirectional write-lock check: plain lock blocks orchestrator spawn.
    final plainHolder = workspace.startAgent(workspace.projectAt(app));
    SessionTools.fileLocksForTesting.claim(
      thread: plainHolder,
      rootPath: app,
      filesOwned: ['lib/shared/'],
      fallbackId: 'plain-holder',
    );
    expect(
      await call('session_new', {
        'text': 'conflict with plain',
        'name': '冲突工',
        'files_owned': ['lib/shared/x.dart'],
      }, from: coord.id),
      contains('plain-holder'),
    );
    SessionTools.releaseFileLock(plainHolder);

    // Wait for spawned worker to finish cleanly.
    final workerThread = workspace.threads.firstWhere(
      (t) => SessionTools.idOf(t) == workerId,
    );
    await settle(workerThread);
  });

  test(
    'implicit board fail-fast rolls back, cold restore preserves plan mode '
    'and skips closed boards, external handoff drops team note, sibling '
    'delegated chats stay isolated, and deleteAll cascades hidden workers',
    () async {
      final prevHostBuilder = OrchestratorRuntime.defaultHostBuilder;
      final prevBridge = SessionTools.orchestratorBridge;
      OrchestratorRuntimeRegistry.clear();
      OrchestratorRuntime.defaultHostBuilder = ({sessionId, cwd}) =>
          WorkspaceOrchestratorHost(
            workspace: workspace,
            coordinatorSessionId: sessionId,
            cwd: cwd,
          );
      OrchestratorTools.register(workspace: workspace);
      addTearDown(() {
        OrchestratorTools.unregister();
        OrchestratorRuntimeRegistry.clear();
        OrchestratorRuntime.defaultHostBuilder = prevHostBuilder;
        SessionTools.orchestratorBridge = prevBridge;
      });

      // 1. Real RuntimeOrchestratorSessionBridge fail-fast on unknown agent
      //    leaves no worktree and no empty implicit board.
      final coord = await lead();
      final badWt = '$app-never-wt';
      expect(
        await call('session_new', {
          'text': 'bad agent on real bridge',
          'agent': 'nonexistent-agent',
          'worktree': 'never-wt',
        }, from: coord.id),
        contains('Unknown or unavailable agent "nonexistent-agent"'),
      );
      expect(Directory(badWt).existsSync(), isFalse);
      expect(
        coord.session.orchestratorOrNull?.isImplicitBoardActive ?? false,
        isFalse,
      );

      // 1b. Bare unknown model name also fails fast before worktree or implicit board.
      final realBridge = SessionTools.orchestratorBridge!;
      final fakeWithCatalog = _FakeModelBridge(
        catalog: const [
          OrchestratorAgentModels(
            agentId: 'claude-code',
            agentLabel: 'Claude Code',
            models: [
              OrchestratorModelEntry(
                id: 'claude-sonnet-4-6',
                label: 'Claude Sonnet 4.6',
              ),
            ],
          ),
        ],
      );
      expect(
        () => SessionTools.validateRequestedModelForSpawn(
          requestedModel: 'no-such-model',
          catalog: fakeWithCatalog.catalog,
          availableKernelIds: const ['claude-code'],
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('No model "no-such-model"'),
          ),
        ),
      );
      final bareBadWt = '$app-never-wt-bare';
      final bareHostBuilder = OrchestratorRuntime.defaultHostBuilder;
      OrchestratorRuntime.defaultHostBuilder = ({sessionId, cwd}) =>
          _CatalogHost(const [
            OrchestratorAgentModels(
              agentId: 'claude-code',
              agentLabel: 'Claude Code',
              models: [
                OrchestratorModelEntry(
                  id: 'claude-sonnet-4-6',
                  label: 'Claude Sonnet 4.6',
                ),
              ],
            ),
          ]);
      final bareCoord = workspace.startAgent(workspace.projectAt(app));
      bareCoord.session.send(const ComposerMessage(text: 'bare init (quick)'));
      await settle(bareCoord);
      expect(
        await call('session_new', {
          'text': 'bad bare model on real bridge',
          'model': 'no-such-model',
          'worktree': 'never-wt-bare',
        }, from: bareCoord.id),
        contains('No model "no-such-model"'),
      );
      expect(Directory(bareBadWt).existsSync(), isFalse);
      expect(
        bareCoord.session.orchestratorOrNull?.isImplicitBoardActive ?? false,
        isFalse,
      );
      OrchestratorRuntime.defaultHostBuilder = bareHostBuilder;

      // 2. Implicit board cold restore preserves `plan` mode & never writes
      //    `.board.mode.json`; closed board never restores as active implicit;
      //    explicitly exited board stays explicitly exited across restart.
      final store = OrchestratorBoardStore(
        storage: MemoryOrchestratorBoardStorage(),
      );
      await store.writeImplicitBoard('plan-coord-sid', true);
      await store.appendRawEvent(
        'plan-coord-sid',
        OrchestratorEvent(
          seq: 1,
          ts: DateTime.utc(2026, 12, 30, 10),
          type: OrchestratorEventType.spawn,
          name: 'worker-a',
          sessionId: 'worker-a-sid',
          agent: 'claude-code',
          model: 'sonnet',
          brief: 'slice',
        ),
      );
      final restoredPlan = OrchestratorRuntime(
        host: NoopOrchestratorHostDelegate(),
        boardStore: store,
        sessionId: 'plan-coord-sid',
        cwd: app,
      );
      addTearDown(restoredPlan.dispose);
      await restoredPlan.loadFromDisk('plan-coord-sid');
      expect(restoredPlan.isEnabled, isFalse);
      expect(restoredPlan.isImplicitBoardActive, isTrue);
      expect(restoredPlan.hasActivity, isTrue);
      expect(await store.readSessionMode('plan-coord-sid'), isNull);

      await store.appendRawEvent(
        'plan-coord-sid',
        OrchestratorEvent(
          seq: 2,
          ts: DateTime.utc(2026, 12, 30, 10, 5),
          type: OrchestratorEventType.close,
          from: orchestratorCoordinatorName,
          text: '[done] all done',
        ),
      );
      final restoredClosed = OrchestratorRuntime(
        host: NoopOrchestratorHostDelegate(),
        boardStore: store,
        sessionId: 'plan-coord-sid',
        cwd: app,
      );
      addTearDown(restoredClosed.dispose);
      await restoredClosed.loadFromDisk('plan-coord-sid');
      expect(restoredClosed.isImplicitBoardActive, isFalse);
      expect(restoredClosed.isScopeActive, isFalse);
      expect(restoredClosed.hasActivity, isTrue);

      final exitStore = OrchestratorBoardStore(
        storage: MemoryOrchestratorBoardStorage(),
      );
      await exitStore.writeSessionMode('exited-coord-sid', 'plan');
      await exitStore.appendRawEvent(
        'exited-coord-sid',
        OrchestratorEvent(
          seq: 1,
          ts: DateTime.utc(2026, 12, 30, 10),
          type: OrchestratorEventType.spawn,
          name: 'worker-x',
          sessionId: 'worker-x-sid',
          agent: 'claude-code',
          model: 'sonnet',
          brief: 'old slice',
        ),
      );
      final restoredExited = OrchestratorRuntime(
        host: NoopOrchestratorHostDelegate(),
        boardStore: exitStore,
        sessionId: 'exited-coord-sid',
        cwd: app,
      );
      addTearDown(restoredExited.dispose);
      await restoredExited.loadFromDisk('exited-coord-sid');
      expect(restoredExited.isExplicitlyExited, isTrue);
      expect(restoredExited.isImplicitBoardActive, isFalse);
      expect(
        await realBridge.prepareSpawn(
          callerSessionId: 'exited-coord-sid',
          callerCwd: app,
          brief: 'must not revive implicit board',
          activateImplicit: true,
        ),
        isNull,
      );

      // 3. Implicit coordinator sending to existing external sidebar chat does
      //    NOT inject "in your orchestration team", and referenceNotes allows
      //    session_read for external refs.
      final ext = workspace.startAgent(workspace.projectAt(app));
      ext.session.send(const ComposerMessage(text: 'ext init (quick)'));
      await until(() => ext.id != null && !ext.session.isStreaming);
      workspace.rename(ext, 'External Chat');

      final spawnRes = await call('session_new', {
        'text': 'spawn temp (quick)',
        'name': 'temp-w',
      }, from: coord.id);
      expect(spawnRes, contains('Started: temp-w'));
      final tempId = coord.session.orchestratorOrNull!.snapshot
          .memberByNameOrSession('temp-w')!
          .sessionId!;

      final notes = SessionTools.referenceNotes(
        workspace,
        coord,
        '[Session ${ext.id}: External Chat]',
      );
      expect(notes.join('\n'), contains('call `session_read`'));

      final extWritesBefore = written
          .where((m) => m['session_id'] == ext.id)
          .length;
      await call('session_send', {
        'session': ext.id!,
        'text': 'ping external (quick)',
      }, from: coord.id);
      final extWrites = written
          .where((m) => m['session_id'] == ext.id)
          .skip(extWritesBefore)
          .map((m) => m.toString())
          .join('\n');
      expect(extWrites, isNot(contains('in your orchestration team')));
      await settle(ext);

      // 4. Sibling delegated sub-conversations cannot inspect each other.
      final d1 = workspace.startAgent(workspace.projectAt(app));
      d1.session.send(const ComposerMessage(text: 'd1 (quick)'));
      await settle(d1);
      final d2 = workspace.startAgent(workspace.projectAt(app));
      d2.session.send(const ComposerMessage(text: 'd2 (quick)'));
      await settle(d2);
      workspace.attachChild(d1, ext);
      workspace.attachChild(d2, ext);
      expect(
        await call('session_read', {'session': d2.id!}, from: d1.id),
        contains('No session'),
      );

      // 5. deleteAll / setArchivedAll and single setArchived / delete /
      //    deleteLater cascade to owned hidden workers.
      final tempThread = workspace.threads.firstWhere(
        (t) => t.title == 'temp-w' || SessionTools.idOf(t) == tempId,
      );
      expect(workspace.isOrchestratorWorkerThread(tempThread), isTrue);
      workspace.setArchived(coord, true);
      expect(tempThread.archived, isTrue);
      workspace.setArchived(coord, false);
      expect(tempThread.archived, isFalse);
      workspace.setArchivedAll([coord], true);
      expect(tempThread.archived, isTrue);
      final cancelDelete = workspace.deleteLater([coord]);
      expect(workspace.threads.contains(coord), isFalse);
      expect(workspace.threads.contains(tempThread), isFalse);
      cancelDelete();
      expect(workspace.threads.contains(tempThread), isTrue);
      workspace.delete(coord);
      expect(workspace.threads.contains(tempThread), isFalse);
    },
  );

  test(
    'evictIdleRuntimes enforces soft cap and Windows commit pressure via LRU '
    'while sparing running, starting, waiting, and viewed sessions',
    () async {
      final prevCap = SessionTools.maxLiveBackgroundSessions;
      final prevProbe = MemoryPressure.probeForTesting;
      SessionTools.maxLiveBackgroundSessions = 2;
      MemoryPressure.probeForTesting = () => const MemoryPressureSnapshot(
        totalCommitBytes: 40 << 30,
        availableCommitBytes: 20 << 30,
        totalPhysicalBytes: 32 << 30,
        availablePhysicalBytes: 16 << 30,
        memoryLoadPercent: 50,
      );
      addTearDown(() {
        SessionTools.maxLiveBackgroundSessions = prevCap;
        MemoryPressure.probeForTesting = prevProbe;
      });

      final project = workspace.projectAt(app);
      final oldestIdle = workspace.startAgent(project);
      oldestIdle.session.send(const ComposerMessage(text: 'oldest'));
      await settle(oldestIdle);
      await Future<void>.delayed(const Duration(milliseconds: 15));

      final newerIdle = workspace.startAgent(project);
      newerIdle.session.send(const ComposerMessage(text: 'newer'));
      await settle(newerIdle);
      await Future<void>.delayed(const Duration(milliseconds: 15));

      final viewedIdle = workspace.startAgent(project);
      viewedIdle.session.send(const ComposerMessage(text: 'viewed'));
      await settle(viewedIdle);
      viewedIdle.session.attach();
      addTearDown(viewedIdle.session.detach);

      final running = workspace.startAgent(project);
      running.session.send(const ComposerMessage(text: 'still running'));
      for (var i = 0; i < 100 && !running.session.isStreaming; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(running.session.isStreaming, isTrue);

      final waiting = workspace.startAgent(project);
      waiting.session.send(const ComposerMessage(text: 'ask (ask)'));
      for (
        var i = 0;
        i < 100 && waiting.session.pendingInteraction == null;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(waiting.session.pendingInteraction, isNotNull);

      final closedBefore = sessions.where((s) => s.closed).length;
      // 4 live background sessions (oldest, newer, running, waiting) + 1
      // reserve slot vs cap=2 -> evicts the 2 oldest idle ones only.
      final evicted = SessionTools.evictIdleRuntimes(
        workspace,
        reserveSlots: 1,
      );
      expect(evicted, 2);
      expect(sessions.where((s) => s.closed).length, closedBefore + 2);
      expect(oldestIdle.session.health.status, KernelHealthStatus.idle);
      expect(newerIdle.session.health.status, KernelHealthStatus.idle);
      expect(viewedIdle.session.health.status, KernelHealthStatus.ready);
      expect(running.session.isStreaming, isTrue);
      expect(waiting.session.pendingInteraction, isNotNull);

      // Now test commit pressure (>= 85% used) evicts even below soft cap.
      SessionTools.maxLiveBackgroundSessions = 20;
      final spare = workspace.startAgent(project);
      spare.session.send(const ComposerMessage(text: 'spare'));
      await settle(spare);
      expect(spare.session.health.status, KernelHealthStatus.ready);

      MemoryPressure.probeForTesting = () => const MemoryPressureSnapshot(
        totalCommitBytes: 40 << 30,
        availableCommitBytes: 1 << 30,
        totalPhysicalBytes: 32 << 30,
        availablePhysicalBytes: 2 << 30,
        memoryLoadPercent: 95,
      );
      final pressureEvicted = SessionTools.evictIdleRuntimes(
        workspace,
        reserveSlots: 1,
      );
      expect(pressureEvicted, 1);
      expect(spare.session.health.status, KernelHealthStatus.idle);
      expect(viewedIdle.session.health.status, KernelHealthStatus.ready);
      expect(running.session.isStreaming, isTrue);
      expect(waiting.session.pendingInteraction, isNotNull);

      await settle(running);
      waiting.session.stop();
    },
  );

  group('remote SSH projects', () {
    Future<({String text, bool isError})> callAt(
      String tool,
      Map<String, Object?> arguments, {
      String? from,
      required String cwd,
    }) async {
      final answer = await ClaudeSdkTools.handle({
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {'name': tool, 'arguments': arguments},
      }, ClaudeSdkCall(cwd: cwd, sessionId: from));
      final result = answer['result'] as Map;
      final text =
          ((result['content'] as List).single as Map)['text'] as String;
      return (text: text, isError: result['isError'] == true);
    }

    test('projectNamed and session_list normalize remote paths and reject ambiguity', () async {
      const hostA = Project('app-a', 'ssh://host-a/workspace');
      const hostB = Project('app-b', 'ssh://host-b/workspace');
      const hostUnique = Project('unique', 'ssh://host-c/srv/unique');
      final workspace = Workspace(
        kernels: [kernel],
        projects: [hostA, hostB, hostUnique],
      );
      addTearDown(workspace.dispose);
      SessionTools.register(workspace);

      final chatA = workspace.startAgent(hostA);
      final chatB = workspace.startAgent(hostB);
      final chatUnique = workspace.startAgent(hostUnique);
      workspace.rename(chatA, 'on A');
      workspace.rename(chatB, 'on B');
      workspace.rename(chatUnique, 'on C');
      await settle(chatA);
      await settle(chatB);
      await settle(chatUnique);

      // Trailing-slash normalization matches project.path directly.
      final listBySlash = await callAt('session_list', {
        'project': 'ssh://host-a/workspace/',
      }, cwd: hostA.path);
      expect(listBySlash.isError, isFalse);
      expect(listBySlash.text, contains('on A'));
      expect(listBySlash.text, isNot(contains('on B')));

      // Remote caller passing bare path matches same-host project.
      final listSameHost = await callAt('session_list', {
        'project': '/workspace',
      }, cwd: 'ssh://host-b/workspace');
      expect(listSameHost.isError, isFalse);
      expect(listSameHost.text, contains('on B'));
      expect(listSameHost.text, isNot(contains('on A')));

      // Unique bare path across hosts resolves cleanly for any caller.
      final listUnique = await callAt('session_list', {
        'project': '/srv/unique/',
      }, cwd: 'ssh://host-a/workspace');
      expect(listUnique.isError, isFalse);
      expect(listUnique.text, contains('on C'));

      // Ambiguous bare path when caller is NOT on either host errors explicitly.
      final listAmbig = await callAt('session_list', {
        'project': '/workspace',
      }, cwd: '/local/caller');
      expect(listAmbig.isError, isTrue);
      expect(
        listAmbig.text,
        allOf(
          contains('Ambiguous project "/workspace"'),
          contains('ssh://host-a/workspace'),
          contains('ssh://host-b/workspace'),
        ),
      );

      // session_new / projectNamed shares the same ambiguity rejection.
      final newAmbig = await callAt('session_new', {
        'project': '/workspace',
        'text': 'hello',
      }, cwd: '/local/caller');
      expect(newAmbig.isError, isTrue);
      expect(
        newAmbig.text,
        allOf(
          contains('Ambiguous project "/workspace"'),
          contains('ssh://host-a/workspace'),
          contains('ssh://host-b/workspace'),
        ),
      );

      // session_new with same-host bare path picks host-a (never host-b).
      launches.clear();
      final newSameHost = await callAt('session_new', {
        'project': '/workspace',
        'text': 'do A work',
      }, cwd: 'ssh://host-a/workspace');
      expect(newSameHost.isError, isFalse, reason: newSameHost.text);
      await settle(workspace.threads.last);
      expect(launches.last.cwd, 'ssh://host-a/workspace');
    });

    test('remote caller bare path is not hijacked by local project and unconnected Windows paths work', () async {
      const localWs = Project('local-ws', '/workspace');
      const remoteWs = Project('remote-ws', 'ssh://devbox/workspace');
      const remoteWsSlash = Project('remote-ws', 'ssh://devbox/workspace/');
      const winProj = Project('win-app', 'ssh://winbox/C:/Users/me/repo');
      final workspace = Workspace(
        kernels: [kernel],
        projects: [localWs, remoteWs, remoteWsSlash, winProj],
      );
      addTearDown(workspace.dispose);
      SessionTools.register(workspace);

      final localChat = workspace.startAgent(localWs);
      final remoteChat = workspace.startAgent(remoteWs);
      final remoteSlashChat = workspace.startAgent(remoteWsSlash);
      final winChat = workspace.startAgent(winProj);
      workspace.rename(localChat, 'local ws chat');
      workspace.rename(remoteChat, 'remote ws chat');
      workspace.rename(remoteSlashChat, 'remote slash chat');
      workspace.rename(winChat, 'win repo chat');
      winChat.session.send(const ComposerMessage(text: 'init win'));
      await settle(localChat);
      await settle(remoteChat);
      await settle(remoteSlashChat);
      await settle(winChat);

      // Remote caller passing /workspace matches remoteWs (never hijacked by localWs),
      // and session_list deduplicates remoteWs + remoteWsSlash without false ambiguity.
      final listRemote = await callAt('session_list', {
        'project': '/workspace',
      }, cwd: 'ssh://devbox/workspace');
      expect(listRemote.isError, isFalse, reason: listRemote.text);
      expect(listRemote.text, contains('remote ws chat'));
      expect(listRemote.text, contains('remote slash chat'));
      expect(listRemote.text, isNot(contains('local ws chat')));

      // Another remote host passing /workspace gets ambiguity (never falls back to localWs).
      final listOtherRemote = await callAt('session_list', {
        'project': '/workspace',
      }, cwd: 'ssh://other/repo');
      expect(listOtherRemote.isError, isTrue);
      expect(
        listOtherRemote.text,
        allOf(
          contains('Ambiguous project "/workspace"'),
          contains('/workspace'),
          contains('ssh://devbox/workspace'),
        ),
      );

      // Local caller passing /workspace still picks localWs directly.
      final listLocal = await callAt('session_list', {
        'project': '/workspace',
      }, cwd: '/local/caller');
      expect(listLocal.isError, isFalse, reason: listLocal.text);
      expect(listLocal.text, contains('local ws chat'));
      expect(listLocal.text, isNot(contains('remote ws chat')));

      // Remote caller spawning with bare /workspace picks remoteWs.
      final beforeRemote = launches.length;
      final spawnRemote = await callAt('session_new', {
        'project': '/workspace',
        'text': 'work on devbox',
      }, cwd: 'ssh://devbox/workspace');
      expect(spawnRemote.isError, isFalse, reason: spawnRemote.text);
      final remoteWorker = workspace.threads.firstWhere(
        (t) =>
            t.project == remoteWs &&
            !identical(t, remoteChat) &&
            !identical(t, remoteSlashChat),
      );
      await settle(remoteWorker);
      expect(launches.length, greaterThan(beforeRemote));
      expect(launches.last.cwd, 'ssh://devbox/workspace');

      // Unconnected Windows remote project matches case-insensitive backslash path
      // in both session_list and session_new, without lazy SshHosts errors.
      final listWin = await callAt('session_list', {
        'project': r'c:\Users\me\repo\',
      }, cwd: '/local/caller');
      expect(listWin.isError, isFalse, reason: listWin.text);
      expect(listWin.text, contains('win repo chat'));

      final beforeWin = launches.length;
      final spawnWin = await callAt('session_new', {
        'project': r'c:\Users\me\repo\',
        'text': 'work on winbox',
      }, cwd: 'ssh://winbox/C:/Users/me/repo');
      expect(spawnWin.isError, isFalse, reason: spawnWin.text);
      final winWorker = workspace.threads.firstWhere(
        (t) => t.project == winProj && !identical(t, winChat),
      );
      await settle(winWorker);
      expect(launches.length, greaterThan(beforeWin));
      expect(launches.last.cwd, 'ssh://winbox/C:/Users/me/repo');

      // session_changes treats case/slash-variant path inside Windows remote root as in-root.
      sessions.last._emit({
        'type': 'assistant',
        'message': {
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 't-edit-win',
              'name': 'Edit',
              'input': {
                'file_path': r'c:\Users\me\repo\lib\a.dart',
                'old_string': 'a',
                'new_string': 'b',
              },
            },
          ],
        },
      });
      await pumpEventQueue();
      final winChanges = await callAt(
        'session_changes',
        {'session': SessionTools.idOf(winWorker)},
        from: winChat.id,
        cwd: winProj.path,
      );
      expect(winChanges.isError, isFalse, reason: winChanges.text);
      expect(winChanges.text, isNot(contains('It last worked at')));
    });

    test('remote _newWorktree keeps ssh:// prefix, displays bare path, and session_merge removes worktree and branch', () async {
      final hasGit = () {
        try {
          return Process.runSync('git', ['--version']).exitCode == 0;
        } on ProcessException {
          return false;
        }
      }();
      if (!hasGit) return;

      final temp = Directory.systemTemp.createTempSync('baocode-remote-wt-');
      final dataDir = Directory.systemTemp.createTempSync('baocode-remote-d-');
      final prevHosts = SshHosts.instance;
      final connector = MemoryConnector(dataDir.path);
      SshHosts.instance = SshHosts(connect: connector.call);
      addTearDown(() async {
        for (final link in connector.links) {
          await link.server.shutdown();
        }
        SshHosts.instance = prevHosts;
        if (temp.existsSync()) temp.deleteSync(recursive: true);
        if (dataDir.existsSync()) dataDir.deleteSync(recursive: true);
      });

      final repoDir = p.join(temp.resolveSymbolicLinksSync(), 'repo');
      Directory(repoDir).createSync(recursive: true);
      Future<void> runGit(List<String> args, {String? cwd}) async {
        final r = await Process.run(
          'git',
          args,
          workingDirectory: cwd ?? repoDir,
        );
        expect(r.exitCode, 0, reason: '${r.stderr}');
      }

      await runGit(['init', '-q']);
      await runGit(['symbolic-ref', 'HEAD', 'refs/heads/main']);
      await runGit(['config', 'user.name', 'Ada']);
      await runGit(['config', 'user.email', 'ada@example.com']);
      await runGit(['config', 'commit.gpgsign', 'false']);
      File(p.join(repoDir, 'a.txt')).writeAsStringSync('base\n');
      await runGit(['add', '-A']);
      await runGit(['commit', '-q', '-m', 'init']);

      final sshPath = RemoteLocation.of('devbox', repoDir);
      final project = Project('repo', sshPath);
      final workspace = Workspace(kernels: [kernel], projects: [project]);
      addTearDown(workspace.dispose);
      SessionTools.register(workspace);
      final caller = workspace.startAgent(project);
      await settle(caller);

      launches.clear();
      written.clear();
      final reply = await callAt(
        'session_new',
        {
          'project': sshPath,
          'text': 'implement remote feature',
          'worktree': 'feat/remote-wt',
        },
        from: caller.id,
        cwd: sshPath,
      );
      expect(reply.isError, isFalse, reason: reply.text);
      final expectedBareWt = '$repoDir-feat-remote-wt';
      final expectedSshWt = RemoteLocation.of('devbox', expectedBareWt);
      addTearDown(() {
        if (Directory(expectedBareWt).existsSync()) {
          Directory(expectedBareWt).deleteSync(recursive: true);
        }
      });

      // startAgent received full ssh:// location, while model text shows bare path.
      final worker = workspace.threads.firstWhere((t) => !identical(t, caller));
      await settle(worker);
      expect(launches.last.cwd, expectedSshWt);
      expect(RemoteLocation.hostOf(launches.last.cwd), 'devbox');
      expect(reply.text, contains('It works in $expectedBareWt,'));
      expect(reply.text, isNot(contains('ssh://devbox')));

      expect(SessionTools.worktreeOf(worker)?.path, expectedSshWt);
      final userMsg = written.lastWhere(
        (m) => m['type'] == 'user' && m['session_id'] == worker.id,
      );
      final sentBlocks = ((userMsg['message']! as Map)['content']! as List);
      final sentText = sentBlocks
          .map((b) => '${(b as Map)['text']}')
          .join('\n');
      expect(sentText, contains('Work in $expectedBareWt '));
      expect(sentText, isNot(contains('ssh://devbox')));

      // Commit a change inside the remote worktree, then merge & verify cleanup.
      File(p.join(expectedBareWt, 'feature.txt')).writeAsStringSync('done\n');
      await runGit(['add', '-A'], cwd: expectedBareWt);
      await runGit(['commit', '-q', '-m', 'feat'], cwd: expectedBareWt);

      final mergeReply = await callAt(
        'session_merge',
        {'session': SessionTools.idOf(worker)},
        from: caller.id,
        cwd: sshPath,
      );
      expect(mergeReply.isError, isFalse, reason: mergeReply.text);
      expect(mergeReply.text, contains('Merged'));
      expect(mergeReply.text, contains('Removed worktree $expectedBareWt.'));
      expect(Directory(expectedBareWt).existsSync(), isFalse);
      expect(File(p.join(repoDir, 'feature.txt')).existsSync(), isTrue);
      expect(SessionTools.worktreeOf(worker), isNull);
    });

    test('SSH files_owned write lock blocks edits with ssh:// cwd and session_changes handles remote paths', () async {
      const sshProj = Project('repo', 'ssh://devbox/srv/repo');
      final workspace = Workspace(kernels: [kernel], projects: [sshProj]);
      addTearDown(workspace.dispose);
      SessionTools.register(workspace);
      final caller = workspace.startAgent(sshProj);
      caller.session.send(const ComposerMessage(text: 'coordinator start'));
      await settle(caller);

      final created = await callAt(
        'session_new',
        {
          'project': sshProj.path,
          'text': 'edit locked file',
          'files_owned': ['lib/locked.dart'],
        },
        from: caller.id,
        cwd: sshProj.path,
      );
      expect(created.isError, isFalse, reason: created.text);
      final lockedThread = workspace.threads.firstWhere(
        (t) => !identical(t, caller),
      );
      for (var i = 0; i < 500 && lockedThread.session.sessionId == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      // Lock was stored with full ssh:// root so validateFileEdit blocks matching host.
      final lock = SessionTools.fileLocksForTesting.lockOf(lockedThread);
      expect(lock?.rootPath, 'ssh://devbox/srv/repo');
      expect(
        SessionTools.validateFileEdit(
          sessionId: 'other-session',
          filePath: 'lib/locked.dart',
          cwd: 'ssh://devbox/srv/repo',
        ),
        allOf(contains('Blocked edit'), contains('lib/locked.dart')),
      );
      // Different SSH host is unaffected.
      expect(
        SessionTools.validateFileEdit(
          sessionId: 'other-session',
          filePath: 'lib/locked.dart',
          cwd: 'ssh://other-host/srv/repo',
        ),
        isNull,
      );
      await settle(lockedThread);

      // Verify session_changes reports worktree path even when it shares project.root prefix.
      final wtPath = '/srv/repo-wt-feat/lib/a.dart';
      sessions.last._emit({
        'type': 'assistant',
        'message': {
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 't-edit-wt',
              'name': 'Edit',
              'input': {
                'file_path': wtPath,
                'old_string': 'a',
                'new_string': 'b',
              },
            },
          ],
        },
      });
      await pumpEventQueue();
      final changes = await callAt(
        'session_changes',
        {'session': SessionTools.idOf(lockedThread)},
        from: caller.id,
        cwd: sshProj.path,
      );
      expect(changes.isError, isFalse, reason: changes.text);
      expect(
        changes.text,
        contains('It last worked at /srv/repo-wt-feat/lib/a.dart.'),
      );
    });

    test('root@host orchestrator worker uses acceptEdits, passes ServerClaude root guard, and auto-allows can_use_tool', () async {
      const rootProj = Project('repo', 'ssh://root@host/srv/repo');
      final workspace = Workspace(kernels: [kernel], projects: [rootProj]);
      addTearDown(workspace.dispose);

      // Start an orchestrator worker directly as session_new / revive / replace do.
      final worker = workspace.startAgent(
        rootProj,
        approvesAll: true,
        noQuestions: true,
        disallowedTools: const [
          'AskUserQuestion',
          'EnterPlanMode',
          'ExitPlanMode',
        ],
        hideFromSidebar: true,
        workerName: 'root-worker',
      );
      launches.clear();
      worker.session.send(const ComposerMessage(text: 'run command'));
      await settle(worker);

      final launch = launches.last;
      expect(launch.cwd, 'ssh://root@host/srv/repo');
      expect(launch.permissionMode, 'acceptEdits');
      expect(launch.approvesAll, isTrue);

      // Passing the launched CLI arguments through ServerClaude root guard succeeds.
      final guarded = ServerClaude.argumentsFor(
        launch.argumentsWithoutSettings,
        root: true,
        environment: const {},
      );
      expect(guarded, isNot(contains('--allow-dangerously-skip-permissions')));
      final modeIdx = guarded.indexOf('--permission-mode');
      expect(modeIdx, greaterThanOrEqualTo(0));
      expect(guarded[modeIdx + 1], 'acceptEdits');

      // can_use_tool under approvesAll: true auto-allows without prompting user.
      final transport = sessions.last;
      written.clear();
      transport._emit({
        'type': 'control_request',
        'request_id': 'perm-root-1',
        'request': {
          'subtype': 'can_use_tool',
          'tool_name': 'Bash',
          'input': {'command': 'uname -a'},
          'matched_ask_rule': 'Bash',
        },
      });
      await pumpEventQueue();
      expect(worker.session.pendingInteraction, isNull);
      final reply = written.where((msg) {
        return msg['type'] == 'control_response' &&
            (msg['response'] as Map?)?['request_id'] == 'perm-root-1';
      }).lastOrNull;
      expect(
        ((reply?['response'] as Map?)?['response'] as Map?)?['behavior'],
        'allow',
      );
    });
  });
}

class _CatalogHost extends NoopOrchestratorHostDelegate {
  _CatalogHost(List<OrchestratorAgentModels> models) : super(models: models);
}

class _FakeModelBridge extends OrchestratorSessionBridge {
  _FakeModelBridge({
    this.catalog = const [],
    this.ownershipConflict,
    this.rateLimitHint,
    this.rateLimitHintThrows = false,
  });

  final List<OrchestratorAgentModels> catalog;
  final String? Function(String cwd, List<String> filesOwned)?
  ownershipConflict;
  final String? rateLimitHint;
  final bool rateLimitHintThrows;
  final List<({String agentId, String? modelId, String? effort})> selections =
      [];

  @override
  String? resolveMemberSessionId(String? callerSessionId, String query) => null;

  @override
  String? displayNameForSession(
    String? callerSessionId,
    String targetSessionId,
  ) => null;

  @override
  bool isOrchestratorMember(String? sessionId) => false;

  @override
  bool isOrchestratorCoordinator(String? sessionId) => false;

  @override
  bool isSameOrchestration(String? sessionA, String? sessionB) => false;

  @override
  Future<OrchestratorSpawnPlan?> prepareSpawn({
    required String callerSessionId,
    required String callerCwd,
    String? requestedName,
    String? brief,
    List<String> filesOwned = const [],
    String? requestedAgent,
    String? requestedModel,
    String? requestedEffort,
    String? requestedWorktree,
    bool fork = false,
    bool activateImplicit = false,
  }) async => null;

  @override
  Future<void> onWorkerSpawned({
    required String callerSessionId,
    required OrchestratorSpawnPlan plan,
    required AgentThread thread,
    String? worktreePath,
  }) async {}

  @override
  Future<void> onWorkerMerged({
    required String callerSessionId,
    required String targetSessionId,
    String? branch,
  }) async {}

  @override
  List<OrchestratorAgentModels> discoverModels({
    String? callerSessionId,
    String? callerCwd,
  }) => catalog;

  @override
  KernelOption? resolveModelOption(
    List<KernelOption> options, {
    required String agentId,
    String? modelId,
    String? sessionKernelId,
  }) => WorkspaceOrchestratorHost.resolveModelSelection(
    options,
    agentId: agentId,
    modelId: modelId,
    sessionKernelId: sessionKernelId,
  );

  @override
  void selectModelForAgent(
    ChatSession session,
    String agentId,
    String? modelId, {
    String? effort,
  }) {
    selections.add((agentId: agentId, modelId: modelId, effort: effort));
    super.selectModelForAgent(session, agentId, modelId, effort: effort);
  }

  @override
  String? validateOwnershipClaim({
    required String cwd,
    required List<String> filesOwned,
    bool isEditCheck = false,
  }) => ownershipConflict?.call(cwd, filesOwned);

  @override
  String? rateLimitSuggestionFor(
    String errorText, {
    String? failedAgentId,
    String? failedModel,
    String? callerSessionId,
    String? callerCwd,
  }) {
    if (rateLimitHintThrows) throw StateError('catalog boom');
    return rateLimitHint;
  }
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
    final rateLimitMs = text.contains('(delayed rate-limit)')
        ? 300
        : text.contains('(rate-limit)')
        ? 80
        : null;
    if (text.contains('(quick)') ||
        text.contains('(ask)') ||
        rateLimitMs != null) {
      final uuid = message['uuid'] as String;
      _running = true;
      _emit({'type': 'system', 'subtype': 'init', 'model': 'claude-opus-5-5'});
      _emit({...message, 'isReplay': true});
      _emit({
        'type': 'command_lifecycle',
        'command_uuid': uuid,
        'state': 'started',
      });
      if (rateLimitMs != null) {
        Timer(Duration(milliseconds: rateLimitMs), () {
          if (!_running) return;
          _running = false;
          _emit({
            'type': 'assistant',
            'error': 'rate_limit',
            'message': {
              'id': 'msg_rl${++_count}',
              'role': 'assistant',
              'content': [
                {'type': 'text', 'text': '429 rate limit exceeded'},
              ],
            },
            'parent_tool_use_id': null,
          });
          _emit({
            'type': 'result',
            'subtype': 'error_during_execution',
            'is_error': true,
            'result': '429 rate limit exceeded',
          });
        });
        return;
      }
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
    if (message case {
      'type': 'control_request',
      'request_id': final String id,
      'request': {'subtype': 'cancel_async_message'},
    }) {
      final msgUuid = (message['request'] as Map)['message_uuid'] as String?;
      _emit({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': id,
          'response': {'cancelled': true},
        },
      });
      if (msgUuid != null) {
        _emit({
          'type': 'command_lifecycle',
          'command_uuid': msgUuid,
          'state': 'cancelled',
        });
      }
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
