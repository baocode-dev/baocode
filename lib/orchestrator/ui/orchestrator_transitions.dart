import 'package:flutter/material.dart';

import 'orchestrator_canvas.dart' show OrchestratorDotGridBackdrop;

/// Shared light-weight motion constants for entering and exiting BaoCode's
/// Orchestrator Mode full-bleed dot-grid backdrop.
abstract final class OrchestratorMotion {
  static const Duration enterDuration = Duration(milliseconds: 220);
  static const Duration exitDuration = Duration(milliseconds: 180);

  static const Curve enterCurve = Curves.easeOutCubic;
  static const Curve exitCurve = Curves.easeInOutCubic;
}

/// Seamless full-bleed dot-grid backdrop that softly breathes in when entering
/// Orchestrator Mode (`idle`, `drafting`, `running`) and softly breathes out on
/// exit, latching the last camera and origin offset during fade-out so the dots
/// never vanish abruptly or shift mid-exit.
class OrchestratorBackdropReveal extends StatefulWidget {
  const OrchestratorBackdropReveal({
    super.key,
    required this.visible,
    required this.camera,
    this.originOffset = Offset.zero,
    this.resetKey,
  });

  final bool visible;
  final TransformationController camera;
  final Offset originOffset;

  /// When changed (e.g. switching sidebar conversations), snaps immediately to
  /// [visible] without replaying an enter/exit animation.
  final Object? resetKey;

  @override
  State<OrchestratorBackdropReveal> createState() =>
      _OrchestratorBackdropRevealState();
}

class _OrchestratorBackdropRevealState extends State<OrchestratorBackdropReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: OrchestratorMotion.enterDuration,
    reverseDuration: OrchestratorMotion.exitDuration,
    value: widget.visible ? 1.0 : 0.0,
  );
  late final Animation<double> _opacity = CurvedAnimation(
    parent: _controller,
    curve: OrchestratorMotion.enterCurve,
    reverseCurve: OrchestratorMotion.enterCurve,
  );

  late TransformationController _latchedCamera = widget.camera;
  late Offset _latchedOriginOffset = widget.originOffset;

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant OrchestratorBackdropReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible) {
      _latchedCamera = widget.camera;
      _latchedOriginOffset = widget.originOffset;
    }
    if (widget.resetKey != oldWidget.resetKey) {
      _controller.value = widget.visible ? 1.0 : 0.0;
      _latchedCamera = widget.camera;
      _latchedOriginOffset = widget.originOffset;
      return;
    }
    if (widget.visible == oldWidget.visible) return;
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced) {
      _controller.value = widget.visible ? 1.0 : 0.0;
    } else if (widget.visible) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible && _controller.isDismissed) {
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      child: ExcludeSemantics(
        child: FadeTransition(
          opacity: _opacity,
          child: OrchestratorDotGridBackdrop(
            camera: _latchedCamera,
            originOffset: _latchedOriginOffset,
          ),
        ),
      ),
    );
  }
}
