import 'dart:async';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/workspace/session_links_host.dart';
import 'package:baocode/workspace/session_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubCatalog implements SessionCatalog {
  _StubCatalog(this.records);

  List<SessionRecord> records;

  @override
  Future<List<ProjectRecord>> projects() async => [
    for (final path in {for (final r in records) r.cwd})
      ProjectRecord(
        path: path,
        sessions: [
          for (final r in records)
            if (r.cwd == path) r,
        ],
      ),
  ];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => const [];

  @override
  Future<void> delete(String id) async {
    records = [
      for (final r in records)
        if (r.id != id) r,
    ];
  }
}

class _DriveKernel implements AgentKernel, QueuesMessages {
  _DriveKernel(this.descriptor, {this.sessionId});

  @override
  final KernelDescriptor descriptor;

  final _events = StreamController<KernelEvent>.broadcast();
  int _seq = 0;
  int cancelCount = 0;
  int releaseCount = 0;
  final List<String> stopSequence = [];
  final List<String> cancelledQueued = [];
  final List<KernelTurn> sentTurns = [];

  @override
  bool get holdsQueuedOnError => false;

  @override
  Future<bool> cancelQueued(String turnId) async {
    stopSequence.add('cancelQueued:$turnId');
    cancelledQueued.add(turnId);
    emit((seq) => ItemRemoved(seq, turnId));
    return true;
  }

  @override
  void sendQueuedNow(String turnId) {}

  @override
  void moveQueued(String turnId, int index) {}

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? sessionId;

  void emit(KernelEvent Function(int seq) build) {
    if (!_events.isClosed) _events.add(build(++_seq));
  }

