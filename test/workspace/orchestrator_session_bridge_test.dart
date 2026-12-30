import 'dart:async';
import 'dart:io';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/plugin_model_ref.dart';
import 'package:baocode/orchestrator/orchestrator_host.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_tools.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/workspace/orchestrator_session_bridge.dart';
import 'package:baocode/workspace/session_links_host.dart';
import 'package:baocode/workspace/session_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  final launches = <ClaudeLaunch>[];
  final writtenMessages = <String, List<Map<String, Object?>>>{};
  final forkedCalls = <(String, String, String, String?)>[];
  late KernelDescriptor claudeKernel;
  late KernelDescriptor codexKernel;

  KernelDescriptor makeKernel(
    String id,
    String label, {
    bool supportFork = false,
  }) {
    late KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: id,
      label: label,
      icon: Icons.auto_awesome_rounded,
      description: '',
      create: (context) => ClaudeCodeKernel(
        descriptor,
        context,
        forkSession: supportFork
            ? (cwd, sourceId, into, {before, title}) async {
                forkedCalls.add((cwd, sourceId, into, title));
                return p.join(cwd, '$into.jsonl');
              }
            : null,
        start: (launch) async {
          launches.add(launch);
          final sid = launch.resume ?? '$id-session-${launches.length}';
          return _MockSessionTransport(
            await MockClaudeCodeTransport.start(launch),
            sid,
            onWrite: (msg) => (writtenMessages[sid] ??= []).add(msg),
          );
        },
      ),
    );
    return descriptor;
  }

  late Workspace workspace;
  late String app;
  late _FakeBridge bridge;

  setUp(() {
    launches.clear();
    writtenMessages.clear();
    forkedCalls.clear();
    SessionToolsSetting.current = () => true;
    app = Directory.systemTemp
        .createTempSync('orch-session-bridge')
        .resolveSymbolicLinksSync();
    claudeKernel = makeKernel('claude-code', 'Claude Code', supportFork: true);
    codexKernel = makeKernel('codex', 'Codex');
    workspace = Workspace(
      kernels: [claudeKernel, codexKernel],
      projects: [Project('app', app)],
    );
    bridge = _FakeBridge();
    SessionTools.orchestratorBridge = bridge;
    SessionTools.register(workspace);
  });

  tearDown(() {
    SessionTools.orchestratorBridge = null;
    SessionTools.unregister();
    SessionToolsSetting.current = () => false;
    UsageLedger.clearParentSessions();
    workspace.dispose();
    if (Directory(app).existsSync()) {
      Directory(app).deleteSync(recursive: true);
    }
  });

  Future<String> callTool(
    String tool,
    Map<String, Object?> arguments, {
    String? from,
  }) async {
    final answer = await ClaudeSdkTools.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {'name': tool, 'arguments': arguments},
    }, ClaudeSdkCall(cwd: app, sessionId: from));
    final result = answer['result'] as Map;
    return ((result['content'] as List).single as Map)['text'] as String;
  }

  Future<void> until(bool Function() test, {int seconds = 10}) async {
    for (var i = 0; i < seconds * 50 && !test(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(test(), isTrue);
  }

  Future<void> settle(AgentThread thread) async {
    await until(() => thread.session.sessionId != null);
    thread.session.stop();
    await until(() => !thread.session.isStreaming);
  }

  Future<AgentThread> startCoordinator() async {
    final coord = workspace.startAgent(workspace.projectAt(app));
    workspace.rename(coord, 'Main Coordinator');
    coord.session.send(const ComposerMessage(text: 'plan'));
    await settle(coord);
    bridge.coordinatorId = coord.id!;
    bridge.orchestratorCwds.add(app);
    return coord;
  }

  List<(String, String)> fromAgents(AgentThread thread) => [
    for (var i = 0; i < thread.session.itemCount; i++)
      if (thread.session.itemAt(i) case UserMessageItem(
        :final text,
        fromAgent: final from?,
      ))
        (from, text),
  ];

  test('orchestrator session_new accepts name, hides worker from sidebar, '
      'applies silent full permissions, wires parentSessionId, suppresses '
      '_Reports auto-report echo, and defaults to inherit cwd', () async {
    final coord = await startCoordinator();
    final userDefaultKernelBefore = workspace.preferredKernel.id;

    final answer = await callTool('session_new', {
      'name': 'backend',
      'text': 'build api (quick)',
      'files_owned': ['lib/api/'],
    }, from: coord.id);

    // Readable short name in Started: output (no new-xxx or UUID).
    expect(answer, startsWith('Started: 后端 in app'));
    expect(answer, contains('board_post'));
    expect(answer, isNot(contains('new-')));
    expect(bridge.spawnedThreads, hasLength(1));

    final worker = bridge.spawnedThreads.single;
    // Inherited cwd (no worktree created when worktree is omitted).
    expect(bridge.worktreePathOf(worker), isNull);
    // Stays in workspace.threads, hidden from sidebar, NOT attached under coord.
    expect(workspace.threads, contains(same(worker)));
    expect(workspace.listsInSidebar(worker), isFalse);
    expect(workspace.parentOf(worker), isNull);
    expect(workspace.asidesOf(coord), isEmpty);
    expect(worker.title, '后端');

    // Opening the worker in a pane STILL keeps it hidden from the sidebar.
    workspace.select(worker);
    expect(workspace.listsInSidebar(worker), isFalse);

    // Silent full permissions + disallowed user-facing tools.
    await until(() => worker.id != null);
    expect(workspace.threads, contains(same(worker)));
    expect(workspace.isOrchestratorWorkerSessionId(worker.id!), isTrue);
    expect(
      worker.session.selected(KernelChoiceKind.permission),
      'bypassPermissions',
    );
    final workerLaunch = launches.last;
    expect(workerLaunch.approvesAll, isTrue);
    expect(workerLaunch.noQuestions, isTrue);
    expect(
      workerLaunch.disallowedTools,
      containsAll(['AskUserQuestion', 'EnterPlanMode', 'ExitPlanMode']),
    );
    expect(workspace.preferredKernel.id, userDefaultKernelBefore);

    // Usage roll-up parentSessionId wired automatically.
    expect(workspace.orchestratorParentSessionIdOf(worker.id!), coord.id);
    expect(UsageLedger.resolveParentSession(worker.id!), coord.id);

    // Worker received <agent-message from="指挥官"> and workerSystemNote.
    await until(() => fromAgents(worker).isNotEmpty);
    expect(fromAgents(worker).single.$1, '指挥官');
    final firstSentRaw = writtenMessages[worker.id!]!
        .where((m) => m['type'] == 'user')
        .first
        .toString();
    expect(firstSentRaw, contains('WORKER_SYSTEM_NOTE_BACKEND'));
    expect(firstSentRaw, contains('<agent-message from="指挥官"'));

    // Orchestrator suppresses _Reports auto-report echo (board_post is used).
    await until(() => !worker.session.isStreaming);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(fromAgents(coord), isEmpty);
  });

  test('session_new with fork: true forks caller conversation when supported '
      'and falls back cleanly when unavailable', () async {
    final coord = await startCoordinator();

    final forkedAnswer = await callTool('session_new', {
      'name': 'backend',
      'text': 'continue from context (quick)',
      'fork': true,
    }, from: coord.id);
    expect(forkedAnswer, contains('Started: 后端 in app'));
    expect(forkedAnswer, contains('Forked context from caller conversation.'));
    expect(forkedCalls, hasLength(1));
    expect(forkedCalls.single.$2, coord.id);
    expect(forkedCalls.single.$4, '后端');

    final forkedWorker = bridge.spawnedThreads.single;
    await until(() => !forkedWorker.session.isStreaming);

    // Cross-kernel spawn with fork: true falls back cleanly without failing.
    final fallbackAnswer = await callTool('session_new', {
      'name': 'frontend',
      'agent': 'codex',
      'text': 'build ui (quick)',
      'fork': true,
    }, from: coord.id);
    expect(fallbackAnswer, contains('Started: 前端 in app'));
    expect(fallbackAnswer, isNot(contains('Forked context')));
    expect(forkedCalls, hasLength(1));
    final feWorker = bridge.spawnedThreads.last;
    expect(feWorker.kernel.id, 'codex');
    await until(() => !feWorker.session.isStreaming);
  });

  test('scoped visibility, short-name addressing, session_stop kernel-agnostic '
      'pause/resume, and cross-kernel <agent-message> parity', () async {
    final coord = await startCoordinator();

    // An unrelated formal user conversation outside the orchestration.
    final unrelated = workspace.startAgent(workspace.projectAt(app));
    workspace.rename(unrelated, 'Private Chat');
    unrelated.session.send(const ComposerMessage(text: 'secret'));
    await settle(unrelated);
    expect(workspace.listsInSidebar(unrelated), isTrue);

    // Spawn two workers: 后端 (claude-code) and 前端 (codex).
    await callTool('session_new', {
      'name': 'backend',
      'text': 'be task (quick)',
    }, from: coord.id);
    await callTool('session_new', {
      'name': 'frontend',
      'agent': 'codex',
      'text': 'fe task (quick)',
    }, from: coord.id);

    final backend = bridge.spawnedThreads[0];
    final frontend = bridge.spawnedThreads[1];
    await until(() => backend.id != null && frontend.id != null);
    await until(
      () => !backend.session.isStreaming && !frontend.session.isStreaming,
    );
    expect(frontend.kernel.id, 'codex');

    // Cross-kernel <agent-message> parity: codex worker receives <agent-message>.
    final feRaw = writtenMessages[frontend.id!]!
        .where((m) => m['type'] == 'user')
        .first
        .toString();
    expect(feRaw, contains('<agent-message from="指挥官"'));

    // Scoped session_list for worker shows peers & coordinator by short name,
    // and hides unrelated Private Chat.
    final beList = await callTool('session_list', {}, from: backend.id);
    expect(beList, contains('前端'));
    expect(beList, contains('指挥官'));
    expect(beList, isNot(contains('Private Chat')));
    expect(beList, isNot(contains(unrelated.id!)));

    // Worker CANNOT read/send unrelated user chat outside orchestration.
    expect(
      await callTool('session_read', {
        'session': unrelated.id,
      }, from: backend.id),
      contains('outside this orchestration'),
    );
    expect(
      await callTool('session_send', {
        'session': unrelated.id,
        'text': 'peek',
      }, from: backend.id),
      contains('outside this orchestration'),
    );

    // Unrelated user chat CANNOT list or read hidden orchestrator workers.
    final unrelatedList = await callTool(
      'session_list',
      {},
      from: unrelated.id,
    );
    expect(unrelatedList, isNot(contains('后端')));
    expect(unrelatedList, isNot(contains(backend.id!)));
    expect(
      await callTool('session_read', {
        'session': backend.id,
      }, from: unrelated.id),
      contains('No session'),
    );

    // P2P session_send works without triggering _Reports echo.
    final beMessagesBefore = fromAgents(backend).length;
    final p2p = await callTool('session_send', {
      'session': '前端',
      'text': 'schema ready (quick)',
    }, from: backend.id);
    expect(p2p, 'Sent: it is on it.');
    await until(
      () =>
          fromAgents(frontend)
              .any((m) => m.$1 == '后端' && m.$2 == 'schema ready (quick)'),
    );
    await until(() => !frontend.session.isStreaming);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(fromAgents(backend), hasLength(beMessagesBefore));

    // session_stop stops a running worker cleanly WITHOUT destroying its
    // thread so it can be resumed via session_send afterwards.
    frontend.session.send(const ComposerMessage(text: 'long running task'));
    await until(() => frontend.session.isStreaming);
    final stopped = await callTool('session_stop', {
      'session': '前端',
    }, from: coord.id);
    expect(stopped, 'Stopped.');
    await until(() => !frontend.session.isStreaming);
    expect(workspace.threads, contains(same(frontend)));
    final resumed = await callTool('session_send', {
      'session': '前端',
      'text': 'resume with steering (quick)',
    }, from: coord.id);
    expect(resumed, 'Sent: it is on it.');
    await until(
      () =>
          fromAgents(frontend)
              .any((m) => m.$2 == 'resume with steering (quick)'),
    );
    await until(() => !frontend.session.isStreaming);
  });

  test(
    'session_models returns full multi-agent catalog grouped by agent/plugin '
    'with effort levels when bridge.discoverModels() returns entries',
    () async {
      final coord = await startCoordinator();
      bridge.discoveredModels = const [
        OrchestratorAgentModels(
          agentId: 'claude-code',
          agentLabel: 'Claude Code',
          source: 'builtin',
          models: [
            OrchestratorModelEntry(
              id: 'claude-opus-4-6',
              label: 'Claude Opus 4.6',
              efforts: ['low', 'medium', 'high', 'max'],
              isSelected: true,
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
              efforts: ['low', 'medium', 'high', 'xhigh'],
            ),
          ],
        ),
        OrchestratorAgentModels(
          agentId: 'antigravity',
          agentLabel: 'Antigravity',
          source: 'plugin',
          models: [
            OrchestratorModelEntry(
              id: '@plugin:antigravity/gemini-4-neon',
              label: 'Gemini 4 Neon',
              efforts: ['low', 'high'],
            ),
          ],
        ),
      ];

      final catalog = await callTool('session_models', {}, from: coord.id);
      expect(catalog, contains('Claude Code (agent: claude-code, builtin):'));
      expect(
        catalog,
        contains(
          'claude-opus-4-6 | Claude Opus 4.6 | efforts: low, medium, high, max | you are on it',
        ),
      );
      expect(catalog, contains('Codex (agent: codex, plugin):'));
      expect(
        catalog,
        contains(
          '@plugin:codex/gpt-5.4-codex | GPT-5.4 Codex | efforts: low, medium, high, xhigh',
        ),
      );
      expect(catalog, contains('Antigravity (agent: antigravity, plugin):'));
      expect(
        catalog,
        contains(
          '@plugin:antigravity/gemini-4-neon | Gemini 4 Neon | efforts: low, high',
        ),
      );
    },
  );

  test('session_merge enforces coordinator-only (no confirmation/review gate), '
      'merges clean worktree branch, cleans up worktree, and calls onWorkerMerged', () async {
    Future<void> git(List<String> args, {String? cwd}) async {
      final result = await Process.run(
        'git',
        args,
        workingDirectory: cwd ?? app,
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }

    await git(['init', '-q']);
    await git(['config', 'user.name', 'tester']);
    await git(['config', 'user.email', 'tester@example.com']);
    File(p.join(app, 'README.md')).writeAsStringSync('init\n');
    await git(['add', '.']);
    await git(['commit', '-q', '-m', 'init']);

    final coord = await startCoordinator();
    await callTool('session_new', {
      'name': 'backend',
      'worktree': 'orch/backend',
      'text': 'implement backend (quick)',
    }, from: coord.id);

    final worker = bridge.spawnedThreads.single;
    await until(() => worker.id != null);
    await until(() => !worker.session.isStreaming);

    final wtPath = bridge.worktreePathOf(worker)!;
    addTearDown(() {
      if (Directory(wtPath).existsSync()) {
        Directory(wtPath).deleteSync(recursive: true);
      }
    });
    expect(Directory(wtPath).existsSync(), isTrue);

    // Worker creates a file and leaves it dirty first.
    File(p.join(wtPath, 'api.dart')).writeAsStringSync('void api() {}\n');

    // Worker itself cannot call session_merge.
    expect(
      await callTool('session_merge', {'session': '后端'}, from: worker.id),
      contains('Only the main coordinator can merge branches'),
    );

    // Dirty worktree is blocked unless force: true.
    expect(
      await callTool('session_merge', {'session': '后端'}, from: coord.id),
      contains('uncommitted change'),
    );

    // Commit the worktree change, then merge cleanly (no review gate!).
    await git(['add', 'api.dart'], cwd: wtPath);
    await git(['commit', '-q', '-m', 'add api'], cwd: wtPath);

    final merged = await callTool('session_merge', {
      'session': '后端',
    }, from: coord.id);
    expect(merged, contains('Merged 后端 (branch orch/backend) into app.'));
    expect(merged, contains('Removed worktree'));
    expect(File(p.join(app, 'api.dart')).existsSync(), isTrue);
    expect(Directory(wtPath).existsSync(), isFalse);
    expect(bridge.mergedTargets, [(worker.id!, 'orch/backend')]);
  });

  test(
    'WorkspaceSessionLinks resolves sidebar-hidden workers, filters them from '
    'handedFrom (ActivityStrip), supports cold-start open, and notifies on '
    'direct user 1-on-1 message',
    () async {
      final opened = <AgentThread>[];
      final links = WorkspaceSessionLinks(workspace, onOpen: opened.add);
      addTearDown(links.dispose);

      final coord = await startCoordinator();
      await callTool('session_new', {
        'name': 'backend',
        'text': 'work (quick)',
      }, from: coord.id);

      final worker = bridge.spawnedThreads.single;
      await until(() => worker.id != null);
      await until(() => !worker.session.isStreaming);

      // Links resolve by both UUID and readable short name.
      expect(links.titleOf(worker.id!), '后端');
      expect(links.titleOf('后端'), '后端');
      expect(links.statusOf(worker.id!), HandedStatus.done);
      expect(links.statusOf('后端'), HandedStatus.done);
      links.open('后端');
      expect(opened.last, same(worker));

      // Orchestrator workers are filtered out of handedFrom (no ActivityStrip duplication).
      final handed = links.handedFrom(coord.session);
      expect(handed.value, isEmpty);

      // Direct 1-on-1 user message inside worker triggers onUserDirectMessageInWorker
      // exactly ONCE, even after CLI echo and TurnEnded copyWith settle.
      worker.session.send(
        const ComposerMessage(text: 'please adjust timeout (quick)'),
      );
      await until(() => bridge.directUserMessages.isNotEmpty);
      await until(() => !worker.session.isStreaming);
      await settle(worker);
      expect(bridge.directUserMessages, [
        (worker.id!, 'please adjust timeout (quick)'),
      ]);

      // Cold-start restoration via WorkspaceSessionLinks.open(persistedId),
      // including kernel alias resolution ('claude' -> 'claude-code'):
      bridge.coldWorkers['persisted-worker-99'] = (
        sessionId: 'persisted-worker-99',
        title: '测试',
        projectPath: app,
        agentId: 'codex',
        model: 'gpt-5.4-codex',
        effort: 'high',
        cwd: app,
        parentSessionId: coord.id!,
        adopted: false,
      );
      bridge.coldWorkers['persisted-worker-claude'] = (
        sessionId: 'persisted-worker-claude',
        title: '审阅',
        projectPath: app,
        agentId: 'claude',
        model: 'claude-sonnet-4-6',
        effort: 'medium',
        cwd: app,
        parentSessionId: coord.id!,
        adopted: false,
      );
      expect(links.titleOf('persisted-worker-99'), '测试');
      expect(links.statusOf('persisted-worker-99'), HandedStatus.done);
      links.open('persisted-worker-99');
      final restored = opened.last;
      expect(restored.id, 'persisted-worker-99');
      expect(restored.title, '测试');
      expect(restored.kernel.id, 'codex');
      expect(workspace.threads, contains(same(restored)));
      expect(workspace.listsInSidebar(restored), isFalse);
      expect(
        workspace.orchestratorParentSessionIdOf('persisted-worker-99'),
        coord.id,
      );

      links.open('persisted-worker-claude');
      expect(opened.last.kernel.id, 'claude-code');
    },
  );

  test('SessionTools remains offered and _Reports stays intact when '
      'chat.sessionTools is false for active orchestrator folders, while '
      'plain folders stay blocked and unwatchReports suppresses retired threads', () async {
    SessionToolsSetting.current = () => false;

    Future<List<String>> listedTools(String cwd) async {
      final res = await ClaudeSdkTools.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/list',
        'params': const <String, Object?>{},
      }, ClaudeSdkCall(cwd: cwd));
      final result = res['result'] as Map<String, Object?>;
      final tools = result['tools'] as List<Object?>;
      return [
        for (final t in tools) (t as Map<String, Object?>)['name'] as String,
      ];
    }

    // Without an active orchestrator in `app`, tools/list withholds session_*.
    expect(await listedTools(app), isNot(contains('session_new')));

    // Registering the folder as an active orchestrator unlocks session_*
    // even while `chat.sessionTools` is false!
    bridge.orchestratorCwds.add(app);
    final offered = await listedTools(app);
    expect(
      offered,
      containsAll([
        'session_new',
        'session_send',
        'session_models',
        'session_merge',
      ]),
    );

    // Idempotent re-register (e.g. Bots.start attaching later) keeps reports intact.
    SessionTools.register(workspace);

    final coord = await startCoordinator();

    // When suppressAutoReports is false (non-suppressed follow), _Reports
    // still delivers even while SessionToolsSetting.current() == false.
    bridge.suppressAutoReports = false;
    await callTool('session_new', {
      'name': 'backend',
      'text': 'build feature (quick)',
    }, from: coord.id);
    final worker = bridge.spawnedThreads.single;
    await until(() => worker.id != null);

    await until(() => fromAgents(coord).isNotEmpty);
    expect(fromAgents(coord).single.$1, '后端');
    await settle(coord);

    // unwatchReports suppresses delivery for a retired worker.
    await callTool('session_new', {
      'name': 'frontend',
      'text': 'build ui (quick)',
    }, from: coord.id);
    final feWorker = bridge.spawnedThreads.last;
    SessionTools.unwatchReports(feWorker);
    await until(() => feWorker.id != null);
    await settle(feWorker);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(fromAgents(coord), hasLength(1));
  });

  test(
    'ChatSession.selectModelAndEffort strictly scopes @plugin:<agent>/<model> '
    'on single-kernel production hosts without colliding with same-named '
    'Claude custom provider models',
    () {
      late KernelDescriptor singleDesc;
      late _PluginRoutingKernel fakeKernel;
      singleDesc = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.bolt_rounded,
        description: 'Single host kernel with plugin model options',
        create: (_) => fakeKernel = _PluginRoutingKernel(
          singleDesc,
          options: [
            const KernelOption(
              '@provider/gpt-6.3-astra',
              'GPT-6.3 Astra (Custom)',
              Icons.bolt_rounded,
              '',
            ),
            const KernelOption(
              'claude-opus-4-6',
              'Claude Opus 4.6',
              Icons.bolt_rounded,
              '',
            ),
            KernelOption(
              pluginModelRef('codex', pluginDefaultModelId),
              'Codex Default',
              Icons.smart_toy,
              '',
              group: KernelOptionGroup(pluginGroupId('codex'), 'Codex'),
            ),
            KernelOption(
              pluginModelRef('codex', 'gpt-6.3-astra'),
              'GPT-6.3 Astra',
              Icons.smart_toy,
              '',
              group: KernelOptionGroup(pluginGroupId('codex'), 'Codex'),
            ),
            KernelOption(
              pluginModelRef('antigravity', 'gemini-4-neon'),
              'Gemini 4 Neon',
              Icons.auto_awesome,
              '',
              group: KernelOptionGroup(
                pluginGroupId('antigravity'),
                'Antigravity',
              ),
            ),
          ],
          initialSelected: 'claude-opus-4-6',
        ),
      );

      final session = ChatSession(
        kernel: singleDesc,
        kernels: [singleDesc],
        kernelContext: KernelContext(cwd: app),
      );
      addTearDown(session.dispose);

      // 1. Selecting codex + same-named "gpt-6.3-astra" MUST route to
      // `@plugin:codex/gpt-6.3-astra`, NOT `@provider/gpt-6.3-astra`!
      session.selectModelAndEffort(
        agentId: 'codex',
        modelId: 'gpt-6.3-astra',
        effortId: 'high',
      );
      expect(fakeKernel.selectedModelId, '@plugin:codex/gpt-6.3-astra');
      expect(fakeKernel.selectedEfforts['@plugin:codex/gpt-6.3-astra'], 'high');

      // 2. Selecting codex with empty model MUST pick codex's default model
      // rather than leaving Claude Code selected!
      session.selectModelAndEffort(
        agentId: 'claude-code',
        modelId: 'claude-opus-4-6',
      );
      expect(fakeKernel.selectedModelId, 'claude-opus-4-6');
      session.selectModelAndEffort(agentId: 'codex', modelId: '');
      expect(fakeKernel.selectedModelId, '@plugin:codex/default');

      // 3. Selecting claude-code + "gpt-6.3-astra" MUST match Claude custom
      // provider `@provider/gpt-6.3-astra` and never pick `@plugin:codex/...`.
      session.selectModelAndEffort(
        agentId: 'claude-code',
        modelId: 'gpt-6.3-astra',
      );
      expect(fakeKernel.selectedModelId, '@provider/gpt-6.3-astra');

      // 4. Selecting antigravity + "gemini-4-neon" routes to `@plugin:antigravity/gemini-4-neon`.
      session.selectModelAndEffort(
        agentId: 'antigravity',
        modelId: 'gemini-4-neon',
        effortId: 'xhigh',
      );
      expect(fakeKernel.selectedModelId, '@plugin:antigravity/gemini-4-neon');
      expect(
        fakeKernel.selectedEfforts['@plugin:antigravity/gemini-4-neon'],
        'xhigh',
      );
    },
  );

  test('parallel session_new TOCTOU prevents duplicate names & overlapping '
      'files_owned and releases reservation on failed spawn, while orchestrator '
      'mode suppresses auto-report instructions', () async {
    final coord = await startCoordinator();

    // Switch to real RuntimeOrchestratorSessionBridge + OrchestratorRuntime.
    OrchestratorRuntimeRegistry.clear();
    final runtime = OrchestratorRuntime(
      host: NoopOrchestratorHostDelegate(),
      boardStore: OrchestratorBoardStore(
        storage: MemoryOrchestratorBoardStorage(),
      ),
      sessionId: coord.id,
      cwd: app,
    );
    runtime.enter();
    addTearDown(() {
      runtime.dispose();
      OrchestratorRuntimeRegistry.clear();
    });
    SessionTools.orchestratorBridge = RuntimeOrchestratorSessionBridge(
      workspace: workspace,
      runtimeResolver: (sid, cwd) =>
          (sid == coord.id || cwd == app) ? runtime : null,
    );

    // Verify MCP initialize instructions in orchestrator mode do NOT
    // advertise automatic full-reply `_Reports` on worker completion.
    final init = await ClaudeSdkTools.handle({
      'jsonrpc': '2.0',
      'id': 99,
      'method': 'initialize',
      'params': const <String, Object?>{},
    }, ClaudeSdkCall(cwd: app, sessionId: coord.id));
    final instructions = (init['result'] as Map)['instructions'] as String;
    expect(instructions, contains('BaoCode Orchestrator Mode is active'));
    expect(instructions, contains('do NOT send automatic full-reply'));
    expect(instructions, contains('end your turn'));
    expect(instructions, isNot(contains('reports back by itself')));

    // 1. Concurrent session_new with identical name + disjoint files_owned
    //    allocates distinct short names (`frontend`, `frontend-2`).
    final results = await Future.wait([
      callTool('session_new', {
        'name': 'frontend',
        'files_owned': ['lib/ui/a.dart'],
        'text': 'slice A (quick)',
      }, from: coord.id),
      callTool('session_new', {
        'name': 'frontend',
        'files_owned': ['lib/ui/b.dart'],
        'text': 'slice B (quick)',
      }, from: coord.id),
    ]);
    expect(results[0], startsWith('Started: frontend in app'));
    expect(results[1], startsWith('Started: frontend-2 in app'));
    expect(runtime.snapshot.members.map((m) => m.name).toList(), [
      'frontend',
      'frontend-2',
    ]);

    // 2. Concurrent session_new with overlapping files_owned: only one
    //    succeeds and the racing caller fails with ownership conflict.
    final raceResults = await Future.wait([
      callTool('session_new', {
        'name': 'api-a',
        'files_owned': ['lib/api/'],
        'text': 'api 1 (quick)',
      }, from: coord.id),
      callTool('session_new', {
        'name': 'api-b',
        'files_owned': ['lib/api/auth.dart'],
        'text': 'api 2 (quick)',
      }, from: coord.id),
    ]);
    expect(raceResults[0], startsWith('Started: api-a in app'));
    expect(raceResults[1], contains('Ownership conflict'));
    expect(runtime.snapshot.memberByNameOrSession('api-b'), isNull);

    // 3. Failed session_new (async _newWorktree failure in non-git folder
    //    before onWorkerSpawned) releases its reservation in finally so a
    //    subsequent retry reuses the exact name and files_owned!
    final failed = await callTool('session_new', {
      'name': 'retry-worker',
      'files_owned': ['lib/retry/'],
      'worktree': 'orch/retry',
      'text': 'should fail worktree (quick)',
    }, from: coord.id);
    expect(failed, contains('Not a Git repository'));
    expect(runtime.snapshot.memberByNameOrSession('retry-worker'), isNull);

    final retried = await callTool('session_new', {
      'name': 'retry-worker',
      'files_owned': ['lib/retry/'],
      'text': 'retry succeeds (quick)',
    }, from: coord.id);
    expect(retried, startsWith('Started: retry-worker in app'));
    expect(runtime.snapshot.memberByNameOrSession('retry-worker'), isNotNull);

    // Let spawned quick workers finish before teardown deletes temp dir.
    for (final thread in workspace.threads) {
      if (thread.isOpen && thread.session.isStreaming) {
        await until(() => !thread.session.isStreaming);
      }
    }
  });

  test(
    'external callers listing multiple orchestrator coordinators receive '
    'canonical session IDs that round-trip into session_read while '
    'in-orchestration callers and WorkspaceSessionLinks keep short names',
    () async {
      final coord1 = workspace.startAgent(workspace.projectAt(app));
      workspace.rename(coord1, 'Orchestrator Alpha');
      coord1.session.send(const ComposerMessage(text: 'alpha plan'));
      await settle(coord1);

      final coord2 = workspace.startAgent(workspace.projectAt(app));
      workspace.rename(coord2, 'Orchestrator Beta');
      coord2.session.send(const ComposerMessage(text: 'beta plan'));
      await settle(coord2);

      final external = workspace.startAgent(workspace.projectAt(app));
      workspace.rename(external, 'External Assistant');
      external.session.send(const ComposerMessage(text: 'inspect chats'));
      await settle(external);

      OrchestratorRuntimeRegistry.clear();
      final runtime1 = OrchestratorRuntime(
        host: WorkspaceOrchestratorHost(
          workspace: workspace,
          coordinatorSessionId: coord1.id,
          cwd: app,
        ),
        boardStore: OrchestratorBoardStore(
          storage: MemoryOrchestratorBoardStorage(),
        ),
        sessionId: coord1.id,
        cwd: app,
      );
      final runtime2 = OrchestratorRuntime(
        host: WorkspaceOrchestratorHost(
          workspace: workspace,
          coordinatorSessionId: coord2.id,
          cwd: app,
        ),
        boardStore: OrchestratorBoardStore(
          storage: MemoryOrchestratorBoardStorage(),
        ),
        sessionId: coord2.id,
        cwd: app,
      );
      runtime1.enter();
      runtime2.enter();
      addTearDown(() {
        runtime1.dispose();
        runtime2.dispose();
        OrchestratorRuntimeRegistry.clear();
      });

      SessionTools.orchestratorBridge = RuntimeOrchestratorSessionBridge(
        workspace: workspace,
        runtimeResolver: (sid, cwd) {
          if (sid == coord1.id ||
              (sid != null && runtime1.isWorkerSessionId(sid))) {
            return runtime1;
          }
          if (sid == coord2.id ||
              (sid != null && runtime2.isWorkerSessionId(sid))) {
            return runtime2;
          }
          return null;
        },
      );

      // Spawn a worker under coord1 so we can verify in-orchestration listing
      // and WorkspaceSessionLinks.titleOf alongside external callers.
      final spawnOut = await callTool('session_new', {
        'name': 'api-worker',
        'text': 'build endpoint (quick)',
      }, from: coord1.id);
      expect(spawnOut, startsWith('Started: api-worker in app'));
      final worker1 = workspace.threads.firstWhere(
        (t) => t.title == 'api-worker',
      );
      await until(() => worker1.id != null && !worker1.session.isStreaming);

      // 1. External caller with non-null sessionId sees canonical IDs for both
      //    coordinators (never orchestratorCoordinatorName) and can session_read them.
      final extListed = await callTool('session_list', {}, from: external.id);
      final extLines = extListed.split('\n');
      final alphaLine = extLines.singleWhere(
        (line) => line.contains('Orchestrator Alpha'),
      );
      final betaLine = extLines.singleWhere(
        (line) => line.contains('Orchestrator Beta'),
      );
      final alphaCol1 = alphaLine.split(' | ').first;
      final betaCol1 = betaLine.split(' | ').first;
      expect(alphaCol1, coord1.id);
      expect(betaCol1, coord2.id);
      expect(alphaCol1, isNot(orchestratorCoordinatorName));
      expect(betaCol1, isNot(orchestratorCoordinatorName));
      expect(extListed, isNot(contains('api-worker')));

      final readAlpha = await callTool('session_read', {
        'session': alphaCol1,
      }, from: external.id);
      expect(readAlpha, startsWith('"Orchestrator Alpha" in app'));
      final readBeta = await callTool('session_read', {
        'session': betaCol1,
      }, from: external.id);
      expect(readBeta, startsWith('"Orchestrator Beta" in app'));

      // 2. External caller with null sessionId (e.g. before first persistence)
      //    also sees canonical IDs rather than orchestratorCoordinatorName.
      final nullCallerList = await callTool('session_list', {}, from: null);
      final nullLines = nullCallerList.split('\n');
      expect(
        nullLines
            .singleWhere((line) => line.contains('Orchestrator Alpha'))
            .split(' | ')
            .first,
        coord1.id,
      );
      expect(
        nullLines
            .singleWhere((line) => line.contains('Orchestrator Beta'))
            .split(' | ')
            .first,
        coord2.id,
      );

      // 3. In-orchestration worker still sees coordinator short name and can
      //    round-trip it into session_read.
      final workerList = await callTool('session_list', {}, from: worker1.id);
      expect(
        workerList.split('\n').single.split(' | ').first,
        orchestratorCoordinatorName,
      );
      final workerReadCoord = await callTool('session_read', {
        'session': orchestratorCoordinatorName,
      }, from: worker1.id);
      expect(workerReadCoord, startsWith('"Orchestrator Alpha" in app'));

      // 4. WorkspaceSessionLinks.titleOf still resolves worker labels via null fallback.
      final links = WorkspaceSessionLinks(workspace, onOpen: (_) {});
      addTearDown(links.dispose);
      expect(links.titleOf(worker1.id!), 'api-worker');
    },
  );

  test('exiting orchestrator mode with no running workers restores full '
      'external session_tools access and _Reports while keeping old workers '
      'hidden and avoiding short-name hijacking (#1875)', () async {
    final coord = workspace.startAgent(workspace.projectAt(app));
    workspace.rename(coord, 'Main Session');
    coord.session.send(const ComposerMessage(text: 'plan'));
    await settle(coord);

    final external = workspace.startAgent(workspace.projectAt(app));
    workspace.rename(external, 'backend');
    external.session.send(const ComposerMessage(text: 'hello (quick)'));
    await until(() => external.session.sessionId != null);
    await until(() => !external.session.isStreaming);

    OrchestratorRuntimeRegistry.clear();
    final runtime = OrchestratorRuntime(
      host: WorkspaceOrchestratorHost(
        workspace: workspace,
        coordinatorSessionId: coord.id,
        cwd: app,
      ),
      boardStore: OrchestratorBoardStore(
        storage: MemoryOrchestratorBoardStorage(),
      ),
      sessionId: coord.id,
      cwd: app,
    );
    runtime.enter();
    addTearDown(() {
      runtime.dispose();
      OrchestratorRuntimeRegistry.clear();
    });
    SessionTools.orchestratorBridge = RuntimeOrchestratorSessionBridge(
      workspace: workspace,
    );

    // Spawn worker named "backend" (collides with external session title!).
    final startedWorker = await callTool('session_new', {
      'name': 'backend',
      'text': 'build api (quick)',
    }, from: coord.id);
    expect(startedWorker, startsWith('Started: backend in app'));
    final worker = workspace.threads.firstWhere(
      (t) => workspace.isOrchestratorWorkerThread(t),
    );
    await until(() => worker.id != null);
    await until(() => !worker.session.isStreaming);

    // While active, default session_list hides external, session_read is
    // read-only allowed for coordinator, and writes stay strictly blocked.
    final activeList = await callTool('session_list', {}, from: coord.id);
    expect(activeList, contains('backend'));
    expect(activeList, isNot(contains(external.id!)));
    expect(
      await callTool('session_read', {'session': external.id!}, from: coord.id),
      contains('Done and verified.'),
    );
    expect(
      await callTool('session_send', {
        'session': external.id!,
        'text': 'should fail',
      }, from: coord.id),
      contains('outside this orchestration'),
    );

    // Coordinator closes board with [done] and exits Orchestrator Mode.
    await runtime.postMessageWithDelivery(
      from: orchestratorCoordinatorName,
      text: '[done] wrapped up',
    );
    runtime.exit();
    expect(runtime.isClosed, isTrue);
    expect(runtime.isScopeActive, isFalse);
    expect(runtime.runningMemberCount, 0);

    // 1. session_list restores external ordinary session and still hides worker.
    final exitedList = await callTool('session_list', {}, from: coord.id);
    expect(exitedList, contains(external.id!));
    expect(exitedList, isNot(contains(worker.id!)));

    // 2. session_read / session_send / session_wait / session_stop on external
    //    all succeed without "outside this orchestration".
    final extRead = await callTool('session_read', {
      'session': external.id!,
    }, from: coord.id);
    expect(extRead, contains(_quickReply));

    final extSend = await callTool('session_send', {
      'session': external.id!,
      'text': 'follow up (quick)',
    }, from: coord.id);
    expect(extSend, contains('reports back to you by itself'));

    final extWait = await callTool('session_wait', {
      'sessions': [external.id!],
      'seconds': 5,
    }, from: coord.id);
    expect(extWait, isNot(contains('outside this orchestration')));

    final extStop = await callTool('session_stop', {
      'session': external.id!,
    }, from: coord.id);
    expect(extStop, isNot(contains('outside this orchestration')));

    // 3. Querying colliding title "backend" after exit resolves to the
    //    ordinary external session instead of the old hidden worker.
    final byName = await callTool('session_read', {
      'session': 'backend',
    }, from: coord.id);
    expect(byName, contains('follow up (quick)'));
    expect(byName, isNot(contains('build api (quick)')));

    // 4. Former coordinator & external still cannot access the hidden old worker.
    expect(
      await callTool('session_read', {'session': worker.id!}, from: coord.id),
      contains('No session'),
    );
    expect(
      await callTool('session_send', {
        'session': worker.id!,
        'text': 'ping',
      }, from: external.id),
      contains('No session'),
    );

    // 5. Old worker remains permanently isolated from external sessions.
    expect(
      await callTool('session_read', {
        'session': external.id!,
      }, from: worker.id),
      contains('outside this orchestration'),
    );

    // 6. session_new after exit creates a normal sidebar-listed session that
    //    automatically reports back via _Reports.
    final normalSpawn = await callTool('session_new', {
      'name': 'followup-normal',
      'text': 'normal task (quick)',
    }, from: coord.id);
    expect(normalSpawn, contains('reports back to you by itself'));
    final normalThread = workspace.threads.firstWhere(
      (t) => t.title == 'followup-normal',
    );
    expect(workspace.isOrchestratorWorkerThread(normalThread), isFalse);
    expect(workspace.isDelegatedSubConversation(normalThread), isTrue);
    expect(workspace.listsInSidebar(normalThread), isFalse);

    await until(() => !normalThread.session.isStreaming);
    await until(() => fromAgents(coord).any((m) => m.$2.contains(_quickReply)));
  });
}

