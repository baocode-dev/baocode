import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/theme_optical_widgets.dart';
import 'package:baocode/update/update_service.dart';
import 'package:baocode/workspace/islands.dart';
import 'package:baocode/workspace/workspace.dart';

import 'update_fakes.dart';

void main() {
  final l10n = englishLocalizations;

  Future<Workspace> show(
    WidgetTester tester,
    UpdateService service,
    VoidCallback onUpdate, {
    Workspace? workspace,
    VoidCallback? onOpenSettings,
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
              onOpenSettings: onOpenSettings ?? () {},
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
  Finder gearIconButton() => find.byWidgetPredicate(
    (widget) =>
        widget is SidebarIconButton && widget.icon == Codicons.settingsGear,
  );
  Finder fullSettingsRow() => find.ancestor(
    of: find.text(l10n.settingsTitle),
    matching: find.byType(OpticalControlSurface),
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

  testWidgets(
    'footer settings fills row with equal outer inset when alone and collapses to right gear with siblings',
    (tester) async {
      final backend = FakeBackend(manifestOf('1.2.0'));
      final service = serviceOf(backend);
      var settingsOpens = 0;
      final workspace = await show(
        tester,
        service,
        () {},
        onOpenSettings: () => settingsOpens++,
      );
      final sidebarRect = tester.getRect(find.byType(Sidebar));

      // Alone: full-width icon + label button with equal outer inset on left, right, and bottom.
      expect(gearIconButton(), findsNothing);
      expect(fullSettingsRow(), findsOneWidget);
      expect(find.byIcon(Codicons.settingsGear), findsOneWidget);
      expect(find.text(l10n.settingsTitle), findsOneWidget);
      final aloneRect = tester.getRect(fullSettingsRow());
      expect(aloneRect.left, sidebarRect.left + Islands.gap);
      expect(aloneRect.right, sidebarRect.right - Islands.gap);
      expect(aloneRect.bottom, sidebarRect.bottom - Islands.gap);
      final expectedRadius = BorderRadius.circular(Islands.rowRadius);
      expect(
        tester.widget<OpticalControlSurface>(fullSettingsRow()).borderRadius,
        expectedRadius,
      );

      await tester.tap(fullSettingsRow());
      expect(settingsOpens, 1);

      // With Update only: justified — Update on the left, gear icon on the right.
      await tester.runAsync(() async {
        await service.check(manual: true);
        await service.download();
      });
      await tester.pump();
      expect(fullSettingsRow(), findsNothing);
      expect(gearIconButton(), findsOneWidget);
      expect(
        tester.widget<SidebarIconButton>(gearIconButton()).borderRadius,
        expectedRadius,
      );
      expect(tester.getTopLeft(update()).dx, lessThan(sidebarRect.center.dx));
      expect(
        tester.getTopRight(gearIconButton()).dx,
        sidebarRect.right - Islands.gap,
      );

      // With both Archived and Update: Archived on the left, Update + gear on the right.
      workspace.setArchived(workspace.threads.first, true);
      await tester.pump();
      final archived = find.text('Archived · 1');
      final archivedSurface = find.ancestor(
        of: archived,
        matching: find.byType(OpticalControlSurface),
      );
      expect(
        tester.widget<OpticalControlSurface>(archivedSurface).borderRadius,
        expectedRadius,
      );
      expect(tester.getTopLeft(archived).dx, lessThan(sidebarRect.center.dx));
      expect(
        tester.getTopLeft(update()).dx,
        greaterThan(sidebarRect.center.dx),
      );
      expect(
        tester.getTopRight(gearIconButton()).dx,
        sidebarRect.right - Islands.gap,
      );

      // With Archived only: Archived on the left, gear on the right, same equal outer inset.
      await tester.runAsync(() async {
        backend.manifest = manifestOf('1.0.0+1');
        await service.check(manual: true);
      });
      await tester.pump();
      expect(update(), findsNothing);
      expect(gearIconButton(), findsOneWidget);
      expect(tester.getTopLeft(archived).dx, lessThan(sidebarRect.center.dx));
      expect(
        tester.getTopRight(gearIconButton()).dx,
        sidebarRect.right - Islands.gap,
      );

      // Unarchived again: back to full-width icon + label button.
      workspace.setArchived(workspace.threads.first, false);
      await tester.pump();
      expect(gearIconButton(), findsNothing);
      expect(fullSettingsRow(), findsOneWidget);
      final restoredRect = tester.getRect(fullSettingsRow());
      expect(restoredRect.left, sidebarRect.left + Islands.gap);
      expect(restoredRect.right, sidebarRect.right - Islands.gap);
      expect(restoredRect.bottom, sidebarRect.bottom - Islands.gap);

      service.dispose();
    },
  );
}
