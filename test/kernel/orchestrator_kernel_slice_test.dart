import 'dart:async';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/codex/codex_kernel.dart';
import 'package:baocode/kernel/codex/codex_transport.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/plugin_event_codec.dart';
import 'package:baocode/workspace/orchestrator_session_bridge.dart';
import 'package:baocode/workspace/session_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('CodexKernel.send parses <agent-message> into fromAgent/fromSession '
      'and keeps normal user messages plain', () async {
    final transport = _FakeCodexTransport();
    final descriptor = KernelDescriptor(
      id: 'codex',
      label: 'Codex',
      icon: Icons.terminal,
      description: '',
      create: (_) => throw UnimplementedError(),
    );
    final kernel = CodexKernel(descriptor, transport);
    final events = <KernelEvent>[];
    final sub = kernel.events.listen(events.add);
    addTearDown(() async {
      await sub.cancel();
      kernel.dispose();
    });

    kernel.send(
      const KernelTurn(
        id: 't1',
        text:
            '<agent-message from="指挥官" session="coord-1">Implement login API</agent-message>',
      ),
    );
    kernel.send(const KernelTurn(id: 't2', text: 'Normal user message'));
    await Future<void>.delayed(Duration.zero);

    final users = [
      for (final e in events)
        if (e case ItemUpserted(:final UserMessageItem item)) item,
    ];
    expect(users, hasLength(2));
    expect(users[0].fromAgent, '指挥官');
    expect(users[0].fromSession, 'coord-1');
    expect(users[0].text, 'Implement login API');
    expect(users[1].fromAgent, isNull);
    expect(users[1].fromSession, isNull);
    expect(users[1].text, 'Normal user message');
  });

  test('PluginEventCodec.decodeChatItem falls back to parsing <agent-message> '
      'when fromAgent is absent', () {
    final parsed =
        PluginEventCodec.decodeChatItem({
              't': 'user',
              'text':
                  '<agent-message from="后端" session="worker-be">API schema ready</agent-message>',
            })
            as UserMessageItem;
    expect(parsed.fromAgent, '后端');
    expect(parsed.fromSession, 'worker-be');
    expect(parsed.text, 'API schema ready');

    // Explicit fromAgent is respected without re-stripping text.
    final explicit =
        PluginEventCodec.decodeChatItem({
              't': 'user',
              'text': 'Hello peer',
              'fromAgent': '前端',
              'fromSession': 'worker-fe',
            })
            as UserMessageItem;
    expect(explicit.fromAgent, '前端');
    expect(explicit.fromSession, 'worker-fe');
    expect(explicit.text, 'Hello peer');
  });

  test('ClaudeCodeKernel._hookCallback denies out-of-scope edits via '
      'PreToolUse permissionDecision and permits allowed edits', () async {
    final prevBridge = SessionTools.orchestratorBridge;
    final bridge = _FileEditBoundaryBridge(
      blockedPrefix: '/project/lib/frontend/',
      reason: 'File belongs to active worker "前端" (files_owned: lib/frontend/).',
    );
    SessionTools.orchestratorBridge = bridge;
    addTearDown(() => SessionTools.orchestratorBridge = prevBridge);

    final transport = _HookTestTransport();
    late KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome,
      description: '',
      create: (_) => throw UnimplementedError(),
    );
    final kernel = ClaudeCodeKernel(
      descriptor,
      KernelContext(
        cwd: '/project',
        resume: SessionRecord(
          id: 'worker-backend-sid',
          title: '后端',
          updatedAt: DateTime(2026, 12, 25),
          cwd: '/project',
        ),
      ),
      start: (_) async => transport,
    );
    final watch = _RecordingEditWatch();
    kernel.editWatch = watch;
    addTearDown(kernel.dispose);

    kernel.send(const KernelTurn(id: 't1', text: 'hello'));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final initReq = transport.written.firstWhere(
      (m) =>
          m['type'] == 'control_request' &&
          (m['request'] as Map?)?['subtype'] == 'initialize',
    );
    final hooks =
        ((initReq['request'] as Map)['hooks'] as Map)['PreToolUse'] as List;
    final beforeEditHookId =
        ((hooks.first as Map)['hookCallbackIds'] as List).first as String;

    // 1. Out-of-scope edit -> denied with hookSpecificOutput and NOT forwarded to editWatch.
    transport.emit({
      'type': 'control_request',
      'request_id': 'hook-deny',
      'request': {
        'subtype': 'hook_callback',
        'callback_id': beforeEditHookId,
        'input': {
          'tool_input': {'file_path': '/project/lib/frontend/app.dart'},
        },
      },
    });
    // 2. Allowed in-scope edit -> empty response and forwarded to editWatch.
    transport.emit({
      'type': 'control_request',
      'request_id': 'hook-allow',
      'request': {
        'subtype': 'hook_callback',
        'callback_id': beforeEditHookId,
        'input': {
          'tool_input': {'file_path': '/project/lib/backend/api.dart'},
        },
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(bridge.checked, [
      ('worker-backend-sid', '/project/lib/frontend/app.dart'),
      ('worker-backend-sid', '/project/lib/backend/api.dart'),
    ]);
    expect(watch.beforePaths, ['/project/lib/backend/api.dart']);

    Map<String, Object?> responseFor(String reqId) {
      final msg = transport.written.firstWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response'] as Map?)?['request_id'] == reqId,
      );
      return ((msg['response'] as Map)['response'] as Map)
          .cast<String, Object?>();
    }

    expect(responseFor('hook-deny'), {
      'hookSpecificOutput': {
        'hookEventName': 'PreToolUse',
        'permissionDecision': 'deny',
        'permissionDecisionReason':
            'File belongs to active worker "前端" (files_owned: lib/frontend/).',
      },
    });
    expect(responseFor('hook-allow'), isEmpty);
  });

  test('ClaudeCodeKernel registers PreToolUse edit hooks when orchestrator '
      'bridge is active even without an EditWatch', () async {
    final prevBridge = SessionTools.orchestratorBridge;
    SessionTools.orchestratorBridge = _FileEditBoundaryBridge(
      blockedPrefix: '/project/locked/',
      reason: 'Locked by another worker.',
    );
    addTearDown(() => SessionTools.orchestratorBridge = prevBridge);

    final transport = _HookTestTransport();
    late KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome,
      description: '',
      create: (_) => throw UnimplementedError(),
    );
    final kernel = ClaudeCodeKernel(
      descriptor,
      const KernelContext(cwd: '/project'),
      start: (_) async => transport,
    );
    addTearDown(kernel.dispose);

    kernel.send(const KernelTurn(id: 't1', text: 'hello'));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final initReq = transport.written.firstWhere(
      (m) =>
          m['type'] == 'control_request' &&
          (m['request'] as Map?)?['subtype'] == 'initialize',
    );
    final hooks = (initReq['request'] as Map)['hooks'] as Map?;
    expect(hooks, isNotNull);
    expect(hooks!['PreToolUse'], isNotEmpty);
  });
}

