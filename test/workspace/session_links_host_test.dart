import 'dart:async';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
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

class _DriveKernel implements AgentKernel {
  _DriveKernel(this.descriptor, {this.sessionId});

  @override
  final KernelDescriptor descriptor;

  final _events = StreamController<KernelEvent>.broadcast();
  int _seq = 0;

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
}
