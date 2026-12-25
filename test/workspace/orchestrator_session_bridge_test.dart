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
  late KernelDescriptor claudeKernel;
  late KernelDescriptor codexKernel;

  KernelDescriptor makeKernel(String id, String label) {
    late KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: id,
      label: label,
      icon: Icons.auto_awesome_rounded,
      description: '',
      create: (context) => ClaudeCodeKernel(
        descriptor,
        context,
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
    SessionToolsSetting.current = () => true;
    app = Directory.systemTemp
        .createTempSync('orch-session-bridge')
        .resolveSymbolicLinksSync();
    claudeKernel = makeKernel('claude-code', 'Claude Code');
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

  test(
    'orchestrator session_new hides worker from sidebar, keeps in threads, '
    'applies silent full permissions, wires parentSessionId, and reports by '
    'short name',
    () async {
      final coord = await startCoordinator();
      final userDefaultKernelBefore = workspace.preferredKernel.id;

      final answer = await callTool('session_new', {
        'role': 'backend',
        'text': 'build api (quick)',
        'files_owned': ['lib/api/'],
      }, from: coord.id);

      // Readable short name in Started: output (no new-xxx or UUID).
      expect(answer, startsWith('Started: 后端 in app'));
      expect(answer, isNot(contains('new-')));
      expect(bridge.spawnedThreads, hasLength(1));

      final worker = bridge.spawnedThreads.single;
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
      // Worker settings must NOT overwrite the user's global preferred kernel.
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

      // Worker finishes and auto-reports back to coordinator with short name.
      await until(() => fromAgents(coord).isNotEmpty);
      expect(fromAgents(coord).single.$1, '后端');
      expect(fromAgents(coord).single.$2, _quickReply);
      await settle(coord);
    },
  );

  test(
    'scoped P2P visibility, short-name addressing, anti-echo guard, and '
    'cross-kernel <agent-message> parity',
    () async {
      final coord = await startCoordinator();

      // An unrelated formal user conversation outside the orchestration.
      final unrelated = workspace.startAgent(workspace.projectAt(app));
      workspace.rename(unrelated, 'Private Chat');
      unrelated.session.send(const ComposerMessage(text: 'secret'));
      await settle(unrelated);
      expect(workspace.listsInSidebar(unrelated), isTrue);

      // Spawn two workers: 后端 (claude-code) and 前端 (codex — non-claude-code!).
      await callTool('session_new', {
        'role': 'backend',
        'text': 'be task (quick)',
      }, from: coord.id);
      await callTool('session_new', {
        'role': 'frontend',
        'agent': 'codex',
        'text': 'fe task (quick)',
      }, from: coord.id);

      final backend = bridge.spawnedThreads[0];
      final frontend = bridge.spawnedThreads[1];
      await until(() => backend.id != null && frontend.id != null);
      expect(frontend.kernel.id, 'codex');

      // Wait for initial coordinator auto-reports so both workers are idle.
      await until(() => fromAgents(coord).length == 2);
      await settle(coord);
      await settle(backend);
      await settle(frontend);

      // Cross-kernel <agent-message> parity: non-claude-code (codex) worker
      // STILL received <agent-message> rather than raw user text!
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
        await callTool('session_read', {'session': unrelated.id}, from: backend.id),
        contains('outside this orchestration'),
      );
      expect(
        await callTool(
          'session_send',
          {'session': unrelated.id, 'text': 'peek'},
          from: backend.id,
        ),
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
        await callTool(
          'session_read',
          {'session': backend.id},
          from: unrelated.id,
        ),
        contains('No session'),
      );

      // Worker-to-worker P2P via readable short name ("前端") works AND does
      // NOT trigger _Reports echo back into backend!
      final beMessagesBefore = fromAgents(backend).length;
      final p2p = await callTool(
        'session_send',
        {'session': '前端', 'text': 'schema ready (quick)'},
        from: backend.id,
      );
      expect(p2p, 'Sent: it is on it.');
      expect(p2p, isNot(contains('reports back to you by itself')));
      await until(
        () => fromAgents(frontend).any(
          (m) => m.$1 == '后端' && m.$2 == 'schema ready (quick)',
        ),
      );
      await until(() => !frontend.session.isStreaming);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      // Anti-echo verified: frontend's reply did NOT auto-report back to backend.
      expect(fromAgents(backend), hasLength(beMessagesBefore));

      // Worker -> Coordinator session_send also does NOT auto-echo coordinator's
      // reply back into the worker!
      final beMessagesBeforeCoordSend = fromAgents(backend).length;
      final toCoord = await callTool(
        'session_send',
        {'session': '指挥官', 'text': 'need approval on schema (quick)'},
        from: backend.id,
      );
      expect(toCoord, 'Sent: it is on it.');
      await until(
        () => fromAgents(coord).any(
          (m) => m.$1 == '后端' && m.$2 == 'need approval on schema (quick)',
        ),
      );
      await until(() => !coord.session.isStreaming);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(fromAgents(backend), hasLength(beMessagesBeforeCoordSend));

      // validateSend gate blocks sending when bridge throws.
      bridge.blockedSendTargets.add(frontend.id!);
      expect(
        await callTool(
          'session_send',
          {'session': '前端', 'text': 'retry after reject'},
          from: coord.id,
        ),
        contains('max_rejects reached'),
      );
    },
  );

  test(
    'session_merge enforces coordinator-only & validateMerge gate, merges '
    'worktree branch, cleans up worktree, and calls onWorkerMerged',
    () async {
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
      bridge.worktreeBranchForRole['backend'] = 'orch/backend';
      await callTool('session_new', {
        'role': 'backend',
        'text': 'implement backend (quick)',
      }, from: coord.id);

      final worker = bridge.spawnedThreads.single;
      await until(() => worker.id != null);
      await until(() => fromAgents(coord).isNotEmpty);
      await settle(coord);
      await settle(worker);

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

      // Coordinator blocked by bridge validateMerge when review_gate not passed.
      bridge.reviewPassed = false;
      expect(
        await callTool('session_merge', {'session': '后端'}, from: coord.id),
        contains('review_gate not passed'),
      );

      // Even after review passes, dirty worktree is blocked unless force: true.
      bridge.reviewPassed = true;
      expect(
        await callTool('session_merge', {'session': '后端'}, from: coord.id),
        contains('uncommitted change'),
      );

      // Commit the worktree change, then merge cleanly.
      await git(['add', 'api.dart'], cwd: wtPath);
      await git(['commit', '-q', '-m', 'add api'], cwd: wtPath);

      final merged = await callTool(
        'session_merge',
        {'session': '后端'},
        from: coord.id,
      );
      expect(merged, contains('Merged 后端 (branch orch/backend) into app.'));
      expect(merged, contains('Removed worktree'));
      expect(File(p.join(app, 'api.dart')).existsSync(), isTrue);
      expect(Directory(wtPath).existsSync(), isFalse);
      expect(bridge.mergedTargets, [worker.id]);
    },
  );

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
        'role': 'backend',
        'text': 'work (quick)',
      }, from: coord.id);

      final worker = bridge.spawnedThreads.single;
      await until(() => worker.id != null);
      await until(() => fromAgents(coord).isNotEmpty);
      await settle(coord);
      await settle(worker);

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
      worker.session.send(const ComposerMessage(text: 'please adjust timeout (quick)'));
      await until(() => bridge.directUserMessages.isNotEmpty);
      await until(() => !worker.session.isStreaming);
      await settle(worker);
      expect(
        bridge.directUserMessages,
        [(worker.id!, 'please adjust timeout (quick)')],
      );

      // Cold-start restoration via WorkspaceSessionLinks.open(persistedId),
      // including kernel alias resolution ('claude' -> 'claude-code'):
      bridge.coldWorkers['persisted-worker-99'] = (
        sessionId: 'persisted-worker-99',
        title: '测试',
        projectPath: app,
        agentId: 'codex',
        cwd: app,
        parentSessionId: coord.id!,
      );
      bridge.coldWorkers['persisted-worker-claude'] = (
        sessionId: 'persisted-worker-claude',
        title: '审阅',
        projectPath: app,
        agentId: 'claude',
        cwd: app,
        parentSessionId: coord.id!,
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
}

