import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../base/step_clock.dart';
import '../theme/codicons.dart';

/// A codicon turning as `codicon-modifier-spin` turns one: once in 1.5s;
/// still where motion is turned down.
///
/// Deviation: upstream's turns in 30 steps; this one a step each of
/// [StepClock.frame]s, which 30 steps of 50ms would not fall on evenly.
class IdeSpinning extends StatefulWidget {
  const IdeSpinning(this.child, {super.key});

  final Widget child;

  /// Once round.
  static const turn = Duration(milliseconds: 1500);

  @override
  State<IdeSpinning> createState() => _IdeSpinningState();
}

class _IdeSpinningState extends State<IdeSpinning> {
  final StepClock _clock = StepClock(StepClock.frame);
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = _clock.keepTo(context);
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: ListenableBuilder(
      listenable: _clock,
      builder: (context, child) => Transform.rotate(
        angle: _still
            ? 0
            : _clock.time.inMicroseconds %
                  IdeSpinning.turn.inMicroseconds /
                  IdeSpinning.turn.inMicroseconds *
                  2 *
                  math.pi,
        child: child,
      ),
      child: widget.child,
    ),
  );
}

/// Smoothly rotates [child] clockwise while [spinning] is true, and completes
/// the current turn cleanly back to `0` when stopping (or runs one full turn
/// whenever [trigger] increments). Still where motion is turned down.
class IdeRefreshSpin extends StatefulWidget {
  const IdeRefreshSpin({
    super.key,
    required this.child,
    this.spinning = false,
    this.trigger = 0,
    this.turn = const Duration(milliseconds: 700),
  });

  final Widget child;
  final bool spinning;
  final int trigger;
  final Duration turn;

  /// Whether [icon] is a refresh glyph that should spin on activation.
  static bool isRefreshIcon(IconData icon) =>
      icon == Codicons.refresh ||
      icon == Codicons.refreshCompact ||
      icon == Icons.refresh_rounded ||
      icon == Icons.refresh;

  @override
  State<IdeRefreshSpin> createState() => _IdeRefreshSpinState();
}

class _IdeRefreshSpinState extends State<IdeRefreshSpin>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.turn,
  )..addStatusListener(_onStatus);

  bool _still = false;
  bool _repeating = false;
  bool _pendingTurn = false;
  int _handledTrigger = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.disableAnimationsOf(context);
    _still = still;
    if (still) {
      _repeating = false;
      _pendingTurn = false;
      _handledTrigger = widget.trigger;
      _controller
        ..stop()
        ..value = 0;
      return;
    }
    if (widget.spinning) {
      _handledTrigger = widget.trigger;
      if (!_repeating) _startContinuous();
    } else if (widget.trigger != _handledTrigger) {
      _handledTrigger = widget.trigger;
      _triggerSingleTurn();
    }
  }

  @override
  void didUpdateWidget(IdeRefreshSpin oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.turn != widget.turn) {
      _controller.duration = widget.turn;
    }
    if (_still) {
      _handledTrigger = widget.trigger;
      return;
    }
    if (widget.spinning) {
      _handledTrigger = widget.trigger;
      _pendingTurn = false;
      if (!_repeating) _startContinuous();
      return;
    }
    if (oldWidget.spinning) {
      _handledTrigger = widget.trigger;
      _repeating = false;
      _finishCurrentTurn();
    } else if (widget.trigger != _handledTrigger) {
      _handledTrigger = widget.trigger;
      _triggerSingleTurn();
    }
  }

  void _startContinuous() {
    _repeating = true;
    _pendingTurn = false;
    if (_controller.value > 0 && _controller.value < 1) {
      _controller.forward(from: _controller.value);
    } else {
      _controller.repeat();
    }
  }

  void _finishCurrentTurn() {
    final v = _controller.value;
    if (v < 0.02) {
      _controller.value = 0;
      _controller.animateTo(
        1.0,
        duration: widget.turn,
        curve: Curves.easeInOutCubic,
      );
      return;
    }
    final remaining = 1.0 - v;
    // Match the linear spin angular velocity (1 / turn) into easeOutSine
    // (whose initial slope is pi / 2) so deceleration has no visible jolt.
    final micros = (widget.turn.inMicroseconds * remaining * (math.pi / 2))
        .round()
        .clamp(1, (widget.turn.inMicroseconds * 1.6).round());
    _controller.animateTo(
      1.0,
      duration: Duration(microseconds: micros),
      curve: Curves.easeOutSine,
    );
  }

  void _triggerSingleTurn() {
    if (!_controller.isAnimating) {
      _controller.value = 0;
      _controller.animateTo(
        1.0,
        duration: widget.turn,
        curve: Curves.easeInOutCubic,
      );
      return;
    }
    _pendingTurn = true;
    if (_controller.value < 1.0) {
      _controller.forward(from: _controller.value);
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _controller.value = 0;
    if (_still) {
      _repeating = false;
      _pendingTurn = false;
      return;
    }
    if (widget.spinning) {
      _repeating = true;
      _controller.repeat();
      return;
    }
    if (_pendingTurn) {
      _pendingTurn = false;
      final micros = (widget.turn.inMicroseconds * (math.pi / 2)).round();
      _controller.animateTo(
        1.0,
        duration: Duration(microseconds: micros),
        curve: Curves.easeOutSine,
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: RotationTransition(turns: _controller, child: widget.child),
  );
}

/// A spinning loading ring with a centered stop square, showing an in-flight
/// action that can be cancelled with a click.
class IdeStopSpinner extends StatelessWidget {
  const IdeStopSpinner({
    super.key,
    required this.size,
    required this.color,
    this.ringColor,
  });

  final double size;
  final Color color;
  final Color? ringColor;

  @override
  Widget build(BuildContext context) {
    final stop = ((size * 0.3125 * 2).round() / 2).clamp(4.0, 8.0);
    return SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          IdeSpinning(
            Icon(
              Codicons.loading,
              size: size,
              color: ringColor ?? color.withValues(alpha: 0.72),
            ),
          ),
          Container(
            width: stop,
            height: stop,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(1.2),
            ),
          ),
        ],
      ),
    );
  }
}
