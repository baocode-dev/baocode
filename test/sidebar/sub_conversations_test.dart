// Sub-conversations (those an agent started: delegated children and
// orchestrator workers) in the sidebar: nested under their parent, folded,
// with their count; listed nowhere on their own.

import 'dart:convert';
import 'dart:io';

import 'package:bao_link/bao_link.dart';
import 'package:baocode/ide/ide_list.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_storage_io.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/link/workspace_bridge.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _cwd = '/tmp/alpha';

/// As Claude Code's catalog: no worker is listed, only read when asked for by
/// id.
class _Catalog implements SessionCatalog, ReadsNamedSessions {
  _Catalog(this.kept);

  final List<SessionRecord> kept;

  static bool _isWorker(SessionRecord record) =>
      record.id.startsWith('w-') || record.id.startsWith('run-');

  @override
  Future<List<ProjectRecord>> projects() async => [
    ProjectRecord(
      path: _cwd,
      sessions: [
        for (final record in kept)
          if (!_isWorker(record)) record,
      ],
    ),
  ];

  @override
  Future<List<SessionRecord>> sessionsNamed(Set<String> ids) async => [
    for (final record in kept)
      if (ids.contains(record.id)) record,
  ];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => const [];

  /// The sessions deleted, by every catalog of this test.
  static final deleted = <String>[];

  @override
  Future<void> delete(String id) async => deleted.add(id);
}

/// The mock CLI, telling the id it was resumed by, as Claude Code does (the
/// mock has one of its own, the same for every conversation).
class _Resumed implements ClaudeCodeTransport {
  _Resumed(this._cli, this._id);

  final ClaudeCodeTransport _cli;
  final String? _id;

  @override
  Stream<Map<String, Object?>> get messages => _cli.messages.map(
    (message) => switch (_id) {
      final id? when message.containsKey('session_id') => {
        ...message,
        'session_id': id,
      },
      _ => message,
    },
  );

  @override
  void write(Map<String, Object?> message) => _cli.write(message);

  @override
  void close() => _cli.close();

  @override
  Future<void> get exited => _cli.exited;
}

SessionRecord _record(String id, String title, int minutesAgo) => SessionRecord(
  id: id,
  title: title,
  updatedAt: DateTime.now().subtract(Duration(minutes: minutesAgo)),
  cwd: _cwd,
);

/// A parent, a conversation with nothing under it, and three workers of the
/// parent's, the first started first.
List<SessionRecord> _kept() => [
  _record('parent', 'Parent thread', 1),
  _record('plain', 'Plain thread', 2),
  _record('w-1', 'Worker 1', 30),
  _record('w-2', 'Worker 2', 20),
  _record('w-3', 'Worker 3', 10),
];

/// What the app kept: [workers] are the parent's.
Map<String, Object?> _state({
  List<String> workers = const ['w-1', 'w-2', 'w-3'],
  Map<String, Object?> sidebar = const {},
}) => {
  'sidebar': {
    'orchestratorWorkers': workers,
    'orchestratorParents': {for (final id in workers) id: 'parent'},
    ...sidebar,
  },
};

Workspace _workspace(List<SessionRecord> kept, Map<String, Object?> state) {
  late final KernelDescriptor claude;
  claude = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.auto_awesome_rounded,
    description: '',
    catalog: _Catalog(kept),
    create: (context) => ClaudeCodeKernel(
      claude,
      context,
      start: (launch) async =>
          _Resumed(await MockClaudeCodeTransport.start(launch), launch.resume),
      readHistory: (session) async => const [],
    ),
  );
  return Workspace(
    kernels: [claude],
    preferences: MemoryPreferenceStore(state),
  );
}

/// Whether [state] configures orchestrator workers: none kept is asked for
/// when none is (see [Workspace.load]).
bool _configuresWorkers(Map<String, Object?>? state) {
  final workers =
      (state?['sidebar'] as Map<String, Object?>?)?['orchestratorWorkers'];
  return workers is List<Object?> && workers.isNotEmpty;
}

