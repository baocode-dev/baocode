import 'dart:async';

import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestEventSource with KernelEventSource {}

void main() {
  group('KernelEventSource', () {
    test(
      'queues re-entrant emits in FIFO order without throwing StateError',
      () {
        final source = _TestEventSource();
        addTearDown(source.closeEvents);

        final seen = <String>[];
        source.events.listen((event) {
          switch (event) {
            case TurnEnded(:final turnId):
              seen.add('l1:end:$turnId');
              source.emit(TurnStarted(source.nextSeq, 'turn-2'));
              source.emit(KernelInfoChanged(source.nextSeq));
            case TurnStarted(:final turnId):
              seen.add('l1:start:$turnId');
            case KernelInfoChanged():
              seen.add('l1:info');
            default:
          }
        });
        source.events.listen((event) {
          switch (event) {
            case TurnEnded(:final turnId):
              seen.add('l2:end:$turnId');
            case TurnStarted(:final turnId):
              seen.add('l2:start:$turnId');
            case KernelInfoChanged():
              seen.add('l2:info');
            default:
          }
        });

        expect(
          () => source.emit(TurnEnded(source.nextSeq, 'turn-1')),
          returnsNormally,
        );

        // Both listeners see TurnEnded first, then the re-entrant events drain
        // synchronously in FIFO order before emit() returns.
        expect(seen, [
          'l1:end:turn-1',
          'l2:end:turn-1',
          'l1:start:turn-2',
          'l2:start:turn-2',
          'l1:info',
          'l2:info',
        ]);
      },
    );

    test('drops queued re-entrant events and defers closing until dispatch '
        'unwinds when closeEvents is called mid-dispatch', () {
      final source = _TestEventSource();
      final seen = <KernelEvent>[];
      var doneFiredDuringDispatch = false;
      var doneFired = false;
      var inDispatch = false;

      source.events.listen(
        (event) {
          seen.add(event);
          if (event is TurnEnded) {
            source.emit(TurnStarted(source.nextSeq, 'turn-2'));
            source.closeEvents();
          }
        },
        onDone: () {
          doneFired = true;
          if (inDispatch) doneFiredDuringDispatch = true;
        },
      );

      inDispatch = true;
      expect(
        () => source.emit(TurnEnded(source.nextSeq, 'turn-1')),
        returnsNormally,
      );
      inDispatch = false;

      // Post-close emits are ignored.
      source.emit(KernelInfoChanged(source.nextSeq));

      expect(seen, hasLength(1));
      expect(seen.single, isA<TurnEnded>());
      expect(doneFired, isTrue);
      // Closing runs in finally as emit() unwinds, never throwing mid-add.
      expect(doneFiredDuringDispatch, isTrue);
    });

    test('resets _emitting and drains/cleans pending re-entrant events when a '
        'listener throws during dispatch', () {
      final source = _TestEventSource();
      addTearDown(source.closeEvents);
      final seen = <KernelEvent>[];
      final errors = <Object>[];

      runZonedGuarded(() {
        source.events.listen((event) {
          seen.add(event);
          if (event is TurnEnded) {
            source.emit(TurnStarted(source.nextSeq, 'reentrant-after-err'));
            throw StateError('listener boom');
          }
        });
      }, (error, _) => errors.add(error));

      expect(
        () => source.emit(TurnEnded(source.nextSeq, 'turn-1')),
        returnsNormally,
      );
      expect(errors, hasLength(1));
      expect(errors.single, isA<StateError>());
      expect(seen.map((e) => e.runtimeType).toList(), [TurnEnded, TurnStarted]);

      // Subsequent emits continue to dispatch cleanly with no stale events
      // and `_emitting` properly reset.
      seen.clear();
      expect(
        () => source.emit(KernelInfoChanged(source.nextSeq)),
        returnsNormally,
      );
      expect(seen, hasLength(1));
      expect(seen.single, isA<KernelInfoChanged>());
    });

    test('clears pending re-entrant events and closes cleanly if a listener '
        'calls closeEvents and throws mid-dispatch', () {
      final source = _TestEventSource();
      final seen = <KernelEvent>[];
      final errors = <Object>[];
      var doneFired = false;

      runZonedGuarded(() {
        source.events.listen((event) {
          seen.add(event);
          if (event is TurnEnded) {
            source.emit(TurnStarted(source.nextSeq, 'dropped-turn'));
            source.closeEvents();
            throw StateError('boom during close');
          }
        }, onDone: () => doneFired = true);
      }, (error, _) => errors.add(error));

      expect(
        () => source.emit(TurnEnded(source.nextSeq, 'turn-1')),
        returnsNormally,
      );
      expect(errors, hasLength(1));
      expect(seen, hasLength(1));
      expect(seen.single, isA<TurnEnded>());
      expect(doneFired, isTrue);
    });
  });
}
