import 'dart:async';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show HostMcpHub;
import 'package:bao_remote/client.dart' show RemoteProcess;
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_environment.dart';
import 'package:baocode/kernel/claude_code/dart_core_transport_io.dart';
import 'package:baocode/kernel/claude_code/process_transport_io.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/remote/remote_claude.dart';
import 'package:baocode/workspace/chat_grid.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeRemoteProcess implements RemoteProcess {
  final _stdout = StreamController<List<int>>.broadcast();
  final _stderr = StreamController<List<int>>.broadcast();
  final _exit = Completer<int>();

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  Future<void> closeStdin() async {}

  @override
  void kill({bool force = false}) {
    if (!_exit.isCompleted) _exit.complete(0);
    unawaited(_stdout.close());
    unawaited(_stderr.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PlainTransport implements ClaudeCodeTransport {
  final _out = StreamController<Map<String, Object?>>.broadcast();
  final _exited = Completer<void>();

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  Future<void> get exited => _exited.future;

  @override
  void write(Map<String, Object?> message) {}

  @override
  void close() {
    if (!_exited.isCompleted) _exited.complete();
    unawaited(_out.close());
  }
}

class _StubCatalog implements SessionCatalog {
  _StubCatalog(this.records);

  List<SessionRecord> records;

  @override
  Future<List<ProjectRecord>> projects() async {
    final byPath = <String, List<SessionRecord>>{};
    for (final r in records) {
      byPath.putIfAbsent(r.cwd, () => []).add(r);
    }
    return [
      for (final entry in byPath.entries)
        ProjectRecord(path: entry.key, sessions: entry.value),
    ];
  }

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => [
    for (final r in records)
      if (r.cwd == cwd) r,
  ];

  @override
  Future<void> delete(String id) async {
    records = [
      for (final r in records)
        if (r.id != id) r,
    ];
  }
}

class _SilentClaudeTransport
    implements ClaudeCodeTransport, ReportsPendingSessionId {
  _SilentClaudeTransport({this.pendingSessionId});

  @override
  final String? pendingSessionId;

  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();
  final Completer<void> _exited = Completer<void>();
  final List<Map<String, Object?>> written = [];
  bool closed = false;

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  Future<void> get exited => _exited.future;

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
    if (message['type'] != 'control_request') return;
    final id = message['request_id'];
    final request = (message['request'] as Map).cast<String, Object?>();
    final subtype = request['subtype'];
    if (closed) return;
    _out.add({
      'type': 'control_response',
      'response': {
        'subtype': 'success',
        'request_id': id,
        'response': subtype == 'initialize'
            ? const <String, Object?>{
                'commands': <Object?>[],
                'models': <Object?>[],
              }
            : const <String, Object?>{},
      },
    });
  }

  void push(Map<String, Object?> message) {
    if (!closed) _out.add(message);
  }

  List<Map<String, Object?>> get users => [
    for (final m in written)
      if (m['type'] == 'user') m,
  ];

  @override
  void close() {
    if (closed) return;
    closed = true;
    if (!_exited.isCompleted) _exited.complete();
    unawaited(_out.close());
  }
}

class _LateIdKernel
    implements AgentKernel, RenamesSession, RunsBackgroundTasks, QueuesMessages {
  _LateIdKernel(this.descriptor, {this.sessionId});

  @override
  final KernelDescriptor descriptor;

  final _events = StreamController<KernelEvent>.broadcast();
  int _seq = 0;
  bool disposed = false;
  final List<String> renames = [];

  @override
  bool get holdsQueuedOnError => false;

  @override
  Future<bool> cancelQueued(String turnId) async {
    emit((seq) => ItemRemoved(seq, turnId));
    return true;
  }

  @override
  void sendQueuedNow(String turnId) {}

  @override
  void moveQueued(String turnId, int index) {}

  @override
  bool get interruptStopsBackgroundTasks => false;

  @override
  void moveToBackground(String taskId) {}

  @override
  void stopTask(String taskId) {}

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? sessionId;

  @override
  Future<void> get stopped => Future.value();

  void emit(KernelEvent Function(int seq) build) {
    if (!_events.isClosed) _events.add(build(++_seq));
  }

  void emitSessionId(String id) {
    sessionId = id;
    emit((seq) => KernelInfoChanged(seq));
  }

  @override
  void rename(String title) => renames.add(title);

  @override
  void send(KernelTurn turn) {
    lastTurnId = turn.id;
    emit((seq) => TurnStarted(seq, turn.id));
    emit((seq) => ItemUpserted(seq, turn.id, UserMessageItem(text: turn.text)));
  }

  String? lastTurnId;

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
    disposed = true;
    _events.close();
  }
}

