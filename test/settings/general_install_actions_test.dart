import 'dart:async';

import 'package:baocode/ide/ide_button.dart';
import 'package:baocode/platform/context_menu.dart';
import 'package:baocode/settings/pages/general_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _BlockingMenu implements ContextMenuInstaller {
  _BlockingMenu(this.installGate);

  final Completer<void> installGate;
  ContextMenuStatus status_ = ContextMenuStatus.off;

  @override
  Future<ContextMenuStatus> status() async => status_;

  @override
  Future<void> install(ContextMenuLabels labels) async {
    await installGate.future;
    status_ = ContextMenuStatus.on;
  }

  @override
  Future<void> uninstall() async {
    status_ = ContextMenuStatus.off;
  }

  @override
  Future<void> Function()? get openSystemSettings => null;
}

void main() {
  testWidgets(
    'GeneralInstallActionsController preserves context menu install state across page unmount and remount',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 4800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final gate = Completer<void>();
      ContextMenu.debugInstaller = _BlockingMenu(gate);
      addTearDown(() => ContextMenu.debugInstaller = null);

      final controller = GeneralInstallActionsController();
      addTearDown(controller.dispose);

      Widget buildPage() => MaterialApp(
        home: Scaffold(body: GeneralSettingsPage(installActions: controller)),
      );

      await tester.pumpWidget(buildPage());
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(IdeButton, 'Turn On'));
      await tester.pump();
      expect(controller.contextMenuInstalling, isTrue);

      // Leave Settings → General while install is in flight.
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();

      // Return to Settings → General: spinning and disabled state persist.
      await tester.pumpWidget(buildPage());
      await tester.pump();
      final turnOn = tester.widget<IdeButton>(
        find.widgetWithText(IdeButton, 'Turn On'),
      );
      expect(turnOn.spinning, isTrue);
      expect(turnOn.onPressed, isNull);

      gate.complete();
      await tester.pumpAndSettle();
      expect(controller.contextMenuBusy, isFalse);
      expect(find.text('On'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
