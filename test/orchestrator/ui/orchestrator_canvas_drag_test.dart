import 'package:baocode/orchestrator/orchestrator_events.dart';
import 'package:baocode/orchestrator/orchestrator_mode.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_store.dart';
import 'package:baocode/orchestrator/ui/orchestrator_canvas.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _dragTestMode = OrchestratorMode(
  id: 'drag-test-mode',
  name: '拖动测试模式',
  description: '用于验证不同缩放比例下的节点拖动跟手性',
  leader: OrchestratorLeader(
    strategy: OrchestratorLeaderStrategy.fixed,
    agentId: 'claude-code',
    agentLabel: 'Claude Code',
    model: 'claude-sonnet-4-6',
    effort: 'high',
  ),
  roles: [
    OrchestratorRole(
      id: 'fe',
      stage: OrchestratorRoleStage.build,
      name: '前端开发',
      duty: '页面交互',
      agentId: 'claude-code',
      agentLabel: 'Claude Code',
      model: 'claude-sonnet-4-6',
      effort: 'high',
    ),
    OrchestratorRole(
      id: 'rev',
      stage: OrchestratorRoleStage.verify,
      name: '代码审查',
      duty: '走查测试',
      agentId: 'codex',
      agentLabel: 'Codex',
      model: 'gpt-5.4-codex',
      effort: 'high',
    ),
  ],
);

void _setCameraScaleAroundPoint(
  TransformationController camera,
  Size viewportSize,
  double targetScale, {
  Offset? focusViewportPoint,
}) {
  final oldScale = camera.value.storage[0].abs();
  final focal =
      focusViewportPoint ?? Offset(viewportSize.width / 2, viewportSize.height / 2);
  final oldTx = camera.value.storage[12];
  final oldTy = camera.value.storage[13];
  final worldX = (focal.dx - oldTx) / oldScale;
  final worldY = (focal.dy - oldTy) / oldScale;
  camera.value =
      Matrix4.translationValues(
        viewportSize.width / 2 - worldX * targetScale,
        viewportSize.height / 2 - worldY * targetScale,
        0,
      ) *
      Matrix4.diagonal3Values(targetScale, targetScale, targetScale);
}

