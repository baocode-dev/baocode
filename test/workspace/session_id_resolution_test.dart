import 'dart:async';
import 'dart:io';

import 'package:baocode/bots/bot.dart';
import 'package:baocode/bots/bot_folders.dart';
import 'package:baocode/bots/bot_tools.dart';
import 'package:baocode/bots/bots.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/link/workspace_bridge.dart';
import 'package:baocode/workspace/orchestrator_session_bridge.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/session_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> nextIds;
  late KernelDescriptor kernel;
  late Workspace workspace;
  late Bots bots;
  late Bot assistant;
  late String app;

  setUp(() async {
    nextIds = [
      'cafebabe-0000-4000-8000-000000000000',
      'a1b2c3d4-0001-4000-8000-000000000001',
      'a1b2c3d4-0002-4000-8000-000000000002',
      'deadbeef-0003-4000-8000-000000000003',
      'feedface-0004-4000-8000-000000000004',
    ];
    var idIndex = 0;
    var otherIndex = 0;
    kernel = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      create: (context) => ClaudeCodeKernel(
        kernel,
        context,
        start: (launch) async {
          final assignedId =
              launch.resume ??
              (launch.cwd == app && idIndex < nextIds.length
                  ? nextIds[idIndex++]
                  : 'other-0000-4000-8000-${otherIndex++}');
          return _FixedIdTransport(
            await MockClaudeCodeTransport.start(launch),
            assignedId,
          );
        },
      ),
    );
    SessionToolsSetting.current = () => true;
    app = Directory.systemTemp
        .createTempSync('session-id-resolution-')
        .resolveSymbolicLinksSync();
    workspace = Workspace(kernels: [kernel], projects: [Project('app', app)]);
    bots = Bots(
      workspace: workspace,
      folders: MemoryBotFolders(),
      store: MemoryPreferenceStore(),
      chinese: false,
      computer: () async => 'Linux',
    );
    await bots.start();
    assistant = bots.bots.firstWhere((b) => b.assistant);
    assistant = bots.save(
      id: assistant.id,
      name: assistant.name,
      identity: assistant.identity,
      abilities: {BotAbility.agents, BotAbility.proactive},
    );
  });

  tearDown(() {
    bots.dispose();
    SessionTools.unregister();
    SessionToolsSetting.current = () => false;
    workspace.dispose();
    if (Directory(app).existsSync()) {
      Directory(app).deleteSync(recursive: true);
    }
  });

  Future<void> settle(AgentThread thread) async {
    for (var i = 0; i < 500 && thread.session.sessionId == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    thread.session.stop();
    for (var i = 0; i < 500 && thread.session.isStreaming; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<AgentThread> startChat(String title, String prompt) async {
    final thread = workspace.startAgent(workspace.projectAt(app));
    workspace.rename(thread, title);
    thread.session.send(ComposerMessage(text: prompt));
    await settle(thread);
    return thread;
  }

  Future<({String text, bool error})> callTool(
    String tool,
    Map<String, Object?> arguments, {
    String? cwd,
    String? from,
  }) async {
    final answer = await ClaudeSdkTools.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {'name': tool, 'arguments': arguments},
    }, ClaudeSdkCall(cwd: cwd ?? app, sessionId: from));
    final result = answer['result'] as Map;
    return (
      text: ((result['content'] as List).single as Map)['text'] as String,
      error: result['isError'] == true,
    );
  }

  test(
    'resolves across 3 tiers (exact ID, 8+ char case-insensitive prefix, '
    'exact title) and rejects substring and ambiguous queries safely',
    () async {
      final caller = await startChat('Coordinator', 'lead');
      final apiOne = await startChat('Backend API v1', 'work 1');
      final apiTwo = await startChat('Backend API v2', 'work 2');
      final uiChat = await startChat('Frontend Pagination', 'work 3');

      expect(caller.id, 'cafebabe-0000-4000-8000-000000000000');
      expect(apiOne.id, 'a1b2c3d4-0001-4000-8000-000000000001');
      expect(apiTwo.id, 'a1b2c3d4-0002-4000-8000-000000000002');
      expect(uiChat.id, 'deadbeef-0003-4000-8000-000000000003');

      // Tier 1: exact UUID.
      final byExact = await callTool('session_read', {
        'session': uiChat.id,
      }, from: caller.id);
      expect(byExact.error, isFalse);
      expect(byExact.text, startsWith('"Frontend Pagination" in app'));

      // Tier 2: unique 8-char prefix (case-insensitive).
      final byPrefixUpper = await callTool('session_read', {
        'session': 'DEADBEEF',
      }, from: caller.id);
      expect(byPrefixUpper.error, isFalse);
      expect(byPrefixUpper.text, startsWith('"Frontend Pagination" in app'));

      final byPrefixChanges = await callTool('session_changes', {
        'session': 'deadbeef',
      }, from: caller.id);
      expect(byPrefixChanges.error, isFalse);
      expect(byPrefixChanges.text, contains('It edited no files.'));

      // Prefix shorter than 8 chars does not match by ID prefix.
      final tooShort = await callTool('session_read', {
        'session': 'deadbee',
      }, from: caller.id);
      expect(tooShort.error, isTrue);
      expect(tooShort.text, contains('No session'));

      // Tier 3: unique case-insensitive exact title match.
      final byExactTitle = await callTool('session_read', {
        'session': 'frontend pagination',
      }, from: caller.id);
      expect(byExactTitle.error, isFalse);
      expect(byExactTitle.text, startsWith('"Frontend Pagination" in app'));

      // Title substring must NOT match (Tier 4 removed), including for
      // mutating/destructive session_* and bot_* tools.
      final subRead = await callTool('session_read', {
        'session': 'Pagination',
      }, from: caller.id);
      expect(subRead.error, isTrue);
      expect(subRead.text, contains('No session'));

      final subSend = await callTool('session_send', {
        'session': 'Pagination',
        'text': 'should not send',
      }, from: caller.id);
      expect(subSend.error, isTrue);
      expect(subSend.text, contains('No session'));

      final subStop = await callTool('session_stop', {
        'session': 'Pagination',
      }, from: caller.id);
      expect(subStop.error, isTrue);
      expect(subStop.text, contains('No session'));

      final subRename = await callTool('session_rename', {
        'session': 'Pagination',
        'title': 'Renamed',
      }, from: caller.id);
      expect(subRename.error, isTrue);
      expect(subRename.text, contains('No session'));
      expect(uiChat.title, 'Frontend Pagination');

      final subArchive = await callTool('bot_archive_chat', {
        'chat': 'Pagination',
      }, cwd: assistant.folder);
      expect(subArchive.error, isTrue);
      expect(subArchive.text, contains('No chat'));
      expect(uiChat.archived, isFalse);

      final subRetry = await callTool('bot_retry_chat', {
        'chat': 'Pagination',
      }, cwd: assistant.folder);
      expect(subRetry.error, isTrue);
      expect(subRetry.text, contains('No chat'));

      // Ambiguous 8-char prefix fails with candidate list and never guesses.
      final ambigPrefix = await callTool('session_read', {
        'session': 'a1b2c3d4',
      }, from: caller.id);
      expect(ambigPrefix.error, isTrue);
      expect(ambigPrefix.text, contains('Ambiguous session'));
      expect(ambigPrefix.text, contains(apiOne.id!));
      expect(ambigPrefix.text, contains(apiTwo.id!));

      // Caller + peer sharing the same 8-char prefix reports ambiguity rather
      // than "That is this conversation.".
      final callerPeerAmbig = await callTool('session_read', {
        'session': 'a1b2c3d4',
      }, from: apiOne.id);
      expect(callerPeerAmbig.error, isTrue);
      expect(callerPeerAmbig.text, contains('Ambiguous session'));
      expect(callerPeerAmbig.text, contains(apiOne.id!));
      expect(callerPeerAmbig.text, contains(apiTwo.id!));
      expect(
        callerPeerAmbig.text,
        isNot(contains('That is this conversation.')),
      );

      // Unique longer prefix matching only the caller still reports self.
      final callerUniquePrefix = await callTool('session_read', {
        'session': 'a1b2c3d4-0001',
      }, from: apiOne.id);
      expect(callerUniquePrefix.error, isTrue);
      expect(callerUniquePrefix.text, contains('That is this conversation.'));

      // Substring in destructive bot_archive_chat matches nothing.
      final subAmbigArchive = await callTool('bot_archive_chat', {
        'chat': 'Backend API',
      }, cwd: assistant.folder);
      expect(subAmbigArchive.error, isTrue);
      expect(subAmbigArchive.text, contains('No chat'));
      expect(apiOne.archived, isFalse);
      expect(apiTwo.archived, isFalse);

      // Longer prefix disambiguates and archives ONLY the targeted chat.
      final disambiguated = await callTool('bot_archive_chat', {
        'chat': 'a1b2c3d4-0001',
      }, cwd: assistant.folder);
      expect(disambiguated.error, isFalse);
      expect(disambiguated.text, 'Archived.');
      expect(apiOne.archived, isTrue);
      expect(apiTwo.archived, isFalse);

      // bot_retry_chat also shares unified resolution (exact title).
      final retried = await callTool('bot_retry_chat', {
        'chat': 'frontend pagination',
      }, cwd: assistant.folder);
      expect(retried.error, isFalse);
      expect(retried.text, 'Asked it to try again.');
      await settle(uiChat);
    },
  );

  test('caller self-targeting via 8-char prefix or synthetic new-* alias is '
      'rejected with That is this conversation', () async {
    final caller = workspace.startAgent(workspace.projectAt(app));
    workspace.rename(caller, 'Self Chat');
    final callerSynthetic = SessionTools.idOf(caller);
    expect(callerSynthetic, startsWith('new-'));

    caller.session.send(const ComposerMessage(text: 'hello'));
    await settle(caller);
    expect(caller.id, 'cafebabe-0000-4000-8000-000000000000');

    final selfPrefix = await callTool('session_read', {
      'session': 'CAFEBABE',
    }, from: caller.id);
    expect(selfPrefix.error, isTrue);
    expect(selfPrefix.text, contains('That is this conversation.'));

    final selfSynthetic = await callTool('session_read', {
      'session': callerSynthetic,
    }, from: caller.id);
    expect(selfSynthetic.error, isTrue);
    expect(selfSynthetic.text, contains('That is this conversation.'));
  });

  test('synthetic new-* handle remains resolvable after kernel assigns a '
      'persistent UUID across session_* and bot_* tools', () async {
    final caller = await startChat('Caller', 'start');

    // Start a brand-new thread and observe its synthetic new-* handle BEFORE
    // the kernel assigns a persistent UUID.
    final fresh = workspace.startAgent(workspace.projectAt(app));
    workspace.rename(fresh, 'Fresh Thread');
    final syntheticId = SessionTools.idOf(fresh);
    expect(syntheticId, startsWith('new-'));
    expect(fresh.id, isNull);

    // Now send a message so the kernel assigns a persistent UUID.
    fresh.session.send(const ComposerMessage(text: 'boot session'));
    await settle(fresh);

    final persistentId = fresh.id!;
    expect(persistentId, 'a1b2c3d4-0001-4000-8000-000000000001');
    expect(SessionTools.idOf(fresh), persistentId);
    expect(BotTools.syntheticAliasOf(fresh), syntheticId);

    // Resolvable via original synthetic new-* handle.
    final bySynthetic = await callTool('session_read', {
      'session': syntheticId,
    }, from: caller.id);
    expect(bySynthetic.error, isFalse);
    expect(bySynthetic.text, startsWith('"Fresh Thread" in app'));

    // Resolvable via new full UUID.
    final byUuid = await callTool('session_read', {
      'session': persistentId,
    }, from: caller.id);
    expect(byUuid.error, isFalse);
    expect(byUuid.text, startsWith('"Fresh Thread" in app'));

    // Resolvable via 8-char prefix of the new UUID.
    final byNewPrefix = await callTool('session_read', {
      'session': 'A1B2C3D4',
    }, from: caller.id);
    expect(byNewPrefix.error, isFalse);
    expect(byNewPrefix.text, startsWith('"Fresh Thread" in app'));

    // bot_archive_chat also resolves the original synthetic new-* handle.
    final archived = await callTool('bot_archive_chat', {
      'chat': syntheticId,
    }, cwd: assistant.folder);
    expect(archived.error, isFalse);
    expect(archived.text, 'Archived.');
    expect(fresh.archived, isTrue);
  });

  test('WorkspaceBridge.idOf tracks synthetic new-* alias even when never '
      'exposed via BotTools.idOf first', () async {
    final caller = await startChat('Caller', 'start');
    final viaBridge = workspace.startAgent(workspace.projectAt(app));
    workspace.rename(viaBridge, 'Phone Exposed Thread');

    // Exposed directly through WorkspaceBridge.idOf (simulating phone link).
    final syntheticId = WorkspaceBridge.idOf(viaBridge);
    expect(syntheticId, startsWith('new-'));
    expect(WorkspaceBridge.syntheticAliasOf(viaBridge), syntheticId);
    expect(BotTools.syntheticAliasOf(viaBridge), syntheticId);

    // Promote to persistent UUID.
    viaBridge.session.send(const ComposerMessage(text: 'boot via phone'));
    await settle(viaBridge);
    expect(viaBridge.id, 'a1b2c3d4-0001-4000-8000-000000000001');
    expect(WorkspaceBridge.syntheticAliasOf(viaBridge), syntheticId);
    expect(BotTools.syntheticAliasOf(viaBridge), syntheticId);

    // Original synthetic handle remains resolvable in session_read.
    final bySynthetic = await callTool('session_read', {
      'session': syntheticId,
    }, from: caller.id);
    expect(bySynthetic.error, isFalse);
    expect(bySynthetic.text, startsWith('"Phone Exposed Thread" in app'));
  });

  test('synthetic new-* handles never prefix-match longer synthetic handles '
      'across bot_archive_chat, session_read, and caller self-checks', () async {
    final caller = await startChat('Caller', 'start');

    // Allocate synthetic handles until we obtain a shorter/longer pair in
    // the same run (e.g. new-<run>-N and new-<run>-N0) where the longer ID
    // starts with the shorter ID.
    var shorter = workspace.startAgent(workspace.projectAt(app));
    var shorterId = SessionTools.idOf(shorter);
    if (shorterId.endsWith('-0')) {
      workspace.delete(shorter);
      shorter = workspace.startAgent(workspace.projectAt(app));
      shorterId = SessionTools.idOf(shorter);
    }
    workspace.rename(shorter, 'Archived Synthetic');
    final seq = int.parse(shorterId.split('-').last);
    final wantedLongerId = '${shorterId}0';

    late AgentThread longer;
    String? longerId;
    for (var i = 0; i < seq * 10 + 5; i++) {
      final candidate = workspace.startAgent(workspace.projectAt(app));
      final cid = SessionTools.idOf(candidate);
      if (cid == wantedLongerId) {
        longer = candidate;
        longerId = cid;
        break;
      }
      workspace.delete(candidate);
    }
    expect(longerId, equals(wantedLongerId));
    expect(
      shorterId.length,
      greaterThanOrEqualTo(SessionTools.minShortPrefixLength),
    );
    expect(longerId!.startsWith(shorterId), isTrue);
    workspace.rename(longer, 'Live Synthetic');

    // Archive the shorter synthetic thread so bot_archive_chat excludes it
    // from active chats(); passing exact shorterId must fail with No chat
    // and must NOT prefix-match or archive longer.
    workspace.setArchived(shorter, true);
    final archiveAttempt = await callTool('bot_archive_chat', {
      'chat': shorterId,
    }, cwd: assistant.folder);
    expect(archiveAttempt.error, isTrue);
    expect(archiveAttempt.text, contains('No chat'));
    expect(longer.archived, isFalse);

    // Direct resolveThread over active candidates must likewise reject.
    expect(
      () => SessionTools.resolveThread([longer], shorterId),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('No session'),
        ),
      ),
    );

    // Remove shorter from workspace.threads (deleted/gone) so session_read
    // reaches the fallback resolver and caller self-check.
    workspace.delete(shorter);

    final readFromOther = await callTool('session_read', {
      'session': shorterId,
    }, from: caller.id);
    expect(readFromOther.error, isTrue);
    expect(readFromOther.text, contains('No session'));
    expect(readFromOther.text, isNot(contains('Live Synthetic')));

    // When caller is new-<run>-N0 (synthetic), querying new-<run>-N must
    // report No session rather than That is this conversation.
    final readFromLongerSynthetic = await callTool('session_read', {
      'session': shorterId,
    }, from: longerId);
    expect(readFromLongerSynthetic.error, isTrue);
    expect(readFromLongerSynthetic.text, contains('No session'));
    expect(
      readFromLongerSynthetic.text,
      isNot(contains('That is this conversation.')),
    );

    // Even after longer receives a persistent UUID (retaining its new-<run>-N0
    // synthetic alias), querying new-<run>-N from longer must report No session.
    longer.session.send(const ComposerMessage(text: 'promote'));
    await settle(longer);
    final readFromLongerUuid = await callTool('session_read', {
      'session': shorterId,
    }, from: longer.id);
    expect(readFromLongerUuid.error, isTrue);
    expect(readFromLongerUuid.text, contains('No session'));
    expect(
      readFromLongerUuid.text,
      isNot(contains('That is this conversation.')),
    );
  });

  test('session_stop and session_send resolve targets by 8-char prefix and '
      'unique title', () async {
    final caller = await startChat('Coordinator', 'lead');
    final worker = workspace.startAgent(workspace.projectAt(app));
    workspace.rename(worker, 'Long Running Build');
    worker.session.send(const ComposerMessage(text: 'compile project'));
    for (var i = 0; i < 500 && worker.session.sessionId == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(worker.id, 'a1b2c3d4-0001-4000-8000-000000000001');
    expect(worker.session.isStreaming, isTrue);

    // Stop by 8-char uppercase prefix.
    final stopped = await callTool('session_stop', {
      'session': 'A1B2C3D4',
    }, from: caller.id);
    expect(stopped.error, isFalse);
    expect(stopped.text, 'Stopped.');
    for (var i = 0; i < 500 && worker.session.isStreaming; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(worker.session.isStreaming, isFalse);

    // Send follow-up by unique title.
    final sent = await callTool('session_send', {
      'session': 'Long Running Build',
      'text': 'run integration tests',
    }, from: caller.id);
    expect(sent.error, isFalse);
    expect(sent.text, startsWith('Sent: it is on it.'));
    await settle(worker);
  });

  test('orchestration boundary blocks 8-char prefix and title lookups for '
      'threads outside the orchestration while allowing same-orchestration '
      'prefix lookup', () async {
    final coord = await startChat('Orch Coordinator', 'coordinate');
    final worker = await startChat('Orch Worker', 'execute');
    final other = await startChat('Other Outside', 'other');
    final outsider = await startChat('Secret Outside Chat', 'private work');

    expect(coord.id, 'cafebabe-0000-4000-8000-000000000000');
    expect(worker.id, 'a1b2c3d4-0001-4000-8000-000000000001');
    expect(other.id, 'a1b2c3d4-0002-4000-8000-000000000002');
    expect(outsider.id, 'deadbeef-0003-4000-8000-000000000003');

    SessionTools.orchestratorBridge = _ScopedOrchestratorBridge(
      members: {coord.id!, worker.id!},
    );
    addTearDown(() => SessionTools.orchestratorBridge = null);

    // Outsider cannot be resolved by 8-char prefix or title from inside
    // the orchestration.
    final outsideByPrefix = await callTool('session_read', {
      'session': 'DEADBEEF',
    }, from: worker.id);
    expect(outsideByPrefix.error, isTrue);
    expect(outsideByPrefix.text, contains('No session'));
    expect(outsideByPrefix.text, isNot(contains('Secret Outside Chat')));

    final outsideByTitle = await callTool('session_read', {
      'session': 'Secret Outside Chat',
    }, from: worker.id);
    expect(outsideByTitle.error, isTrue);
    expect(outsideByTitle.text, contains('No session'));

    final outsideByExact = await callTool('session_read', {
      'session': outsider.id,
    }, from: worker.id);
    expect(outsideByExact.error, isTrue);
    expect(outsideByExact.text, contains('outside this orchestration'));

    // Same-orchestration peer CAN still be resolved by 8-char prefix.
    final peerByPrefix = await callTool('session_read', {
      'session': 'CAFEBABE',
    }, from: worker.id);
    expect(peerByPrefix.error, isFalse);
    expect(peerByPrefix.text, startsWith('"Orch Coordinator" in app'));
  });
}

class _ScopedOrchestratorBridge extends OrchestratorSessionBridge {
  _ScopedOrchestratorBridge({required this.members});

  final Set<String> members;

  @override
  bool isOrchestratorMember(String? sessionId) =>
      sessionId != null && members.contains(sessionId);

  @override
  bool isOrchestratorCoordinator(String? sessionId) => false;

  @override
  bool isSameOrchestration(String? sessionA, String? sessionB) =>
      isOrchestratorMember(sessionA) && isOrchestratorMember(sessionB);

  @override
  String? resolveMemberSessionId(String? callerSessionId, String query) => null;

  @override
  String? displayNameForSession(
    String? callerSessionId,
    String targetSessionId,
  ) => null;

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
}

class _FixedIdTransport implements ClaudeCodeTransport {
  _FixedIdTransport(this._inner, this._id) {
    _inner.messages.listen(_out.add, onDone: _out.close);
  }

  final ClaudeCodeTransport _inner;
  final String _id;
  final _out = StreamController<Map<String, Object?>>.broadcast();

  @override
  Stream<Map<String, Object?>> get messages => _out.stream.map(
    (message) => message.containsKey('session_id')
        ? {...message, 'session_id': _id}
        : message,
  );

  @override
  void write(Map<String, Object?> message) => _inner.write(message);

  @override
  void close() => _inner.close();

  @override
  Future<void> get exited => _inner.exited;
}