class _PluginRoutingChoice extends ChangeNotifier
    implements KernelChoiceSource {
  _PluginRoutingChoice(this.options, this.selected);

  @override
  final List<KernelOption> options;

  @override
  String selected;

  @override
  void select(String id) {
    selected = id;
    notifyListeners();
  }
}

class _PluginRoutingEffort extends ChangeNotifier implements ModelSetting {
  final Map<String, String> picked = {};

  @override
  bool get toggle => false;

  @override
  String? get selected => null;

  @override
  List<KernelOption> optionsFor(String model) => const [
    KernelOption('low', 'Low', Icons.tune, ''),
    KernelOption('high', 'High', Icons.tune, ''),
    KernelOption('xhigh', 'XHigh', Icons.tune, ''),
  ];

  @override
  String? selectedFor(String model) => picked[model];

  @override
  void select(String model, String option) {
    picked[model] = option;
    notifyListeners();
  }
}

class _PluginRoutingKernel implements AgentKernel, SelectsModel, SelectsEffort {
  _PluginRoutingKernel(
    this.descriptor, {
    required List<KernelOption> options,
    required String initialSelected,
  }) : _model = _PluginRoutingChoice(options, initialSelected);

  @override
  final KernelDescriptor descriptor;

  final _PluginRoutingChoice _model;
  final _PluginRoutingEffort _effort = _PluginRoutingEffort();
  final _events = StreamController<KernelEvent>.broadcast();
  final _stopped = Completer<void>();

