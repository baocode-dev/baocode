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

    test(
      'drops queued re-entrant events if closeEvents is called mid-dispatch',
      () {
        final source = _TestEventSource();
        final seen = <KernelEvent>[];

        source.events.listen((event) {
          seen.add(event);
          if (event is TurnEnded) {
            source.emit(TurnStarted(source.nextSeq, 'turn-2'));
            source.closeEvents();
          }
        });

        expect(
          () => source.emit(TurnEnded(source.nextSeq, 'turn-1')),
          returnsNormally,
        );
        expect(seen, hasLength(1));
        expect(seen.single, isA<TurnEnded>());
      },
    );
  });
}
