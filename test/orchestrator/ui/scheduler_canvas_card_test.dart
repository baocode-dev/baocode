import 'package:baocode/orchestrator/orchestrator_mode.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/scheduler_file.dart';
import 'package:baocode/orchestrator/ui/orchestrator_canvas.dart';
import 'package:baocode/orchestrator/ui/scheduler_canvas_card.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

SchedulerFrame _makeFrame({
  String title = '跨模型重构方案',
  String backendModel = 'gpt-5.4-codex',
}) => SchedulerFrame(
  title: title,
  roles: [
    OrchestratorRole(
      id: 'backend',
      stage: OrchestratorRoleStage.build,
      name: '后端开发',
      duty: '实现核心引擎',
      agentId: 'codex',
      agentLabel: 'Codex',
      model: backendModel,
      effort: 'high',
      countPolicy: OrchestratorCountPolicy.upToTwo,
    ),
    const OrchestratorRole(
      id: 'reviewer',
      stage: OrchestratorRoleStage.verify,
      name: '代码审查',
      duty: '走查与测试',
      agentId: 'claude-code',
      agentLabel: 'Claude Code',
      model: 'claude-opus-4-6',
    ),
  ],
);

void main() {
  testWidgets(
    'renders bounded OrchestratorInfiniteCanvas without local backdrop or permission field, reloads on writes/watcher, and syncs edits back to .scheduler',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final storage = MemorySchedulerFileStorage();
      final schedulerFile = SchedulerFile(storage: storage);
      final runtime = OrchestratorRuntime(
        schedulerFile: schedulerFile,
        host: const NoopOrchestratorHostDelegate(),
      );
      addTearDown(runtime.dispose);

      final pair = runtime.enterOrchestratorMode();
      await schedulerFile.writeScheduler(pair.schedulerPath, _makeFrame());
      await runtime.reloadSchedulerFromDisk();
      expect(runtime.phase, OrchestratorPhase.drafting);

      var writes = 1;
      late StateSetter setHostState;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  return SchedulerCanvasCard(
                    path: pair.schedulerPath,
                    writes: writes,
                    // Deliberately null fallbackText to prove disk reload (Trap 2).
                    fallbackText: null,
                    runtime: runtime,
                    schedulerFile: schedulerFile,
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Bounded height (Trap 12) + paintLocalBackdrop: false + showTopRightButtons: false.
      final viewport = find.byKey(const ValueKey('scheduler-canvas-viewport'));
      expect(viewport, findsOneWidget);
      expect(
        tester.getSize(viewport).height,
        SchedulerCanvasCard.defaultCanvasHeight,
      );
      final canvas = tester.widget<OrchestratorInfiniteCanvas>(
        find.byType(OrchestratorInfiniteCanvas),
      );
      expect(canvas.paintLocalBackdrop, isFalse);
      expect(canvas.showTopRightButtons, isFalse);
      expect(canvas.editable, isTrue);

      // Role nodes show headcount + stage, never legacy permission label.
      expect(find.text('跨模型重构方案'), findsOneWidget);
      expect(find.text('后端开发'), findsOneWidget);
      expect(find.text('代码审查'), findsOneWidget);
      expect(find.textContaining('可写'), findsNothing);
      expect(find.textContaining('只读'), findsNothing);

      // Clicking a role node opens FloatDOM WITHOUT a '权限' dropdown (Trap 11).
      await tester.tap(find.byKey(const ValueKey('canvas-node-backend')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('float-editor-backend')), findsOneWidget);
      expect(find.text('权限'), findsNothing);
      expect(find.byKey(const ValueKey('float-role-perm-backend')), findsNothing);
      expect(find.byKey(const ValueKey('float-role-count-backend')), findsOneWidget);

      // Edit role duty -> atomically writes back to .scheduler & records [画布修改].
      final dutyField = find.byKey(const ValueKey('float-role-duty-backend'));
      await tester.enterText(dutyField, '实现引擎与并发锁');
      await tester.pumpAndSettle();

      final savedRaw = await storage.readString(pair.schedulerPath);
      expect(savedRaw, isNotNull);
      expect(savedRaw, contains('实现引擎与并发锁'));
      expect(savedRaw, contains('"fallback": "auto"'));
      expect(savedRaw, isNot(contains('"permission"')));
      expect(
        runtime.pendingEvents.any((e) => e.contains('[画布修改]')),
        isTrue,
      );

      // Add a role via header button -> persists new role & records diff.
      await tester.tap(find.byKey(const ValueKey('scheduler-add-role-btn')));
      await tester.pumpAndSettle();
      final afterAdd = await schedulerFile.readScheduler(pair.schedulerPath);
      expect(afterAdd?.roles.length, 3);

      // External Edit to .scheduler + writes increment -> reloads fresh frame from disk.
      final updatedExternal = _makeFrame(
        title: '外部 Edit 更新后的方案',
        backendModel: 'gpt-5.4-mini',
      );
      await storage.writeExternal(
        pair.schedulerPath,
        updatedExternal.toPrettyJson(),
      );
      setHostState(() => writes++);
      await tester.pumpAndSettle();
      expect(find.text('外部 Edit 更新后的方案'), findsOneWidget);
      expect(find.text('2 个角色'), findsOneWidget);
    },
  );

  testWidgets(
    'bottom action bar confirms execution, locks canvas editing cleanly, and supports default-off autoConfirm toggle',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final storage = MemorySchedulerFileStorage();
      final schedulerFile = SchedulerFile(storage: storage);
      final runtime = OrchestratorRuntime(
        schedulerFile: schedulerFile,
        host: const NoopOrchestratorHostDelegate(),
      );
      addTearDown(runtime.dispose);

      final pair = runtime.enterOrchestratorMode();
      await schedulerFile.writeScheduler(pair.schedulerPath, _makeFrame());
      await runtime.reloadSchedulerFromDisk();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: SchedulerCanvasCard(
                path: pair.schedulerPath,
                writes: 1,
                runtime: runtime,
                schedulerFile: schedulerFile,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Auto-confirm starts OFF by default.
      expect(runtime.autoConfirm, isFalse);
      expect(find.byKey(const ValueKey('scheduler-action-bar')), findsOneWidget);
      expect(find.text('开始执行'), findsOneWidget);
      expect(find.text('自动确认'), findsOneWidget);

      // Tap "开始执行" -> enters running, hides action bar, locks node editing.
      await tester.tap(find.byKey(const ValueKey('scheduler-confirm-btn')));
      await tester.pumpAndSettle();

      expect(runtime.phase, OrchestratorPhase.running);
      expect(find.byKey(const ValueKey('scheduler-action-bar')), findsNothing);
      expect(find.text('执行中'), findsOneWidget);
      expect(find.byKey(const ValueKey('scheduler-add-role-btn')), findsNothing);

      // Clicking a node once locked does NOT open FloatDOM editor.
      await tester.tap(find.byKey(const ValueKey('canvas-node-backend')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('float-editor-backend')), findsNothing);
    },
  );

  testWidgets(
    'toggling autoConfirm on while drafting immediately locks scheduler and transitions to running',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final storage = MemorySchedulerFileStorage();
      final schedulerFile = SchedulerFile(storage: storage);
      final runtime = OrchestratorRuntime(
        schedulerFile: schedulerFile,
        host: const NoopOrchestratorHostDelegate(),
      );
      addTearDown(runtime.dispose);

      final pair = runtime.enterOrchestratorMode();
      await schedulerFile.writeScheduler(pair.schedulerPath, _makeFrame());
      await runtime.reloadSchedulerFromDisk();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: SchedulerCanvasCard(
                path: pair.schedulerPath,
                writes: 1,
                runtime: runtime,
                schedulerFile: schedulerFile,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('scheduler-auto-confirm-toggle')));
      await tester.pumpAndSettle();

      expect(runtime.autoConfirm, isTrue);
      expect(runtime.phase, OrchestratorPhase.running);
      expect(find.byKey(const ValueKey('scheduler-action-bar')), findsNothing);
    },
  );
}