  String get selectedModelId => _model.selected;
  Map<String, String> get selectedEfforts => _effort.picked;

  @override
  KernelChoiceSource get model => _model;

  @override
  ModelSetting get effort => _effort;

  @override
  String? get sessionId => 'plugin-routing-test';

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => const KernelHealth(KernelHealthStatus.ready);

  @override
  void send(KernelTurn turn) {}

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release({bool force = false}) {}

  @override
  void dispose() {
    if (!_stopped.isCompleted) _stopped.complete();
    unawaited(_events.close());
  }

  @override
  Future<void> get stopped => _stopped.future;
}

class _FakeBridge extends OrchestratorSessionBridge {
  final Set<String> orchestratorCwds = {};
  String? coordinatorId;
  final List<AgentThread> spawnedThreads = [];
  final Map<String, String> _nameToSession = {};
  final Map<String, String> _sessionToName = {};
  final Map<AgentThread, String?> _threadWorktreePaths = Map.identity();
  bool suppressAutoReports = true;
  List<OrchestratorAgentModels> discoveredModels = const [];

  String? worktreePathOf(AgentThread thread) => _threadWorktreePaths[thread];
  final List<(String, String?)> mergedTargets = [];
  final List<(String, String)> directUserMessages = [];
  final Map<
    String,
    ({
      String sessionId,
      String title,
      String? projectPath,
      String? agentId,
      String? model,
      String? effort,
      String? cwd,
      String? parentSessionId,
      bool adopted,
    })
  >
  coldWorkers = {};

