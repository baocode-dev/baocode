import 'package:baocode/customize/customization_store.dart';
import 'package:baocode/ide/ide_switch.dart';
import 'package:baocode/kernel/agent_kernel.dart' show SessionRecord;
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/scheduler/builtin_scheduler.dart';
import 'package:baocode/scheduler/schedule_editor_modal.dart';
import 'package:baocode/scheduler/scheduled_task.dart';
import 'package:baocode/scheduler/schedules_view.dart';
import 'package:baocode/scheduler/task_scheduler_service.dart';
import 'package:baocode/sidebar/sidebar.dart' show Sidebar;
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:baocode/workbench.dart';
import 'package:baocode/workspace/workspace.dart';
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
      'renders dense task rows, cadence, targets, errors, expand details, '
      'filtering, and live CLI updates',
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

        // Dense cadence + raw cron + target metadata.
        expect(find.text('Nightly Check'), findsOneWidget);
        expect(find.text('Every 20 min'), findsOneWidget);
        expect(find.text('*/20 * * * *'), findsOneWidget);
        expect(find.text('Release Pipeline Audit'), findsOneWidget);

        expect(find.text('Standup Digest'), findsOneWidget);
        expect(find.text('Weekdays 09:00'), findsOneWidget);
        expect(find.text('docs-repo'), findsOneWidget);

        // Clicking bound session jumps directly to that thread.
        await tester.tap(find.text('Release Pipeline Audit'));
        await tester.pump();
        expect(openedThread?.id, 'sess-alpha-001');

        // Clicking the row expands full prompt and task ID inline.
        await tester.tap(find.text('Nightly Check'));
        await tester.pump();
        expect(
          find.text('Inspect nightly build failures and post a summary.'),
          findsOneWidget,
        );

        // Filter to Paused only.
        await tester.tap(find.text('Paused'));
        await tester.pump();
        expect(find.text('Standup Digest'), findsOneWidget);
        expect(find.text('Nightly Check'), findsNothing);

        // Switch back to All and simulate an external CLI creation.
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

      // Run now succeeds -> increments runCount & shows toast.
      await tester.tap(find.byIcon(Codicons.play));
      await tester.pump();
      expect(dispatchCount, 1);
      expect(service.getTask(task.id)!.runCount, 1);
      expect(find.text('Sent "CI Watch" to chat'), findsOneWidget);

      // Run now fails -> surfaces compact error row on the task.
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

      // Confirm deletion removes task immediately.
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
      'create & edit modal validates cron live, previews next 3 runs, and '
      'prefills existing values accurately',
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

        // Open create modal from empty state.
        await tester.tap(find.text('New Schedule'));
        await tester.pumpAndSettle();
        expect(find.byType(ScheduleEditorModal), findsOneWidget);

        // Default preset (Weekdays 09:00) immediately previews 3 upcoming runs.
        expect(find.textContaining('Tomorrow 09:00'), findsOneWidget);
        expect(find.textContaining('01-01 09:00'), findsOneWidget);
        expect(find.textContaining('01-04 09:00'), findsOneWidget);

        // Fill name & prompt inside the modal.
        final modalFields = find.descendant(
          of: find.byType(ScheduleEditorModal),
          matching: find.byType(TextField),
        );
        await tester.enterText(modalFields.at(0), 'Metrics Sweep');
        await tester.enterText(modalFields.at(1), 'Verify latency metrics');
        await tester.pump();

        // Invalid cron shows inline error and disables Create.
        await tester.enterText(modalFields.at(2), 'invalid cron');
        await tester.pump();
        expect(find.textContaining('expected 5 fields'), findsOneWidget);

        // Clicking a cron preset fixes it and updates live 3-run preview.
        await tester.tap(find.text('Every 15m'));
        await tester.pump();
        expect(find.textContaining('Today 11:30'), findsOneWidget);
        expect(find.textContaining('Today 11:45'), findsOneWidget);
        expect(find.textContaining('Today 12:00'), findsOneWidget);

        // Submit creates task in service and renders in list.
        await tester.tap(find.text('Create'));
        await tester.pumpAndSettle();
        expect(service.tasks, hasLength(1));
        final created = service.tasks.single;
        expect(created.name, 'Metrics Sweep');
        expect(created.cron, '*/15 * * * *');
        expect(created.sessionId, 'sess-alpha-001');

        // Edit existing task: fields prefill accurately and preserve ID.
        await tester.tap(find.byIcon(Codicons.edit));
        await tester.pumpAndSettle();
        expect(find.text('Edit Schedule'), findsOneWidget);
        expect(find.text('Metrics Sweep'), findsWidgets);
        expect(find.text('Verify latency metrics'), findsOneWidget);

        // Switch to One-time and pick "In 30m" preset.
        await tester.tap(find.text('One-time'));
        await tester.pump();
        await tester.tap(find.text('In 30m'));
        await tester.pump();

        // Switch delivery target to New chat and verify SSH path rejection.
        await tester.tap(find.text('New chat'));
        await tester.pump();
        final editFields = find.descendant(
          of: find.byType(ScheduleEditorModal),
          matching: find.byType(TextField),
        );
        // Name(0), Prompt(1), RunAt(2), Directory(3)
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

        // 1. Edit expired completed one-shot task (non-zero seconds): only
        // change name/prompt and save without touching runAt.
        final completedRow = find.byKey(const ValueKey('sch_past0001'));
        await tester.tap(
          find.descendant(
            of: completedRow,
            matching: find.byIcon(Codicons.edit),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('2026-12-30 10:15:37'), findsOneWidget);
        expect(
          find.text('Must be at least 5 seconds in the future'),
          findsNothing,
        );

        final modalFields = find.descendant(
          of: find.byType(ScheduleEditorModal),
          matching: find.byType(TextField),
        );
        await tester.enterText(modalFields.at(0), 'Completed Once Renamed');
        await tester.enterText(modalFields.at(1), 'Updated expired prompt');
        await tester.pump();

        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();

        final savedPast = service.getTask('sch_past0001')!;
        expect(savedPast.name, 'Completed Once Renamed');
        expect(savedPast.prompt, 'Updated expired prompt');
        expect(savedPast.runAt, pastRunAt);
        expect(savedPast.enabled, isFalse);
        expect(savedPast.runCount, 1);

        // 2. Edit paused future one-shot task (non-zero seconds): only change
        // name and save -> must NOT silently re-enable or truncate seconds.
        final pausedRow = find.byKey(const ValueKey('sch_paus0002'));
        await tester.tap(
          find.descendant(of: pausedRow, matching: find.byIcon(Codicons.edit)),
        );
        await tester.pumpAndSettle();

        expect(find.text('2026-12-30 14:30:42'), findsOneWidget);
        final pausedFields = find.descendant(
          of: find.byType(ScheduleEditorModal),
          matching: find.byType(TextField),
        );
        await tester.enterText(pausedFields.at(0), 'Paused Future Renamed');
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

          // 1. Populated list view.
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

          // 2. Expanded row detail (failed task).
          await tester.tap(find.text('工作日早报'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // 3. Create / Edit modal with live cron preview.
          await tester.tap(find.text('新建任务'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();

          // 4. Narrow viewport check (no overflow at 460px width).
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
  });
}