void main() {
  testWidgets(
    'mouse dragging a node tracks the pointer 1:1 across zoom scales (0.45x..1.85x) without moving camera or siblings',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final runtime = OrchestratorRuntime(
        store: OrchestratorStore(storage: MemoryOrchestratorModeStorage()),
        host: const NoopOrchestratorHostDelegate(),
      );
      addTearDown(runtime.dispose);
      runtime.selectMode(_dragTestMode);

      final camera = TransformationController();
      addTearDown(camera.dispose);

      const viewportSize = Size(1100, 680);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            // Non-zero viewport offset verifies globalToLocal coordinate mapping.
            body: Padding(
              padding: const EdgeInsets.only(left: 140, top: 90),
              child: SizedBox(
                width: viewportSize.width,
                height: viewportSize.height,
                child: ListenableBuilder(
                  listenable: runtime,
                  builder: (context, _) => OrchestratorInfiniteCanvas(
                    runtime: runtime,
                    camera: camera,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final leaderNode = find.byKey(const ValueKey('canvas-node-leader'));
      final feNode = find.byKey(const ValueKey('canvas-node-fe'));
      expect(leaderNode, findsOneWidget);
      expect(feNode, findsOneWidget);

      const testScales = [0.45, 0.5, 0.75, 1.0, 1.4, 1.85];
      const dragDelta = Offset(136, -64);
      const viewportOrigin = Offset(140, 90);

      for (final scale in testScales) {
        final leaderInViewport = tester.getCenter(leaderNode) - viewportOrigin;
        _setCameraScaleAroundPoint(
          camera,
          viewportSize,
          scale,
          focusViewportPoint: leaderInViewport,
        );
        await tester.pump();

        final cameraBefore = camera.value.clone();
        final startCenter = tester.getCenter(leaderNode);
        final siblingBefore = tester.getCenter(feNode);
        // Grab off-center (top-left quadrant) to also verify off-center anchor tracking.
        final grabOffset = Offset(-32 * scale, -10 * scale);
        final grabStart = startCenter + grabOffset;

        final gesture = await tester.startGesture(
          grabStart,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();

        // Multi-step drag verifies midpoint AND endpoint stay 1:1 with cursor.
        const steps = 8;
        for (var i = 1; i <= steps; i++) {
          final stepDelta = dragDelta * (i / steps);
          await gesture.moveTo(grabStart + stepDelta);
          await tester.pump();
          final currentCenter = tester.getCenter(leaderNode);
          final expectedCenter = startCenter + stepDelta;
          expect(
            currentCenter.dx,
            closeTo(expectedCenter.dx, 0.75),
            reason: 'X drifted at scale $scale step $i',
          );
          expect(
            currentCenter.dy,
            closeTo(expectedCenter.dy, 0.75),
            reason: 'Y drifted at scale $scale step $i',
          );
        }

        await gesture.up();
        await tester.pump();

        final finalCenter = tester.getCenter(leaderNode);
        expect(
          finalCenter.dx,
          closeTo(startCenter.dx + dragDelta.dx, 0.75),
          reason: 'Final X mismatch at scale $scale',
        );
        expect(
          finalCenter.dy,
          closeTo(startCenter.dy + dragDelta.dy, 0.75),
          reason: 'Final Y mismatch at scale $scale',
        );

        // Dragging a node never pans/scales the camera, moves sibling nodes,
        // or opens the tap float editor.
        expect(camera.value, cameraBefore);
        expect(tester.getCenter(feNode), siblingBefore);
        expect(find.byKey(const ValueKey('float-editor-leader')), findsNothing);

        // Reset before the next scale test.
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
        await tester.pumpAndSettle();
      }
    },
  );

  testWidgets(
    'touch drag includes initial slop distance (DragStartBehavior.down) so node stays glued to finger at low zoom',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final runtime = OrchestratorRuntime(
        store: OrchestratorStore(storage: MemoryOrchestratorModeStorage()),
        host: const NoopOrchestratorHostDelegate(),
      );
      addTearDown(runtime.dispose);
      runtime.selectMode(_dragTestMode);

      final camera = TransformationController();
      addTearDown(camera.dispose);
      const viewportSize = Size(1100, 640);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: SizedBox(
              width: viewportSize.width,
              height: viewportSize.height,
              child: OrchestratorInfiniteCanvas(
                runtime: runtime,
                camera: camera,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _setCameraScaleAroundPoint(camera, viewportSize, 0.5);
      await tester.pump();

      final leaderNode = find.byKey(const ValueKey('canvas-node-leader'));
      final startCenter = tester.getCenter(leaderNode);

      // Drag with touch (18px slop). With DragStartBehavior.down, the full
      // 110px move is preserved with zero 18px lag.
      final touch = await tester.startGesture(
        startCenter,
        kind: PointerDeviceKind.touch,
      );
      await tester.pump();
      await touch.moveBy(const Offset(10, 4));
      await tester.pump();
      await touch.moveBy(const Offset(30, 16));
      await tester.pump();
      await touch.moveBy(const Offset(70, 30));
      await tester.pump();
      await touch.up();
      await tester.pump();

      final endCenter = tester.getCenter(leaderNode);
      expect(endCenter.dx, closeTo(startCenter.dx + 110, 0.75));
      expect(endCenter.dy, closeTo(startCenter.dy + 50, 0.75));
    },
  );

  testWidgets(
    'consecutive drags across pan + zoom changes accumulate accurately and reset view restores alignment',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final runtime = OrchestratorRuntime(
        store: OrchestratorStore(storage: MemoryOrchestratorModeStorage()),
        host: const NoopOrchestratorHostDelegate(),
      );
      addTearDown(runtime.dispose);
      runtime.selectMode(_dragTestMode);

      final camera = TransformationController();
      addTearDown(camera.dispose);
      const viewportSize = Size(1100, 640);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: SizedBox(
              width: viewportSize.width,
              height: viewportSize.height,
              child: OrchestratorInfiniteCanvas(
                runtime: runtime,
                camera: camera,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final leaderNode = find.byKey(const ValueKey('canvas-node-leader'));
      final feNode = find.byKey(const ValueKey('canvas-node-fe'));
      final alignedDeltaAt1x =
          (tester.getCenter(feNode) - tester.getCenter(leaderNode)) /
          camera.value.storage[0];

      // 1) Zoom to 0.5x + pan camera, then drag leader (+80, +40) in screen px
      //    => (+160, +80) in world px.
      _setCameraScaleAroundPoint(camera, viewportSize, 0.5);
      camera.value =
          Matrix4.translationValues(45, -30, 0) * camera.value;
      await tester.pump();

      final start1 = tester.getCenter(leaderNode);
      final g1 = await tester.startGesture(
        start1,
        kind: PointerDeviceKind.mouse,
      );
      await g1.moveTo(start1 + const Offset(80, 40));
      await tester.pump();
      await g1.up();
      await tester.pump();
      expect(tester.getCenter(leaderNode).dx, closeTo(start1.dx + 80, 0.75));
      expect(tester.getCenter(leaderNode).dy, closeTo(start1.dy + 40, 0.75));

      // 2) Zoom to 1.5x, then drag leader (-45, +60) in screen px
      //    => (-30, +40) in world px; net world offset should be (+130, +120).
      _setCameraScaleAroundPoint(camera, viewportSize, 1.5);
      await tester.pump();

      final start2 = tester.getCenter(leaderNode);
      final g2 = await tester.startGesture(
        start2,
        kind: PointerDeviceKind.mouse,
      );
      await g2.moveTo(start2 + const Offset(-45, 60));
      await tester.pump();
      await g2.up();
      await tester.pump();
      expect(tester.getCenter(leaderNode).dx, closeTo(start2.dx - 45, 0.75));
      expect(tester.getCenter(leaderNode).dy, closeTo(start2.dy + 60, 0.75));

      // Verify net world displacement relative to untouched sibling `fe`.
      final worldDeltaAfter =
          (tester.getCenter(feNode) - tester.getCenter(leaderNode)) / 1.5;
      expect(
        worldDeltaAfter.dx,
        closeTo(alignedDeltaAt1x.dx - 130, 1.0),
      );
      expect(
        worldDeltaAfter.dy,
        closeTo(alignedDeltaAt1x.dy - 120, 1.0),
      );

      // 3) Reset view restores node alignment.
      await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
      await tester.pumpAndSettle();
      final resetScale = camera.value.storage[0];
      final worldDeltaReset =
          (tester.getCenter(feNode) - tester.getCenter(leaderNode)) /
          resetScale;
      expect(worldDeltaReset.dx, closeTo(alignedDeltaAt1x.dx, 1.0));
      expect(worldDeltaReset.dy, closeTo(alignedDeltaAt1x.dy, 1.0));
    },
  );

  testWidgets(
    'live member node tracks cursor 1:1 even when camera zooms mid-drag',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final runtime = OrchestratorRuntime(
        store: OrchestratorStore(storage: MemoryOrchestratorModeStorage()),
        host: const NoopOrchestratorHostDelegate(),
      );
      addTearDown(runtime.dispose);
      runtime.selectMode(_dragTestMode);
      await runtime.spawnMember(
        id: 'fe',
        name: '前端开发',
        role: '前端',
        agentId: 'claude-code',
        model: 'claude-sonnet-4-6',
        brief: '写页面',
      );
      runtime.updateMemberActivity('fe', status: OrchestratorMemberStatus.done);

      final camera = TransformationController();
      addTearDown(camera.dispose);
      const viewportSize = Size(1100, 640);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: SizedBox(
              width: viewportSize.width,
              height: viewportSize.height,
              child: ListenableBuilder(
                listenable: runtime,
                builder: (context, _) => OrchestratorInfiniteCanvas(
                  runtime: runtime,
                  camera: camera,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _setCameraScaleAroundPoint(camera, viewportSize, 0.6);
      await tester.pump();

      final memberNode = find.byKey(const ValueKey('canvas-member-node-fe'));
      expect(memberNode, findsOneWidget);
      final startCenter = tester.getCenter(memberNode);

      final g = await tester.startGesture(
        startCenter,
        kind: PointerDeviceKind.mouse,
      );
      await g.moveTo(startCenter + const Offset(60, 30));
      await tester.pump();
      expect(tester.getCenter(memberNode).dx, closeTo(startCenter.dx + 60, 0.75));
      expect(tester.getCenter(memberNode).dy, closeTo(startCenter.dy + 30, 0.75));

      // Zoom camera mid-drag from 0.6x -> 1.25x, then continue moving pointer.
      _setCameraScaleAroundPoint(camera, viewportSize, 1.25);
      await tester.pump();
      final nextCursor = startCenter + const Offset(110, -25);
      await g.moveTo(nextCursor);
      await tester.pump();

      // Grabbed node center stays locked directly onto the live cursor position!
      expect(tester.getCenter(memberNode).dx, closeTo(nextCursor.dx, 0.75));
      expect(tester.getCenter(memberNode).dy, closeTo(nextCursor.dy, 0.75));

      await g.up();
      await tester.pump();
    },
  );

  testWidgets(
    'trackpad two-finger pan over a node pans the canvas instead of dragging the node',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final runtime = OrchestratorRuntime(
        store: OrchestratorStore(storage: MemoryOrchestratorModeStorage()),
        host: const NoopOrchestratorHostDelegate(),
      );
      addTearDown(runtime.dispose);
      runtime.selectMode(_dragTestMode);

      final camera = TransformationController();
      addTearDown(camera.dispose);
      const viewportSize = Size(1100, 640);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: SizedBox(
              width: viewportSize.width,
              height: viewportSize.height,
              child: OrchestratorInfiniteCanvas(
                runtime: runtime,
                camera: camera,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final leaderNode = find.byKey(const ValueKey('canvas-node-leader'));
      final feNode = find.byKey(const ValueKey('canvas-node-fe'));
      final leaderCenter = tester.getCenter(leaderNode);
      final spacingBefore = tester.getCenter(feNode) - leaderCenter;
      final cameraBefore = camera.value.clone();

      // Two-finger trackpad pan starting right over the leader node.
      const pointer = 42;
      tester.binding.handlePointerEvent(
        PointerPanZoomStartEvent(pointer: pointer, position: leaderCenter),
      );
      await tester.pump();
      tester.binding.handlePointerEvent(
        PointerPanZoomUpdateEvent(
          pointer: pointer,
          position: leaderCenter,
          pan: const Offset(60, 35),
          panDelta: const Offset(60, 35),
        ),
      );
      await tester.pump();
      tester.binding.handlePointerEvent(
        PointerPanZoomEndEvent(pointer: pointer, position: leaderCenter),
      );
      await tester.pumpAndSettle();

      // Canvas camera panned, while leader did NOT separate from sibling `fe`.
      expect(camera.value, isNot(cameraBefore));
      final spacingAfter =
          tester.getCenter(feNode) - tester.getCenter(leaderNode);
      expect(spacingAfter.dx, closeTo(spacingBefore.dx, 0.75));
      expect(spacingAfter.dy, closeTo(spacingBefore.dy, 0.75));
    },
  );
}