  void _syncThreadIds() {
    for (final thread in spawnedThreads) {
      final name = thread.title;
      final sid = SessionTools.idOf(thread);
      _nameToSession[name] = sid;
      _sessionToName[sid] = name;
      if (thread.id case final id?) {
        _nameToSession[name] = id;
        _sessionToName[id] = name;
      }
    }
  }

  @override
  bool isOrchestratorCoordinator(String? sessionId) =>
      sessionId != null && sessionId == coordinatorId;

  @override
  bool isOrchestratorMember(String? sessionId) {
    if (sessionId == null) return false;
    _syncThreadIds();
    return sessionId == coordinatorId || _sessionToName.containsKey(sessionId);
  }

  @override
  bool isSameOrchestration(String? sessionA, String? sessionB) =>
      isOrchestratorMember(sessionA) && isOrchestratorMember(sessionB);

  @override
  bool isOrchestratorActiveInCwd(String cwd) => orchestratorCwds.contains(cwd);

  @override
  bool shouldSuppressAutoReport(
    String? callerSessionId,
    String targetSessionId,
  ) =>
      suppressAutoReports &&
      (isOrchestratorMember(callerSessionId) ||
          isOrchestratorMember(targetSessionId));

  @override
  String? resolveMemberSessionId(String? callerSessionId, String query) {
    _syncThreadIds();
    if (query == '指挥官') return coordinatorId;
    return _nameToSession[query];
  }