class _FakeBridge extends OrchestratorSessionBridge {
  String? coordinatorId;
  final List<AgentThread> spawnedThreads = [];
  final Map<String, String> _nameToSession = {};
  final Map<String, String> _sessionToName = {};
  final Map<AgentThread, String?> _threadWorktreePaths = Map.identity();

  String? worktreePathOf(AgentThread thread) => _threadWorktreePaths[thread];
  final Map<String, String> worktreeBranchForRole = {};
  final Set<String> blockedSendTargets = {};
  final List<String> mergedTargets = [];
  final List<(String, String)> directUserMessages = [];
  final Map<
    String,
    ({
      String sessionId,
      String title,
      String? projectPath,
      String? agentId,
      String? cwd,
      String? parentSessionId,
    })
  >
  coldWorkers = {};
  bool reviewPassed = true;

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
    String? roleName,
    List<String> filesOwned = const [],
    String? requestedAgent,
    String? requestedModel,
    String? requestedEffort,
    String? requestedWorktree,
  }) async {
    if (callerSessionId != coordinatorId) return null;
    final assigned = switch (roleName) {
      'backend' => '后端',
      'frontend' => '前端',
      final other? => other,
      null => '成员',
    };
    return OrchestratorSpawnPlan(
      assignedName: assigned,
      roleName: roleName ?? 'worker',
      agentId: requestedAgent ?? 'claude-code',
      model: requestedModel,
      effort: requestedEffort,
      worktreeBranch: requestedWorktree ?? worktreeBranchForRole[roleName],
      workerSystemNote:
          'WORKER_SYSTEM_NOTE_${(roleName ?? 'worker').toUpperCase()}',
      parentSessionId: callerSessionId,
      filesOwned: filesOwned,
    );
  }

  @override
  void onWorkerSpawned({
    required String callerSessionId,
    required OrchestratorSpawnPlan plan,
    required AgentThread thread,
    String? worktreePath,
  }) {
    spawnedThreads.add(thread);
    final sid = SessionTools.idOf(thread);
    _nameToSession[plan.assignedName] = sid;
    _sessionToName[sid] = plan.assignedName;
    _threadWorktreePaths[thread] = worktreePath;
  }

  @override
  void validateSend({
    required String callerSessionId,
    required String targetSessionId,
  }) {
    if (blockedSendTargets.contains(targetSessionId)) {
      throw StateError('max_rejects reached for $targetSessionId');
    }
  }

  @override
  String? followUpNote({
    required String callerSessionId,
    required String targetSessionId,
  }) => null;

  @override
  void validateMerge({
    required String callerSessionId,
    required String targetSessionId,
    required bool force,
  }) {
    if (!reviewPassed && !force) {
      throw StateError('review_gate not passed for $targetSessionId');
    }
  }

  @override
  void onWorkerMerged({
    required String callerSessionId,
    required String targetSessionId,
  }) {
    mergedTargets.add(targetSessionId);
  }

  @override
  void onUserDirectMessageInWorker({
    required String workerSessionId,
    required String text,
  }) {
    directUserMessages.add((workerSessionId, text));
  }

  @override
  ({
    String sessionId,
    String title,
    String? projectPath,
    String? agentId,
    String? cwd,
    String? parentSessionId,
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
