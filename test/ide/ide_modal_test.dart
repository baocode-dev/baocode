import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:baocode/ide/ide_modal.dart';
import 'package:baocode/ide/ide_quick_input.dart' show IdeQuickInput;
import 'package:baocode/theme/thickness_border.dart';

void main() {
  testWidgets(
    'showIdeModal animates enter/exit and closes on Esc or close button',
    (tester) async {
      String? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () async {
                  result = await showIdeModal<String>(
                    context,
                    builder: (dialogContext) => IdeModal(
                      title: 'Modal Title',
                      subtitle: 'Subtle description',
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(dialogContext, 'ok'),
                          child: const Text('Confirm'),
                        ),
                      ],
                      child: const Text('Modal Body'),
                    ),
                  );
                },
                child: const Text('Launch'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Launch'));
      await tester.pump();
      // Mid-enter: transition widgets wrap IdeModal and semantics are already readable.
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        find.ancestor(
          of: find.byType(IdeModal),
          matching: find.byType(FadeTransition),
        ),
        findsOneWidget,
      );
      expect(
        find.ancestor(
          of: find.byType(IdeModal),
          matching: find.byType(ScaleTransition),
        ),
        findsOneWidget,
      );
      expect(
        find.ancestor(
          of: find.byType(IdeModal),
          matching: find.byType(SlideTransition),
        ),
        findsOneWidget,
      );
      expect(find.text('Modal Title'), findsOneWidget);
      expect(find.text('Subtle description'), findsOneWidget);
      expect(find.text('Modal Body'), findsOneWidget);

      await tester.pumpAndSettle();

      // Matches SearchPalette surface, ThicknessBorderDecoration edge, and 12px radius.
      final material = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(IdeModal),
              matching: find.byType(Material),
            )
            .first,
      );
      final shape = material.shape! as RoundedRectangleBorder;
      expect(
        material.color,
        IdeQuickInput.backgroundOf(tester.element(find.byType(IdeModal))),
      );
      expect(shape.borderRadius, BorderRadius.circular(IdeModal.cornerRadius));
      final borderBox = tester
          .widgetList<DecoratedBox>(
            find.descendant(
              of: find.byType(IdeModal),
              matching: find.byType(DecoratedBox),
            ),
          )
          .map((box) => box.decoration)
          .whereType<ThicknessBorderDecoration>()
          .single;
      expect(borderBox.borderRadius, IdeModal.cornerRadius);
      expect(borderBox.color, Colors.transparent);

      // Esc dismisses the modal.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(IdeModal), findsNothing);
      expect(result, isNull);

      // Reopen and confirm returns the value.
      await tester.tap(find.text('Launch'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.byType(IdeModal), findsNothing);
      expect(result, 'ok');

      // Reopen and close via header × button.
      await tester.tap(find.text('Launch'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(IdeModalCloseButton));
      await tester.pumpAndSettle();
      expect(find.byType(IdeModal), findsNothing);
    },
  );

  testWidgets('showIdeModal honors MediaQuery.disableAnimations', (
    tester,
  ) async {
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showIdeModal<void>(
                context,
                builder: (_) => const IdeModal(child: Text('Instant')),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pump();
    expect(find.text('Instant'), findsOneWidget);
    expect(find.byType(ScaleTransition), findsNothing);
  });

  testWidgets(
    'dragging the title bar moves the window without dismissing the modal; '
    'clicking it still dismisses',
    (tester) async {
      final calls = <String>[];
      const channel = MethodChannel('baocode/window');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showIdeModal<void>(
                  context,
                  builder: (_) => const IdeModal(child: Text('Body')),
                ),
                child: const Text('Launch'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Launch'));
      await tester.pumpAndSettle();
      expect(find.byType(IdeModal), findsOneWidget);

      // Drag across the top title bar strip: triggers dragWindow and keeps modal open.
      final gesture = await tester.startGesture(
        const Offset(200, 12),
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryButton,
      );
      await gesture.moveTo(const Offset(240, 14));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(calls, ['dragWindow']);
      expect(find.byType(IdeModal), findsOneWidget);

      // A plain click on the title bar strip still dismisses a dismissible modal.
      await tester.tapAt(const Offset(200, 12));
      await tester.pumpAndSettle();
      expect(find.byType(IdeModal), findsNothing);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.linux,
    }),
  );

  testWidgets(
    'non-dismissible modal keeps dragging the title bar and handles double click',
    (tester) async {
      final calls = <String>[];
      const channel = MethodChannel('baocode/window');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showIdeModal<void>(
                  context,
                  barrierDismissible: false,
                  builder: (_) => const IdeModal(child: Text('Body')),
                ),
                child: const Text('Launch'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Launch'));
      await tester.pumpAndSettle();

      final gesture = await tester.startGesture(
        const Offset(200, 12),
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryButton,
      );
      await gesture.moveTo(const Offset(240, 14));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(calls, ['dragWindow']);
      expect(find.byType(IdeModal), findsOneWidget);

      await tester.tapAt(const Offset(200, 12));
      await tester.pumpAndSettle();
      expect(find.byType(IdeModal), findsOneWidget);
      expect(calls, ['dragWindow']);

      await tester.tapAt(const Offset(200, 12));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(const Offset(200, 12));
      await tester.pumpAndSettle();
      expect(find.byType(IdeModal), findsOneWidget);
      expect(calls, ['dragWindow', 'handleTitleDoubleClick']);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.linux,
    }),
  );
}