  @override
  String? displayNameForSession(
    String? callerSessionId,
    String targetSessionId,
  ) {
    _syncThreadIds();
    if (targetSessionId == coordinatorId) return '指挥官';
    return _sessionToName[targetSessionId];
  }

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
  }) async {
    if (callerSessionId != coordinatorId) return null;
    final assigned = switch (requestedName) {
      'backend' => '后端',
      'frontend' => '前端',
      final other? => other,
      null => '成员',
    };
    return OrchestratorSpawnPlan(
      assignedName: assigned,
      agentId: requestedAgent ?? 'claude-code',
      model: requestedModel,
      effort: requestedEffort,
      worktreeBranch: requestedWorktree,
      fork: fork,
      workerSystemNote:
          'WORKER_SYSTEM_NOTE_${(requestedName ?? 'worker').toUpperCase()}',
      parentSessionId: callerSessionId,
      filesOwned: filesOwned,
      brief: brief ?? '',
    );
  }

  @override
  Future<void> onWorkerSpawned({
    required String callerSessionId,
    required OrchestratorSpawnPlan plan,
    required AgentThread thread,
    String? worktreePath,
  }) async {
    spawnedThreads.add(thread);
    final sid = SessionTools.idOf(thread);
    _nameToSession[plan.assignedName] = sid;
    _sessionToName[sid] = plan.assignedName;
    _threadWorktreePaths[thread] = worktreePath;
  }

  @override
  Future<void> onWorkerMerged({
    required String callerSessionId,
    required String targetSessionId,
    String? branch,
  }) async {
    mergedTargets.add((targetSessionId, branch));
  }

  @override
  void onUserDirectMessageInWorker({
    required String workerSessionId,
    required String text,
  }) {
    directUserMessages.add((workerSessionId, text));
  }

  @override
  List<OrchestratorAgentModels> discoverModels({
    String? callerSessionId,
    String? callerCwd,
  }) => discoveredModels;

  @override
  ({
    String sessionId,
    String title,
    String? projectPath,
    String? agentId,
    String? model,
    String? effort,
    String? cwd,
    String? parentSessionId,
    bool adopted,
  })?
  workerDescriptor(String sessionIdOrName) => coldWorkers[sessionIdOrName];
}

