import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/thread_tag.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Catalog implements SessionCatalog {
  _Catalog(this.records);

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

SessionRecord _session(String id, String title) => SessionRecord(
  id: id,
  title: title,
  updatedAt: DateTime(2026, 12, 1),
  cwd: '/tmp/project',
);

KernelDescriptor _kernel(_Catalog catalog) {
  late final KernelDescriptor descriptor;
  descriptor = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.auto_awesome_rounded,
    description: '',
    catalog: catalog,
    create: (context) => ClaudeCodeKernel(
      descriptor,
      context,
      start: MockClaudeCodeTransport.start,
    ),
  );
  return descriptor;
}

void main() {
  group('ThreadTag', () {
    test('roundtrips color-only and labeled tags through JSON', () {
      const dot = ThreadTag(id: 't1', color: 'charts.red');
      expect(dot.isColorOnly, isTrue);
      expect(dot.hasLabel, isFalse);
      expect(dot.toJson(), {'id': 't1', 'color': 'charts.red'});
      expect(ThreadTag.fromJson(dot.toJson()), dot);

      const labeled = ThreadTag(id: 't2', label: 'Bug', color: 'charts.blue');
      expect(labeled.isColorOnly, isFalse);
      expect(labeled.hasLabel, isTrue);
      expect(labeled.toJson(), {
        'id': 't2',
        'label': 'Bug',
        'color': 'charts.blue',
      });
      expect(ThreadTag.fromJson(labeled.toJson()), labeled);

      const neutral = ThreadTag(id: 't3', label: 'Draft');
      expect(neutral.toJson(), {'id': 't3', 'label': 'Draft'});
      expect(ThreadTag.fromJson(neutral.toJson()), neutral);
    });

    test(
      'trims label whitespace, supports copyWith, and rejects invalid JSON',
      () {
        expect(
          ThreadTag.fromJson({
            'id': 't1',
            'label': '  Urgent  ',
            'color': 'charts.orange',
          }),
          const ThreadTag(id: 't1', label: 'Urgent', color: 'charts.orange'),
        );
        expect(
          ThreadTag.fromJson({
            'id': 't1',
            'label': '   ',
            'color': 'charts.green',
          })?.isColorOnly,
          isTrue,
        );
        expect(ThreadTag.fromJson({'id': ''}), isNull);
        expect(ThreadTag.fromJson({'label': 'No id'}), isNull);
        expect(ThreadTag.fromJson('bad'), isNull);

        const original = ThreadTag(id: 't1', label: 'Bug', color: 'charts.red');
        expect(
          original.copyWith(label: '  Fix  '),
          const ThreadTag(id: 't1', label: 'Fix', color: 'charts.red'),
        );
        expect(
          original.copyWith(label: '   ', color: null),
          const ThreadTag(id: 't1', label: '', color: null),
        );
      },
    );
  });

  group('Workspace thread tags', () {
    test('persists definitions and thread links across reload', () async {
      final store = MemoryPreferenceStore();
      final catalog = _Catalog([
        _session('s1', 'First'),
        _session('s2', 'Second'),
      ]);

      final workspace = Workspace(
        kernels: [_kernel(catalog)],
        preferences: store,
      );
      addTearDown(workspace.dispose);
      await workspace.load();

      final t1 = workspace.threads.firstWhere((t) => t.id == 's1');
      final t2 = workspace.threads.firstWhere((t) => t.id == 's2');

      final redDot = workspace.createThreadTag(
        color: 'charts.red',
        attachTo: [t1],
      );
      final bugTag = workspace.createThreadTag(
        label: '  Bug  ',
        color: 'charts.blue',
        attachTo: [t1, t2],
      );

      expect(redDot.isColorOnly, isTrue);
      expect(bugTag.label, 'Bug');
      expect(workspace.tagsOf(t1), [redDot, bugTag]);
      expect(workspace.tagsOf(t2), [bugTag]);
      expect(workspace.hasThreadTag(t1, redDot.id), isTrue);
      expect(workspace.hasThreadTag(t2, redDot.id), isFalse);

      // Reload into a fresh Workspace over the same preference store.
      final restored = Workspace(
        kernels: [_kernel(catalog)],
        preferences: store,
      );
      addTearDown(restored.dispose);
      await restored.load();

      final r1 = restored.threads.firstWhere((t) => t.id == 's1');
      final r2 = restored.threads.firstWhere((t) => t.id == 's2');
      expect(restored.threadTags, [redDot, bugTag]);
      expect(restored.tagsOf(r1), [redDot, bugTag]);
      expect(restored.tagsOf(r2), [bugTag]);
    });

    test(
      'editing a tag updates every linked thread live and persists',
      () async {
        final store = MemoryPreferenceStore();
        final catalog = _Catalog([
          _session('s1', 'First'),
          _session('s2', 'Second'),
        ]);

        final workspace = Workspace(
          kernels: [_kernel(catalog)],
          preferences: store,
        );
        addTearDown(workspace.dispose);
        await workspace.load();

        final t1 = workspace.threads.firstWhere((t) => t.id == 's1');
        final t2 = workspace.threads.firstWhere((t) => t.id == 's2');

        final tag = workspace.createThreadTag(
          label: 'WIP',
          color: 'charts.yellow',
          attachTo: [t1, t2],
        );

        // Update text and color: both linked threads immediately reflect it.
        expect(
          workspace.updateThreadTag(
            tag.id,
            label: 'Ready',
            color: 'charts.green',
          ),
          isTrue,
        );
        expect(workspace.tagsOf(t1).single.label, 'Ready');
        expect(workspace.tagsOf(t1).single.color, 'charts.green');
        expect(workspace.tagsOf(t2).single.label, 'Ready');
        expect(workspace.tagsOf(t2).single.color, 'charts.green');

        // Clearing label converts text tag cleanly to a pure color dot tag.
        expect(
          workspace.updateThreadTag(
            tag.id,
            label: '   ',
            color: 'charts.purple',
          ),
          isTrue,
        );
        expect(workspace.tagsOf(t1).single.isColorOnly, isTrue);
        expect(workspace.tagsOf(t1).single.color, 'charts.purple');

        final restored = Workspace(
          kernels: [_kernel(catalog)],
          preferences: store,
        );
        addTearDown(restored.dispose);
        await restored.load();
        final r1 = restored.threads.firstWhere((t) => t.id == 's1');
        expect(restored.tagsOf(r1).single.isColorOnly, isTrue);
        expect(restored.tagsOf(r1).single.color, 'charts.purple');
      },
    );

    test('deleting a tag cascades cleanup across all threads', () async {
      final store = MemoryPreferenceStore();
      final catalog = _Catalog([
        _session('s1', 'First'),
        _session('s2', 'Second'),
      ]);

      final workspace = Workspace(
        kernels: [_kernel(catalog)],
        preferences: store,
      );
      addTearDown(workspace.dispose);
      await workspace.load();

      final t1 = workspace.threads.firstWhere((t) => t.id == 's1');
      final t2 = workspace.threads.firstWhere((t) => t.id == 's2');

      final a = workspace.createThreadTag(
        label: 'A',
        color: 'charts.red',
        attachTo: [t1, t2],
      );
      final b = workspace.createThreadTag(color: 'charts.blue', attachTo: [t1]);

      expect(workspace.deleteThreadTag(a.id), isTrue);
      expect(workspace.deleteThreadTag(a.id), isFalse);
      expect(workspace.threadTags, [b]);
      expect(workspace.tagsOf(t1), [b]);
      expect(workspace.tagsOf(t2), isEmpty);

      final saved = await store.read();
      expect((saved['threadTagLinks'] as Map).keys, ['s1']);
    });

    test(
      'deleting a thread removes its tag link while preserving tag definitions',
      () async {
        final store = MemoryPreferenceStore();
        final catalog = _Catalog([
          _session('s1', 'First'),
          _session('s2', 'Second'),
        ]);

        final workspace = Workspace(
          kernels: [_kernel(catalog)],
          preferences: store,
        );
        addTearDown(workspace.dispose);
        await workspace.load();

        final t1 = workspace.threads.firstWhere((t) => t.id == 's1');
        final tag = workspace.createThreadTag(
          label: 'Keep',
          color: 'charts.green',
          attachTo: [t1],
        );

        workspace.delete(t1);
        expect(workspace.threadTags, [tag]);
        final saved = await store.read();
        expect(saved.containsKey('threadTagLinks'), isFalse);
      },
    );

    test('forgetting gone sessions prunes stale links without deleting tag definitions', () async {
      final store = MemoryPreferenceStore({
        'threadTags': [
          {'id': 't1', 'label': 'Saved', 'color': 'charts.blue'},
        ],
        'threadTagLinks': {
          's1': ['t1'],
          'gone-session': ['t1'],
        },
      });
      final catalog = _Catalog([_session('s1', 'First')]);

      final workspace = Workspace(
        kernels: [_kernel(catalog)],
        preferences: store,
      );
      addTearDown(workspace.dispose);
      await workspace.load();

      expect(workspace.threadTags, hasLength(1));
      final saved = await store.read();
      expect(saved['threadTagLinks'], {
        's1': ['t1'],
      });
    });

    test(
      'supports toggle, batch apply, clear, and unsaved new threads',
      () async {
        final store = MemoryPreferenceStore();
        final catalog = _Catalog([
          _session('s1', 'First'),
          _session('s2', 'Second'),
        ]);

        final workspace = Workspace(
          kernels: [_kernel(catalog)],
          preferences: store,
        );
        addTearDown(workspace.dispose);
        await workspace.load();

        final t1 = workspace.threads.firstWhere((t) => t.id == 's1');
        final t2 = workspace.threads.firstWhere((t) => t.id == 's2');
        final fresh = workspace.create(project: t1.project);
        expect(fresh.id, isNull);

        final tag = workspace.createThreadTag(label: 'P0', color: 'charts.red');
        workspace.setThreadTagAll([t1, t2, fresh], tag.id, true);
        expect(workspace.hasThreadTag(t1, tag.id), isTrue);
        expect(workspace.hasThreadTag(t2, tag.id), isTrue);
        expect(workspace.hasThreadTag(fresh, tag.id), isTrue);

        workspace.toggleThreadTag(t2, tag.id);
        expect(workspace.hasThreadTag(t2, tag.id), isFalse);

        workspace.clearThreadTags([t1, fresh]);
        expect(workspace.tagsOf(t1), isEmpty);
        expect(workspace.tagsOf(fresh), isEmpty);
      },
    );

    test(
      'migrates pending tags once a new conversation receives its session id',
      () async {
        final store = MemoryPreferenceStore();
        final catalog = _Catalog([_session('s1', 'First')]);

        final workspace = Workspace(
          kernels: [_kernel(catalog)],
          preferences: store,
        );
        addTearDown(workspace.dispose);
        await workspace.load();

        final fresh = workspace.create(project: workspace.projects.first);
        expect(fresh.id, isNull);
        final tag = workspace.createThreadTag(
          label: 'Fresh',
          color: 'charts.purple',
          attachTo: [fresh],
        );
        expect(workspace.tagsOf(fresh), [tag]);

        // Send a message so MockClaudeCodeTransport assigns a session id.
        fresh.session.send(const ComposerMessage(text: 'hello'));
        for (var i = 0; i < 40 && fresh.id == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        final sid = fresh.id;
        expect(sid, isNotNull);
        expect(workspace.tagsOf(fresh), [tag]);
        final saved = await store.read();
        expect((saved['threadTagLinks'] as Map)[sid], [tag.id]);
        fresh.session.stop();
      },
    );

    test('sidebarTagFilter supports All, multi-select union, fallback on last uncheck, and auto-prunes deleted tags', () async {
      final store = MemoryPreferenceStore();
      final catalog = _Catalog([
        _session('s1', 'First'),
        _session('s2', 'Second'),
        _session('s3', 'Third'),
      ]);

      final workspace = Workspace(
        kernels: [_kernel(catalog)],
        preferences: store,
      );
      addTearDown(workspace.dispose);
      await workspace.load();

      final t1 = workspace.threads.firstWhere((t) => t.record?.id == 's1');
      final t2 = workspace.threads.firstWhere((t) => t.record?.id == 's2');
      final t3 = workspace.threads.firstWhere((t) => t.record?.id == 's3');

      final bug = workspace.createThreadTag(
        label: 'Bug',
        color: 'charts.red',
        attachTo: [t1],
      );
      final ship = workspace.createThreadTag(
        label: 'Ship',
        color: 'charts.green',
        attachTo: [t2],
      );

      // Initial "All" matches tagged and untagged threads alike.
      expect(workspace.hasSidebarTagFilter, isFalse);
      expect(workspace.sidebarTagFilter, isEmpty);
      expect(workspace.matchesSidebarTagFilter(t1), isTrue);
      expect(workspace.matchesSidebarTagFilter(t2), isTrue);
      expect(workspace.matchesSidebarTagFilter(t3), isTrue);

      // Unknown tag ids are ignored.
      workspace.toggleSidebarTagFilter('nonexistent');
      expect(workspace.hasSidebarTagFilter, isFalse);

      // Single select -> narrows to matching tag only.
      workspace.toggleSidebarTagFilter(bug.id);
      expect(workspace.sidebarTagFilter, {bug.id});
      expect(workspace.matchesSidebarTagFilter(t1), isTrue);
      expect(workspace.matchesSidebarTagFilter(t2), isFalse);
      expect(workspace.matchesSidebarTagFilter(t3), isFalse);

      // Multi-select -> OR union across selected tags.
      workspace.toggleSidebarTagFilter(ship.id);
      expect(workspace.sidebarTagFilter, {bug.id, ship.id});
      expect(workspace.matchesSidebarTagFilter(t1), isTrue);
      expect(workspace.matchesSidebarTagFilter(t2), isTrue);
      expect(workspace.matchesSidebarTagFilter(t3), isFalse);

      // Deleting one of multiple active tags keeps the remaining active tag.
      workspace.deleteThreadTag(bug.id);
      expect(workspace.sidebarTagFilter, {ship.id});
      expect(workspace.matchesSidebarTagFilter(t1), isFalse);
      expect(workspace.matchesSidebarTagFilter(t2), isTrue);

      // Deleting the last active tag automatically falls back to "All".
      workspace.deleteThreadTag(ship.id);
      expect(workspace.hasSidebarTagFilter, isFalse);
      expect(workspace.matchesSidebarTagFilter(t1), isTrue);
      expect(workspace.matchesSidebarTagFilter(t3), isTrue);

      // Re-create tag: toggling off last active tag and clearSidebarTagFilter both restore "All".
      final docs = workspace.createThreadTag(
        label: 'Docs',
        color: 'charts.blue',
        attachTo: [t1],
      );
      workspace.toggleSidebarTagFilter(docs.id);
      expect(workspace.hasSidebarTagFilter, isTrue);
      workspace.toggleSidebarTagFilter(docs.id);
      expect(workspace.hasSidebarTagFilter, isFalse);

      workspace.toggleSidebarTagFilter(docs.id);
      workspace.clearSidebarTagFilter();
      expect(workspace.hasSidebarTagFilter, isFalse);
    });
  });
}