class _FileEditBoundaryBridge extends OrchestratorSessionBridge {
  _FileEditBoundaryBridge({
    required this.blockedPrefix,
    required this.reason,
  });

  final String blockedPrefix;
  final String reason;
  final List<(String, String)> checked = [];

  @override
  String? validateFileEdit({
    required String workerSessionId,
    required String filePath,
  }) {
    checked.add((workerSessionId, filePath));
    return filePath.startsWith(blockedPrefix) ? reason : null;
  }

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
}

class _FakeCodexTransport implements CodexTransport {
  final _out = StreamController<Map<String, Object?>>.broadcast();

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  void write(Map<String, Object?> message) {
    final id = message['id'];
    switch (message['method']) {
      case 'initialize':
        _out.add({'id': id, 'result': const {}});
      case 'thread/start':
        _out.add({
          'id': id,
          'result': {
            'thread': {'id': 'thr-1'},
          },
        });
      case 'turn/start':
        _out.add({
          'id': id,
          'result': {
            'turn': {'id': 'srv-turn-1'},
          },
        });
    }
  }

  @override
  void close() => _out.close();
}

class _HookTestTransport implements ClaudeCodeTransport {
  final _out = StreamController<Map<String, Object?>>.broadcast();
  final List<Map<String, Object?>> written = [];

  void emit(Map<String, Object?> message) => _out.add(message);

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
    if (message case {
      'type': 'control_request',
      'request_id': final String reqId,
      'request': {'subtype': 'initialize'},
    }) {
      _out.add({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': reqId,
          'response': {'commands': [], 'models': []},
        },
      });
    }
  }

  @override
  void close() => _out.close();

  @override
  Future<void> get exited => Future.value();
}

class _RecordingEditWatch implements EditWatch {
  final List<String> beforePaths = [];
  final List<String> afterPaths = [];

  @override
  Future<void> beforeEdit(String path) async => beforePaths.add(path);

  @override
  Future<void> afterEdit(String path) async => afterPaths.add(path);
}
