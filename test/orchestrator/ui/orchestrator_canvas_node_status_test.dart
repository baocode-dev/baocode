import 'package:baocode/chat/widgets/pixel_loader.dart';
import 'package:baocode/orchestrator/orchestrator_events.dart';
import 'package:baocode/orchestrator/orchestrator_mode.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_store.dart';
import 'package:baocode/orchestrator/ui/orchestrator_canvas.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/theme_optical_widgets.dart';
import 'package:baocode/theme/theme_surface_style.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

int _countActiveRepaintBoundaries(RenderObject root) {
  var count = 0;
  void visit(RenderObject node) {
    if (node.isRepaintBoundary) count++;
    node.visitChildren(visit);
  }

  visit(root);
  return count;
}

const _sampleMode = OrchestratorMode(
  id: 'duel-mode',
  name: '左右互搏',
  description: '左搏出招 · 右搏拆招',
  leader: OrchestratorLeader(
    strategy: OrchestratorLeaderStrategy.fixed,
    agentId: 'claude-code',
    agentLabel: 'Claude Code',
    model: 'deepseek-v4.1-flash-zy',
    effort: 'high',
  ),
  roles: [
    OrchestratorRole(
      id: 'left',
      stage: OrchestratorRoleStage.build,
      name: '左搏·出招',
      duty: '深入研究并亮出观点',
      agentId: 'claude-code',
      agentLabel: 'Claude Code',
      model: 'deepseek-v4.1-flash',
      effort: 'xhigh',
    ),
    OrchestratorRole(
      id: 'right',
      stage: OrchestratorRoleStage.verify,
      name: '右搏·拆招',
      duty: '专职拆台审校',
      agentId: 'claude-code',
      agentLabel: 'Claude Code',
      model: 'deepseek-v4.1-flash-zy',
      effort: 'xhigh',
    ),
  ],
);

