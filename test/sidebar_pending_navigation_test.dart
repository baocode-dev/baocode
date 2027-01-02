import 'dart:async';
import 'dart:typed_data';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/ide/ide_command_center.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/main.dart';
import 'package:baocode/notifications/attention_host.dart';
import 'package:baocode/notifications/attention_service.dart';
import 'package:baocode/notifications/attention_settings.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/sidebar/sidebar_attention.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeKernel implements AgentKernel, RunsBackgroundTasks, StartsPlans {
  _FakeKernel(this.descriptor, {this.sessionId});

  @override
  final KernelDescriptor descriptor;

  @override
  final String? sessionId;

  final _events = StreamController<KernelEvent>.broadcast();
  int _seq = 0;
  final List<KernelTurn> sentTurns = [];
  bool startedBuilding = false;

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => const KernelHealth(KernelHealthStatus.ready);

  void emit(KernelEvent Function(int seq) build) {
    _events.add(build(++_seq));
  }

  @override
  void startBuilding() {
    startedBuilding = true;
  }

  @override
  void send(KernelTurn turn) {
    sentTurns.add(turn);
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void stopTask(String taskId) {}

  @override
  void moveToBackground(String toolUseId) {}

  @override
  bool get interruptStopsBackgroundTasks => false;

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
  Future<void> get stopped => Future.value();
}

class _StaticCatalog implements SessionCatalog {
  _StaticCatalog(this.records);

  final List<SessionRecord> records;
  final List<String> deleted = [];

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
    deleted.add(id);
  }
}

class _FakeAttentionHost implements AttentionHost {
  final List<({String id, String title, String body})> notifications = [];
  final List<Object> sounds = [];
  int attentionRequests = 0;
  int? badge;
  @override
  set onOpen(void Function(String? id)? handler) {}

  @override
  Future<void> notify({
    required String id,
    required String title,
    required String body,
  }) async => notifications.add((id: id, title: title, body: body));

  @override
  Future<void> playSound({String? path, Uint8List? bytes}) async =>
      sounds.add(path ?? bytes!);

  @override
  Future<void> requestAttention() async => attentionRequests++;

  @override
  Future<void> setBadge(int count) async => badge = count;

  @override
  Future<bool> setTray(TrayState? state) async => true;

  @override
  Future<bool> ensureTray() async => true;

  @override
  Future<void> quit() async {}

  @override
  Future<String?> pickSound() async => null;
}

({
  Workspace workspace,
  Map<String, _FakeKernel> kernels,
  MemoryPreferenceStore store,
})
_makeEnv(List<SessionRecord> records, {MemoryPreferenceStore? store}) {
  final kernels = <String, _FakeKernel>{};
  final catalog = _StaticCatalog(records);
  final prefs = store ?? MemoryPreferenceStore();
  late final KernelDescriptor descriptor;
  descriptor = KernelDescriptor(
    id: 'fake',
    label: 'Fake',
    icon: Icons.bolt,
    description: '',
    catalog: catalog,
    create: (context) {
      final id = context.resume?.id ?? 'new-${kernels.length}';
      return kernels[id] = _FakeKernel(descriptor, sessionId: id);
    },
  );
  return (
    workspace: Workspace(kernels: [descriptor], preferences: prefs),
    kernels: kernels,
    store: prefs,
  );
}

AgentThread _thread(Workspace workspace, String id) =>
    workspace.threads.firstWhere((t) => t.record?.id == id);

Finder _inSidebar(Finder finder) =>
    find.descendant(of: find.byType(Sidebar), matching: finder);