  @override
  void send(KernelTurn turn) {
    sentTurns.add(turn);
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {
    stopSequence.add('cancel');
    cancelCount++;
  }

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release({bool force = false}) {
    releaseCount++;
  }

  @override
  void dispose() {
    _events.close();
  }

  @override
  Future<void> get stopped async {}
}

void main() {
  test('WorkspaceSessionLinks handles 800+ threads without O(N^2) rebuilds '
      'and skips index builds when no handed children exist', () async {
    const totalThreads = 800;
    const projectPath = '/tmp/perf-project';
    final records = [
      for (var i = 0; i < totalThreads; i++)
        SessionRecord(
          id: 'child-$i',
          title: 'Child $i',
          updatedAt: DateTime(2026, 12, 1).add(Duration(seconds: i)),
          cwd: projectPath,
        ),
    ];
    final catalog = _StubCatalog(records);
    final created = <String?, _DriveKernel>{};
    late final KernelDescriptor kernel;
    kernel = KernelDescriptor(
      id: 'stub',
      label: 'Stub',
      icon: Icons.bolt,
      description: '',
      catalog: catalog,
      create: (context) {
        final k = _DriveKernel(kernel, sessionId: context.resume?.id);
        created[context.resume?.id] = k;
        return k;
      },
    );

    final workspace = Workspace(
      kernels: [kernel],
      projects: [Project('perf', projectPath)],
    );
    addTearDown(workspace.dispose);
    await workspace.load();
    expect(workspace.threads.length, greaterThanOrEqualTo(totalThreads));

    final lead = workspace.create(project: workspace.projects.single);
    final leadKernel = created[null]!;
    final links = WorkspaceSessionLinks(workspace, onOpen: (_) {});
    addTearDown(links.dispose);

    final handed = links.handedFrom(lead.session);
    expect(handed.value, isEmpty);
    expect(links.threadIndexBuildCountForTesting, 0);

    final historyThreads = [
      for (final t in workspace.threads)
        if (t.id != null) t,
    ];
    expect(historyThreads.length, totalThreads);

    // 40 workspace updates while the open session has no handed children must
    // never build the 800-thread lookup index.
    for (var i = 0; i < 40; i++) {
      workspace.rename(historyThreads[i], 'Renamed $i');
    }
    expect(links.threadIndexBuildCountForTesting, 0);

    // Emit 20 handed references (mix of session_new, session_send, and
    // UserMessageItem.fromSession).
    for (var i = 0; i < 20; i++) {
      final childId = 'child-${totalThreads - 1 - i}';
      final ChatItem item = switch (i % 3) {
        0 => ToolCallItem(
          kind: ToolKind.other,
          target: 'session_new',
          tool: 'session_new',
          output: 'Started: $childId\n',
        ),
        1 => ToolCallItem(
          kind: ToolKind.other,
          target: 'session_send',
          tool: 'session_send',
          input: {'session': childId, 'text': 'go'},
        ),
        _ => UserMessageItem(text: 'reply', fromSession: childId),
      };
      leadKernel.emit((seq) => ItemUpserted(seq, 'item-$i', item));
    }
    await Future<void>.delayed(Duration.zero);
    expect(handed.value.length, 20);
    final buildsAfterAdd = links.threadIndexBuildCountForTesting;
    // All 20 lookups share a single lazy index build while workspace is unchanged.
    expect(buildsAfterAdd, 1);

    // Repeated workspace updates should rebuild the index at most once per
    // notification (O(N + H)) rather than once per handed child (O(N * H)).
    final watch = Stopwatch()..start();
    const notifications = 50;
    for (var i = 0; i < notifications; i++) {
      workspace.rename(historyThreads[i], 'Child $i v$i');
    }
    watch.stop();

    expect(
      links.threadIndexBuildCountForTesting - buildsAfterAdd,
      notifications,
    );
    expect(watch.elapsedMilliseconds, lessThan(2000));
    expect(handed.value.length, 20);

    // Subsequent point lookups on links reuse the cached index (0 rebuilds).
    final beforeLookups = links.threadIndexBuildCountForTesting;
    for (var i = 0; i < 100; i++) {
      expect(links.titleOf('child-${totalThreads - 1}'), isNotNull);
      expect(links.statusOf('child-${totalThreads - 1}'), HandedStatus.done);
    }
    expect(links.threadIndexBuildCountForTesting, beforeLookups);
  });

  test(
    'incremental _Handed resolves pending session_new output in place, '
    'preserves first-seen order, and handles history prepend/reset',
    () async {
      const projectPath = '/tmp/inc-project';
      final catalog = _StubCatalog([
        SessionRecord(
          id: 'child-a',
          title: 'Alpha',
          updatedAt: DateTime(2026, 12, 1),
          cwd: projectPath,
        ),
        SessionRecord(
          id: 'child-b',
          title: 'Beta',
          updatedAt: DateTime(2026, 12, 2),
          cwd: projectPath,
        ),
        SessionRecord(
          id: 'child-c',
          title: 'Gamma',
          updatedAt: DateTime(2026, 12, 3),
          cwd: projectPath,
        ),
      ]);
      final created = <String?, _DriveKernel>{};
      late final KernelDescriptor kernel;
      kernel = KernelDescriptor(
        id: 'stub',
        label: 'Stub',
        icon: Icons.bolt,
        description: '',
        catalog: catalog,
        create: (context) {
          final k = _DriveKernel(kernel, sessionId: context.resume?.id);
          created[context.resume?.id] = k;
          return k;
        },
      );

      final workspace = Workspace(
        kernels: [kernel],
        projects: [Project('inc', projectPath)],
      );
      addTearDown(workspace.dispose);
      await workspace.load();

      final lead = workspace.create(project: workspace.projects.single);
      final leadKernel = created[null]!;
      final links = WorkspaceSessionLinks(workspace, onOpen: (_) {});
      addTearDown(links.dispose);
      final handed = links.handedFrom(lead.session);

      // 1. In-flight session_new (output: null) produces no entry yet.
      leadKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'call-a',
          const ToolCallItem(
            kind: ToolKind.other,
            target: 'session_new',
            tool: 'session_new',
            status: ToolStatus.running,
          ),
        ),
      );
      // 2. A second call references child-b before call-a completes.
      leadKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'call-b',
          const ToolCallItem(
            kind: ToolKind.other,
            target: 'session_send',
            tool: 'session_send',
            input: {'session': 'child-b'},
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.map((c) => c.id), ['child-b']);

      // 3. call-a completes in place (same itemCount): child-a appears BEFORE
      // child-b, matching full SessionTools.handedFrom order.
      leadKernel.emit(
        (seq) => ItemCompleted(
          seq,
          'call-a',
          item: const ToolCallItem(
            kind: ToolKind.other,
            target: 'session_new',
            tool: 'session_new',
            output: 'Started: child-a\n',
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.map((c) => c.id), ['child-a', 'child-b']);
      expect(
        SessionTools.handedFrom(lead.session, workspace).map(SessionTools.idOf),
        ['child-a', 'child-b'],
      );

      // 4. Prepending earlier history (changes itemAt(0)) triggers rescan and
      // puts child-c first.
      leadKernel.emit(
        (seq) => HistoryPrepended(seq, const [
          (
            'hist-c',
            ToolCallItem(
              kind: ToolKind.other,
              target: 'session_new',
              tool: 'session_new',
              output: 'Started: child-c\n',
            ),
          ),
        ]),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.map((c) => c.id), ['child-c', 'child-a', 'child-b']);

      // 5. Removing an item (itemCount shrinks) drops stale handed entry.
      leadKernel.emit((seq) => ItemRemoved(seq, 'call-b'));
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.map((c) => c.id), ['child-c', 'child-a']);

      // 6. Renaming a handed thread updates handed.value immediately.
      final childA = workspace.threads.firstWhere((t) => t.id == 'child-a');
      workspace.rename(childA, 'Alpha Renamed');
      expect(
        handed.value.firstWhere((c) => c.id == 'child-a').title,
        'Alpha Renamed',
      );
    },
  );

