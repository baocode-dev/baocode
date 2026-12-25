import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/update/update_service.dart';
import 'package:baocode/workspace/workspace.dart';

import 'update_fakes.dart';

void main() {
  final l10n = englishLocalizations;

  Future<Workspace> show(
    WidgetTester tester,
    UpdateService service,
    VoidCallback onUpdate, {
    Workspace? workspace,
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ws = workspace ?? Workspace.mock();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 260,
            child: Sidebar(
              workspace: ws,
              onCollapse: () {},
              onOpenSettings: () {},
              updates: service,
              onUpdate: onUpdate,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return ws;
  }

  Finder update() => find.text(l10n.updateButton);
  Finder gear() => find.byWidgetPredicate(
    (widget) =>
        widget is SidebarIconButton && widget.icon == Codicons.settingsGear,
  );

  testWidgets('Update shows beside the gear while an update waits', (
    tester,
  ) async {
    final backend = FakeBackend(manifestOf('1.2.0'));
    final service = serviceOf(backend);
    var updates = 0;
    await show(tester, service, () => updates++);
    expect(update(), findsNothing);

    await tester.runAsync(() async {
      await service.check(manual: true);
      await service.download();
    });
    await tester.pump();
    expect(update(), findsOneWidget);

    await tester.tap(update());
    expect(updates, 1);

    // Skipped: not offered again, but still there to install.
    service.skip(service.release!);
    await tester.pump();
    expect(update(), findsOneWidget);

    // Up to date: it goes.
    await tester.runAsync(() async {
      backend.manifest = manifestOf('1.0.0+1');
      await service.check(manual: true);
    });
    await tester.pump();
    expect(update(), findsNothing);
    service.dispose();
  });

  testWidgets('footer gear aligns left when alone and right with siblings', (
    tester,
  ) async {
    final backend = FakeBackend(manifestOf('1.2.0'));
    final service = serviceOf(backend);
    final workspace = await show(tester, service, () {});
    final sidebarRect = tester.getRect(find.byType(Sidebar));

    // Alone: left-aligned inside the 6px footer padding.
    expect(tester.getTopLeft(gear()).dx, sidebarRect.left + 6);

    // With Update only: justified — Update on the left, gear on the right.
    await tester.runAsync(() async {
      await service.check(manual: true);
      await service.download();
    });
    await tester.pump();
    expect(tester.getTopLeft(update()).dx, lessThan(sidebarRect.center.dx));
    expect(tester.getTopRight(gear()).dx, sidebarRect.right - 6);

    // With both Archived and Update: Archived on the left, Update + gear on the right.
    workspace.setArchived(workspace.threads.first, true);
    await tester.pump();
    final archived = find.text('Archived · 1');
    expect(tester.getTopLeft(archived).dx, lessThan(sidebarRect.center.dx));
    expect(tester.getTopLeft(update()).dx, greaterThan(sidebarRect.center.dx));
    expect(tester.getTopRight(gear()).dx, sidebarRect.right - 6);

    // With Archived only: Archived on the left, gear on the right.
    await tester.runAsync(() async {
      backend.manifest = manifestOf('1.0.0+1');
      await service.check(manual: true);
    });
    await tester.pump();
    expect(update(), findsNothing);
    expect(tester.getTopLeft(archived).dx, lessThan(sidebarRect.center.dx));
    expect(tester.getTopRight(gear()).dx, sidebarRect.right - 6);

    // Unarchived again: back to left-aligned.
    workspace.setArchived(workspace.threads.first, false);
    await tester.pump();
    expect(tester.getTopLeft(gear()).dx, sidebarRect.left + 6);

    service.dispose();
  });
}