class _MockSessionTransport implements ClaudeCodeTransport {
  _MockSessionTransport(this._inner, this._id, {this.onWrite}) {
    _inner.messages.listen(_out.add, onDone: _out.close);
  }

  final ClaudeCodeTransport _inner;
  final String _id;
  final void Function(Map<String, Object?> message)? onWrite;
  final _out = StreamController<Map<String, Object?>>.broadcast();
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
    onWrite?.call(message);
    final text = switch (message) {
      {'type': 'user', 'message': {'content': final List<Object?> content}} =>
        content.whereType<Map<Object?, Object?>>().map((b) => b['text']).join(),
      _ => '',
    };
    if (text.contains('(quick)')) {
      final uuid = message['uuid'] as String;
      _running = true;
      _emit({'type': 'system', 'subtype': 'init', 'model': 'claude-opus-5-5'});
      _emit({...message, 'isReplay': true});
      _emit({
        'type': 'command_lifecycle',
        'command_uuid': uuid,
        'state': 'started',
      });
      Timer(const Duration(milliseconds: 80), () {
        if (!_running) return;
        _running = false;
        _emit({
          'type': 'assistant',
          'message': {
            'id': 'msg_${++_count}',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': _quickReply},
            ],
          },
          'parent_tool_use_id': null,
        });
        _emit({
          'type': 'result',
          'subtype': 'success',
          'is_error': false,
          'total_cost_usd': 0.01,
          'usage': {'input_tokens': 10, 'output_tokens': 10},
        });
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
      _emit({
        'type': 'result',
        'subtype': 'error_during_execution',
        'is_error': false,
        'total_cost_usd': 0.0,
        'usage': {'input_tokens': 0, 'output_tokens': 0},
      });
      return;
    }
    _inner.write(message);
  }

  @override
  void close() => _inner.close();

  @override
  Future<void> get exited => _inner.exited;
}

const _quickReply = 'Done and verified.';