  test(
    'incremental _Handed tracks streaming session_send empty input -> in-place '
    'fill and same-count remove+append mutations',
    () async {
      const projectPath = '/tmp/stream-send-project';
      final catalog = _StubCatalog([
        SessionRecord(
          id: 'child-1',
          title: 'Child One',
          updatedAt: DateTime(2026, 12, 1),
          cwd: projectPath,
        ),
        SessionRecord(
          id: 'child-2',
          title: 'Child Two',
          updatedAt: DateTime(2026, 12, 2),
          cwd: projectPath,
        ),
      ]);
      final created = <String?, _DriveKernel>{};
      late final KernelDescriptor kernel;
      kernel = KernelDescriptor(
        id: 'stub',
        label: 'Stub',
        icon: Icons.bolt,
        description: '',
        catalog: catalog,
        create: (context) {
          final k = _DriveKernel(kernel, sessionId: context.resume?.id);
          created[context.resume?.id] = k;
          return k;
        },
      );

      final workspace = Workspace(
        kernels: [kernel],
        projects: [Project('stream', projectPath)],
      );
      addTearDown(workspace.dispose);
      await workspace.load();

      final lead = workspace.create(project: workspace.projects.single);
      final leadKernel = created[null]!;
      final links = WorkspaceSessionLinks(workspace, onOpen: (_) {});
      addTearDown(links.dispose);
      final handed = links.handedFrom(lead.session);

      // 1. Streaming content_block_start arrives with empty input and running
      // status (no `session` key yet).
      leadKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'send-1',
          const ToolCallItem(
            kind: ToolKind.other,
            target: 'session_send',
            tool: 'session_send',
            status: ToolStatus.running,
          ),
          streaming: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value, isEmpty);

      // 2. Same itemId updates in place (itemCount unchanged) once input JSON
      // completes with `session: 'child-1'`.
      leadKernel.emit(
        (seq) => ItemCompleted(
          seq,
          'send-1',
          item: const ToolCallItem(
            kind: ToolKind.other,
            target: 'session_send',
            tool: 'session_send',
            input: {'session': 'child-1', 'text': 'hello'},
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.map((c) => c.id), ['child-1']);

      // 3. Remove a middle item and append a new item at the tail (same total
      // itemCount and unchanged itemAt(0)): _Handed detects the tail-id drift
      // and picks up child-2.
      leadKernel.emit(
        (seq) =>
            ItemUpserted(seq, 'msg-0', const UserMessageItem(text: 'anchor')),
      );
      await Future<void>.delayed(Duration.zero);
      // Prepend anchor at index 0 is not needed; insert another trailing item,
      // remove `msg-0`, and add `send-2` in the same microtask burst.
      leadKernel.emit((seq) => ItemRemoved(seq, 'msg-0'));
      leadKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'send-2',
          const ToolCallItem(
            kind: ToolKind.other,
            target: 'session_send',
            tool: 'session_send',
            input: {'session': 'child-2', 'text': 'next'},
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.map((c) => c.id), ['child-1', 'child-2']);
    },
  );

  test(
    'WorkspaceSessionLinks immediately resolves in-place AgentThread.id '
    'transitions (null -> real -> renamed) without workspace notify',
    () async {
      const projectPath = '/tmp/id-drift-project';
      final catalog = _StubCatalog(const []);
      final created = <_DriveKernel>[];
      late final KernelDescriptor kernel;
      kernel = KernelDescriptor(
        id: 'stub',
        label: 'Stub',
        icon: Icons.bolt,
        description: '',
        catalog: catalog,
        create: (context) {
          final k = _DriveKernel(kernel, sessionId: context.resume?.id);
          created.add(k);
          return k;
        },
      );

      final workspace = Workspace(
        kernels: [kernel],
        projects: [Project('drift', projectPath)],
      );
      addTearDown(workspace.dispose);
      await workspace.load();

      final child = workspace.create(project: workspace.projects.single);
      workspace.rename(child, 'Dynamic Worker');
      final childKernel = created.last;
      expect(child.id, isNull);

      final links = WorkspaceSessionLinks(workspace, onOpen: (_) {});
      addTearDown(links.dispose);

      // Build the lazy index while child.id is still null (only synthetic id).
      final syntheticId = SessionTools.idOf(child);
      expect(links.titleOf(syntheticId), 'Dynamic Worker');
      final buildsBefore = links.threadIndexBuildCountForTesting;
      expect(buildsBefore, 1);

      // Kernel assigns real sessionId in place without triggering a workspace
      // notifyListeners(): _ensureThreadIndex picks it up in O(|unassigned|)
      // without rebuilding the whole index.
      childKernel.sessionId = 'real-session-42';
      expect(links.titleOf('real-session-42'), 'Dynamic Worker');
      expect(links.statusOf('real-session-42'), HandedStatus.done);
      expect(links.threadIndexBuildCountForTesting, buildsBefore);

      // If an open thread's sessionId changes in place again (real -> real-2),
      // lookup detects drift, rebuilds once, resolves the new id, and does not
      // falsely return the stale id.
      childKernel.sessionId = 'real-session-99';
      expect(links.titleOf('real-session-99'), 'Dynamic Worker');
      expect(links.titleOf('real-session-42'), isNull);
      expect(links.threadIndexBuildCountForTesting, buildsBefore + 1);
    },
  );

  test(
    'WorkspaceSessionLinks tracks live detail for open running handed '
    'children, skips per-token churn, and stops streaming children',
    () async {
      const projectPath = '/tmp/live-detail-project';
      final catalog = _StubCatalog([
        SessionRecord(
          id: 'child-run',
          title: 'Worker',
          updatedAt: DateTime(2026, 12, 1),
          cwd: projectPath,
        ),
      ]);
      final created = <String?, _DriveKernel>{};
      late final KernelDescriptor kernel;
      kernel = KernelDescriptor(
        id: 'stub',
        label: 'Stub',
        icon: Icons.bolt,
        description: '',
        catalog: catalog,
        create: (context) {
          final k = _DriveKernel(kernel, sessionId: context.resume?.id);
          created[context.resume?.id] = k;
          return k;
        },
      );

      final workspace = Workspace(
        kernels: [kernel],
        projects: [Project('live', projectPath)],
      );
      addTearDown(workspace.dispose);
      await workspace.load();

      final lead = workspace.create(project: workspace.projects.single);
      final leadKernel = created[null]!;
      final links = WorkspaceSessionLinks(workspace, onOpen: (_) {});
      var linksDisposed = false;
      addTearDown(() {
        if (!linksDisposed) links.dispose();
      });
      final handed = links.handedFrom(lead.session);
      var notifications = 0;
      handed.addListener(() => notifications++);

      // Reference child-run before opening it: closed child has null detail.
      leadKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'send-run',
          const ToolCallItem(
            kind: ToolKind.other,
            target: 'session_send',
            tool: 'session_send',
            input: {'session': 'child-run', 'text': 'work'},
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.single.status, HandedStatus.done);
      expect(handed.value.single.detail, isNull);

      // Stopping a closed/idle session is a safe no-op.
      links.stop('child-run');
      links.stop('missing-session');

      // Open child-run and start a streaming turn with a tool call.
      final childThread = workspace.threads.firstWhere(
        (t) => t.id == 'child-run',
      );
      childThread.session;
      final childKernel = created['child-run']!;
      childKernel.emit((seq) => TurnStarted(seq, 't1'));
      childKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'tool-1',
          const ToolCallItem(
            kind: ToolKind.read,
            target: 'login.dart',
            status: ToolStatus.running,
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.single.status, HandedStatus.running);
      final firstDetail = handed.value.single.detail;
      expect(firstDetail, contains('login.dart'));

      // Single-line streaming AssistantTextItem and bold ThinkingItem tokens
      // must not trigger repeated notifications.
      final beforeTokens = notifications;
      childKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'think-1',
          const ThinkingItem(text: '**Plan', tokens: 0),
          streaming: true,
        ),
      );
      childKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'think-1',
          const ThinkingItem(text: '**Planning', tokens: 0),
          streaming: true,
        ),
      );
      childKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'txt-1',
          const AssistantTextItem('Checking'),
          streaming: true,
        ),
      );
      childKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'txt-1',
          const AssistantTextItem('Checking the auth flow'),
          streaming: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(notifications, beforeTokens);
      expect(handed.value.single.detail, firstDetail);

      // Once line 1 finishes with a newline, detail updates once; subsequent
      // tokens after the newline produce zero extra notifications.
      childKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'txt-1',
          const AssistantTextItem('Checking the auth flow\n'),
          streaming: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.single.detail, 'Checking the auth flow');
      final afterLineOne = notifications;
      expect(afterLineOne, beforeTokens + 1);

      childKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'txt-1',
          const AssistantTextItem('Checking the auth flow\nmore tokens here'),
          streaming: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(notifications, afterLineOne);

      // Moving to a second tool call updates detail cleanly.
      childKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'tool-2',
          const ToolCallItem(
            kind: ToolKind.edit,
            target: 'auth.dart',
            status: ToolStatus.running,
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.single.detail, contains('auth.dart'));
      expect(handed.value.single.detail, isNot(firstDetail));

      // HandedConversation equality and hashCode reflect detail.
      const a = HandedConversation(
        id: 'x',
        title: 'T',
        status: HandedStatus.running,
        detail: 'Read a.dart',
      );
      const b = HandedConversation(
        id: 'x',
        title: 'T',
        status: HandedStatus.running,
        detail: 'Edit b.dart',
      );
      expect(a, isNot(equals(b)));
      expect(a.hashCode, isNot(equals(b.hashCode)));

      // stop(id) cancels the open streaming child; once its turn ends, status
      // settles to done and detail clears.
      expect(childKernel.cancelCount, 0);
      links.stop('child-run');
      expect(childKernel.cancelCount, 1);

      childKernel.emit((seq) => TurnEnded(seq, 't1'));
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.single.status, HandedStatus.done);
      expect(handed.value.single.detail, isNull);

      // Stopping again while no longer streaming is a no-op.
      links.stop('child-run');
      expect(childKernel.cancelCount, 1);

      // Re-running then disposing links stops notifying cleanly.
      childKernel.emit((seq) => TurnStarted(seq, 't2'));
      await Future<void>.delayed(Duration.zero);
      final countBeforeDispose = notifications;
      linksDisposed = true;
      links.dispose();
      childKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'tool-3',
          const ToolCallItem(
            kind: ToolKind.read,
            target: 'after_dispose.dart',
            status: ToolStatus.running,
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(notifications, countBeforeDispose);
    },
  );

  test(
    'regression: turn boundary, leading-newline streaming, unwatchReports + '
    'queue cancel on stop, and listener detach on waiting/archive/dispose',
    () async {
      const projectPath = '/tmp/regression-project';
      final catalog = _StubCatalog([
        SessionRecord(
          id: 'child-1',
          title: 'Child 1',
          updatedAt: DateTime(2026, 12, 1),
          cwd: projectPath,
        ),
        SessionRecord(
          id: 'child-2',
          title: 'Child 2',
          updatedAt: DateTime(2026, 12, 2),
          cwd: projectPath,
        ),
      ]);
      final created = <String?, _DriveKernel>{};
      late final KernelDescriptor kernel;
      kernel = KernelDescriptor(
        id: 'stub',
        label: 'Stub',
        icon: Icons.bolt,
        description: '',
        catalog: catalog,
        create: (context) {
          final k = _DriveKernel(kernel, sessionId: context.resume?.id);
          created[context.resume?.id] = k;
          return k;
        },
      );

      final workspace = Workspace(
        kernels: [kernel],
        projects: [Project('reg', projectPath)],
      );
      addTearDown(workspace.dispose);
      await workspace.load();
      final previousSetting = SessionToolsSetting.current;
      SessionToolsSetting.current = () => true;
      addTearDown(() => SessionToolsSetting.current = previousSetting);
      SessionTools.register(workspace);
      addTearDown(SessionTools.unregister);

      final lead = workspace.create(project: workspace.projects.single);
      final leadKernel = created[null]!..sessionId = 'lead-1';
      final links = WorkspaceSessionLinks(workspace, onOpen: (_) {});
      var linksDisposed = false;
      addTearDown(() {
        if (!linksDisposed) links.dispose();
      });
      final handed = links.handedFrom(lead.session);
      var notifications = 0;
      handed.addListener(() => notifications++);

      // Start following child-1 via session_send so _Reports watches it, and
      // record the session_send step on lead so _Handed tracks child-1.
      final child1 = workspace.threads.firstWhere((t) => t.id == 'child-1');
      child1.session;
      final child1Kernel = created['child-1']!;
      await ClaudeSdkTools.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'session_send',
          'arguments': {'session': 'child-1', 'text': 'turn 1'},
        },
      }, const ClaudeSdkCall(cwd: projectPath, sessionId: 'lead-1'));
      leadKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'send-1',
          const ToolCallItem(
            kind: ToolKind.other,
            target: 'session_send',
            tool: 'session_send',
            input: {'session': 'child-1', 'text': 'turn 1'},
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.map((c) => c.id), ['child-1']);

      // 1. Multi-turn UserMessageItem boundary: turn 1 runs a tool, turn 2
      // starts with a non-queued UserMessageItem -> detail must be null.
      child1Kernel.emit((seq) => TurnStarted(seq, 't1'));
      child1Kernel.emit(
        (seq) =>
            ItemUpserted(seq, 'u1', const UserMessageItem(text: 'first turn')),
      );
      child1Kernel.emit(
        (seq) => ItemUpserted(
          seq,
          'tool-old',
          const ToolCallItem(
            kind: ToolKind.read,
            target: 'stale_prev_turn.dart',
            status: ToolStatus.succeeded,
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.single.detail, contains('stale_prev_turn.dart'));

      // A queued UserMessageItem must NOT cut off the current turn's detail.
      child1Kernel.emit(
        (seq) => ItemUpserted(
          seq,
          'q-live',
          const UserMessageItem(text: 'next queued', queued: true),
        ),
      );
      child1Kernel.emit(
        (seq) => ItemUpserted(
          seq,
          'q-held',
          const UserMessageItem(text: 'held prompt', queued: true, held: true),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.single.detail, contains('stale_prev_turn.dart'));

      // 2. Leading-newline streaming AssistantTextItem must not notify per
      // token and must lock once a non-empty line is closed by `\n`.
      final beforeLeadingNl = notifications;
      child1Kernel.emit(
        (seq) => ItemUpserted(
          seq,
          'a1',
          const AssistantTextItem('\n'),
          streaming: true,
        ),
      );
      child1Kernel.emit(
        (seq) => ItemUpserted(
          seq,
          'a1',
          const AssistantTextItem('\n\nChecking'),
          streaming: true,
        ),
      );
      child1Kernel.emit(
        (seq) => ItemUpserted(
          seq,
          'a1',
          const AssistantTextItem('\n\nChecking auth'),
          streaming: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(notifications, beforeLeadingNl);
      expect(handed.value.single.detail, contains('stale_prev_turn.dart'));

      child1Kernel.emit(
        (seq) => ItemUpserted(
          seq,
          'a1',
          const AssistantTextItem('\n\nChecking auth\n'),
          streaming: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.single.detail, 'Checking auth');
      final afterClosedLine = notifications;
      expect(afterClosedLine, beforeLeadingNl + 1);

      child1Kernel.emit(
        (seq) => ItemUpserted(
          seq,
          'a1',
          const AssistantTextItem('\n\nChecking auth\nstill streaming...'),
          streaming: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(notifications, afterClosedLine);

      // 3. stop(id) suppresses reports + cancels non-held queued turns BEFORE
      // calling stop() (keeping held ones) and prevents auto-reporting back
      // into lead on TurnEnded.
      leadKernel.sentTurns.clear();
      child1Kernel.stopSequence.clear();
      links.stop('child-1');
      await Future<void>.delayed(Duration.zero);
      expect(child1Kernel.cancelCount, 1);
      expect(child1Kernel.cancelledQueued, ['q-live']);
      expect(child1Kernel.stopSequence, ['cancelQueued:q-live', 'cancel']);

      child1Kernel.emit((seq) => TurnEnded(seq, 't1', interrupted: true));
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(leadKernel.sentTurns, isEmpty);
      expect(handed.value.single.status, HandedStatus.done);
      expect(handed.value.single.detail, isNull);

      // Turn 2 starting with a non-queued UserMessageItem must not show turn
      // 1's stale step.
      child1Kernel.emit((seq) => TurnStarted(seq, 't2'));
      child1Kernel.emit(
        (seq) => ItemUpserted(
          seq,
          'u2',
          const UserMessageItem(text: 'brand new turn'),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.single.status, HandedStatus.running);
      expect(handed.value.single.detail, isNull);

      // 4. Transitioning to waiting detaches child listener; further tool
      // calls while waiting do not notify handed listeners.
      child1Kernel.emit(
        (seq) => InteractionRequested(
          seq,
          const QuestionRequest(
            id: 'req-1',
            title: 'Need input',
            questions: [],
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.single.status, HandedStatus.waiting);
      expect(handed.value.single.detail, isNull);
      final afterWaiting = notifications;
      child1Kernel.emit(
        (seq) => ItemUpserted(
          seq,
          'tool-while-waiting',
          const ToolCallItem(
            kind: ToolKind.read,
            target: 'ignored_while_waiting.dart',
            status: ToolStatus.running,
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(notifications, afterWaiting);

      // 5. Archiving a running child detaches its listener cleanly.
      final child2 = workspace.threads.firstWhere((t) => t.id == 'child-2');
      child2.session;
      final child2Kernel = created['child-2']!;
      leadKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'send-2',
          const ToolCallItem(
            kind: ToolKind.other,
            target: 'session_send',
            tool: 'session_send',
            input: {'session': 'child-2', 'text': 'go'},
          ),
        ),
      );
      child2Kernel.emit((seq) => TurnStarted(seq, 't1'));
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.map((c) => c.id), contains('child-2'));

      workspace.setArchived(child2, true);
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.map((c) => c.id), isNot(contains('child-2')));
      final afterArchive = notifications;
      child2Kernel.emit(
        (seq) => ItemUpserted(
          seq,
          'tool-after-archive',
          const ToolCallItem(
            kind: ToolKind.read,
            target: 'ignored_after_archive.dart',
            status: ToolStatus.running,
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(notifications, afterArchive);

      // 6. Deleting/disposing a running child session detaches its listener
      // and leaves stop/dispose safe.
      child1Kernel.emit((seq) => InteractionResolved(seq, 'req-1'));
      await Future<void>.delayed(Duration.zero);
      expect(handed.value.single.status, HandedStatus.running);
      final child1Session = child1.session;
      workspace.delete(child1);
      await Future<void>.delayed(Duration.zero);
      expect(child1Session.isDisposed, isTrue);
      expect(handed.value, isEmpty);
      links.stop('child-1');
      linksDisposed = true;
      links.dispose();
    },
  );

  test(
    'stop(id) on a session_new child suppresses auto-report while preserving '
    'idle kernel release',
    () async {
      const projectPath = '/tmp/idle-release-project';
      final catalog = _StubCatalog(const []);
      final created = <_DriveKernel>[];
      late final KernelDescriptor kernel;
      kernel = KernelDescriptor(
        id: 'stub',
        label: 'Stub',
        icon: Icons.bolt,
        description: '',
        catalog: catalog,
        create: (context) {
          final k = _DriveKernel(kernel, sessionId: context.resume?.id);
          created.add(k);
          return k;
        },
      );

      final workspace = Workspace(
        kernels: [kernel],
        projects: [Project('rel', projectPath)],
      );
      addTearDown(workspace.dispose);
      await workspace.load();
      final previousSetting = SessionToolsSetting.current;
      SessionToolsSetting.current = () => true;
      addTearDown(() => SessionToolsSetting.current = previousSetting);
      final previousDelay = SessionTools.backgroundIdleReleaseDelay;
      SessionTools.backgroundIdleReleaseDelay = const Duration(
        milliseconds: 40,
      );
      addTearDown(
        () => SessionTools.backgroundIdleReleaseDelay = previousDelay,
      );
      SessionTools.register(workspace);
      addTearDown(SessionTools.unregister);

      workspace.create(project: workspace.projects.single);
      final leadKernel = created.first..sessionId = 'lead-rel';
      final links = WorkspaceSessionLinks(workspace, onOpen: (_) {});
      addTearDown(links.dispose);

      // Spawn child via session_new so _Reports owns its background release.
      final res = await ClaudeSdkTools.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'session_new',
          'arguments': {'text': 'run task', 'title': 'BgChild'},
        },
      }, const ClaudeSdkCall(cwd: projectPath, sessionId: 'lead-rel'));
      final text =
          (((res['result'] as Map)['content'] as List).single as Map)['text']
              as String;
      final childId = RegExp(r'^Started: (\S+)').firstMatch(text)![1]!;
      final child = SessionTools.threadOf(workspace, childId)!;
      final childKernel = created.last..sessionId = childId;

      childKernel.emit((seq) => TurnStarted(seq, 't1'));
      await Future<void>.delayed(Duration.zero);
      expect(child.session.isStreaming, isTrue);

      // Stop from strip: suppresses report AND keeps _backgroundOwned alive.
      leadKernel.sentTurns.clear();
      links.stop(childId);
      expect(childKernel.cancelCount, 1);
      childKernel.emit((seq) => TurnEnded(seq, 't1', interrupted: true));

      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(leadKernel.sentTurns, isEmpty);
      expect(childKernel.releaseCount, greaterThan(0));
    },
  );
}