class _NoopPluginKernel implements AgentKernel {
  _NoopPluginKernel(this.descriptor);

  @override
  final KernelDescriptor descriptor;
  final _events = StreamController<KernelEvent>.broadcast();

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => null;

  @override
  Future<void> get stopped => Future.value();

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
}

void main() {
  final uuidV4 = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );

  test(
    'pendingSessionId blocks duplicate disk row before system/init while '
    'keeping authoritative thread.id null until init arrives',
    () async {
      final dir = Directory.systemTemp.createTempSync('dup-session-a-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final cwd = dir.resolveSymbolicLinksSync();

      final launches = <ClaudeLaunch>[];
      final transports = <_SilentClaudeTransport>[];
      final catalog = _StubCatalog([]);

      late KernelDescriptor kernel;
      kernel = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        catalog: catalog,
        create: (context) => ClaudeCodeKernel(
          kernel,
          context,
          providers: ModelProviders.memory(),
          start: (launch) async {
            launches.add(launch);
            final t = _SilentClaudeTransport(
              pendingSessionId: 'pending-uuid-0001',
            );
            transports.add(t);
            return t;
          },
        ),
      );

      final workspace = Workspace(
        kernels: [kernel],
        projects: [Project('app', cwd)],
      );
      addTearDown(workspace.dispose);

      final thread = workspace.startAgent(workspace.projectAt(cwd));
      workspace.select(thread);
      thread.session.send(const ComposerMessage(text: '修复禅道 bug 28465'));
      await pumpEventQueue();

      expect(launches, hasLength(1));
      expect(launches.single.resume, isNull);
      expect(launches.single.sessionId, isNull);
      expect(thread.session.pendingSessionId, 'pending-uuid-0001');
      // Authoritative sessionId stays null until system/init (preserves
      // titler & WorkspaceBridge contracts).
      expect(thread.session.sessionId, isNull);
      expect(thread.id, isNull);
      expect(thread.record, isNull);

      // JSONL hits disk before system/init arrives.
      catalog.records = [
        SessionRecord(
          id: 'pending-uuid-0001',
          title: '修复禅道 bug 28465',
          cwd: cwd,
          updatedAt: DateTime.now().add(const Duration(seconds: 2)),
        ),
      ];
      await workspace.refresh();

      expect(workspace.threads, hasLength(1));
      expect(identical(workspace.threads.single, thread), isTrue);
      expect(identical(workspace.selected, thread), isTrue);
      expect(thread.status, ThreadStatus.running);
      expect(thread.record, isNull);

      // Once system/init arrives, sessionId becomes authoritative and
      // pendingSessionId clears.
      transports.single.push({
        'type': 'system',
        'subtype': 'init',
        'session_id': 'pending-uuid-0001',
      });
      await pumpEventQueue();
      expect(thread.session.sessionId, 'pending-uuid-0001');
      expect(thread.id, 'pending-uuid-0001');
      expect(thread.session.pendingSessionId, isNull);
    },
  );

  test(
    'workspace._sync() absorbs disk shadow with full state, enforces '
    'pinned/archived exclusion, migrates pendingAsides/ideChats/grid/rename, '
    'and cleans covered grid slots',
    () async {
      final dir = Directory.systemTemp.createTempSync('dup-session-b-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final cwd = dir.resolveSymbolicLinksSync();

      final createdKernels = <_LateIdKernel>[];
      final catalog = _StubCatalog([]);

      late KernelDescriptor kernel;
      kernel = KernelDescriptor(
        id: 'late-cli',
        label: 'Late CLI',
        icon: Icons.terminal_rounded,
        description: '',
        catalog: catalog,
        create: (context) {
          final k = _LateIdKernel(kernel, sessionId: context.resume?.id);
          createdKernels.add(k);
          return k;
        },
      );

      final workspace = Workspace(
        kernels: [kernel],
        projects: [Project('app', cwd)],
      );
      addTearDown(workspace.dispose);

      final live = workspace.startAgent(workspace.projectAt(cwd));
      final third = workspace.startAgent(
        workspace.projectAt(cwd),
        fresh: true,
      );
      workspace.select(live);
      live.session.send(const ComposerMessage(text: '修复禅道 bug 28465'));
      await pumpEventQueue();
      workspace.setPinned(live, true);
      expect(live.pinned, isTrue);
      expect(live.archived, isFalse);

      // Disk shadow appears before live learns its sessionId.
      catalog.records = [
        SessionRecord(
          id: 'late-sid-1',
          title: '修复禅道 bug 28465',
          cwd: cwd,
          updatedAt: DateTime.now().add(const Duration(seconds: 5)),
        ),
      ];
      await workspace.refresh();
      expect(workspace.threads, hasLength(3));
      final shadow = workspace.threads.firstWhere(
        (t) => !identical(t, live) && !identical(t, third),
      );
      workspace.rename(shadow, '手动改名');
      workspace.setArchived(shadow, true);
      expect(shadow.archived, isTrue);
      expect(shadow.pinned, isFalse);

      // Put shadow in IDE tab, attach a pending child under shadow, and cover
      // shadow under `third` inside the grid.
      final child = workspace.startAgent(
        workspace.projectAt(cwd),
        fresh: true,
      );
      workspace.attachChild(child, shadow);
      expect(workspace.parentOf(child), same(shadow));
      workspace.openIdeChat(cwd, shadow);
      expect(workspace.ideChats(cwd), contains(same(shadow)));
      expect(workspace.ideChat(cwd), same(shadow));
      workspace.openBeside(shadow, live, PaneSide.right);
      workspace.openInPlaceOf(shadow, third);
      expect(workspace.grid.isCovered(shadow), isTrue);

      var notifications = 0;
      workspace.addListener(() => notifications++);

      // Now live kernel receives its authoritative sessionId.
      final liveKernel = createdKernels.first;
      liveKernel.emitSessionId('late-sid-1');
      await pumpEventQueue();

      expect(notifications, greaterThan(0));
      expect(workspace.threads.contains(shadow), isFalse);
      expect(workspace.threads.contains(live), isTrue);
      expect(live.isOpen, isTrue);
      expect(live.title, '手动改名');
      expect(liveKernel.renames, contains('手动改名'));
      // Mutual exclusion: archived wins, pinned cleared!
      expect(live.archived, isTrue);
      expect(live.pinned, isFalse);
      // Pending child re-pointed to live (never dropped).
      expect(workspace.parentOf(child), same(live));
      // IDE tab replaced with live (never dangling shadow).
      expect(workspace.ideChats(cwd), isNot(contains(same(shadow))));
      expect(workspace.ideChats(cwd), contains(same(live)));
      expect(workspace.ideChat(cwd), same(live));
      // Grid contains neither visible nor covered shadow after closing third.
      expect(workspace.grid.contains(shadow), isFalse);
      expect(workspace.grid.isCovered(shadow), isFalse);
      workspace.closePane(third);
      expect(workspace.grid.contains(shadow), isFalse);
      expect(identical(workspace.selected, shadow), isFalse);
    },
  );

  test(
    'workspace._sync() absorbs shadow shown alongside live in split grid and '
    'disposes an opened idle shadow while leaving an actively running one',
    () async {
      final dir = Directory.systemTemp.createTempSync('dup-session-grid-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final cwd = dir.resolveSymbolicLinksSync();

      final createdKernels = <String?, _LateIdKernel>{};
      final catalog = _StubCatalog([]);

      late KernelDescriptor kernel;
      kernel = KernelDescriptor(
        id: 'late-cli',
        label: 'Late CLI',
        icon: Icons.terminal_rounded,
        description: '',
        catalog: catalog,
        create: (context) {
          final k = _LateIdKernel(kernel, sessionId: context.resume?.id);
          createdKernels[context.resume?.id] = k;
          return k;
        },
      );

      final workspace = Workspace(
        kernels: [kernel],
        projects: [Project('app', cwd)],
      );
      addTearDown(workspace.dispose);

      final live = workspace.startAgent(workspace.projectAt(cwd));
      workspace.select(live);
      live.session.send(const ComposerMessage(text: 'work'));
      await pumpEventQueue();

      catalog.records = [
        SessionRecord(
          id: 'split-sid',
          title: 'work',
          cwd: cwd,
          updatedAt: DateTime.now(),
        ),
      ];
      await workspace.refresh();
      final shadow = workspace.threads.firstWhere((t) => !identical(t, live));
      // Open shadow (idle) and split it beside live.
      workspace.openBeside(shadow, live, PaneSide.right);
      shadow.session;
      expect(shadow.isOpen, isTrue);
      expect(workspace.grid.contains(live), isTrue);
      expect(workspace.grid.contains(shadow), isTrue);
      final shadowKernel = createdKernels['split-sid']!;
      expect(shadowKernel.disposed, isFalse);

      // Live binds the same id: shadow must be removed from grid AND disposed.
      createdKernels[null]!.emitSessionId('split-sid');
      await pumpEventQueue();

      expect(workspace.threads, hasLength(1));
      expect(workspace.grid.contains(shadow), isFalse);
      expect(workspace.grid.isCovered(shadow), isFalse);
      expect(workspace.grid.contains(live), isTrue);
      expect(shadowKernel.disposed, isTrue);
    },
  );

  test(
    'startAgent(cwd:) converges same-host shadows and never merges across '
    'different remote hosts',
    () async {
      final dirA = Directory.systemTemp.createTempSync('dup-session-c1-');
      final dirB = Directory.systemTemp.createTempSync('dup-session-c2-');
      addTearDown(() {
        dirA.deleteSync(recursive: true);
        dirB.deleteSync(recursive: true);
      });
      final cwdA = dirA.resolveSymbolicLinksSync();
      final cwdB = dirB.resolveSymbolicLinksSync();

      final createdKernels = <_LateIdKernel>[];
      final catalog = _StubCatalog([
        SessionRecord(
          id: 'same-host-sid',
          title: 'sub dir session',
          cwd: cwdB,
          updatedAt: DateTime.now(),
        ),
        SessionRecord(
          id: 'remote-sid',
          title: 'remote session',
          cwd: 'ssh://host-b/srv/app',
          updatedAt: DateTime.now(),
        ),
      ]);

      late KernelDescriptor kernel;
      kernel = KernelDescriptor(
        id: 'late-cli',
        label: 'Late CLI',
        icon: Icons.terminal_rounded,
        description: '',
        catalog: catalog,
        create: (context) {
          final k = _LateIdKernel(kernel, sessionId: context.resume?.id);
          createdKernels.add(k);
          return k;
        },
      );

      final workspace = Workspace(
        kernels: [kernel],
        projects: [
          Project('a', cwdA),
          Project('b', cwdB),
          Project('remote-a', 'ssh://host-a/srv/app'),
          Project('remote-b', 'ssh://host-b/srv/app'),
        ],
      );
      addTearDown(workspace.dispose);
      await workspace.refresh();
      expect(workspace.threads, hasLength(2));

      // Same local host, different cwd via startAgent(cwd:): MUST converge.
      final localLive = workspace.startAgent(
        workspace.projectAt(cwdA),
        cwd: cwdB,
      );
      localLive.session.send(const ComposerMessage(text: 'local prompt'));
      await pumpEventQueue();
      final localKernel = createdKernels.last;
      localKernel.emitSessionId('same-host-sid');
      await pumpEventQueue();

      expect(
        workspace.threads.where((t) => t.record?.id == 'same-host-sid'),
        isEmpty,
      );
      expect(workspace.threads.contains(localLive), isTrue);

      // Different remote host (host-a vs host-b): MUST NOT merge.
      final remoteLive = workspace.startAgent(
        workspace.projectAt('ssh://host-a/srv/app'),
      );
      remoteLive.session.send(const ComposerMessage(text: 'remote prompt'));
      await pumpEventQueue();
      final remoteKernel = createdKernels.last;
      remoteKernel.emitSessionId('remote-sid');
      await pumpEventQueue();

      expect(
        workspace.threads.where(
          (t) => !t.isOpen && t.record?.id == 'remote-sid',
        ),
        hasLength(1),
      );
    },
  );

  test(
    'fallback capture sets sessionId and persists it so restart resumes '
    'instead of repeating --session-id, and teardown clears pendingSessionId',
    () async {
      final providerA = ModelProvider(
        id: 'prov-a',
        name: 'Provider A',
        baseUrl: 'https://a.example/v1',
        models: [ProviderModel(id: 'model-a', label: 'Model A')],
      );
      final providerB = ModelProvider(
        id: 'prov-b',
        name: 'Provider B',
        baseUrl: 'https://b.example/v1',
        models: [ProviderModel(id: 'model-b', label: 'Model B')],
      );
      final providers = ModelProviders.memory(
        providers: [providerA, providerB],
      );

      final launches = <ClaudeLaunch>[];
      final transports = <_SilentClaudeTransport>[];
      final kernel = ClaudeCodeKernel(
        KernelDescriptor(
          id: 'claude-code',
          label: 'Claude Code',
          icon: Icons.auto_awesome_rounded,
          description: '',
          create: (_) => throw UnimplementedError(),
        ),
        const KernelContext(
          cwd: '/tmp/proj',
          settings: {'model': '@prov-a/model-a'},
        ),
        providers: providers,
        providerEnvironment: (p, m) async => {'ANTHROPIC_BASE_URL': p.baseUrl},
        start: (launch) async {
          launches.add(launch);
          final t = _SilentClaudeTransport(
            pendingSessionId: 'pending-${launches.length}',
          );
          transports.add(t);
          return t;
        },
      );
      addTearDown(kernel.dispose);

      // First turn before any event: sessionId stays null, pendingSessionId set,
      // and ClaudeCodeKernel does NOT force launch.sessionId on plain CLI.
      kernel.send(const KernelTurn(id: 't1', text: 'first prompt'));
      await pumpEventQueue();
      expect(launches, hasLength(1));
      expect(launches.single.resume, isNull);
      expect(launches.single.sessionId, isNull);
      expect(kernel.sessionId, isNull);
      expect(kernel.pendingSessionId, 'pending-1');

      // Fallback capture from non-init event binds sessionId, clears
      // pendingSessionId, and marks persisted so upstream switch resumes.
      final infoChanges = <String?>[];
      kernel.events.listen((event) {
        if (event is KernelInfoChanged) infoChanges.add(kernel.sessionId);
      });
      transports.single.push({
        'type': 'user',
        'session_id': 'fallback-sid-1',
        'message': {'role': 'user', 'content': 'hi'},
      });
      await pumpEventQueue();
      expect(kernel.sessionId, 'fallback-sid-1');
      expect(kernel.pendingSessionId, isNull);
      expect(infoChanges, contains('fallback-sid-1'));

      // Switching upstream now uses --resume fallback-sid-1 (never --session-id).
      kernel.model.select('@prov-b/model-b');
      kernel.send(const KernelTurn(id: 't2', text: 'continue on B'));
      await pumpEventQueue();
      expect(launches, hasLength(2));
      expect(launches[1].resume, 'fallback-sid-1');
      expect(launches[1].sessionId, isNull);
      expect(launches[1].arguments, isNot(contains('--session-id')));

      // Separate kernel: teardown before any event clears pendingSessionId and
      // never forces stale UUID on retry.
      final retryLaunches = <ClaudeLaunch>[];
      final retryKernel = ClaudeCodeKernel(
        KernelDescriptor(
          id: 'claude-code',
          label: 'Claude Code',
          icon: Icons.auto_awesome_rounded,
          description: '',
          create: (_) => throw UnimplementedError(),
        ),
        const KernelContext(cwd: '/tmp/proj'),
        providers: ModelProviders.memory(),
        start: (launch) async {
          retryLaunches.add(launch);
          return _SilentClaudeTransport(
            pendingSessionId: 'retry-pending-${retryLaunches.length}',
          );
        },
      );
      addTearDown(retryKernel.dispose);

      retryKernel.prepare();
      await pumpEventQueue();
      expect(retryKernel.pendingSessionId, 'retry-pending-1');
      retryKernel.restart();
      await pumpEventQueue();
      expect(retryLaunches, hasLength(2));
      expect(retryLaunches[1].resume, isNull);
      expect(retryLaunches[1].sessionId, isNull);
      expect(retryKernel.pendingSessionId, 'retry-pending-2');
    },
  );

  test(
    'resume/fork paths, blank resume normalization, and all transports '
    'honor explicit sessionId cleanly',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('dup-session-d-');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final cwd = tempDir.resolveSymbolicLinksSync();
      addTearDown(() => ClaudeEnvironment.use(const {}));
      ClaudeEnvironment.use({
        'HOME': cwd,
        'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
      });

      // Blank/whitespace resume normalizes to null across ClaudeLaunch and all
      // transports.
      final freshLaunch = ClaudeLaunch(cwd: cwd, sessionId: '  new-uuid-1  ');
      expect(
        freshLaunch.arguments,
        containsAllInOrder(['--session-id', 'new-uuid-1']),
      );
      expect(freshLaunch.arguments, isNot(contains('--resume')));

      final blankResumeLaunch = ClaudeLaunch(
        cwd: cwd,
        resume: '   ',
        sessionId: 'new-uuid-2',
      );
      expect(
        blankResumeLaunch.arguments,
        containsAllInOrder(['--session-id', 'new-uuid-2']),
      );
      expect(blankResumeLaunch.arguments, isNot(contains('--resume')));

      final resumeLaunch = ClaudeLaunch(
        cwd: cwd,
        resume: 'existing-uuid-9',
        sessionId: 'ignored-uuid',
      );
      expect(
        resumeLaunch.arguments,
        containsAllInOrder(['--resume', 'existing-uuid-9']),
      );
      expect(resumeLaunch.arguments, isNot(contains('--session-id')));

      // Kernel resume + fork.
      final launches = <ClaudeLaunch>[];
      final kernel = ClaudeCodeKernel(
        KernelDescriptor(
          id: 'claude-code',
          label: 'Claude Code',
          icon: Icons.auto_awesome_rounded,
          description: '',
          create: (_) => throw UnimplementedError(),
        ),
        KernelContext(
          cwd: cwd,
          resume: SessionRecord(
            id: 'existing-uuid-9',
            title: 'Old',
            cwd: cwd,
            updatedAt: DateTime.now(),
          ),
        ),
        providers: ModelProviders.memory(),
        forkSession: (forkCwd, fromId, intoId, {before, title}) async {
          expect(forkCwd, cwd);
          expect(fromId, 'existing-uuid-9');
          expect(intoId, matches(uuidV4));
          return '$cwd/$intoId.jsonl';
        },
        start: (launch) async {
          launches.add(launch);
          return _SilentClaudeTransport(pendingSessionId: 'should-ignore');
        },
      );
      addTearDown(kernel.dispose);

      kernel.prepare();
      await pumpEventQueue();
      expect(launches.single.resume, 'existing-uuid-9');
      expect(launches.single.sessionId, isNull);
      expect(kernel.pendingSessionId, isNull);
      expect(launches.single.arguments, isNot(contains('--session-id')));

      final forked = await kernel.fork(title: 'Forked');
      expect(forked, isNotNull);
      expect(forked!.id, isNot('existing-uuid-9'));
      expect(forked.id, matches(uuidV4));

      // ProcessTransport.prepareScheduleLaunch.
      final procFresh = ProcessTransport.prepareScheduleLaunch(
        blankResumeLaunch,
        schedulerAvailable: false,
      );
      expect(procFresh.sessionId, 'new-uuid-2');
      final procResume = ProcessTransport.prepareScheduleLaunch(
        resumeLaunch,
        schedulerAvailable: true,
      );
      expect(procResume.sessionId, 'existing-uuid-9');
      expect(procResume.launch.arguments, isNot(contains('--session-id')));

      // DartCoreTransport.engineOptions.
      final coreFresh = await DartCoreTransport.engineOptions(blankResumeLaunch);
      expect(coreFresh.resume, isNull);
      expect(coreFresh.sessionId, 'new-uuid-2');
      final coreResume = await DartCoreTransport.engineOptions(resumeLaunch);
      expect(coreResume.resume, 'existing-uuid-9');
      expect(coreResume.sessionId, isNull);

      // PluginClaudeTransport.start (both remote & local _openStoreLazy).
      final pluginDesc = KernelDescriptor(
        id: 'test-plugin',
        label: 'Test Plugin',
        icon: Icons.extension_rounded,
        description: '',
        create: (_) => throw UnimplementedError(),
      );
      final pluginRemoteFresh = await PluginClaudeTransport.start(
        blankResumeLaunch,
        pluginId: 'test-plugin',
        label: 'Test Plugin',
        isRemote: true,
        createKernel: (_) => _NoopPluginKernel(pluginDesc),
      );
      addTearDown(pluginRemoteFresh.close);
      expect(pluginRemoteFresh.sessionId, 'new-uuid-2');
      expect(pluginRemoteFresh.pendingSessionId, 'new-uuid-2');

      final pluginLocalFresh = await PluginClaudeTransport.start(
        freshLaunch,
        pluginId: 'test-plugin',
        label: 'Test Plugin',
        isRemote: false,
        environment: {'HOME': cwd},
        createKernel: (_) => _NoopPluginKernel(pluginDesc),
      );
      addTearDown(pluginLocalFresh.close);
      expect(pluginLocalFresh.sessionId, 'new-uuid-1');
      expect(pluginLocalFresh.pendingSessionId, 'new-uuid-1');

      final pluginResume = await PluginClaudeTransport.start(
        resumeLaunch,
        pluginId: 'test-plugin',
        label: 'Test Plugin',
        isRemote: true,
        createKernel: (_) => _NoopPluginKernel(pluginDesc),
      );
      addTearDown(pluginResume.close);
      expect(pluginResume.sessionId, 'existing-uuid-9');
      expect(pluginResume.pendingSessionId, isNull);

      // RemoteClaudeTransport exposes real pendingSessionId.
      final remoteProc = _FakeRemoteProcess();
      final remoteWithPending = RemoteClaudeTransport.forProcess(
        remoteProc,
        pendingSessionId: 'remote-pending-1',
      );
      addTearDown(remoteWithPending.close);
      expect(
        (remoteWithPending as ReportsPendingSessionId).pendingSessionId,
        'remote-pending-1',
      );
      final remoteProcEmpty = _FakeRemoteProcess();
      final remoteWithoutPending = RemoteClaudeTransport.forProcess(
        remoteProcEmpty,
      );
      addTearDown(remoteWithoutPending.close);
      expect(
        (remoteWithoutPending as ReportsPendingSessionId).pendingSessionId,
        isNull,
      );

      // _HubLeasedClaudeTransport forwards ReportsPendingSessionId from inner
      // and returns null when inner does not implement it.
      final hub = HostMcpHub(idleTimeout: const Duration(seconds: 10));
      addTearDown(hub.close);
      final leaseA = await hub.registerSession(
        cwd: cwd,
        servers: const {},
      );
      final innerPending = _SilentClaudeTransport(
        pendingSessionId: 'hub-pending-1',
      );
      final leasedPending = hubLeasedTransportForTest(innerPending, leaseA);
      addTearDown(leasedPending.close);
      expect(leasedPending, isA<ReportsPendingSessionId>());
      expect(
        (leasedPending as ReportsPendingSessionId).pendingSessionId,
        'hub-pending-1',
      );

      final leaseB = await hub.registerSession(
        cwd: cwd,
        servers: const {},
      );
      final leasedPlain = hubLeasedTransportForTest(
        _PlainTransport(),
        leaseB,
      );
      addTearDown(leasedPlain.close);
      expect(
        (leasedPlain as ReportsPendingSessionId).pendingSessionId,
        isNull,
      );
    },
  );

  test(
    'non-turn events (system/commands_changed, system/session_title_changed, '
    'rate_limit_event) do NOT bind sessionId or mark session persisted',
    () async {
      final launches = <ClaudeLaunch>[];
      final transports = <_SilentClaudeTransport>[];
      final kernel = ClaudeCodeKernel(
        KernelDescriptor(
          id: 'claude-code',
          label: 'Claude Code',
          icon: Icons.auto_awesome_rounded,
          description: '',
          create: (_) => throw UnimplementedError(),
        ),
        const KernelContext(cwd: '/tmp/proj'),
        providers: ModelProviders.memory(),
        start: (launch) async {
          launches.add(launch);
          final t = _SilentClaudeTransport(pendingSessionId: 'pre-1');
          transports.add(t);
          return t;
        },
      );
      addTearDown(kernel.dispose);

      kernel.prepare();
      await pumpEventQueue();
      expect(kernel.sessionId, isNull);
      expect(kernel.pendingSessionId, 'pre-1');

      transports.single.push({
        'type': 'system',
        'subtype': 'commands_changed',
        'session_id': 'unpersisted-uuid-1',
        'commands': const <Object?>[],
      });
      transports.single.push({
        'type': 'system',
        'subtype': 'session_title_changed',
        'session_id': 'unpersisted-uuid-1',
        'title': 'New Chat',
      });
      transports.single.push({
        'type': 'rate_limit_event',
        'session_id': 'unpersisted-uuid-1',
        'rate_limit_info': const <String, Object?>{},
      });
      await pumpEventQueue();

      expect(kernel.sessionId, isNull);
      expect(kernel.pendingSessionId, 'pre-1');

      // Restarting/switching back to CLI must NOT pass --resume for an
      // unpersisted UUID.
      kernel.restart();
      await pumpEventQueue();
      expect(launches, hasLength(2));
      expect(launches[1].resume, isNull);
      expect(launches[1].sessionId, isNull);
    },
  );

  test(
    'busy open shadow is deferred until idle and then converges automatically, '
    'while canStartPlan/background task/queued message shadows stay protected',
    () async {
      final dir = Directory.systemTemp.createTempSync('dup-session-busy-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final cwd = dir.resolveSymbolicLinksSync();

      final createdKernels = <String?, _LateIdKernel>{};
      final catalog = _StubCatalog([]);

      late KernelDescriptor kernel;
      kernel = KernelDescriptor(
        id: 'late-cli',
        label: 'Late CLI',
        icon: Icons.terminal_rounded,
        description: '',
        catalog: catalog,
        create: (context) {
          final k = _LateIdKernel(kernel, sessionId: context.resume?.id);
          createdKernels[context.resume?.id] = k;
          return k;
        },
      );

      final store = MemoryPreferenceStore();
      final workspace = Workspace(
        kernels: [kernel],
        projects: [Project('app', cwd)],
        preferences: store,
      );
      addTearDown(workspace.dispose);

      // 1. Streaming open shadow deferred until turn ends.
      final live = workspace.startAgent(workspace.projectAt(cwd));
      live.session.send(const ComposerMessage(text: 'live work'));
      await pumpEventQueue();
      catalog.records = [
        SessionRecord(
          id: 'busy-sid',
          title: 'shadow work',
          cwd: cwd,
          updatedAt: DateTime.now(),
        ),
      ];
      await workspace.refresh();
      final shadow = workspace.threads.firstWhere((t) => !identical(t, live));
      shadow.session.send(const ComposerMessage(text: 'shadow turn'));
      await pumpEventQueue();
      expect(shadow.session.isStreaming, isTrue);

      createdKernels[null]!.emitSessionId('busy-sid');
      await pumpEventQueue();
      // Must NOT kill actively streaming shadow.
      expect(workspace.threads, hasLength(2));
      expect(createdKernels['busy-sid']!.disposed, isFalse);

      // Shadow finishes turn -> deferred convergence fires automatically!
      final shadowKernel = createdKernels['busy-sid']!;
      shadowKernel.emit(
        (seq) => TurnEnded(seq, shadowKernel.lastTurnId!, interrupted: false),
      );
      await pumpEventQueue();
      expect(workspace.threads, hasLength(1));
      expect(identical(workspace.threads.single, live), isTrue);
      expect(createdKernels['busy-sid']!.disposed, isTrue);

      // 2. Shadow with pending draft text must NOT be absorbed while dirty.
      catalog.records = [
        SessionRecord(
          id: 'draft-sid',
          title: 'draft shadow',
          cwd: cwd,
          updatedAt: DateTime.now(),
        ),
      ];
      await workspace.refresh();
      final live2 = workspace.startAgent(
        workspace.projectAt(cwd),
        fresh: true,
      );
      live2.session;
      final live2Kernel = createdKernels[null]!;
      final draftShadow = workspace.threads.firstWhere(
        (t) => t.record?.id == 'draft-sid',
      );
      draftShadow.session.draft.content = 'unsent work';
      live2Kernel.emitSessionId('draft-sid');
      await pumpEventQueue();
      expect(workspace.threads.contains(draftShadow), isTrue);
      expect(workspace.threads.contains(live2), isTrue);

      // Clearing draft triggers deferred convergence cleanly.
      draftShadow.session.draft.content = '';
      createdKernels['draft-sid']!.emit((seq) => KernelInfoChanged(seq));
      await pumpEventQueue();
      expect(workspace.threads.contains(draftShadow), isFalse);
      expect(workspace.threads.contains(live2), isTrue);

      // 3. Shadow with running background task or queued message is protected.
      catalog.records = [
        SessionRecord(
          id: 'task-sid',
          title: 'task shadow',
          cwd: cwd,
          updatedAt: DateTime.now(),
        ),
      ];
      await workspace.refresh();
      final live3 = workspace.startAgent(
        workspace.projectAt(cwd),
        fresh: true,
      );
      live3.session;
      final live3Kernel = createdKernels[null]!;
      final taskShadow = workspace.threads.firstWhere(
        (t) => t.record?.id == 'task-sid',
      );
      taskShadow.session;
      final taskKernel = createdKernels['task-sid']!;
      taskKernel.emit(
        (seq) => TasksReported(seq, [
          KernelTask(
            id: 'bg-1',
            kind: KernelTaskKind.command,
            description: 'watch',
            status: CommandStatus.running,
            startedAt: DateTime.now(),
            background: true,
          ),
        ]),
      );
      await pumpEventQueue();
      live3Kernel.emitSessionId('task-sid');
      await pumpEventQueue();
      expect(workspace.threads.contains(taskShadow), isTrue);
      expect(taskKernel.disposed, isFalse);

      // Finishing background task converges automatically.
      taskKernel.emit(
        (seq) => TasksReported(seq, [
          KernelTask(
            id: 'bg-1',
            kind: KernelTaskKind.command,
            description: 'watch',
            status: CommandStatus.succeeded,
            startedAt: DateTime.now(),
            background: true,
          ),
        ]),
      );
      await pumpEventQueue();
      expect(workspace.threads.contains(taskShadow), isFalse);
      expect(taskKernel.disposed, isTrue);

      // 4. Shadow with queued message is protected until removed.
      catalog.records = [
        SessionRecord(
          id: 'queued-sid',
          title: 'queued shadow',
          cwd: cwd,
          updatedAt: DateTime.now(),
        ),
      ];
      await workspace.refresh();
      final live4 = workspace.startAgent(
        workspace.projectAt(cwd),
        fresh: true,
      );
      live4.session;
      final live4Kernel = createdKernels[null]!;
      final queuedShadow = workspace.threads.firstWhere(
        (t) => t.record?.id == 'queued-sid',
      );
      queuedShadow.session;
      final queuedKernel = createdKernels['queued-sid']!;
      queuedKernel.emit(
        (seq) => ItemUpserted(
          seq,
          'q1',
          const UserMessageItem(text: 'waiting', queued: true),
        ),
      );
      await pumpEventQueue();
      expect(queuedShadow.session.queued, hasLength(1));
      live4Kernel.emitSessionId('queued-sid');
      await pumpEventQueue();
      expect(workspace.threads.contains(queuedShadow), isTrue);
      expect(queuedKernel.disposed, isFalse);

      queuedKernel.emit((seq) => ItemRemoved(seq, 'q1'));
      await pumpEventQueue();
      expect(workspace.threads.contains(queuedShadow), isFalse);
      expect(queuedKernel.disposed, isTrue);
    },
  );
}
