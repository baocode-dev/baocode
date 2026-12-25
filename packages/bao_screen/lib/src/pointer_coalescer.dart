import 'dart:async';

import 'protocol.dart';

/// Coalesces high-frequency pointer motion events (`PointerMoveAbsEvent` and
/// `PointerMoveRelEvent`) within a short window (default 12ms) while flushing
/// pending motion immediately before any discrete event (button click, scroll,
/// key press, text, or shortcut) so event ordering is preserved.
class PointerMoveCoalescer {
  PointerMoveCoalescer({
    required this.onEmit,
    this.window = const Duration(milliseconds: 12),
  });

  /// Callback invoked whenever a coalesced move or discrete event is ready.
  final void Function(ScreenInputEvent event) onEmit;

  /// Coalescing window duration (recommended 8–16ms).
  final Duration window;

  ScreenInputEvent? _pendingMove;
  Timer? _timer;
  bool _disposed = false;

  bool get hasPending => _pendingMove != null;

  /// Submits an input event to the coalescer.
  void add(ScreenInputEvent event) {
    if (_disposed) return;

    if (event is PointerMoveAbsEvent) {
      final pending = _pendingMove;
      if (pending is PointerMoveRelEvent ||
          (pending is PointerMoveAbsEvent &&
              pending.displayId != event.displayId)) {
        flush();
      }
      _pendingMove = event;
      _armTimer();
      return;
    }

    if (event is PointerMoveRelEvent) {
      final pending = _pendingMove;
      if (pending is PointerMoveAbsEvent ||
          (pending is PointerMoveRelEvent &&
              pending.displayId != event.displayId)) {
        flush();
      }
      final current = _pendingMove;
      if (current is PointerMoveRelEvent) {
        _pendingMove = PointerMoveRelEvent(
          displayId: event.displayId,
          dx: current.dx + event.dx,
          dy: current.dy + event.dy,
        );
      } else {
        _pendingMove = event;
      }
      _armTimer();
      return;
    }

    // Any non-move event flushes pending motion first to preserve ordering.
    flush();
    onEmit(event);
  }

  /// Immediately emits any buffered pointer move and cancels the window timer.
  void flush() {
    _timer?.cancel();
    _timer = null;
    final pending = _pendingMove;
    _pendingMove = null;
    if (pending == null) return;
    if (pending is PointerMoveRelEvent && pending.dx == 0 && pending.dy == 0) {
      return;
    }
    onEmit(pending);
  }

  /// Cancels any pending timer and discards buffered motion.
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _pendingMove = null;
  }

  void _armTimer() {
    _timer ??= Timer(window, flush);
  }
}
