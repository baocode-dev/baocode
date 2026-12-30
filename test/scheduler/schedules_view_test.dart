import 'package:baocode/chat/chat_session.dart' show ComposerMessage;
import 'package:baocode/chat/composer/session_model_picker.dart';
import 'package:baocode/chat/widgets/scroll_edge_fade.dart';
import 'package:baocode/customize/customization_store.dart';
import 'package:baocode/ide/ide_back_button.dart';
import 'package:baocode/ide/ide_modal.dart';
import 'package:baocode/ide/ide_switch.dart';
import 'package:baocode/kernel/agent_kernel.dart' show SessionRecord;
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/scheduler/builtin_scheduler.dart';
import 'package:baocode/scheduler/schedule_editor_modal.dart';
import 'package:baocode/scheduler/scheduled_task.dart';
import 'package:baocode/scheduler/schedules_view.dart';
import 'package:baocode/scheduler/task_scheduler_service.dart';
import 'package:baocode/sidebar/sidebar.dart' show Sidebar;
import 'package:baocode/sidebar/thread_tag_view.dart' show ThreadTagStrip;
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:baocode/workbench.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kBackMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';

void main() {
  final fixedNow = DateTime(2026, 12, 30, 11, 20);

  Widget wrap(Widget child, {Locale locale = const Locale('en')}) {
    final theme = buildAppTheme();
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      theme: theme,
      home: Scaffold(backgroundColor: AppColors.background, body: child),
    );
  }

  Workspace makeWorkspaceWithSession({
    String sessionId = 'sess-alpha-001',
    String title = 'Release Pipeline Audit',
    String projectPath = '/tmp/baocode-app',
  }) {
    final ws = Workspace.mock();
    ws.addProjectFolders([projectPath]);
    final project = ws.projectAt(projectPath);
    ws.startAgent(
      project,
      resume: SessionRecord(
        id: sessionId,
        title: title,
        updatedAt: DateTime(2026, 12, 30, 11, 0),
        cwd: projectPath,
      ),
    );
    return ws;
  }

  group('SchedulesView core interactions', () {
    testWidgets('empty state shows concise guidance and single create CTA', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => fixedNow,
      );
      addTearDown(service.dispose);
      await service.load();
      final workspace = makeWorkspaceWithSession();
      addTearDown(workspace.dispose);

      await tester.pumpWidget(
        wrap(
          SchedulesView(
            scheduler: service,
            workspace: workspace,
            onClose: () {},
            clock: () => fixedNow,
            showTitleBar: false,
          ),
        ),
      );

      expect(find.text('Schedules'), findsOneWidget);
      expect(find.text('No scheduled tasks'), findsOneWidget);
      expect(find.text('baocode-schedule'), findsOneWidget);
      // Single focused CTA in empty state (no duplicate header button/filters).
      expect(find.text('New Schedule'), findsOneWidget);
      expect(find.text('Active'), findsNothing);
      expect(find.text('Paused'), findsNothing);
    });

    testWidgets(
      'renders compact SliverGrid cards with prompt preview, cadence, model, '
      'bound session jump, filtering, and live CLI updates',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 760);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final service = TaskSchedulerService(
          store: MemoryScheduleStore(),
          clock: () => fixedNow,
        );
        addTearDown(service.dispose);
        await service.load();
        final workspace = makeWorkspaceWithSession(
          sessionId: 'sess-alpha-001',
          title: 'Release Pipeline Audit',
          projectPath: '/tmp/baocode-app',
        );
        addTearDown(workspace.dispose);
        final firstModel = workspace.current!.session.models!.options.first;

        await service.createTask(
          cron: '*/20 * * * *',
          prompt: 'Inspect nightly build failures and post a summary.',
          name: 'Nightly Check',
          sessionId: 'sess-alpha-001',
          cwd: '/tmp/baocode-app',
        );
        final pausedTask = await service.createTask(
          cron: '0 9 * * 1-5',
          prompt: 'Prepare morning standup notes.',
          name: 'Standup Digest',
          newChat: true,
          cwd: '/tmp/docs-repo',
          model: firstModel.id,
          effort: 'high',
        );
        await service.pauseTask(pausedTask.id);

        AgentThread? openedThread;
        await tester.pumpWidget(
          wrap(
            SchedulesView(
              scheduler: service,
              workspace: workspace,
              onClose: () {},
              onOpenAgent: (thread) => openedThread = thread,
              clock: () => fixedNow,
              showTitleBar: false,
            ),
          ),
        );

        // True SliverGrid layout with multi-column cards on wide viewport.
        expect(find.byType(SliverGrid), findsOneWidget);
        final card1Pos = tester.getTopLeft(find.text('Nightly Check'));
        final card2Pos = tester.getTopLeft(find.text('Standup Digest'));
        expect(card1Pos.dy, closeTo(card2Pos.dy, 1.0));
        expect(card2Pos.dx, greaterThan(card1Pos.dx));

        // Cards surface prompt preview & human cadence without raw cron noise.
        expect(find.text('Nightly Check'), findsOneWidget);
        expect(
          find.text('Inspect nightly build failures and post a summary.'),
          findsOneWidget,
        );
        expect(find.textContaining('Every 20 min'), findsOneWidget);
        expect(find.text('*/20 * * * *'), findsNothing);
        expect(find.text('Release Pipeline Audit'), findsOneWidget);

        expect(find.text('Standup Digest'), findsOneWidget);
        expect(find.text('Prepare morning standup notes.'), findsOneWidget);
        expect(find.text('Weekdays 09:00'), findsOneWidget);
        expect(
          find.textContaining('docs-repo · ${firstModel.label}'),
          findsOneWidget,
        );

        // Clicking bound session jumps directly to that thread without opening
        // the secondary editor page.
        await tester.tap(find.text('Release Pipeline Audit'));
        await tester.pump();
        expect(openedThread?.id, 'sess-alpha-001');
        expect(find.byType(ScheduleEditorPage), findsNothing);

        // Clicking the card opens the native secondary detail/edit page (no modal dialog).
        await tester.tap(find.text('Nightly Check'));
        await tester.pumpAndSettle();
        expect(find.byType(ScheduleEditorPage), findsOneWidget);
        expect(find.byType(Dialog), findsNothing);
        expect(find.byType(IdeModal), findsNothing);
        expect(find.byType(IdeBackButton), findsOneWidget);
        await tester.tap(find.byType(IdeBackButton));
        await tester.pumpAndSettle();
        expect(find.byType(ScheduleEditorPage), findsNothing);

        // Filter to Paused only.
        await tester.tap(find.text('Paused'));
        await tester.pump();
        expect(find.text('Standup Digest'), findsOneWidget);
        expect(find.text('Nightly Check'), findsNothing);

        // Switch back to All and simulate an external CLI one-time creation.
        // One-time tasks stay hidden by default until toggled on in the header.
        await tester.tap(find.text('All'));
        await tester.pump();
        await service.createTask(
          delay: '30m',
          prompt: 'Check deployment rollout status',
          name: 'CLI Rollout Check',
          newChat: true,
          cwd: '/tmp/baocode-app',
        );
        await tester.pump();
        expect(find.text('CLI Rollout Check'), findsNothing);
        expect(find.text('One-time (1)'), findsOneWidget);

        await tester.tap(find.text('One-time (1)'));
        await tester.pump();
        expect(find.text('CLI Rollout Check'), findsOneWidget);
        expect(find.textContaining('Once ·'), findsOneWidget);
      },
    );

    testWidgets('toggle pause/resume, run now, and confirm delete', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1100, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      var dispatchOutcome = ScheduleDispatchOutcome.delivered;
      String? dispatchError;
      var dispatchCount = 0;

      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => fixedNow,
        dispatcher: (_, _) async {
          dispatchCount++;
          return (outcome: dispatchOutcome, error: dispatchError);
        },
      );
      addTearDown(service.dispose);
      await service.load();
      final workspace = makeWorkspaceWithSession();
      addTearDown(workspace.dispose);

      final task = await service.createTask(
        cron: '0 * * * *',
        prompt: 'Check CI health',
        name: 'CI Watch',
        sessionId: 'sess-alpha-001',
      );

      await tester.pumpWidget(
        wrap(
          SchedulesView(
            scheduler: service,
            workspace: workspace,
            onClose: () {},
            clock: () => fixedNow,
            showTitleBar: false,
          ),
        ),
      );

      // Pause via IdeSwitch.
      await tester.tap(find.byType(IdeSwitch));
      await tester.pump();
      expect(service.getTask(task.id)!.enabled, isFalse);

      // Resume via IdeSwitch.
      await tester.tap(find.byType(IdeSwitch));
      await tester.pump();
      expect(service.getTask(task.id)!.enabled, isTrue);

      // Without hovering, tapping the hidden Run / Delete corner must NOT
      // trigger hidden actions (it opens the card editor instead).
      final hiddenPlayCenter = tester.getCenter(find.byIcon(Codicons.play));
      final hiddenTrashCenter = tester.getCenter(find.byIcon(Codicons.trash));
      await tester.tapAt(hiddenTrashCenter);
      await tester.pumpAndSettle();
      expect(find.text('Delete schedule'), findsNothing);
      expect(find.byType(ScheduleEditorPage), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      await tester.tapAt(hiddenPlayCenter);
      await tester.pumpAndSettle();
      expect(dispatchCount, 0);
      expect(find.byType(ScheduleEditorPage), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      // Hover the card to reveal Run / Delete actions.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: tester.getCenter(find.text('CI Watch')));
      await tester.pumpAndSettle();

      // Run now succeeds -> increments runCount & shows toast.
      await tester.tap(find.byIcon(Codicons.play));
      await tester.pump();
      expect(dispatchCount, 1);
      expect(service.getTask(task.id)!.runCount, 1);
      expect(find.text('Sent "CI Watch" to chat'), findsOneWidget);

      // Run now fails -> surfaces compact error line on the card.
      dispatchOutcome = ScheduleDispatchOutcome.failed;
      dispatchError = 'Target session disconnected';
      await tester.tap(find.byIcon(Codicons.play));
      await tester.pump();
      expect(find.text('Target session disconnected'), findsOneWidget);

      // Delete asks confirmation; cancel preserves task.
      await tester.tap(find.byIcon(Codicons.trash));
      await tester.pumpAndSettle();
      expect(find.text('Delete schedule'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(service.tasks, hasLength(1));

      // Re-hover card and confirm deletion removes task immediately.
      await mouse.moveTo(tester.getCenter(find.text('CI Watch')));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Codicons.trash));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(service.tasks, isEmpty);
      expect(find.text('No scheduled tasks'), findsOneWidget);

      // Drain toast timer cleanly.
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets(
      'create secondary page reuses SessionModelPicker in non-mutating draft '
      'mode, validates cron live, and edit page prefills existing values '
      'accurately',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 820);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final service = TaskSchedulerService(
          store: MemoryScheduleStore(),
          clock: () => fixedNow,
        );
        addTearDown(service.dispose);
        await service.load();
        final workspace = makeWorkspaceWithSession(
          sessionId: 'sess-alpha-001',
          title: 'Release Pipeline Audit',
          projectPath: '/tmp/baocode-app',
        );
        // Start an active (non-resumed) thread and run one quick mock turn so
        // MockClaudeCodeTransport's initialize response populates the full
        // multi-model & effort catalog on the current session.
        final activeThread = workspace.startAgent(
          workspace.projectAt('/tmp/baocode-app'),
        );
        addTearDown(workspace.dispose);

        final liveSession = activeThread.session;
        liveSession.send(const ComposerMessage(text: 'init'));
        for (var i = 0; i < 40 && liveSession.models!.options.length < 2; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        liveSession.stop();
        await tester.pump(const Duration(milliseconds: 100));

        await tester.pumpWidget(
          wrap(
            SchedulesView(
              scheduler: service,
              workspace: workspace,
              onClose: () {},
              clock: () => fixedNow,
              showTitleBar: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final initialLiveModelId = liveSession.models!.selected.id;
        final alternateModel = liveSession.models!.options.firstWhere(
          (o) => o.id != initialLiveModelId,
        );

        // Open create secondary page from empty state (no modal dialog).
        await tester.tap(find.text('New Schedule'));
        await tester.pumpAndSettle();
        expect(find.byType(ScheduleEditorPage), findsOneWidget);
        expect(find.byType(Dialog), findsNothing);
        expect(find.byType(IdeModal), findsNothing);
        expect(find.byType(IdeBackButton), findsOneWidget);

        // New tasks default to New chat and Workspace default (not pinned).
        expect(find.byType(SessionModelPicker), findsOneWidget);
        expect(find.text('Workspace default'), findsOneWidget);

        // Open the reused model picker, verify Esc dismisses the popover first
        // without leaving the secondary page.
        await tester.ensureVisible(find.byType(SessionModelPicker));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(SessionModelPicker));
        await tester.pumpAndSettle();
        expect(find.text(alternateModel.label), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text(alternateModel.label), findsNothing);
        expect(find.byType(ScheduleEditorPage), findsOneWidget);

        // Re-open model picker and pick an alternate model in draft mode.
        await tester.tap(find.byType(SessionModelPicker));
        await tester.pumpAndSettle();
        await tester.tap(find.text(alternateModel.label).last);
        await tester.pumpAndSettle();

        // Live ChatSession model must NOT have been mutated!
        expect(liveSession.models!.selected.id, initialLiveModelId);

        // Switching back to Workspace default clears draft model & effort.
        await tester.tap(find.byType(SessionModelPicker));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Workspace default').last);
        await tester.pumpAndSettle();
        expect(find.text('Workspace default'), findsOneWidget);

        // Pick alternate model again so the created task persists it.
        await tester.tap(find.byType(SessionModelPicker));
        await tester.pumpAndSettle();
        await tester.tap(find.text(alternateModel.label).last);
        await tester.pumpAndSettle();

        // Default preset (Weekdays 09:00) previews 3 upcoming runs.
        expect(find.textContaining('Tomorrow 09:00'), findsOneWidget);
        expect(find.textContaining('01-01 09:00'), findsOneWidget);
        expect(find.textContaining('01-04 09:00'), findsOneWidget);

        // Fill prompt (0) & name (1) inside the secondary page.
        final editorFields = find.descendant(
          of: find.byType(ScheduleEditorPage),
          matching: find.byType(TextField),
        );
        await tester.enterText(editorFields.at(0), 'Verify latency metrics');
        await tester.enterText(editorFields.at(1), 'Metrics Sweep');
        await tester.pump();

        // Invalid cron (2) shows inline error and disables Create.
        await tester.enterText(editorFields.at(2), 'invalid cron');
        await tester.pump();
        expect(find.textContaining('expected 5 fields'), findsOneWidget);

        // Clicking a cron preset fixes it and updates live 3-run preview.
        await tester.tap(find.text('Every 15m'));
        await tester.pump();
        expect(find.textContaining('Today 11:30'), findsOneWidget);
        expect(find.textContaining('Today 11:45'), findsOneWidget);
        expect(find.textContaining('Today 12:00'), findsOneWidget);

        // Submit creates task with persisted draft model and returns to list.
        await tester.tap(find.text('Create'));
        await tester.pumpAndSettle();
        expect(find.byType(ScheduleEditorPage), findsNothing);
        expect(service.tasks, hasLength(1));
        final created = service.tasks.single;
        expect(created.name, 'Metrics Sweep');
        expect(created.cron, '*/15 * * * *');
        expect(created.newChat, isTrue);
        expect(created.model, alternateModel.id);
        expect(find.textContaining(alternateModel.label), findsOneWidget);

        // Tap card directly to edit existing task: fields prefill accurately.
        await tester.tap(find.text('Metrics Sweep'));
        await tester.pumpAndSettle();
        expect(find.byType(ScheduleEditorPage), findsOneWidget);
        expect(find.byType(Dialog), findsNothing);
        expect(find.text('Edit Schedule'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(ScheduleEditorPage),
            matching: find.text('Metrics Sweep'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(ScheduleEditorPage),
            matching: find.text('Verify latency metrics'),
          ),
          findsOneWidget,
        );

        // Switch to One-time and pick "In 30m" preset.
        await tester.tap(find.text('One-time'));
        await tester.pump();
        await tester.tap(find.text('In 30m'));
        await tester.pump();

        // Verify SSH path rejection on directory field.
        final editFields = find.descendant(
          of: find.byType(ScheduleEditorPage),
          matching: find.byType(TextField),
        );
        // Prompt(0), Name(1), RunAt(2), Directory(3)
        await tester.enterText(editFields.at(3), 'ssh://prod/srv/app');
        await tester.pump();
        expect(
          find.text('Remote SSH directories are not supported'),
          findsOneWidget,
        );

        await tester.enterText(editFields.at(3), '/tmp/baocode-app');
        await tester.pump();
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();

        final updated = service.getTask(created.id)!;
        expect(updated.id, created.id);
        expect(updated.kind, ScheduleKind.once);
        expect(updated.newChat, isTrue);
        expect(updated.cwd, '/tmp/baocode-app');
        expect(updated.model, alternateModel.id);
      },
    );

    testWidgets(
      'editing non-zero-second expired or paused one-shot tasks without '
      'changing time preserves exact runAt, paused state, and runCount',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 820);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final pastRunAt = DateTime(2026, 12, 30, 10, 15, 37);
        final pausedFutureRunAt = DateTime(2026, 12, 30, 14, 30, 42);
        final store = MemoryScheduleStore([
          ScheduledTask(
            id: 'sch_past0001',
            name: 'Completed Once',
            prompt: 'Old expired prompt',
            cwd: '/tmp/baocode-app',
            newChat: true,
            spec: ScheduleSpec.once(pastRunAt),
            enabled: false,
            runCount: 1,
            createdAt: DateTime(2026, 12, 30, 9, 0),
            lastRunAt: pastRunAt,
          ),
          ScheduledTask(
            id: 'sch_paus0002',
            name: 'Paused Future Once',
            prompt: 'Old paused prompt',
            cwd: '/tmp/baocode-app',
            newChat: true,
            spec: ScheduleSpec.once(pausedFutureRunAt),
            enabled: false,
            runCount: 0,
            createdAt: DateTime(2026, 12, 30, 9, 5),
          ),
        ]);
        final service = TaskSchedulerService(
          store: store,
          clock: () => fixedNow,
        );
        addTearDown(service.dispose);
        await service.load();
        final workspace = makeWorkspaceWithSession();
        addTearDown(workspace.dispose);

        await tester.pumpWidget(
          wrap(
            SchedulesView(
              scheduler: service,
              workspace: workspace,
              onClose: () {},
              clock: () => fixedNow,
              showTitleBar: false,
            ),
          ),
        );

        // One-time tasks are hidden by default until toggled in header.
        expect(find.text('Completed Once'), findsNothing);
        expect(find.text('Paused Future Once'), findsNothing);
        expect(find.text('One-time (2)'), findsOneWidget);
        await tester.tap(find.text('One-time (2)'));
        await tester.pump();

        // 1. Tap expired completed one-shot card directly to edit: only
        // change prompt/name and save without touching runAt.
        await tester.tap(find.text('Completed Once'));
        await tester.pumpAndSettle();

        expect(find.text('2026-12-30 10:15:37'), findsOneWidget);
        expect(
          find.text('Must be at least 5 seconds in the future'),
          findsNothing,
        );

        final editorFields = find.descendant(
          of: find.byType(ScheduleEditorPage),
          matching: find.byType(TextField),
        );
        await tester.enterText(editorFields.at(0), 'Updated expired prompt');
        await tester.enterText(editorFields.at(1), 'Completed Once Renamed');
        await tester.pump();

        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();

        final savedPast = service.getTask('sch_past0001')!;
        expect(savedPast.name, 'Completed Once Renamed');
        expect(savedPast.prompt, 'Updated expired prompt');
        expect(savedPast.runAt, pastRunAt);
        expect(savedPast.enabled, isFalse);
        expect(savedPast.runCount, 1);

        // 2. Tap paused future one-shot card directly to edit: only change
        // name and save -> must NOT silently re-enable or truncate seconds.
        await tester.tap(find.text('Paused Future Once'));
        await tester.pumpAndSettle();

        expect(find.text('2026-12-30 14:30:42'), findsOneWidget);
        final pausedFields = find.descendant(
          of: find.byType(ScheduleEditorPage),
          matching: find.byType(TextField),
        );
        await tester.enterText(pausedFields.at(1), 'Paused Future Renamed');
        await tester.pump();

        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();

        final savedPaused = service.getTask('sch_paus0002')!;
        expect(savedPaused.name, 'Paused Future Renamed');
        expect(savedPaused.runAt, pausedFutureRunAt);
        expect(savedPaused.enabled, isFalse);
        expect(savedPaused.runCount, 0);
      },
    );

    testWidgets(
      'preserves Workspace default, effort-only legacy tasks, and unknown '
      'draftModelId without spoofing live session model',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 820);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final service = TaskSchedulerService(
          store: MemoryScheduleStore([
            ScheduledTask(
              id: 'sch_effortonly',
              name: 'Effort Only Legacy',
              prompt: 'Run with effort only',
              cwd: '/tmp/baocode-app',
              newChat: true,
              model: null,
              effort: 'high',
              spec: ScheduleSpec.cron('0 9 * * *'),
              enabled: true,
              createdAt: DateTime(2026, 12, 30, 9, 0),
            ),
            ScheduledTask(
              id: 'sch_ghostmodel',
              name: 'Disabled Plugin Model',
              prompt: 'Run with removed plugin model',
              cwd: '/tmp/baocode-app',
              newChat: true,
              model: '@plugin:removed/ghost-model',
              effort: 'xhigh',
              spec: ScheduleSpec.cron('0 10 * * *'),
              enabled: true,
              createdAt: DateTime(2026, 12, 30, 9, 5),
            ),
          ]),
          clock: () => fixedNow,
        );
        addTearDown(service.dispose);
        await service.load();

        final workspace = makeWorkspaceWithSession();
        addTearDown(workspace.dispose);
        final active = workspace.startAgent(
          workspace.projectAt('/tmp/baocode-app'),
        );
        final liveSession = active.session;
        liveSession.send(const ComposerMessage(text: 'init'));
        for (var i = 0; i < 40 && liveSession.models!.options.length < 2; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        liveSession.stop();
        await tester.pump(const Duration(milliseconds: 100));
        final liveModelLabel = liveSession.models!.selected.label;

        await tester.pumpWidget(
          wrap(
            SchedulesView(
              scheduler: service,
              workspace: workspace,
              onClose: () {},
              clock: () => fixedNow,
              showTitleBar: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Create without touching model picker keeps model == null, effort == null.
        await tester.tap(find.text('New Schedule'));
        await tester.pumpAndSettle();
        final createFields = find.descendant(
          of: find.byType(ScheduleEditorPage),
          matching: find.byType(TextField),
        );
        await tester.enterText(createFields.at(0), 'Default model run');
        await tester.enterText(createFields.at(1), 'Default Task');
        await tester.pump();
        await tester.tap(find.text('Create'));
        await tester.pumpAndSettle();
        final defaultCreated = service.tasks.firstWhere(
          (t) => t.name == 'Default Task',
        );
        expect(defaultCreated.model, isNull);
        expect(defaultCreated.effort, isNull);

        // 2. Edit legacy effort-only task -> shows "Workspace default · High" and preserves both.
        await tester.tap(find.text('Effort Only Legacy'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(ScheduleEditorPage),
            matching: find.text('Workspace default · High'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        final savedEffortOnly = service.getTask('sch_effortonly')!;
        expect(savedEffortOnly.model, isNull);
        expect(savedEffortOnly.effort, 'high');

        // 3. Edit task with unknown model -> trigger preserves raw draftModelId instead of live model.
        await tester.tap(find.text('Disabled Plugin Model'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(SessionModelPicker),
            matching: find.text('@plugin:removed/ghost-model · XHigh'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(SessionModelPicker),
            matching: find.textContaining(liveModelLabel),
          ),
          findsNothing,
        );
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        final savedGhost = service.getTask('sch_ghostmodel')!;
        expect(savedGhost.model, '@plugin:removed/ghost-model');
        expect(savedGhost.effort, 'xhigh');
      },
    );

    testWidgets('Escape clears search first, then closes view', (tester) async {
      tester.view.physicalSize = const Size(1024, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => fixedNow,
      );
      addTearDown(service.dispose);
      await service.load();
      await service.createTask(
        cron: '0 * * * *',
        prompt: 'Ping',
        name: 'Hourly Ping',
        newChat: true,
        cwd: '/tmp/a',
      );
      final workspace = makeWorkspaceWithSession();
      addTearDown(workspace.dispose);

      var closed = 0;
      await tester.pumpWidget(
        wrap(
          SchedulesView(
            scheduler: service,
            workspace: workspace,
            onClose: () => closed++,
            clock: () => fixedNow,
            showTitleBar: false,
          ),
        ),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(closed, 1);
    });

    testWidgets(
      'secondary pages return via IdeBackButton, Esc, and mouse back while '
      'preserving list filter and scroll offset',
      (tester) async {
        tester.view.physicalSize = const Size(900, 560);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final service = TaskSchedulerService(
          store: MemoryScheduleStore(),
          clock: () => fixedNow,
        );
        addTearDown(service.dispose);
        await service.load();
        for (var i = 1; i <= 18; i++) {
          final task = await service.createTask(
            cron: '0 9 * * *',
            prompt: 'Scheduled check number $i',
            name: 'Task ${i.toString().padLeft(2, '0')}',
            newChat: true,
            cwd: '/tmp/baocode-app',
          );
          if (i == 18) {
            await service.pauseTask(task.id);
          }
        }
        final workspace = makeWorkspaceWithSession();
        addTearDown(workspace.dispose);

        var closed = 0;
        await tester.pumpWidget(
          wrap(
            SchedulesView(
              scheduler: service,
              workspace: workspace,
              onClose: () => closed++,
              clock: () => fixedNow,
              showTitleBar: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Filter to Active and scroll list down.
        await tester.tap(find.text('Active'));
        await tester.pumpAndSettle();
        final scrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          ),
        );
        scrollable.position.jumpTo(220);
        await tester.pumpAndSettle();
        expect(scrollable.position.pixels, closeTo(220, 1.0));

        // 1. Open New Schedule secondary page -> Esc returns to list without closing view.
        await tester.tap(find.text('New Schedule'));
        await tester.pumpAndSettle();
        expect(find.byType(ScheduleEditorPage), findsOneWidget);
        expect(find.byType(Dialog), findsNothing);
        expect(find.byType(IdeModal), findsNothing);
        expect(find.text('New Schedule'), findsOneWidget);
        expect(find.byType(IdeBackButton), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(ScheduleEditorPage), findsNothing);
        expect(closed, 0);
        expect(scrollable.position.pixels, closeTo(220, 1.0));

        // 2. Open an existing scrolled card -> mouse back side button returns to list.
        final visibleCard = find.text('Task 10');
        expect(visibleCard, findsOneWidget);
        await tester.tap(visibleCard);
        await tester.pumpAndSettle();
        expect(find.byType(ScheduleEditorPage), findsOneWidget);
        expect(find.byType(Dialog), findsNothing);
        expect(find.text('Edit Schedule'), findsOneWidget);

        final center = tester.getCenter(find.byType(ScheduleEditorPage));
        final mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          buttons: kBackMouseButton,
        );
        addTearDown(mouse.removePointer);
        await mouse.down(center);
        await mouse.up();
        await tester.pumpAndSettle();

        expect(find.byType(ScheduleEditorPage), findsNothing);
        expect(closed, 0);
        expect(scrollable.position.pixels, closeTo(220, 1.0));
        // Active filter stayed intact (paused Task 18 remains excluded).
        expect(find.text('Task 18'), findsNothing);
      },
    );

    testWidgets(
      'detail/edit secondary page supports live toggle, run now, bound session '
      'jump, save without clobbering toggle, and delete back to list',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 760);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        var dispatchCount = 0;
        final service = TaskSchedulerService(
          store: MemoryScheduleStore(),
          clock: () => fixedNow,
          dispatcher: (_, _) async {
            dispatchCount++;
            return (outcome: ScheduleDispatchOutcome.delivered, error: null);
          },
        );
        addTearDown(service.dispose);
        await service.load();

        final workspace = makeWorkspaceWithSession(
          sessionId: 'sess-alpha-001',
          title: 'Release Pipeline Audit',
          projectPath: '/tmp/baocode-app',
        );
        addTearDown(workspace.dispose);

        final task = await service.createTask(
          cron: '0 9 * * 1-5',
          prompt: 'Audit release branch status',
          name: 'Release Audit',
          sessionId: 'sess-alpha-001',
          cwd: '/tmp/baocode-app',
        );

        AgentThread? openedThread;
        await tester.pumpWidget(
          wrap(
            SchedulesView(
              scheduler: service,
              workspace: workspace,
              onClose: () {},
              onOpenAgent: (thread) => openedThread = thread,
              clock: () => fixedNow,
              showTitleBar: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Enter detail/edit secondary page.
        await tester.tap(find.text('Release Audit'));
        await tester.pumpAndSettle();
        expect(find.byType(ScheduleEditorPage), findsOneWidget);
        expect(find.byType(Dialog), findsNothing);
        expect(find.text(task.id), findsOneWidget);

        // Jump to bound session right from detail overview.
        await tester.tap(
          find.descendant(
            of: find.byType(ScheduleEditorPage),
            matching: find.text('Release Pipeline Audit'),
          ),
        );
        await tester.pump();
        expect(openedThread?.id, 'sess-alpha-001');

        // Run now from secondary page top bar -> updates live run count & toast.
        await tester.tap(
          find.descendant(
            of: find.byType(ScheduleEditorPage),
            matching: find.byIcon(Codicons.play),
          ),
        );
        await tester.pump();
        expect(dispatchCount, 1);
        expect(service.getTask(task.id)!.runCount, 1);
        expect(find.text('Sent "Release Audit" to chat'), findsOneWidget);
        expect(find.text('1 runs'), findsOneWidget);

        // Toggle pause inside detail page, then edit name and save -> paused
        // state must be preserved rather than overwritten by stale snapshot.
        await tester.tap(
          find.descendant(
            of: find.byType(ScheduleEditorPage),
            matching: find.byType(IdeSwitch),
          ),
        );
        await tester.pump();
        expect(service.getTask(task.id)!.enabled, isFalse);

        final fields = find.descendant(
          of: find.byType(ScheduleEditorPage),
          matching: find.byType(TextField),
        );
        await tester.enterText(fields.at(1), 'Release Audit Renamed');
        await tester.pump();
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();

        expect(find.byType(ScheduleEditorPage), findsNothing);
        final updated = service.getTask(task.id)!;
        expect(updated.name, 'Release Audit Renamed');
        expect(updated.enabled, isFalse);

        // Re-open detail page and delete from top bar -> returns to list.
        await tester.tap(find.text('Release Audit Renamed'));
        await tester.pumpAndSettle();
        expect(find.byType(ScheduleEditorPage), findsOneWidget);

        await tester.tap(
          find.descendant(
            of: find.byType(ScheduleEditorPage),
            matching: find.byIcon(Codicons.trash),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Delete schedule'), findsOneWidget);
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();

        expect(service.tasks, isEmpty);
        expect(find.byType(ScheduleEditorPage), findsNothing);
        expect(find.text('No scheduled tasks'), findsOneWidget);

        // External deletion while viewing a task smoothly returns to the list.
        final externalTask = await service.createTask(
          cron: '0 10 * * *',
          prompt: 'External check',
          name: 'External Task',
          newChat: true,
          cwd: '/tmp/baocode-app',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('External Task'));
        await tester.pumpAndSettle();
        expect(find.byType(ScheduleEditorPage), findsOneWidget);

        await service.deleteTask(externalTask.id);
        await tester.pumpAndSettle();
        expect(find.byType(ScheduleEditorPage), findsNothing);
        expect(find.text('No scheduled tasks'), findsOneWidget);

        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'hides one-time schedules by default until toggled on, and auto-reveals '
      'when creating a new one-time schedule',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 760);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final service = TaskSchedulerService(
          store: MemoryScheduleStore([
            ScheduledTask(
              id: 'sch_cron_keep',
              name: 'Daily Digest',
              prompt: 'Summarize daily commits',
              cwd: '/tmp/baocode-app',
              newChat: true,
              spec: ScheduleSpec.cron('0 9 * * *'),
              enabled: true,
              createdAt: DateTime(2026, 12, 30, 8, 0),
              nextRunAt: DateTime(2026, 12, 31, 9, 0),
            ),
            ScheduledTask(
              id: 'sch_once_pending',
              name: 'Pending Rollout Check',
              prompt: 'Check canary rollout',
              cwd: '/tmp/baocode-app',
              newChat: true,
              spec: ScheduleSpec.once(DateTime(2026, 12, 30, 12, 0)),
              enabled: true,
              createdAt: DateTime(2026, 12, 30, 9, 0),
              nextRunAt: DateTime(2026, 12, 30, 12, 0),
            ),
            ScheduledTask(
              id: 'sch_once_done',
              name: 'Done One-shot',
              prompt: 'Old reminder',
              cwd: '/tmp/baocode-app',
              newChat: true,
              spec: ScheduleSpec.once(DateTime(2026, 12, 30, 10, 0)),
              enabled: false,
              runCount: 1,
              createdAt: DateTime(2026, 12, 30, 7, 0),
              lastRunAt: DateTime(2026, 12, 30, 10, 0),
            ),
          ]),
          clock: () => fixedNow,
        );
        addTearDown(service.dispose);
        await service.load();
        final workspace = makeWorkspaceWithSession();
        addTearDown(workspace.dispose);

        await tester.pumpWidget(
          wrap(
            SchedulesView(
              scheduler: service,
              workspace: workspace,
              onClose: () {},
              clock: () => fixedNow,
              showTitleBar: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Recurring task is shown; both pending and completed one-time tasks are hidden.
        expect(find.text('Daily Digest'), findsOneWidget);
        expect(find.text('Pending Rollout Check'), findsNothing);
        expect(find.text('Done One-shot'), findsNothing);
        expect(find.text('One-time (2)'), findsOneWidget);

        // Toggle on -> both one-time tasks become visible.
        await tester.tap(find.text('One-time (2)'));
        await tester.pumpAndSettle();
        expect(find.text('Pending Rollout Check'), findsOneWidget);
        expect(find.text('Done One-shot'), findsOneWidget);

        // Toggle off -> hidden again.
        await tester.tap(find.text('One-time (2)'));
        await tester.pumpAndSettle();
        expect(find.text('Pending Rollout Check'), findsNothing);
        expect(find.text('Done One-shot'), findsNothing);

        // Creating a new one-time schedule via UI auto-reveals one-time tasks on return.
        await tester.tap(find.text('New Schedule'));
        await tester.pumpAndSettle();
        final fields = find.descendant(
          of: find.byType(ScheduleEditorPage),
          matching: find.byType(TextField),
        );
        await tester.enterText(fields.at(0), 'Verify production metrics');
        await tester.enterText(fields.at(1), 'Fresh Once Task');
        await tester.tap(find.text('One-time'));
        await tester.pump();
        await tester.tap(find.text('In 15m'));
        await tester.pump();
        await tester.tap(find.text('Create'));
        await tester.pumpAndSettle();

        expect(find.text('Fresh Once Task'), findsOneWidget);
        expect(find.text('One-time (3)'), findsOneWidget);
      },
    );

    testWidgets('target session picker uses bounded sidebar-style popover with project '
        'groups, live search, and hides orchestrator workers', (tester) async {
      tester.view.physicalSize = const Size(1100, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => fixedNow,
      );
      addTearDown(service.dispose);
      await service.load();

      final workspace = Workspace.mock();
      addTearDown(workspace.dispose);
      workspace.addProjectFolders(['/tmp/baocode', '/tmp/mobile']);
      final baocodeProject = workspace.projectAt('/tmp/baocode');
      final mobileProject = workspace.projectAt('/tmp/mobile');
      final remoteProject = workspace.projectAt('ssh://prod/srv/app');

      // Populate many local sessions across two projects so an unbounded
      // menu would exceed the 720px viewport.
      for (var i = 1; i <= 18; i++) {
        workspace.startAgent(
          baocodeProject,
          resume: SessionRecord(
            id: 'sess-bao-$i',
            title: i == 12
                ? 'Nightly Release Hotfix'
                : 'BaoCode Thread ${i.toString().padLeft(2, '0')}',
            updatedAt: DateTime(2026, 12, 30, 10, i),
            cwd: baocodeProject.path,
          ),
        );
      }
      for (var i = 1; i <= 8; i++) {
        workspace.startAgent(
          mobileProject,
          resume: SessionRecord(
            id: 'sess-mob-$i',
            title: i == 4
                ? 'iOS Push Notification Audit'
                : 'Mobile Thread ${i.toString().padLeft(2, '0')}',
            updatedAt: DateTime(2026, 12, 30, 9, i),
            cwd: mobileProject.path,
          ),
        );
      }

      // Hidden orchestrator worker sessions (both via hideFromSidebar and
      // explicit markOrchestratorWorkerSession) must never leak into picker.
      workspace.startAgent(
        baocodeProject,
        hideFromSidebar: true,
        workerName: 'review-orch-neon',
        resume: SessionRecord(
          id: 'worker-review-orch-neon',
          title: 'review-orch-neon',
          updatedAt: DateTime(2026, 12, 30, 11, 15),
          cwd: baocodeProject.path,
        ),
      );
      workspace.startAgent(
        baocodeProject,
        resume: SessionRecord(
          id: 'worker-session-foundation',
          title: 'session-foundation',
          updatedAt: DateTime(2026, 12, 30, 11, 16),
          cwd: baocodeProject.path,
        ),
      );
      workspace.markOrchestratorWorkerSession('worker-session-foundation');

      // Archived local session & remote SSH session must also be excluded.
      final archivedThread = workspace.startAgent(
        baocodeProject,
        resume: SessionRecord(
          id: 'sess-archived-01',
          title: 'Archived Legacy Chat',
          updatedAt: DateTime(2026, 12, 30, 11, 10),
          cwd: baocodeProject.path,
        ),
      );
      workspace.setArchived(archivedThread, true);
      workspace.startAgent(
        remoteProject,
        resume: SessionRecord(
          id: 'sess-remote-01',
          title: 'Remote Prod Debug',
          updatedAt: DateTime(2026, 12, 30, 11, 12),
          cwd: remoteProject.path,
        ),
      );

      await tester.pumpWidget(
        wrap(
          SchedulesView(
            scheduler: service,
            workspace: workspace,
            onClose: () {},
            clock: () => fixedNow,
            showTitleBar: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open create secondary page and switch Delivery target to Bound session.
      await tester.tap(find.text('New Schedule'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bound session'));
      await tester.pumpAndSettle();

      expect(find.byType(ScheduleSessionPicker), findsOneWidget);
      // Trigger defaults to a visible sidebar session, never a hidden worker.
      expect(find.textContaining('review-orch-neon'), findsNothing);
      expect(find.textContaining('session-foundation'), findsNothing);

      // Open the anchored sidebar-style session popover.
      await tester.ensureVisible(find.byType(ScheduleSessionPicker));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ScheduleSessionPicker));
      await tester.pumpAndSettle();

      final panelFinder = find.byKey(
        const ValueKey('schedule-session-picker-panel'),
      );
      expect(panelFinder, findsOneWidget);
      expect(tester.takeException(), isNull);

      // Bounded width & height: never blows out viewport height.
      final panelRect = tester.getRect(panelFinder);
      expect(panelRect.width, greaterThanOrEqualTo(360));
      expect(panelRect.width, lessThanOrEqualTo(420));
      expect(
        panelRect.height,
        lessThanOrEqualTo(ScheduleSessionPicker.maxPopoverHeight),
      );
      expect(panelRect.bottom, lessThanOrEqualTo(720));
      expect(panelRect.top, greaterThanOrEqualTo(0));

      // Grouped by project matching sidebar order; collapsing first project
      // reveals the second project group directly in view.
      final baocodeHeader = find.descendant(
        of: panelFinder,
        matching: find.text('baocode'),
      );
      expect(baocodeHeader, findsOneWidget);
      await tester.tap(baocodeHeader);
      await tester.pumpAndSettle();
      expect(find.text('BaoCode Thread 18'), findsNothing);
      expect(
        find.descendant(of: panelFinder, matching: find.text('mobile')),
        findsOneWidget,
      );
      // Re-expand baocode group.
      await tester.tap(baocodeHeader);
      await tester.pumpAndSettle();
      expect(find.text('BaoCode Thread 18'), findsOneWidget);

      // Hidden orchestrator workers, archived, and remote sessions excluded.
      expect(find.text('review-orch-neon'), findsNothing);
      expect(find.text('session-foundation'), findsNothing);
      expect(find.text('Archived Legacy Chat'), findsNothing);
      expect(find.text('Remote Prod Debug'), findsNothing);

      // Live search filters by conversation title and by project name.
      final searchFinder = find.byKey(
        const ValueKey('schedule-session-picker-search'),
      );
      await tester.enterText(searchFinder, 'Push Notification');
      await tester.pumpAndSettle();
      expect(find.text('iOS Push Notification Audit'), findsOneWidget);
      expect(
        find.descendant(of: panelFinder, matching: find.text('mobile')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: panelFinder, matching: find.text('baocode')),
        findsNothing,
      );

      // Searching hidden worker name returns no matching agents.
      await tester.enterText(searchFinder, 'review-orch-neon');
      await tester.pumpAndSettle();
      expect(find.text('No matching agents'), findsOneWidget);

      // Esc dismisses the session popover without leaving the secondary page.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(panelFinder, findsNothing);
      expect(find.byType(ScheduleEditorPage), findsOneWidget);

      // Re-open, search for target session, pick it, and save schedule.
      await tester.tap(find.byType(ScheduleSessionPicker));
      await tester.pumpAndSettle();
      await tester.enterText(searchFinder, 'Hotfix');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Nightly Release Hotfix'));
      await tester.pumpAndSettle();
      expect(panelFinder, findsNothing);
      expect(find.textContaining('Nightly Release Hotfix'), findsOneWidget);

      final fields = find.descendant(
        of: find.byType(ScheduleEditorPage),
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.at(0), 'Run hotfix verification');
      await tester.enterText(fields.at(1), 'Hotfix Watch');
      await tester.pump();
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();

      final created = service.tasks.single;
      expect(created.name, 'Hotfix Watch');
      expect(created.newChat, isFalse);
      expect(created.sessionId, 'sess-bao-12');
      expect(created.cwd, '/tmp/baocode');
    });
  });

  group('Workbench & Sidebar integration', () {
    testWidgets(
      'Sidebar orders Schedules directly below Plugins and above Search',
      (tester) async {
        tester.view.physicalSize = const Size(320, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final workspace = makeWorkspaceWithSession();
        addTearDown(workspace.dispose);

        await tester.pumpWidget(
          wrap(
            Sidebar(
              workspace: workspace,
              onCollapse: () {},
              onPlugins: () {},
              onSchedules: () {},
              schedulesOpen: true,
              onSearch: () {},
              onCustomize: () {},
            ),
          ),
        );
        await tester.pump();

        final pluginsY = tester.getTopLeft(find.text('Plugins')).dy;
        final schedulesY = tester.getTopLeft(find.text('Schedules')).dy;
        final searchY = tester.getTopLeft(find.text('Search')).dy;
        final skillsY = tester.getTopLeft(find.text('Skills')).dy;
        expect(schedulesY, greaterThan(pluginsY));
        expect(schedulesY, lessThan(searchY));
        expect(searchY, lessThan(skillsY));
      },
    );

    testWidgets(
      'Workbench wires Schedules below Plugins, mutually exclusive with '
      'Plugins/Skills, and hides gracefully when unavailable',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final previousCurrent = BuiltinScheduler.current;
        BuiltinScheduler.current = null;
        addTearDown(() => BuiltinScheduler.current = previousCurrent);

        final workspace = makeWorkspaceWithSession();
        addTearDown(workspace.dispose);
        final customizations = CustomizationStore(
          configDir: '/tmp/baocode-test-empty-config',
          homeDir: '/tmp/baocode-test-empty-home',
        );

        // 1. Without a scheduler, the Schedules entry is hidden gracefully.
        await tester.pumpWidget(
          wrap(Workbench(workspace: workspace, customizations: customizations)),
        );
        await tester.pump();
        final sidebar = find.byType(Sidebar);
        expect(
          find.descendant(of: sidebar, matching: find.text('Plugins')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sidebar, matching: find.text('Schedules')),
          findsNothing,
        );

        // 2. With a scheduler, Schedules sits directly below Plugins and above Skills.
        final scheduler = TaskSchedulerService(
          store: MemoryScheduleStore(),
          clock: () => fixedNow,
        );
        addTearDown(scheduler.dispose);
        await scheduler.load();

        await tester.pumpWidget(
          wrap(
            Workbench(
              workspace: workspace,
              customizations: customizations,
              scheduler: scheduler,
            ),
          ),
        );
        await tester.pump();

        final sidebarPlugins = find.descendant(
          of: sidebar,
          matching: find.text('Plugins'),
        );
        final sidebarSchedules = find.descendant(
          of: sidebar,
          matching: find.text('Schedules'),
        );
        final sidebarSkills = find.descendant(
          of: sidebar,
          matching: find.text('Skills'),
        );
        final pluginsY = tester.getTopLeft(sidebarPlugins).dy;
        final schedulesY = tester.getTopLeft(sidebarSchedules).dy;
        final skillsY = tester.getTopLeft(sidebarSkills).dy;
        expect(schedulesY, greaterThan(pluginsY));
        expect(schedulesY, lessThan(skillsY));

        // Open Schedules -> renders SchedulesView in place of chat.
        await tester.tap(sidebarSchedules);
        await tester.pump();
        expect(find.byType(SchedulesView), findsOneWidget);

        // Opening Plugins closes Schedules cleanly (mutually exclusive).
        await tester.tap(sidebarPlugins);
        await tester.pump();
        expect(find.byType(SchedulesView), findsNothing);

        // Re-open Schedules, then toggle off by clicking Schedules again.
        await tester.tap(sidebarSchedules);
        await tester.pump();
        expect(find.byType(SchedulesView), findsOneWidget);

        await tester.tap(sidebarSchedules);
        await tester.pump();
        expect(find.byType(SchedulesView), findsNothing);
      },
    );
  });

  group('Dual-theme visual & layout verification', () {
    testWidgets(
      'renders cleanly without overflow in Bao Light and Obsidian Indigo',
      (tester) async {
        final previous = WorkbenchThemeService.instance;
        final themes = WorkbenchThemeService()..restore(setting: 'Bao Light');
        WorkbenchThemeService.instance = themes;
        addTearDown(() {
          WorkbenchThemeService.instance = previous;
          themes.dispose();
        });
        await tester.runAsync(themes.initialize);

        final now = DateTime(2026, 12, 30, 11, 20);
        final service = TaskSchedulerService(
          store: MemoryScheduleStore(),
          clock: () => now,
          dispatcher: (_, _) async => (
            outcome: ScheduleDispatchOutcome.failed,
            error: 'Target session "sess-old" was closed before delivery.',
          ),
        );
        addTearDown(service.dispose);
        await service.load();

        final workspace = makeWorkspaceWithSession(
          sessionId: 'sess-alpha-001',
          title: 'Nightly CI 巡检与修复',
          projectPath: '/Users/dev/baocode',
        );
        addTearDown(workspace.dispose);
        final sampleModel = workspace.current!.session.models!.options.first.id;

        await service.createTask(
          cron: '*/20 * * * *',
          prompt: '检查最近一次 Nightly 失败日志并汇总根因与修复建议。',
          name: 'Nightly 巡检',
          sessionId: 'sess-alpha-001',
          cwd: '/Users/dev/baocode',
        );
        final errTask = await service.createTask(
          cron: '0 9 * * 1-5',
          prompt: '整理昨天合入的 PR 变更并生成团队早报。',
          name: '工作日早报',
          sessionId: 'sess-old',
          cwd: '/Users/dev/baocode',
          maxRuns: 20,
        );
        await service.runTaskNow(errTask.id);
        await service.createTask(
          delay: '45m',
          prompt: '检查发布流水线构建产物是否全部上传完成。',
          name: '发版产物复核',
          newChat: true,
          cwd: '/Users/dev/release-scripts',
          model: sampleModel,
          effort: 'high',
        );
        final paused = await service.createTask(
          cron: '0 18 * * 5',
          prompt: '生成本周代码质量与测试覆盖率周报。',
          name: '周五质量汇总',
          newChat: true,
          cwd: '/Users/dev/baocode',
        );
        await service.pauseTask(paused.id);

        for (final themeId in const [
          ThemeSettingDefaults.colorThemeLight,
          ThemeSettingDefaults.colorThemeObsidianIndigo,
        ]) {
          await tester.runAsync(() => themes.setColorTheme(themeId));

          tester.view.physicalSize = const Size(1120, 720);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);

          // 1. Populated small-card grid view.
          await tester.pumpWidget(
            wrap(
              SchedulesView(
                scheduler: service,
                workspace: workspace,
                onClose: () {},
                onOpenAgent: (_) {},
                clock: () => now,
                showTitleBar: false,
                island: AppColors.conversationSurface,
              ),
              locale: const Locale('zh', 'CN'),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // 2. Tap failed task card -> secondary detail/edit page surfaces full
          // error cleanly with no dialog and zero overflow (wide & narrow).
          await tester.tap(find.text('工作日早报'));
          await tester.pumpAndSettle();
          expect(find.byType(ScheduleEditorPage), findsOneWidget);
          expect(find.byType(Dialog), findsNothing);
          expect(find.byType(IdeModal), findsNothing);
          expect(find.byType(IdeBackButton), findsOneWidget);
          expect(tester.takeException(), isNull);
          tester.view.physicalSize = const Size(460, 720);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          tester.view.physicalSize = const Size(1120, 720);
          await tester.pumpAndSettle();
          await tester.tap(find.byType(IdeBackButton));
          await tester.pumpAndSettle();

          // 3. Create secondary page with reused conversation SessionModelPicker
          // and sidebar-style ScheduleSessionPicker open (wide & narrow, zero overflow).
          await tester.tap(find.text('新建任务'));
          await tester.pumpAndSettle();
          expect(find.byType(ScheduleEditorPage), findsOneWidget);
          expect(find.byType(Dialog), findsNothing);
          expect(find.byType(SessionModelPicker), findsOneWidget);
          await tester.tap(find.byType(SessionModelPicker));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();

          // Switch to target session and verify sidebar-style session popover.
          await tester.tap(find.text('指定会话'));
          await tester.pumpAndSettle();
          expect(find.byType(ScheduleSessionPicker), findsOneWidget);
          await tester.ensureVisible(find.byType(ScheduleSessionPicker));
          await tester.pumpAndSettle();
          await tester.tap(find.byType(ScheduleSessionPicker));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();

          tester.view.physicalSize = const Size(460, 720);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          tester.view.physicalSize = const Size(1120, 720);
          await tester.pumpAndSettle();
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();

          // 4. Narrow viewport check on list view (no overflow at 460px width).
          tester.view.physicalSize = const Size(460, 720);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        // 5. Empty state check in both themes.
        final emptyService = TaskSchedulerService(
          store: MemoryScheduleStore(),
          clock: () => now,
        );
        addTearDown(emptyService.dispose);
        await emptyService.load();

        for (final themeId in const [
          ThemeSettingDefaults.colorThemeLight,
          ThemeSettingDefaults.colorThemeObsidianIndigo,
        ]) {
          await tester.runAsync(() => themes.setColorTheme(themeId));
          tester.view.physicalSize = const Size(1120, 720);
          await tester.pumpWidget(
            wrap(
              SchedulesView(
                scheduler: emptyService,
                workspace: workspace,
                onClose: () {},
                clock: () => now,
                showTitleBar: false,
                island: AppColors.conversationSurface,
              ),
              locale: const Locale('zh', 'CN'),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        // Dispose armed scheduler services before widget test invariant checks.
        service.dispose();
        emptyService.dispose();
      },
    );

    testWidgets(
      'SchedulesView list header and ScheduleEditorPage top bar draw no bottom border when scrolled',
      (tester) async {
        tester.view.physicalSize = const Size(960, 420);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        bool hasBottomBorder(Finder headerContent) {
          final boxes = tester.widgetList<DecoratedBox>(
            find.ancestor(
              of: headerContent,
              matching: find.byType(DecoratedBox),
            ),
          );
          for (final box in boxes) {
            final dec = box.decoration;
            if (dec is BoxDecoration && dec.border is Border) {
              if ((dec.border! as Border).bottom != BorderSide.none) {
                return true;
              }
            }
          }
          return false;
        }

        final service = TaskSchedulerService(
          store: MemoryScheduleStore(),
          clock: () => fixedNow,
        );
        addTearDown(service.dispose);
        await service.load();
        final workspace = makeWorkspaceWithSession();
        addTearDown(workspace.dispose);

        for (var i = 0; i < 12; i++) {
          await service.createTask(
            name: 'Task $i',
            prompt: 'Run check $i',
            cron: '0 9 * * 1-5',
            newChat: true,
            cwd: '/tmp/baocode-app',
          );
        }

        await tester.pumpWidget(
          wrap(
            SchedulesView(
              scheduler: service,
              workspace: workspace,
              onClose: () {},
              clock: () => fixedNow,
              showTitleBar: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ScrollEdgeFade), findsOneWidget);
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -240));
        await tester.pumpAndSettle();
        expect(hasBottomBorder(find.text('Schedules')), isFalse);

        // Open create secondary page and scroll past old threshold (> 6px).
        await tester.tap(find.text('New Schedule'));
        await tester.pumpAndSettle();
        expect(find.byType(ScheduleEditorPage), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(ScheduleEditorPage),
            matching: find.byType(ScrollEdgeFade),
          ),
          findsOneWidget,
        );
        await tester.drag(
          find.descendant(
            of: find.byType(ScheduleEditorPage),
            matching: find.byType(ListView),
          ),
          const Offset(0, -240),
        );
        await tester.pumpAndSettle();
        expect(hasBottomBorder(find.byType(IdeBackButton)), isFalse);

        service.dispose();
      },
    );

    testWidgets(
      'ScheduleSessionPicker renders conversation tags inline and filters by tag label',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 760);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final service = TaskSchedulerService(
          store: MemoryScheduleStore(),
          clock: () => fixedNow,
        );
        addTearDown(service.dispose);
        await service.load();

        final workspace = Workspace.mock();
        workspace.addProjectFolders(['/tmp/baocode-app']);
        final project = workspace.projectAt('/tmp/baocode-app');
        workspace.startAgent(
          project,
          resume: SessionRecord(
            id: 'sess-tagged-1',
            title: '确认蓝鲸知识库更新权限',
            updatedAt: DateTime(2026, 12, 30, 11, 10),
            cwd: '/tmp/baocode-app',
          ),
        );
        workspace.startAgent(
          project,
          resume: SessionRecord(
            id: 'sess-tagged-many',
            title: '测试版发布与检查',
            updatedAt: DateTime(2026, 12, 30, 11, 5),
            cwd: '/tmp/baocode-app',
          ),
        );
        workspace.startAgent(
          project,
          resume: SessionRecord(
            id: 'sess-plain',
            title: '普通未打标对话',
            updatedAt: DateTime(2026, 12, 30, 11, 0),
            cwd: '/tmp/baocode-app',
          ),
        );
        addTearDown(workspace.dispose);

        final t1 = workspace.threads.firstWhere((t) => t.id == 'sess-tagged-1');
        final tMany = workspace.threads.firstWhere(
          (t) => t.id == 'sess-tagged-many',
        );
        workspace.createThreadTag(
          label: '知识库更新',
          color: '#A855F7',
          attachTo: [t1],
        );
        workspace.createThreadTag(
          label: '重要',
          color: '#EF4444',
          attachTo: [tMany],
        );
        workspace.createThreadTag(
          label: '编排器',
          color: '#14B8A6',
          attachTo: [tMany],
        );
        workspace.createThreadTag(
          label: '问题调查',
          color: '#F59E0B',
          attachTo: [tMany],
        );
        workspace.createThreadTag(
          label: 'HRBI',
          color: '#3B82F6',
          attachTo: [tMany],
        );

        await tester.pumpWidget(
          wrap(
            SchedulesView(
              scheduler: service,
              workspace: workspace,
              onClose: () {},
              clock: () => fixedNow,
              showTitleBar: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('New Schedule'));
        await tester.pumpAndSettle();

        // Switch Delivery target to Bound session to reveal target session picker.
        await tester.tap(find.text('Bound session'));
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.byType(ScheduleSessionPicker));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(ScheduleSessionPicker));
        await tester.pumpAndSettle();

        final panel = find.byKey(
          const ValueKey('schedule-session-picker-panel'),
        );
        expect(panel, findsOneWidget);
        expect(
          find.descendant(of: panel, matching: find.byType(ThreadTagStrip)),
          findsNWidgets(2),
        );
        expect(
          find.descendant(of: panel, matching: find.text('知识库更新')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: panel, matching: find.text('重要')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: panel, matching: find.text('+1')),
          findsOneWidget,
        );

        // Search by tag label filters straight to the matching tagged thread.
        await tester.enterText(
          find.byKey(const ValueKey('schedule-session-picker-search')),
          'HRBI',
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: panel, matching: find.text('测试版发布与检查')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: panel, matching: find.text('普通未打标对话')),
          findsNothing,
        );

        service.dispose();
      },
    );
  });
}