void main() {
  group('Manual pending (opt-in unfinished) state machine', () {
    test('default behavior stays clean: unread clears to idle when viewed, never auto-pending', () async {
      final now = DateTime.now();
      final env = _makeEnv([
        SessionRecord(
          id: 'a',
          title: 'Task A',
          updatedAt: now.subtract(const Duration(minutes: 5)),
          cwd: '/tmp/app',
        ),
        SessionRecord(
          id: 'b',
          title: 'Task B',
          updatedAt: now.subtract(const Duration(minutes: 1)),
          cwd: '/tmp/app',
        ),
      ]);
      await env.workspace.load();
      final a = _thread(env.workspace, 'a');
      final b = _thread(env.workspace, 'b');
      env.workspace.select(b);

      // Background completion produces unread.
      a.session;
      env.kernels['a']!.emit((s) => TurnStarted(s, 't1'));
      env.kernels['a']!.emit((s) => TurnEnded(s, 't1'));
      await Future<void>.delayed(Duration.zero);
      expect(a.status, ThreadStatus.unread);
      expect(a.pending, isFalse);

      // Viewing clears unread directly to idle (no auto-pending).
      env.workspace.select(a);
      expect(a.status, ThreadStatus.idle);
      expect(a.pending, isFalse);

      // Finishing while currently in view also stays idle (no auto-pending).
      env.kernels['a']!.emit((s) => TurnStarted(s, 't2'));
      env.kernels['a']!.emit((s) => TurnEnded(s, 't2'));
      await Future<void>.delayed(Duration.zero);
      expect(a.status, ThreadStatus.idle);
      expect(a.pending, isFalse);

      // Finishing while window is unfocused produces unread; refocusing window
      // clears unread back to idle without auto-pending.
      env.workspace.windowActive = false;
      env.kernels['a']!.emit((s) => TurnStarted(s, 't3'));
      env.kernels['a']!.emit((s) => TurnEnded(s, 't3'));
      await Future<void>.delayed(Duration.zero);
      expect(a.status, ThreadStatus.unread);
      env.workspace.windowActive = true;
      expect(a.status, ThreadStatus.idle);
      expect(a.pending, isFalse);
    });

    test('opt-in pending survives re-viewing and new unread, clears on user send or manual unmark', () async {
      final now = DateTime.now();
      final env = _makeEnv([
        SessionRecord(
          id: 'a',
          title: 'Task A',
          updatedAt: now.subtract(const Duration(minutes: 5)),
          cwd: '/tmp/app',
        ),
        SessionRecord(
          id: 'b',
          title: 'Task B',
          updatedAt: now.subtract(const Duration(minutes: 1)),
          cwd: '/tmp/app',
        ),
      ]);
      await env.workspace.load();
      final a = _thread(env.workspace, 'a');
      final b = _thread(env.workspace, 'b');
      env.workspace.select(a);

      // Untouched blank draft cannot be marked pending.
      final blank = env.workspace.create(project: a.project);
      expect(blank.untouched, isTrue);
      expect(blank.canMarkPending, isFalse);
      env.workspace.setPending(blank, true);
      expect(blank.pending, isFalse);

      // Mark A as unfinished.
      env.workspace.select(a);
      a.session;
      env.workspace.setPending(a, true);
      expect(a.pending, isTrue);
      expect(a.status, ThreadStatus.pending);
      expect(a.indicator, ThreadIndicator.pending);

      // Switching away and back does not clear manual pending.
      env.workspace.select(b);
      env.workspace.select(a);
      expect(a.pending, isTrue);
      expect(a.status, ThreadStatus.pending);

      // Background completion shows unread on top; viewing clears unread but keeps pending.
      // (A background subagent wake or unprompted turn ends unseen.)
      env.workspace.select(b);
      env.kernels['a']!.emit((s) => TurnStarted(s, 't1', unprompted: true));
      env.kernels['a']!.emit((s) => TurnEnded(s, 't1'));
      await Future<void>.delayed(Duration.zero);
      expect(a.status, ThreadStatus.unread);
      expect(a.pending, isTrue);

      env.workspace.select(a);
      expect(a.unread, isFalse);
      expect(a.pending, isTrue);
      expect(a.status, ThreadStatus.pending);

      // Sending a new user message automatically clears pending.
      a.session.send(const ComposerMessage(text: 'follow up'), fromUser: true);
      await Future<void>.delayed(Duration.zero);
      expect(a.pending, isFalse);
      expect(a.status, ThreadStatus.idle);

      // Manual unmark also clears pending.
      env.workspace.setPending(a, true);
      expect(a.pending, isTrue);
      env.workspace.setPending(a, false);
      expect(a.pending, isFalse);
      expect(a.status, ThreadStatus.idle);
    });

    test('persists pending across restart, cleans on archive/delete, and restores on deleteLater undo', () async {
      final now = DateTime.now();
      final records = [
        SessionRecord(
          id: 'a',
          title: 'Persist me',
          updatedAt: now.subtract(const Duration(minutes: 5)),
          cwd: '/tmp/app',
        ),
        SessionRecord(
          id: 'b',
          title: 'Archive me',
          updatedAt: now.subtract(const Duration(minutes: 2)),
          cwd: '/tmp/app',
        ),
      ];
      final env1 = _makeEnv(records);
      await env1.workspace.load();
      final a1 = _thread(env1.workspace, 'a');
      final b1 = _thread(env1.workspace, 'b');

      env1.workspace.setPending(a1, true);
      env1.workspace.setPending(b1, true);
      await Future<void>.delayed(Duration.zero);

      // Archiving clears pending.
      env1.workspace.setArchived(b1, true);
      expect(b1.pending, isFalse);
      await Future<void>.delayed(Duration.zero);

      // Undoable delete hides thread temporarily, then undo preserves pending.
      final undo = env1.workspace.deleteLater([a1]);
      expect(env1.workspace.threads.contains(a1), isFalse);
      undo();
      expect(env1.workspace.threads.contains(a1), isTrue);
      expect(a1.pending, isTrue);

      // Restart with same preference store restores A as pending (never unread).
      final env2 = _makeEnv(records, store: env1.store);
      await env2.workspace.load();
      final a2 = _thread(env2.workspace, 'a');
      final b2 = _thread(env2.workspace, 'b');
      expect(a2.pending, isTrue);
      expect(a2.status, ThreadStatus.pending);
      expect(a2.unread, isFalse);
      expect(b2.pending, isFalse);

      // Opening restored pending thread and sending a message clears pending.
      env2.workspace.select(a2);
      expect(a2.pending, isTrue);
      a2.session.send(const ComposerMessage(text: 'continue'), fromUser: true);
      await Future<void>.delayed(Duration.zero);
      expect(a2.pending, isFalse);
    });

    test(
      'reload() resets userSendSeq baseline and startPlan() clears pending',
      () async {
        final now = DateTime.now();
        final env = _makeEnv([
          SessionRecord(
            id: 'a',
            title: 'Task A',
            updatedAt: now,
            cwd: '/tmp/app',
          ),
        ]);
        await env.workspace.load();
        final a = _thread(env.workspace, 'a');
        env.workspace.select(a);

        // Send 2 messages, then mark pending (baseline userSendSeq = 2).
        a.session.send(const ComposerMessage(text: 'm1'), fromUser: true);
        a.session.send(const ComposerMessage(text: 'm2'), fromUser: true);
        env.workspace.setPending(a, true);
        expect(a.pending, isTrue);

        // Reload replaces ChatSession (new userSendSeq = 0); sending the very
        // first message afterward must still clear pending.
        env.workspace.reload(a);
        expect(a.pending, isTrue);
        a.session.send(
          const ComposerMessage(text: 'after reload'),
          fromUser: true,
        );
        await Future<void>.delayed(Duration.zero);
        expect(a.pending, isFalse);

        // startPlan() also clears manual pending.
        env.workspace.setPending(a, true);
        env.kernels['a']!.emit((s) => TurnStarted(s, 'tp'));
        env.kernels['a']!.emit(
          (s) => ItemUpserted(
            s,
            'plan-1',
            const PlanItem(
              path: '/tmp/plan.md',
              round: 1,
              status: PlanStatus.awaiting,
            ),
          ),
        );
        env.kernels['a']!.emit((s) => TurnEnded(s, 'tp'));
        await Future<void>.delayed(Duration.zero);
        expect(a.session.canStartPlan, isTrue);
        a.session.startPlan('go ahead');
        await Future<void>.delayed(Duration.zero);
        expect(a.pending, isFalse);
      },
    );

    test('reorderPinned preserves relative slot of pinned thread promoted to Pending', () async {
      final now = DateTime.now();
      final env = _makeEnv([
        SessionRecord(
          id: 'p1',
          title: 'Pin 1',
          updatedAt: now,
          cwd: '/tmp/app',
        ),
        SessionRecord(
          id: 'p2',
          title: 'Pin 2',
          updatedAt: now.subtract(const Duration(minutes: 1)),
          cwd: '/tmp/app',
        ),
        SessionRecord(
          id: 'p3',
          title: 'Pin 3',
          updatedAt: now.subtract(const Duration(minutes: 2)),
          cwd: '/tmp/app',
        ),
      ]);
      await env.workspace.load();
      final p1 = _thread(env.workspace, 'p1');
      final p2 = _thread(env.workspace, 'p2');
      final p3 = _thread(env.workspace, 'p3');
      env.workspace.reorderPinned([p1, p2, p3]);
      expect(
        env.workspace.inPinnedOrder([p1, p2, p3]).map((t) => t.id).toList(),
        ['p1', 'p2', 'p3'],
      );

      // Promote P2 to Pending, then reorder visible pinned [P3, P1].
      env.workspace.setPending(p2, true);
      env.workspace.reorderPinned([p3, p1]);
      env.workspace.setPending(p2, false);
      expect(
        env.workspace.inPinnedOrder([p1, p2, p3]).map((t) => t.id).toList(),
        ['p3', 'p2', 'p1'],
      );
    });

    test(
      'pending never triggers desktop notifications, sounds, or app icon badge',
      () async {
        final now = DateTime.now();
        final env = _makeEnv([
          SessionRecord(
            id: 'a',
            title: 'Task A',
            updatedAt: now.subtract(const Duration(minutes: 5)),
            cwd: '/tmp/app',
          ),
          SessionRecord(
            id: 'b',
            title: 'Task B',
            updatedAt: now.subtract(const Duration(minutes: 1)),
            cwd: '/tmp/app',
          ),
        ]);
        await env.workspace.load();
        final host = _FakeAttentionHost();
        final service = AttentionService(
          workspace: env.workspace,
          host: host,
          settings: () => const AttentionSettings(),
          l10n: () => englishLocalizations,
          onOpen: (_) {},
          focused: () => false,
        )..start();
        addTearDown(service.dispose);

        final a = _thread(env.workspace, 'a');
        final b = _thread(env.workspace, 'b');
        env.workspace.select(b);

        // Marking pending emits no notification, sound, attention request, or badge.
        env.workspace.setPending(a, true);
        expect(host.notifications, isEmpty);
        expect(host.sounds, isEmpty);
        expect(host.attentionRequests, 0);
        expect(host.badge, 0);

        // Unread raises badge to 1; viewing drops badge back to 0 even though A stays pending.
        a.session;
        env.kernels['a']!.emit((s) => TurnStarted(s, 't1'));
        env.kernels['a']!.emit((s) => TurnEnded(s, 't1'));
        await Future<void>.delayed(Duration.zero);
        expect(host.badge, 1);

        env.workspace.select(a);
        expect(a.pending, isTrue);
        expect(host.badge, 0);
      },
    );
  });

  group('Navigation history stack (back / forward)', () {
    test('tracks visits, navigates back/forward, truncates forward on manual switch, drops deleted/archived', () async {
      final now = DateTime.now();
      final env = _makeEnv([
        SessionRecord(id: 'a', title: 'Alpha', updatedAt: now, cwd: '/tmp/app'),
        SessionRecord(
          id: 'b',
          title: 'Beta',
          updatedAt: now.subtract(const Duration(minutes: 1)),
          cwd: '/tmp/app',
        ),
        SessionRecord(
          id: 'c',
          title: 'Gamma',
          updatedAt: now.subtract(const Duration(minutes: 2)),
          cwd: '/tmp/app',
        ),
        SessionRecord(
          id: 'd',
          title: 'Delta',
          updatedAt: now.subtract(const Duration(minutes: 3)),
          cwd: '/tmp/app',
        ),
      ]);
      await env.workspace.load();
      final a = _thread(env.workspace, 'a');
      final b = _thread(env.workspace, 'b');
      final c = _thread(env.workspace, 'c');
      final d = _thread(env.workspace, 'd');

      // Leaving the initial untouched blank draft to open A keeps history clean.
      env.workspace.select(a);
      expect(env.workspace.current, same(a));
      expect(env.workspace.canNavigateBack, isFalse);
      expect(env.workspace.canNavigateForward, isFalse);

      // Repeated select of same thread does not push duplicate history.
      env.workspace.select(a);
      expect(env.workspace.canNavigateBack, isFalse);

      env.workspace.select(b);
      env.workspace.select(c);
      expect(env.workspace.navigateBackTarget, same(b));
      expect(env.workspace.navigateForwardTarget, isNull);

      // Back preserves forward stack.
      expect(env.workspace.navigate(back: true), isTrue);
      expect(env.workspace.current, same(b));
      expect(env.workspace.navigateBackTarget, same(a));
      expect(env.workspace.navigateForwardTarget, same(c));

      // Forward returns to C.
      expect(env.workspace.navigate(back: false), isTrue);
      expect(env.workspace.current, same(c));
      expect(env.workspace.canNavigateForward, isFalse);

      // Back to B, then manual select D truncates forward stack.
      expect(env.workspace.navigate(back: true), isTrue);
      env.workspace.select(d);
      expect(env.workspace.canNavigateForward, isFalse);
      expect(env.workspace.navigateBackTarget, same(b));

      // Archiving or deleting B skips B and falls back to A.
      env.workspace.setArchived(b, true);
      expect(env.workspace.navigateBackTarget, same(a));
      env.workspace.delete(a);
      expect(env.workspace.canNavigateBack, isFalse);
      expect(env.workspace.navigateBackTarget, isNull);

      // Exceeding history cap (50) drops oldest entries cleanly.
      final extra = [
        for (var i = 0; i < 60; i++)
          SessionRecord(
            id: 'extra-$i',
            title: 'Extra $i',
            updatedAt: now,
            cwd: '/tmp/app',
          ),
      ];
      final capEnv = _makeEnv(extra);
      await capEnv.workspace.load();
      for (final r in extra) {
        capEnv.workspace.select(_thread(capEnv.workspace, r.id));
      }
      var steps = 0;
      while (capEnv.workspace.navigate(back: true)) {
        steps++;
      }
      expect(steps, 50);
    });

    test(
      'skips threads pending deleteLater and threads in hidden projects',
      () async {
        final now = DateTime.now();
        final env = _makeEnv([
          SessionRecord(
            id: 'a',
            title: 'Alpha',
            updatedAt: now,
            cwd: '/tmp/alpha',
          ),
          SessionRecord(
            id: 'b',
            title: 'Beta',
            updatedAt: now,
            cwd: '/tmp/beta',
          ),
          SessionRecord(
            id: 'c',
            title: 'Gamma',
            updatedAt: now,
            cwd: '/tmp/alpha',
          ),
        ]);
        await env.workspace.load();
        final a = _thread(env.workspace, 'a');
        final b = _thread(env.workspace, 'b');
        final c = _thread(env.workspace, 'c');

        env.workspace.select(a);
        env.workspace.select(b);
        env.workspace.select(c);
        expect(env.workspace.navigateBackTarget, same(b));

        // During deleteLater 5s undo window, B must not be navigable; undoing
        // restores it cleanly.
        final undo = env.workspace.deleteLater([b]);
        expect(env.workspace.navigateBackTarget, same(a));
        undo();
        expect(env.workspace.navigateBackTarget, same(b));

        // Hiding project beta removes B from navigable targets without resurrecting it.
        env.workspace.hideProject(b.project);
        expect(env.workspace.navigateBackTarget, same(a));
        expect(env.workspace.navigate(back: true), isTrue);
        expect(env.workspace.current, same(a));
      },
    );
  });

  group('Sidebar pending section, bookmark triggers, attention sync & navigation buttons', () {
    testWidgets(
      'pending section hides when empty, deduplicates above pinned, sorts needsInput > unread > pending, clears without touching needsInput',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final now = DateTime.now();
        final env = _makeEnv([
          SessionRecord(
            id: 'wait',
            title: 'Waiting approval',
            updatedAt: now.subtract(const Duration(minutes: 10)),
            cwd: '/tmp/alpha',
          ),
          SessionRecord(
            id: 'unread',
            title: 'Finished unread',
            updatedAt: now.subtract(const Duration(minutes: 5)),
            cwd: '/tmp/beta',
          ),
          SessionRecord(
            id: 'pend',
            title: 'Manual unfinished',
            updatedAt: now.subtract(const Duration(minutes: 2)),
            cwd: '/tmp/alpha',
          ),
          SessionRecord(
            id: 'pin',
            title: 'Pinned idle',
            updatedAt: now.subtract(const Duration(minutes: 1)),
            cwd: '/tmp/beta',
          ),
        ]);
        await tester.pumpWidget(BaoCodeApp(workspace: env.workspace));
        await tester.runAsync(env.workspace.load);
        await tester.pump();

        final wait = _thread(env.workspace, 'wait');
        final unread = _thread(env.workspace, 'unread');
        final pend = _thread(env.workspace, 'pend');
        final pin = _thread(env.workspace, 'pin');
        env.workspace.select(pin);
        env.workspace.setPinned(pin, true);
        await tester.pump();

        // Empty pending section is hidden.
        expect(_inSidebar(find.text('Pending')), findsNothing);

        // Populate all three buckets.
        wait.session;
        env.kernels['wait']!.emit(
          (s) => InteractionRequested(
            s,
            const ApprovalRequest(
              id: 'req-1',
              title: 'Run bash',
              toolName: 'bash',
            ),
          ),
        );
        unread.session;
        env.kernels['unread']!.emit((s) => TurnStarted(s, 't1'));
        env.kernels['unread']!.emit((s) => TurnEnded(s, 't1'));
        env.workspace.setPending(pend, true);
        await tester.pump();

        // Pending section appears above Pinned, deduplicated from project groups.
        expect(_inSidebar(find.text('Pending')), findsOneWidget);
        expect(_inSidebar(find.text('Pinned')), findsOneWidget);
        final pendingHeaderY = tester
            .getTopLeft(_inSidebar(find.text('Pending')))
            .dy;
        final pinnedHeaderY = tester
            .getTopLeft(_inSidebar(find.text('Pinned')))
            .dy;
        expect(pendingHeaderY, lessThan(pinnedHeaderY));

        // Each pending item appears only once (deduplicated) and in priority order.
        expect(
          _inSidebar(find.textContaining('Waiting approval')),
          findsOneWidget,
        );
        expect(
          _inSidebar(find.textContaining('Finished unread')),
          findsOneWidget,
        );
        expect(
          _inSidebar(find.textContaining('Manual unfinished')),
          findsOneWidget,
        );

        final waitY = tester
            .getTopLeft(_inSidebar(find.textContaining('Waiting approval')))
            .dy;
        final unreadY = tester
            .getTopLeft(_inSidebar(find.textContaining('Finished unread')))
            .dy;
        final pendY = tester
            .getTopLeft(_inSidebar(find.textContaining('Manual unfinished')))
            .dy;
        expect(waitY, lessThan(unreadY));
        expect(unreadY, lessThan(pendY));
        expect(pendY, lessThan(pinnedHeaderY));

        // Status grouping does not duplicate the top Pending section.
        env.workspace.sidebarGrouping = SidebarGrouping.status.name;
        await tester.pump();
        expect(_inSidebar(find.text('Pending')), findsNothing);
        expect(_inSidebar(find.text('Unfinished')), findsOneWidget);

        // Switch back to project grouping and hover Pending header to clear all.
        env.workspace.sidebarGrouping = SidebarGrouping.project.name;
        await tester.pump();
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(tester.getCenter(_inSidebar(find.text('Pending'))));
        await tester.pump();

        final clearBtn = find.byKey(
          const ValueKey('sidebar-pending-clear-all'),
        );
        expect(clearBtn, findsOneWidget);
        await tester.tap(clearBtn);
        await tester.pump();

        // Unread and manual pending are cleared, while needsInput stays untouched.
        expect(unread.status, ThreadStatus.idle);
        expect(pend.pending, isFalse);
        expect(wait.status, ThreadStatus.needsInput);
        expect(_inSidebar(find.text('Pending')), findsOneWidget);
      },
    );

    testWidgets(
      'row hover bookmark toggles pending without switching current conversation, and card header bookmark toggles current',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final now = DateTime.now();
        final env = _makeEnv([
          SessionRecord(
            id: 'a',
            title: 'Focus A',
            updatedAt: now,
            cwd: '/tmp/app',
          ),
          SessionRecord(
            id: 'b',
            title: 'Other B',
            updatedAt: now.subtract(const Duration(minutes: 2)),
            cwd: '/tmp/app',
          ),
        ]);
        await tester.pumpWidget(BaoCodeApp(workspace: env.workspace));
        await tester.runAsync(env.workspace.load);
        await tester.pump();

        final a = _thread(env.workspace, 'a');
        final b = _thread(env.workspace, 'b');
        env.workspace.select(a);
        await tester.pump();

        // Card header bookmark toggles current conversation A.
        final headerBookmark = find.byKey(
          const ValueKey('chat-bookmark-button-a'),
        );
        expect(headerBookmark, findsOneWidget);
        await tester.tap(headerBookmark);
        await tester.pump();
        expect(a.pending, isTrue);

        // Hovering B and clicking its bookmark marks B without switching away from A.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(tester.getCenter(_inSidebar(find.text('Other B'))));
        await tester.pump();

        final rowBookmark = _inSidebar(
          find.byIcon(Icons.bookmark_border_rounded),
        );
        expect(rowBookmark, findsOneWidget);
        await tester.tap(rowBookmark);
        await tester.pump();

        expect(b.pending, isTrue);
        expect(env.workspace.current, same(a));

        // Attention popover includes pending entries without lighting the bell badge dot.
        final snapshot = collectSidebarAttention(env.workspace);
        expect(
          snapshot.entries
              .where((e) => e.bucket == AttentionBucket.pending)
              .length,
          2,
        );
        expect(snapshot.badge, isNull);
      },
    );

    testWidgets(
      'static back/forward buttons reflect disabled state and show target conversation title in tooltip',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final now = DateTime.now();
        final env = _makeEnv([
          SessionRecord(
            id: 'a',
            title: 'Alpha Chat',
            updatedAt: now,
            cwd: '/tmp/app',
          ),
          SessionRecord(
            id: 'b',
            title: 'Beta Chat',
            updatedAt: now.subtract(const Duration(minutes: 1)),
            cwd: '/tmp/app',
          ),
        ]);
        await tester.pumpWidget(BaoCodeApp(workspace: env.workspace));
        await tester.runAsync(env.workspace.load);
        await tester.pump();

        final a = _thread(env.workspace, 'a');
        final b = _thread(env.workspace, 'b');
        env.workspace.select(a);
        await tester.pump();
        expect(env.workspace.current, same(a));

        final backFinder = find.byKey(IdeNavigationButtons.backButtonKey);
        final forwardFinder = find.byKey(IdeNavigationButtons.forwardButtonKey);
        expect(backFinder, findsOneWidget);
        expect(forwardFinder, findsOneWidget);

        // Initially both disabled.
        expect(tester.widget<IdeActionButton>(backFinder).onPressed, isNull);
        expect(tester.widget<IdeActionButton>(forwardFinder).onPressed, isNull);

        // Navigate to B: back enabled with tooltip naming Alpha Chat.
        env.workspace.select(b);
        await tester.pump();
        final backBtn = tester.widget<IdeActionButton>(backFinder);
        expect(backBtn.onPressed, isNotNull);
        expect(backBtn.tooltip, contains('Back: Alpha Chat'));
        expect(tester.widget<IdeActionButton>(forwardFinder).onPressed, isNull);

        // Tap back: returns to A, forward enabled with tooltip naming Beta Chat.
        await tester.tap(backFinder);
        await tester.pump();
        expect(env.workspace.current, same(a));
        final forwardBtn = tester.widget<IdeActionButton>(forwardFinder);
        expect(forwardBtn.onPressed, isNotNull);
        expect(forwardBtn.tooltip, contains('Forward: Beta Chat'));

        // Tap forward: returns to B.
        await tester.tap(forwardFinder);
        await tester.pump();
        expect(env.workspace.current, same(b));
      },
    );

    testWidgets(
      'clearing Pending header clears folded aside unread/pending and attention popover clear respects project filter',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final now = DateTime.now();
        final store = MemoryPreferenceStore();
        await store.write({
          'sidebar': {
            'asides': {
              'child': {'parent': 'parent', 'from': 'msg-1', 'at': 'msg-1'},
            },
            'foldedAsides': ['parent'],
          },
        });
        final env = _makeEnv([
          SessionRecord(
            id: 'parent',
            title: 'Parent Chat',
            updatedAt: now,
            cwd: '/tmp/alpha',
          ),
          SessionRecord(
            id: 'child',
            title: 'Folded Child',
            updatedAt: now.subtract(const Duration(minutes: 1)),
            cwd: '/tmp/alpha',
          ),
          SessionRecord(
            id: 'other',
            title: 'Beta Pending',
            updatedAt: now.subtract(const Duration(minutes: 2)),
            cwd: '/tmp/beta',
          ),
        ], store: store);
        await tester.runAsync(env.workspace.load);
        await tester.pumpWidget(BaoCodeApp(workspace: env.workspace));
        await tester.pump();

        final parent = _thread(env.workspace, 'parent');
        final child = _thread(env.workspace, 'child');
        final other = _thread(env.workspace, 'other');
        env.workspace.select(parent);

        // Mark folded child pending: parent is promoted into Pending section
        // even though parent itself is idle, and header clear clears child too.
        env.workspace.setPending(child, true);
        await tester.pump();
        expect(_inSidebar(find.text('Pending')), findsOneWidget);

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(tester.getCenter(_inSidebar(find.text('Pending'))));
        await tester.pump();

        final clearBtn = find.byKey(
          const ValueKey('sidebar-pending-clear-all'),
        );
        expect(clearBtn, findsOneWidget);
        await tester.tap(clearBtn);
        await tester.pump();
        expect(child.pending, isFalse);
        expect(_inSidebar(find.text('Pending')), findsNothing);

        // Attention popover clear only clears currently filtered project entries.
        env.workspace.setPending(parent, true);
        env.workspace.setPending(other, true);
        await tester.pump();

        await tester.tap(find.byKey(sidebarAttentionButtonKey));
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('sidebar-attention-project-/tmp/alpha')),
        );
        await tester.pump();
        await tester.tap(
          find.descendant(
            of: find.byKey(sidebarAttentionPopoverKey),
            matching: find.text('Clear all'),
          ),
        );
        await tester.pump();

        expect(parent.pending, isFalse);
        expect(other.pending, isTrue);
      },
    );
  });
}