Future<Workspace> _pump(
  WidgetTester tester, {
  List<SessionRecord>? kept,
  Map<String, Object?>? state,
}) async {
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final configured = state ?? _state();
  final workspace = _workspace(kept ?? _kept(), configured);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 300,
          child: Sidebar(workspace: workspace, onCollapse: () {}),
        ),
      ),
    ),
  );
  await tester.runAsync(workspace.load);
  // The workers kept are counted once load is over, not waited for (see
  // Workspace.load): wait for that count, as the restart test below does,
  // or the assertions here could run before the read is back.
  if (_configuresWorkers(configured)) {
    await tester.runAsync(() async {
      for (var i = 0; i < 100; i++) {
        if (workspace.subConversations().unloaded.isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
  }
  await tester.pump();
  return workspace;
}

AgentThread _thread(Workspace workspace, String id) =>
    workspace.threads.firstWhere((thread) => thread.record?.id == id);

bool _loaded(Workspace workspace, String id) =>
    workspace.threads.any((thread) => thread.record?.id == id);

Finder _inSidebar(Finder finder) =>
    find.descendant(of: find.byType(Sidebar), matching: finder);

Finder _title(String title) => _inSidebar(find.text(title));

Finder _row(String title) =>
    find.ancestor(of: _title(title), matching: find.byType(IdeListRow));

Finder _inRow(String title, Finder finder) =>
    find.descendant(of: _row(title), matching: finder);

/// The folded row's tag, saying how many are under it.
Finder _tag(String title) =>
    _inRow(title, find.byIcon(Codicons.commentDiscussion));

/// Past the row's wait for a second click.
Future<void> _click(
  WidgetTester tester,
  Finder finder, {
  int buttons = kPrimaryButton,
}) async {
  await tester.tap(finder, buttons: buttons);
  await tester.pump(const Duration(milliseconds: 400));
}

Future<TestGesture> _hover(WidgetTester tester, String title) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  await mouse.moveTo(tester.getCenter(_row(title)));
  await tester.pump();
  return mouse;
}

Future<void> _leave(WidgetTester tester, TestGesture mouse) async {
  await mouse.removePointer();
  await tester.pump(const Duration(seconds: 2));
}

/// Stops every agent, its timers run out.
Future<void> _stopAll(WidgetTester tester, Workspace workspace) async {
  for (final thread in workspace.threads) {
    if (thread.isOpen) thread.session.stop();
  }
  await tester.pump(const Duration(seconds: 2));
}

/// Picks Delete in the menu of [title]'s row.
Future<void> _delete(WidgetTester tester, String title) async {
  await _click(tester, _title(title), buttons: kSecondaryButton);
  await _click(tester, find.text('Delete'));
}

/// Past the time a deletion can be called off.
Future<void> _done(WidgetTester tester) async {
  await tester.pump(Workspace.deleteDelay);
  await tester.pump(const Duration(seconds: 2));
}

void main() {
  setUp(_Catalog.deleted.clear);

  for (final unfolded in [false, true]) {
    testWidgets('a parent deleted takes its workers with it and says how many, '
        '${unfolded ? 'unfolded' : 'never unfolded'}', (tester) async {
      final workspace = await _pump(tester);
      if (unfolded) await _click(tester, _tag('Parent thread'));

      await _delete(tester, 'Parent thread');
      expect(
        find.text('With 3 sub-conversations: Deleted “Parent thread”'),
        findsOneWidget,
      );
      expect(_title('Parent thread'), findsNothing);
      for (var i = 1; i <= 3; i++) {
        expect(_title('Worker $i'), findsNothing);
      }
      expect(_Catalog.deleted, isEmpty);
      await _done(tester);
      expect(
        _Catalog.deleted,
        unorderedEquals(['parent', 'w-1', 'w-2', 'w-3']),
      );
      expect(_title('Plain thread'), findsOneWidget);
      await _stopAll(tester, workspace);
    });
  }

  testWidgets('a parent\'s deletion called off leaves it and its workers', (
    tester,
  ) async {
    final workspace = await _pump(tester);
    await _delete(tester, 'Parent thread');
    await _click(tester, find.text('Undo'));
    await _done(tester);

    expect(_Catalog.deleted, isEmpty);
    expect(_inRow('Parent thread', find.text('3')), findsOneWidget);
    // Counted for the note, not made threads of: still lazy.
    expect(_loaded(workspace, 'w-1'), isFalse);
    expect(_title('Worker 1'), findsNothing);
    await _stopAll(tester, workspace);
  });

  testWidgets('one sub-conversation deleted goes at once, alone', (
    tester,
  ) async {
    final workspace = await _pump(tester);
    await _click(tester, _tag('Parent thread'));

    await _delete(tester, 'Worker 2');
    expect(find.text('Deleted “Worker 2”'), findsOneWidget);
    expect(_title('Worker 2'), findsNothing);
    expect(_title('Worker 1'), findsOneWidget);
    await _done(tester);
    expect(_Catalog.deleted, ['w-2']);
    expect(_title('Worker 2'), findsNothing);
    expect(_title('Worker 3'), findsOneWidget);
    await _stopAll(tester, workspace);
  });

  testWidgets('after a restart, folded with their count and not loaded; '
      'unfolded, listed under the parent; one opens', (tester) async {
    final workspace = await _pump(tester);

    expect(_title('Parent thread'), findsOneWidget);
    expect(_tag('Parent thread'), findsOneWidget);
    expect(_inRow('Parent thread', find.text('3')), findsOneWidget);
    for (var i = 1; i <= 3; i++) {
      expect(_title('Worker $i'), findsNothing);
      expect(_loaded(workspace, 'w-$i'), isFalse);
    }

    await _click(tester, _tag('Parent thread'));
    final parent = tester.getTopLeft(_title('Parent thread'));
    final places = [
      for (var i = 1; i <= 3; i++) tester.getTopLeft(_title('Worker $i')),
    ];
    for (final place in places) {
      expect(place.dx, greaterThan(parent.dx));
      expect(place.dy, greaterThan(parent.dy));
    }
    // The first started first.
    expect(places[0].dy, lessThan(places[1].dy));
    expect(places[1].dy, lessThan(places[2].dy));
    expect(_tag('Parent thread'), findsNothing);

    await _click(tester, _title('Worker 2'));
    expect(workspace.current, same(_thread(workspace, 'w-2')));

    // Folded again, only the one shown stays, as an aside does.
    final mouse = await _hover(tester, 'Parent thread');
    await _click(
      tester,
      _inRow('Parent thread', find.byIcon(Icons.chevron_right_rounded)),
    );
    await _leave(tester, mouse);
    expect(_title('Worker 2'), findsOneWidget);
    expect(_title('Worker 1'), findsNothing);
    expect(_title('Worker 3'), findsNothing);
    await _stopAll(tester, workspace);
  });

  testWidgets('a conversation with nothing under it is as it was', (
    tester,
  ) async {
    final workspace = await _pump(tester);

    expect(_tag('Plain thread'), findsNothing);
    final mouse = await _hover(tester, 'Plain thread');
    expect(
      _inRow('Plain thread', find.byIcon(Icons.chevron_right_rounded)),
      findsNothing,
    );
    expect(
      _inRow('Plain thread', find.byIcon(Icons.push_pin_outlined)),
      findsOneWidget,
    );
    expect(
      _inRow('Plain thread', find.byIcon(Icons.inventory_2_outlined)),
      findsOneWidget,
    );
    await _leave(tester, mouse);
    await _stopAll(tester, workspace);
  });

  testWidgets('a sub-conversation is not pinned or archived on its own; its '
      'parent archived, it is under it in the archived ones', (tester) async {
    final workspace = await _pump(tester);
    await _click(tester, _tag('Parent thread'));

    final mouse = await _hover(tester, 'Worker 1');
    expect(
      _inRow('Worker 1', find.byIcon(Icons.push_pin_outlined)),
      findsNothing,
    );
    expect(
      _inRow('Worker 1', find.byIcon(Icons.inventory_2_outlined)),
      findsNothing,
    );
    await _leave(tester, mouse);
    await _click(tester, _title('Worker 1'), buttons: kSecondaryButton);
    expect(find.text('Rename'), findsOneWidget);
    expect(find.text('Pin'), findsNothing);
    expect(find.text('Archive'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(seconds: 1));

    final parent = _thread(workspace, 'parent');
    workspace.setArchived(parent, true);
    await tester.pump();
    expect(_title('Parent thread'), findsNothing);
    expect(_title('Worker 1'), findsNothing);
    // One archived: the workers go with it, not counted on their own.
    expect(_inSidebar(find.text('Archived · 1')), findsOneWidget);

    workspace.showArchived = true;
    await tester.pump(const Duration(seconds: 1));
    final at = tester.getTopLeft(_title('Parent thread'));
    for (var i = 1; i <= 3; i++) {
      expect(tester.getTopLeft(_title('Worker $i')).dy, greaterThan(at.dy));
    }

    workspace.setArchived(parent, false);
    await tester.pump(const Duration(seconds: 1));
    expect(_title('Worker 1'), findsOneWidget);
    await _stopAll(tester, workspace);
  });

  testWidgets('archived before this run, its workers are under it there', (
    tester,
  ) async {
    final workspace = await _pump(
      tester,
      state: _state(
        sidebar: {
          'archived': ['parent'],
          'showArchived': true,
        },
      ),
    );

    expect(_tag('Parent thread'), findsOneWidget);
    expect(_title('Worker 1'), findsNothing);
    await _click(tester, _tag('Parent thread'));
    for (var i = 1; i <= 3; i++) {
      expect(_title('Worker $i'), findsOneWidget);
    }
    // Loaded, they are still not counted on their own.
    workspace.showArchived = false;
    await tester.pump(const Duration(seconds: 1));
    expect(_inSidebar(find.text('Archived · 1')), findsOneWidget);
    await _stopAll(tester, workspace);
  });

  testWidgets('a hundred workers stay folded; unfolded, only the rows in view '
      'are built', (tester) async {
    final ids = [for (var i = 0; i < 100; i++) 'w-$i'];
    final workspace = await _pump(
      tester,
      kept: [
        ..._kept().take(2),
        for (final (i, id) in ids.indexed) _record(id, 'Run $i', 200 - i),
      ],
      state: _state(workers: ids),
    );

    expect(_inRow('Parent thread', find.text('100')), findsOneWidget);
    expect(_title('Run 0'), findsNothing);
    // None made a thread of until unfolded.
    expect(workspace.threads.length, lessThan(10));

    await _click(tester, _tag('Parent thread'));
    expect(_title('Run 0'), findsOneWidget);
    expect(_title('Run 99'), findsNothing);
    expect(
      tester.widgetList(_inSidebar(find.byType(IdeListRow))).length,
      lessThan(60),
    );
    await _stopAll(tester, workspace);
  });

  testWidgets('workers started in this run are folded as they come, one row '
      'for each session', (tester) async {
    final ids = ['run-1', 'run-2'];
    // Already known as workers: nothing to record beside the preferences.
    final workspace = await _pump(
      tester,
      kept: _kept().take(2).toList(),
      state: {
        'sidebar': {'orchestratorWorkers': ids},
      },
    );
    final parent = _thread(workspace, 'parent');
    // The second of them twice, as one revived is.
    for (final id in [...ids, 'run-2']) {
      workspace.startAgent(
        parent.project,
        resume: _record(id, 'Started $id', 0),
        hideFromSidebar: true,
        parentSessionId: 'parent',
      );
    }
    await tester.pump(const Duration(seconds: 1));

    expect(_inRow('Parent thread', find.text('2')), findsOneWidget);
    expect(_title('Started run-1'), findsNothing);
    await _click(tester, _tag('Parent thread'));
    expect(_title('Started run-1'), findsOneWidget);
    expect(_title('Started run-2'), findsOneWidget);
    await _stopAll(tester, workspace);
  });

  testWidgets('a delegated child from before is folded under its parent, and '
      'can still be detached', (tester) async {
    final workspace = await _pump(
      tester,
      kept: [..._kept().take(2), _record('child', 'Delegated child', 5)],
      state: {
        'sidebar': {
          'asides': {
            'child': {'parent': 'parent', 'from': 'parent'},
          },
        },
      },
    );

    expect(_inRow('Parent thread', find.text('1')), findsOneWidget);
    expect(_title('Delegated child'), findsNothing);
    await _click(tester, _tag('Parent thread'));
    expect(_title('Delegated child'), findsOneWidget);
    await _click(tester, _title('Delegated child'), buttons: kSecondaryButton);
    expect(find.text('Detach from Conversation'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _stopAll(tester, workspace);
  });

  test(
    'a worker Claude Code\'s catalog hides is read for its parent',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final temp = await Directory.systemTemp.createTemp('sub_conversations');
      addTearDown(() => temp.delete(recursive: true));
      const parentId = '10000000-0000-4000-8000-000000000001';
      const workerId = '20000000-0000-4000-8000-000000000001';
      final sessions = Directory('${temp.path}/projects/work')
        ..createSync(recursive: true);
      void write(String id, String title, String said) {
        File('${sessions.path}/$id.jsonl').writeAsStringSync(
          [
            {'type': 'custom-title', 'customTitle': title, 'sessionId': id},
            {
              'type': 'user',
              'message': {'role': 'user', 'content': said},
              'uuid': id,
              'timestamp': '2026-12-31T00:00:00.000Z',
              'cwd': temp.path,
              'sessionId': id,
            },
          ].map((line) => '${jsonEncode(line)}\n').join(),
        );
      }

      write(parentId, 'The parent', 'Do the thing.');
      write(
        workerId,
        'tester',
        'You are tester, a worker in a BaoCode cross-agent orchestration team.',
      );
      final storage = ClaudeStorage(
        configDir: temp.path,
        cacheFile: '${temp.path}/cache.json',
      );
      final listed = [
        for (final project in await storage.projects())
          for (final session in project.sessions) session.id,
      ];
      expect(listed, [parentId]);

      late final KernelDescriptor claude;
      claude = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        catalog: storage,
        create: (context) => ClaudeCodeKernel(
          claude,
          context,
          start: MockClaudeCodeTransport.start,
        ),
      );
      final workspace = Workspace(
        kernels: [claude],
        preferences: MemoryPreferenceStore({
          'sidebar': {
            'orchestratorWorkers': [workerId],
            'orchestratorParents': {
              workerId: parentId,
              // Noted before the worker's session had an id.
              'new-abc-1': parentId,
            },
          },
        }),
      );
      addTearDown(workspace.dispose);
      await workspace.load();
      for (var i = 0; i < 100; i++) {
        if (workspace.subConversations().unloaded.isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final parent = _thread(workspace, parentId);
      expect(workspace.subConversations().unloaded, {parent: 1});

      workspace.toggleSubConversations(parent);
      final worker = workspace.subConversations().loaded[parent]!.single;
      expect(worker.title, 'tester');
      expect(worker.record!.cwd, temp.path);
      expect(worker.project, parent.project);
      expect(workspace.listsInSidebar(worker), isFalse);
    },
  );

  test(
    'the phone and the assistants list none of them, unfolded or not',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final workspace = _workspace(_kept(), _state());
      addTearDown(workspace.dispose);
      await workspace.load();
      await pumpEventQueue();
      workspace.toggleSubConversations(_thread(workspace, 'parent'));
      final workers = [for (var i = 1; i <= 3; i++) _thread(workspace, 'w-$i')];
      // What the assistants', the scheduler's and the phone's lists ask.
      for (final worker in workers) {
        expect(workspace.listsInSidebar(worker), isFalse);
        expect(workspace.isVisibleInSidebar(worker), isFalse);
      }

      final (a, b) = MemoryLinkConnection.pair(
        a: LinkIdentity.generate().id,
        b: LinkIdentity.generate().id,
      );
      final accepted = LinkPeer.accept(b);
      final phone = await LinkPeer.connect(a);
      final bridge = WorkspaceBridge(
        workspace: workspace,
        peer: await accepted,
        device: () =>
            const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
      );
      addTearDown(() async {
        bridge.dispose();
        await phone.close();
      });
      final listed = {
        for (final session in bridge.state().sessions) session.id,
      };
      expect(
        listed,
        contains(WorkspaceBridge.idOf(_thread(workspace, 'parent'))),
      );
      for (final worker in workers) {
        expect(listed, isNot(contains(WorkspaceBridge.idOf(worker))));
      }
    },
  );
}
