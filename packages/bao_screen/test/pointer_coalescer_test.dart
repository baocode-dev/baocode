import 'package:bao_screen/bao_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PointerMoveCoalescer', () {
    test('coalesces rapid absolute moves into latest position', () async {
      final emitted = <ScreenInputEvent>[];
      final coalescer = PointerMoveCoalescer(
        onEmit: emitted.add,
        window: const Duration(milliseconds: 12),
      );

      coalescer.add(const PointerMoveAbsEvent(displayId: 1, x: 0.1, y: 0.1));
      coalescer.add(const PointerMoveAbsEvent(displayId: 1, x: 0.2, y: 0.3));
      coalescer.add(const PointerMoveAbsEvent(displayId: 1, x: 0.5, y: 0.8));

      expect(emitted, isEmpty);
      expect(coalescer.hasPending, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 25));

      expect(emitted, const [
        PointerMoveAbsEvent(displayId: 1, x: 0.5, y: 0.8),
      ]);
      expect(coalescer.hasPending, isFalse);
      coalescer.dispose();
    });

    test(
      'accumulates rapid relative moves and skips zero-sum deltas',
      () async {
        final emitted = <ScreenInputEvent>[];
        final coalescer = PointerMoveCoalescer(
          onEmit: emitted.add,
          window: const Duration(milliseconds: 12),
        );

        coalescer.add(
          const PointerMoveRelEvent(displayId: 1, dx: 0.01, dy: 0.02),
        );
        coalescer.add(
          const PointerMoveRelEvent(displayId: 1, dx: 0.03, dy: -0.01),
        );
        coalescer.flush();

        expect(emitted.length, 1);
        final move = emitted.single as PointerMoveRelEvent;
        expect(move.displayId, 1);
        expect(move.dx, closeTo(0.04, 1e-9));
        expect(move.dy, closeTo(0.01, 1e-9));

        // Cancelling deltas produce no packet.
        emitted.clear();
        coalescer.add(const PointerMoveRelEvent(displayId: 1, dx: 0.05, dy: 0));
        coalescer.add(
          const PointerMoveRelEvent(displayId: 1, dx: -0.05, dy: 0),
        );
        coalescer.flush();
        expect(emitted, isEmpty);

        coalescer.dispose();
      },
    );

    test('flushes pending move immediately before discrete events', () {
      final emitted = <ScreenInputEvent>[];
      final coalescer = PointerMoveCoalescer(
        onEmit: emitted.add,
        window: const Duration(milliseconds: 50),
      );

      coalescer.add(const PointerMoveAbsEvent(displayId: 1, x: 0.2, y: 0.2));
      coalescer.add(const PointerMoveAbsEvent(displayId: 1, x: 0.4, y: 0.6));
      const click = PointerButtonEvent(
        displayId: 1,
        button: ScreenPointerButton.left,
        down: true,
        x: 0.4,
        y: 0.6,
      );
      coalescer.add(click);

      expect(emitted, const [
        PointerMoveAbsEvent(displayId: 1, x: 0.4, y: 0.6),
        click,
      ]);
      expect(coalescer.hasPending, isFalse);

      // Also verify flush before scroll, key, unicode, shortcut.
      emitted.clear();
      coalescer.add(const PointerMoveRelEvent(displayId: 1, dx: 0.1, dy: 0.2));
      const scroll = PointerScrollEvent(displayId: 1, dx: 0, dy: -10);
      coalescer.add(scroll);
      expect(emitted.length, 2);
      expect(emitted[0], isA<PointerMoveRelEvent>());
      expect(emitted[1], scroll);

      coalescer.dispose();
    });

    test('flushes when displayId or move type changes', () {
      final emitted = <ScreenInputEvent>[];
      final coalescer = PointerMoveCoalescer(
        onEmit: emitted.add,
        window: const Duration(milliseconds: 50),
      );

      coalescer.add(const PointerMoveAbsEvent(displayId: 1, x: 0.1, y: 0.2));
      coalescer.add(const PointerMoveAbsEvent(displayId: 2, x: 0.3, y: 0.4));
      coalescer.add(
        const PointerMoveRelEvent(displayId: 2, dx: 0.05, dy: 0.05),
      );
      coalescer.flush();

      expect(emitted, const [
        PointerMoveAbsEvent(displayId: 1, x: 0.1, y: 0.2),
        PointerMoveAbsEvent(displayId: 2, x: 0.3, y: 0.4),
        PointerMoveRelEvent(displayId: 2, dx: 0.05, dy: 0.05),
      ]);
      coalescer.dispose();
    });

    test(
      'dispose discards pending moves and ignores subsequent events',
      () async {
        final emitted = <ScreenInputEvent>[];
        final coalescer = PointerMoveCoalescer(
          onEmit: emitted.add,
          window: const Duration(milliseconds: 10),
        );

        coalescer.add(const PointerMoveAbsEvent(displayId: 1, x: 0.5, y: 0.5));
        coalescer.dispose();
        coalescer.add(const ShortcutEvent(shortcut: ScreenShortcut.copy));

        await Future<void>.delayed(const Duration(milliseconds: 25));
        expect(emitted, isEmpty);
      },
    );
  });
}