void main() {
  testWidgets(
    'running canvas nodes drop PixelLoader/leading dot and sweep full outer border; non-running terminal/alert icons sit on far right',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final runtime = OrchestratorRuntime(
        store: OrchestratorStore(storage: MemoryOrchestratorModeStorage()),
        host: const NoopOrchestratorHostDelegate(),
      );
      addTearDown(runtime.dispose);
      runtime.selectMode(_sampleMode);

      await runtime.spawnMember(
        id: 'left',
        name: '左搏·出招',
        role: '出招',
        agentId: 'claude-code',
        model: 'deepseek-v4.1-flash',
        effort: 'xhigh',
        brief: '深入研究',
      );
      await runtime.spawnMember(
        id: 'right',
        name: '右搏·拆招',
        role: '拆招',
        agentId: 'claude-code',
        model: 'deepseek-v4.1-flash-zy',
        effort: 'xhigh',
        brief: '专职拆台审校',
      );

      var coordinatorStreaming = false;
      late StateSetter setHostState;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return SizedBox(
                  width: 1200,
                  height: 320,
                  child: ListenableBuilder(
                    listenable: runtime,
                    builder: (context, _) => OrchestratorInfiniteCanvas(
                      runtime: runtime,
                      coordinatorStreaming: coordinatorStreaming,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 120));

      // Zero PixelLoader anywhere on the live canvas.
      expect(find.byType(PixelLoader), findsNothing);

      final leaderNode = find.byKey(const ValueKey('canvas-node-leader'));
      final leftNode = find.byKey(const ValueKey('canvas-member-node-left'));
      final rightNode = find.byKey(const ValueKey('canvas-member-node-right'));
      expect(leaderNode, findsOneWidget);
      expect(leftNode, findsOneWidget);
      expect(rightNode, findsOneWidget);

      OpticalRunningBorder borderOf(Finder node) => tester.widget(
        find.descendant(
          of: node,
          matching: find.byType(OpticalRunningBorder),
        ),
      );

      // Leader is waiting on workers (not streaming): no status icon, no sweep.
      expect(borderOf(leaderNode).running, isFalse);
      expect(borderOf(leaderNode).alwaysActive, isTrue);
      expect(
        find.byKey(const ValueKey('canvas-node-leader-status-icon')),
        findsNothing,
      );
      expect(
        _countActiveRepaintBoundaries(
          tester.renderObject(
            find.descendant(
              of: leaderNode,
              matching: find.byType(OpticalRunningBorder),
            ),
          ),
        ),
        0,
      );

      // Both working members sweep cleanly across frames with zero status icons.
      expect(borderOf(leftNode).running, isTrue);
      expect(borderOf(rightNode).running, isTrue);
      expect(
        find.byKey(const ValueKey('canvas-member-status-icon-left')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('canvas-member-status-icon-right')),
        findsNothing,
      );
      expect(
        _countActiveRepaintBoundaries(
          tester.renderObject(
            find.descendant(
              of: leftNode,
              matching: find.byType(OpticalRunningBorder),
            ),
          ),
        ),
        2,
      );

      // Advance sweep frames to ensure GPU shader painting stays exception-free.
      await tester.pump(const Duration(milliseconds: 240));
      await tester.pump(const Duration(milliseconds: 240));
      expect(tester.takeException(), isNull);

      // Leader starts streaming: leader node activates perimeter sweep, still no icon.
      setHostState(() => coordinatorStreaming = true);
      await tester.pump(const Duration(milliseconds: 120));
      expect(borderOf(leaderNode).running, isTrue);
      expect(
        find.byKey(const ValueKey('canvas-node-leader-status-icon')),
        findsNothing,
      );
      expect(find.byType(PixelLoader), findsNothing);

      // Transition states: done -> check on far right, failed -> error on far right.
      setHostState(() => coordinatorStreaming = false);
      runtime.updateMemberActivity('left', status: OrchestratorMemberStatus.done);
      runtime.updateMemberActivity(
        'right',
        status: OrchestratorMemberStatus.failed,
      );
      await tester.pump(const Duration(milliseconds: 120));

      expect(borderOf(leaderNode).running, isFalse);
      expect(borderOf(leftNode).running, isFalse);
      expect(borderOf(rightNode).running, isFalse);
      expect(
        _countActiveRepaintBoundaries(
          tester.renderObject(
            find.descendant(
              of: leftNode,
              matching: find.byType(OpticalRunningBorder),
            ),
          ),
        ),
        0,
      );

      final leftStatusFinder = find.byKey(
        const ValueKey('canvas-member-status-icon-left'),
      );
      final rightStatusFinder = find.byKey(
        const ValueKey('canvas-member-status-icon-right'),
      );
      expect(leftStatusFinder, findsOneWidget);
      expect(rightStatusFinder, findsOneWidget);

      final leftIcon = tester.widget<Icon>(
        find.descendant(of: leftStatusFinder, matching: find.byType(Icon)),
      );
      final rightIcon = tester.widget<Icon>(
        find.descendant(of: rightStatusFinder, matching: find.byType(Icon)),
      );
      expect(leftIcon.icon, Codicons.check);
      expect(rightIcon.icon, Codicons.error);

      // Verify status icon sits strictly to the right of the model label (never left).
      final leftModelRect = tester.getRect(
        find.descendant(
          of: leftNode,
          matching: find.text('deepseek-v4.1-flash'),
        ),
      );
      final leftIconRect = tester.getRect(leftStatusFinder);
      expect(leftIconRect.left, greaterThan(leftModelRect.right));

      final rightModelRect = tester.getRect(
        find.descendant(
          of: rightNode,
          matching: find.text('deepseek-v4.1-flash-zy'),
        ),
      );
      final rightIconRect = tester.getRect(rightStatusFinder);
      expect(rightIconRect.left, greaterThan(rightModelRect.right));

      // Waiting / idle states show zero status icon.
      runtime.updateMemberActivity(
        'left',
        status: OrchestratorMemberStatus.waiting,
      );
      await tester.pump();
      expect(leftStatusFinder, findsNothing);

      // Blocked state shows warning icon on far right.
      runtime.updateMemberActivity(
        'left',
        status: OrchestratorMemberStatus.blocked,
      );
      await tester.pump();
      expect(leftStatusFinder, findsOneWidget);
      final blockedIcon = tester.widget<Icon>(
        find.descendant(of: leftStatusFinder, matching: find.byType(Icon)),
      );
      expect(blockedIcon.icon, Codicons.warning);
      expect(
        tester.getRect(leftStatusFinder).left,
        greaterThan(leftModelRect.right),
      );
    },
  );

  testWidgets(
    'OpticalRunningBorder supports alwaysActive across themes while preserving default non-optical short-circuit and reduced motion',
    (tester) async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(
          setting: ThemeSettingDefaults.colorThemeDark,
          brightness: Brightness.dark,
        );
      WorkbenchThemeService.instance = themes;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await tester.runAsync(themes.initialize);

      // Default OpticalRunningBorder short-circuits when ThemeSurfaceStyle.current == null.
      expect(ThemeSurfaceStyle.current, isNull);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 260,
                height: 92,
                child: OpticalRunningBorder(
                  key: const ValueKey('default-runner'),
                  running: true,
                  focused: false,
                  borderRadius: BorderRadius.circular(13),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
      expect(
        _countActiveRepaintBoundaries(
          tester.renderObject(find.byKey(const ValueKey('default-runner'))),
        ),
        0,
      );

      // alwaysActive OpticalRunningBorder paints cleanly in Bao Dark, Bao Light,
      // and Obsidian Indigo, and stays still under disableAnimations.
      for (final brightness in [Brightness.dark, Brightness.light]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(disableAnimations: false),
                child: Center(
                  child: SizedBox(
                    width: 264,
                    height: 96,
                    child: OpticalRunningBorder(
                      key: const ValueKey('always-runner'),
                      running: true,
                      focused: false,
                      alwaysActive: true,
                      accentColor: const Color(0xFFD97757),
                      drawBaseRim: false,
                      sweepPeriod: const Duration(milliseconds: 3000),
                      borderRadius: BorderRadius.circular(13),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          _countActiveRepaintBoundaries(
            tester.renderObject(find.byKey(const ValueKey('always-runner'))),
          ),
          2,
        );
        expect(tester.takeException(), isNull);
      }

      // Reduced motion: paints static rim with 0 dynamic boundaries and no frames.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Center(
              child: SizedBox(
                width: 264,
                height: 96,
                child: OpticalRunningBorder(
                  key: const ValueKey('still-runner'),
                  running: true,
                  focused: false,
                  alwaysActive: true,
                  accentColor: const Color(0xFFD97757),
                  drawBaseRim: false,
                  borderRadius: BorderRadius.circular(13),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        _countActiveRepaintBoundaries(
          tester.renderObject(find.byKey(const ValueKey('still-runner'))),
        ),
        0,
      );
      expect(tester.binding.hasScheduledFrame, isFalse);

      // Obsidian Indigo active: uses ThemeSurfaceStyle.current cleanly.
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeObsidianIndigo),
      );
      expect(ThemeSurfaceStyle.current, isNotNull);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(disableAnimations: false),
              child: Center(
                child: SizedBox(
                  width: 264,
                  height: 96,
                  child: OpticalRunningBorder(
                    key: const ValueKey('indigo-runner'),
                    running: true,
                    focused: false,
                    alwaysActive: true,
                    accentColor: const Color(0xFFD97757),
                    drawBaseRim: false,
                    borderRadius: BorderRadius.circular(13),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        _countActiveRepaintBoundaries(
          tester.renderObject(find.byKey(const ValueKey('indigo-runner'))),
        ),
        2,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('history replay never animates running border even for working snapshots', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final runtime = OrchestratorRuntime(
      store: OrchestratorStore(storage: MemoryOrchestratorModeStorage()),
      host: const NoopOrchestratorHostDelegate(),
    );
    addTearDown(runtime.dispose);

    final archive = OrchestratorRunArchive(
      id: 'arc-1',
      modeName: _sampleMode.name,
      mode: _sampleMode,
      headline: '历史复盘',
      completedAt: DateTime(2026, 12, 25, 10, 0),
      members: const [
        OrchestratorMemberState(
          id: 'left',
          name: '左搏·出招',
          role: '出招',
          agentId: 'claude-code',
          agentLabel: 'Claude Code',
          model: 'deepseek-v4.1-flash',
          status: OrchestratorMemberStatus.working,
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: SizedBox(
            width: 1200,
            height: 320,
            child: OrchestratorInfiniteCanvas(
              runtime: runtime,
              replayArchive: archive,
              coordinatorStreaming: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    for (final border in tester.widgetList<OpticalRunningBorder>(
      find.byType(OpticalRunningBorder),
    )) {
      expect(border.running, isFalse);
    }
    expect(find.byType(PixelLoader), findsNothing);
  });
}
