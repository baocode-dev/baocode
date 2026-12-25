import 'package:flutter/material.dart';

import 'orchestrator_canvas.dart' show OrchestratorDotGridBackdrop;
import 'orchestrator_card_primitives.dart';

/// Shared light-weight motion constants for entering and exiting BaoCode's
/// Orchestrator Mode (top topology dock, full-bleed dot-grid, header controls,
/// Design Studio overlay, and empty-chat composer glide).
abstract final class OrchestratorMotion {
  static const Duration enterDuration = Duration(milliseconds: 220);
  static const Duration exitDuration = Duration(milliseconds: 180);
  static const Duration headerEnterDuration = Duration(milliseconds: 200);
  static const Duration headerExitDuration = Duration(milliseconds: 160);
  static const Duration swapDuration = Duration(milliseconds: 150);

  static const Curve enterCurve = Curves.easeOutCubic;
  static const Curve exitCurve = Curves.easeInOutCubic;
}

/// Seamless full-bleed dot-grid backdrop that softly breathes in when entering
/// Orchestrator Mode (or Design Studio) and softly breathes out on exit,
/// latching the last camera and origin offset during fade-out so the dots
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

/// Light, smooth height + opacity + micro-settle transition for the Top
/// Topology Dock.
///
/// Keeps a single invariant wrapper structure from `t = 0` through `t = 1` so
/// desktop accessibility trees never observe reparented semantics nodes, keeps
/// the canvas laid out at full target height (zero camera refit / node jump),
/// latches the last rendered dock child on exit (zero blank flash), paints a
/// crisp moving bottom hairline mid-transition, and reports live animated
/// height so floating side-panel rails glide in lockstep.
class OrchestratorDockReveal extends StatefulWidget {
  const OrchestratorDockReveal({
    super.key,
    required this.visible,
    required this.targetHeight,
    required this.child,
    this.resetKey,
    this.onAnimatedHeightChanged,
  });

  final bool visible;
  final double targetHeight;
  final Widget? child;

  /// When changed (e.g. switching sidebar conversations), snaps immediately to
  /// [visible] without replaying an enter/exit animation.
  final Object? resetKey;

  /// Called with the live visible height (`heightFactor * targetHeight`) on
  /// animation ticks and settled target changes.
  final ValueChanged<double>? onAnimatedHeightChanged;

  @override
  State<OrchestratorDockReveal> createState() => _OrchestratorDockRevealState();
}

class _OrchestratorDockRevealState extends State<OrchestratorDockReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: OrchestratorMotion.enterDuration,
    reverseDuration: OrchestratorMotion.exitDuration,
    value: widget.visible ? 1.0 : 0.0,
  );

  Widget? _latchedChild;
  double _latchedTargetHeight = 0.0;
  double _lastReportedHeight = -1.0;

  @override
  void initState() {
    super.initState();
    if (widget.visible) {
      _latchedChild = widget.child;
      _latchedTargetHeight = widget.targetHeight;
    }
    _controller.addListener(_onTick);
    _controller.addStatusListener(_onStatus);
    _reportHeight(force: true);
  }

  double _heightFactor() {
    final t = _controller.value;
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    final reversing = _controller.status == AnimationStatus.reverse;
    return (reversing
            ? OrchestratorMotion.exitCurve
            : OrchestratorMotion.enterCurve)
        .transform(t);
  }

  void _reportHeight({bool force = false}) {
    final cb = widget.onAnimatedHeightChanged;
    if (cb == null) return;
    final h = _heightFactor() * _latchedTargetHeight;
    if (!force && (h - _lastReportedHeight).abs() < 0.25) return;
    _lastReportedHeight = h;
    cb(h);
  }

  void _onTick() {
    _reportHeight();
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.visible) {
      _latchedChild = null;
      _latchedTargetHeight = 0.0;
      _reportHeight(force: true);
      if (mounted) setState(() {});
    } else if (status == AnimationStatus.completed && widget.visible) {
      _reportHeight(force: true);
      if (mounted) setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant OrchestratorDockReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.resetKey != oldWidget.resetKey) {
      _controller.value = widget.visible ? 1.0 : 0.0;
      _latchedChild = widget.visible ? widget.child : null;
      _latchedTargetHeight = widget.visible ? widget.targetHeight : 0.0;
      _reportHeight(force: true);
      return;
    }
    if (widget.visible) {
      _latchedChild = widget.child;
      _latchedTargetHeight = widget.targetHeight;
    }
    if (widget.visible != oldWidget.visible) {
      final reduced = MediaQuery.disableAnimationsOf(context);
      if (reduced) {
        _controller.value = widget.visible ? 1.0 : 0.0;
        if (!widget.visible) {
          _latchedChild = null;
          _latchedTargetHeight = 0.0;
        }
        _reportHeight(force: true);
      } else if (widget.visible) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    } else if (widget.visible &&
        (widget.targetHeight - oldWidget.targetHeight).abs() >= 0.25) {
      _reportHeight(force: true);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onTick);
    _controller.removeStatusListener(_onStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = _latchedChild;
    if (child == null || (!widget.visible && _controller.isDismissed)) {
      return const SizedBox.shrink();
    }

    final p = OrchestratorPalette.of(context);
    return AnimatedBuilder(
      animation: _controller,
      child: child,
      builder: (context, cached) {
        final t = _controller.value;
        final settledOpen = widget.visible && _controller.isCompleted;
        final reversing = _controller.status == AnimationStatus.reverse;
        final heightT = settledOpen
            ? 1.0
            : (reversing
                      ? OrchestratorMotion.exitCurve
                      : OrchestratorMotion.enterCurve)
                  .transform(t);
        final fadeT = settledOpen
            ? 1.0
            : (reversing
                      ? const Interval(0.18, 1.0, curve: Curves.easeOut)
                      : const Interval(0.06, 1.0, curve: Curves.easeOut))
                  .transform(t);
        final slideY = settledOpen
            ? 0.0
            : (reversing ? -8.0 : -10.0) * (1.0 - heightT);
        final scale = settledOpen ? 1.0 : 0.988 + 0.012 * heightT;

        return IgnorePointer(
          ignoring: !widget.visible,
          child: TickerMode(
            enabled: widget.visible,
            child: ClipRect(
              clipBehavior: settledOpen ? Clip.none : Clip.hardEdge,
              child: Stack(
                children: [
                  Align(
                    alignment: Alignment.center,
                    heightFactor: heightT.clamp(0.0, 1.0),
                    child: Opacity(
                      opacity: fadeT.clamp(0.0, 1.0),
                      alwaysIncludeSemantics: true,
                      child: Transform.translate(
                        offset: Offset(0, slideY),
                        child: Transform.scale(
                          scale: scale,
                          alignment: Alignment.center,
                          child: cached,
                        ),
                      ),
                    ),
                  ),
                  if (!settledOpen)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: IgnorePointer(
                        child: Opacity(
                          opacity: fadeT.clamp(0.0, 1.0),
                          alwaysIncludeSemantics: true,
                          child: Divider(
                            height: 1,
                            thickness: 1,
                            color: p.border,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Smooth cross-dissolve + gentle depth-settle stage between the primary
/// conversation and the isolated Design Studio overlay.
///
/// Keeps a single invariant tree structure around [conversation] across
/// normal, transitioning, and settled Design Studio states so desktop
/// accessibility updates stay valid while preserving scroll state via
/// [Offstage] + [ExcludeFocus] + [ExcludeSemantics] + paused [TickerMode].
class OrchestratorDesignStage extends StatefulWidget {
  const OrchestratorDesignStage({
    super.key,
    required this.active,
    required this.conversation,
    required this.overlay,
    this.resetKey,
  });

  final bool active;
  final Widget conversation;
  final Widget? overlay;
  final Object? resetKey;

  @override
  State<OrchestratorDesignStage> createState() =>
      _OrchestratorDesignStageState();
}

class _OrchestratorDesignStageState extends State<OrchestratorDesignStage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: OrchestratorMotion.enterDuration,
    reverseDuration: OrchestratorMotion.exitDuration,
    value: widget.active ? 1.0 : 0.0,
  );

  Widget? _latchedOverlay;

  @override
  void initState() {
    super.initState();
    if (widget.active) {
      _latchedOverlay = widget.overlay;
    }
    _controller.addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.active) {
      _latchedOverlay = null;
      if (mounted) setState(() {});
    } else if (status == AnimationStatus.completed && widget.active) {
      if (mounted) setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant OrchestratorDesignStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.resetKey != oldWidget.resetKey) {
      _controller.value = widget.active ? 1.0 : 0.0;
      _latchedOverlay = widget.active ? widget.overlay : null;
      return;
    }
    if (widget.active) {
      _latchedOverlay = widget.overlay;
    }
    if (widget.active != oldWidget.active) {
      final reduced = MediaQuery.disableAnimationsOf(context);
      if (reduced) {
        _controller.value = widget.active ? 1.0 : 0.0;
        if (!widget.active) _latchedOverlay = null;
      } else if (widget.active) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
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
    return AnimatedBuilder(
      animation: _controller,
      child: widget.conversation,
      builder: (context, cachedConversation) {
        final t = _controller.value;
        final overlay = _latchedOverlay;
        final settledBase =
            !widget.active && (_controller.isDismissed || overlay == null);
        final settledOverlay =
            widget.active && _controller.isCompleted && overlay != null;
        final reversing = _controller.status == AnimationStatus.reverse;
        final eased = settledBase
            ? 0.0
            : settledOverlay
            ? 1.0
            : (reversing
                      ? OrchestratorMotion.exitCurve
                      : OrchestratorMotion.enterCurve)
                  .transform(t);
        final baseOpacity = settledBase
            ? 1.0
            : settledOverlay
            ? 0.0
            : const Interval(
                0.30,
                1.0,
                curve: Curves.easeOut,
              ).transform((1.0 - eased).clamp(0.0, 1.0));
        final baseSlideY = settledBase ? 0.0 : 6.0 * eased;
        final overlayOpacity = settledOverlay
            ? 1.0
            : const Interval(
                0.12,
                1.0,
                curve: Curves.easeOut,
              ).transform(eased);
        final overlaySlideY = settledOverlay ? 0.0 : 8.0 * (1.0 - eased);
        final overlayScale = settledOverlay ? 1.0 : 0.988 + 0.012 * eased;

        return Stack(
          fit: StackFit.expand,
          children: [
            if (!settledOverlay)
              KeyedSubtree(
                key: const ValueKey('orchestrator-stage-base'),
                child: IgnorePointer(
                  ignoring: widget.active,
                  child: ExcludeFocus(
                    excluding: widget.active,
                    child: Opacity(
                      opacity: baseOpacity.clamp(0.0, 1.0),
                      alwaysIncludeSemantics: true,
                      child: Transform.translate(
                        offset: Offset(0, baseSlideY),
                        child: cachedConversation,
                      ),
                    ),
                  ),
                ),
              ),
            if (overlay != null && !settledBase)
              KeyedSubtree(
                key: const ValueKey('orchestrator-stage-overlay'),
                child: IgnorePointer(
                  ignoring: !widget.active,
                  child: ExcludeFocus(
                    excluding: !widget.active,
                    child: TickerMode(
                      enabled: widget.active,
                      child: Opacity(
                        opacity: overlayOpacity.clamp(0.0, 1.0),
                        alwaysIncludeSemantics: true,
                        child: Transform.translate(
                          offset: Offset(0, overlaySlideY),
                          child: Transform.scale(
                            scale: overlayScale,
                            alignment: Alignment.center,
                            child: overlay,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Horizontal width + opacity + subtle slide reveal for orchestrator header
/// elements (mode capsule on the left, text action buttons on the right).
class OrchestratorHeaderSlotReveal extends StatefulWidget {
  const OrchestratorHeaderSlotReveal({
    super.key,
    required this.visible,
    required this.child,
    this.axisAlignment = -1.0,
    this.slideOffset = -6.0,
    this.resetKey,
  });

  final bool visible;
  final Widget? child;
  final double axisAlignment;
  final double slideOffset;
  final Object? resetKey;

  @override
  State<OrchestratorHeaderSlotReveal> createState() =>
      _OrchestratorHeaderSlotRevealState();
}

class _OrchestratorHeaderSlotRevealState
    extends State<OrchestratorHeaderSlotReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: OrchestratorMotion.headerEnterDuration,
    reverseDuration: OrchestratorMotion.headerExitDuration,
    value: widget.visible ? 1.0 : 0.0,
  );

  Widget? _latchedChild;

  @override
  void initState() {
    super.initState();
    if (widget.visible) _latchedChild = widget.child;
    _controller.addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.visible) {
      _latchedChild = null;
      if (mounted) setState(() {});
    } else if (status == AnimationStatus.completed && widget.visible) {
      if (mounted) setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant OrchestratorHeaderSlotReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.resetKey != oldWidget.resetKey) {
      _controller.value = widget.visible ? 1.0 : 0.0;
      _latchedChild = widget.visible ? widget.child : null;
      return;
    }
    if (widget.visible) _latchedChild = widget.child;
    if (widget.visible != oldWidget.visible) {
      final reduced = MediaQuery.disableAnimationsOf(context);
      if (reduced) {
        _controller.value = widget.visible ? 1.0 : 0.0;
        if (!widget.visible) _latchedChild = null;
      } else if (widget.visible) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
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
    final child = _latchedChild;
    if (child == null || (!widget.visible && _controller.isDismissed)) {
      return const SizedBox.shrink();
    }
    return AnimatedBuilder(
      animation: _controller,
      child: child,
      builder: (context, cached) {
        final t = _controller.value;
        final settledOpen = widget.visible && _controller.isCompleted;
        final reversing = _controller.status == AnimationStatus.reverse;
        final sizeT = settledOpen
            ? 1.0
            : (reversing
                      ? OrchestratorMotion.exitCurve
                      : OrchestratorMotion.enterCurve)
                  .transform(t);
        final fadeT = settledOpen
            ? 1.0
            : (reversing
                      ? const Interval(0.15, 1.0, curve: Curves.easeOut)
                      : const Interval(0.08, 1.0, curve: Curves.easeOut))
                  .transform(t);
        final dx = settledOpen ? 0.0 : widget.slideOffset * (1.0 - sizeT);
        return IgnorePointer(
          ignoring: !widget.visible,
          child: ClipRect(
            clipBehavior: settledOpen ? Clip.none : Clip.hardEdge,
            child: Align(
              alignment: Alignment(widget.axisAlignment, 0),
              widthFactor: sizeT.clamp(0.0, 1.0),
              child: Opacity(
                opacity: fadeT.clamp(0.0, 1.0),
                alwaysIncludeSemantics: true,
                child: Transform.translate(
                  offset: Offset(dx, 0),
                  child: cached,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Smooth vertical flex layout that glides the centered empty-chat composer
/// down to the bottom edge when entering Orchestrator Mode and back up to the
/// center when exiting, while snapping immediately when messages are sent or
/// conversations switch.
class OrchestratorStartFlexLayout extends StatefulWidget {
  const OrchestratorStartFlexLayout({
    super.key,
    required this.starting,
    required this.animate,
    required this.top,
    required this.bottom,
    this.resetKey,
  });

  final bool starting;
  final bool animate;
  final Widget top;
  final Widget bottom;
  final Object? resetKey;

  @override
  State<OrchestratorStartFlexLayout> createState() =>
      _OrchestratorStartFlexLayoutState();
}

class _OrchestratorStartFlexLayoutState
    extends State<OrchestratorStartFlexLayout>
    with SingleTickerProviderStateMixin {
  static const int _baseFlex = 1000;

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: OrchestratorMotion.enterDuration,
    reverseDuration: OrchestratorMotion.enterDuration,
    value: widget.starting ? 1.0 : 0.0,
  );

  @override
  void didUpdateWidget(covariant OrchestratorStartFlexLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.resetKey != oldWidget.resetKey) {
      _controller.value = widget.starting ? 1.0 : 0.0;
      return;
    }
    if (widget.starting == oldWidget.starting) return;
    final reduced =
        !widget.animate || MediaQuery.disableAnimationsOf(context);
    if (reduced) {
      _controller.value = widget.starting ? 1.0 : 0.0;
    } else if (widget.starting) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = _controller.value;
        final eased = t <= 0.0
            ? 0.0
            : t >= 1.0
            ? 1.0
            : OrchestratorMotion.enterCurve.transform(t);
        final bottomFlex = (eased * _baseFlex).round();
        return Column(
          children: [
            Expanded(flex: _baseFlex, child: widget.top),
            widget.bottom,
            if (bottomFlex > 0)
              Flexible(flex: bottomFlex, child: const SizedBox.shrink()),
          ],
        );
      },
    );
  }
}

/// Soft vertical height + fade collapse used for the empty-chat welcome header
/// when entering or exiting Orchestrator Mode.
class OrchestratorSoftCollapse extends StatefulWidget {
  const OrchestratorSoftCollapse({
    super.key,
    required this.visible,
    required this.animate,
    required this.child,
    this.resetKey,
  });

  final bool visible;
  final bool animate;
  final Widget? child;
  final Object? resetKey;

  @override
  State<OrchestratorSoftCollapse> createState() =>
      _OrchestratorSoftCollapseState();
}

class _OrchestratorSoftCollapseState extends State<OrchestratorSoftCollapse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: OrchestratorMotion.headerEnterDuration,
    reverseDuration: OrchestratorMotion.headerExitDuration,
    value: widget.visible ? 1.0 : 0.0,
  );

  Widget? _latchedChild;

  @override
  void initState() {
    super.initState();
    if (widget.visible) _latchedChild = widget.child;
    _controller.addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.visible) {
      _latchedChild = null;
      if (mounted) setState(() {});
    } else if (status == AnimationStatus.completed && widget.visible) {
      if (mounted) setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant OrchestratorSoftCollapse oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.resetKey != oldWidget.resetKey) {
      _controller.value = widget.visible ? 1.0 : 0.0;
      _latchedChild = widget.visible ? widget.child : null;
      return;
    }
    if (widget.visible) _latchedChild = widget.child;
    if (widget.visible != oldWidget.visible) {
      final reduced =
          !widget.animate || MediaQuery.disableAnimationsOf(context);
      if (reduced) {
        _controller.value = widget.visible ? 1.0 : 0.0;
        if (!widget.visible) _latchedChild = null;
      } else if (widget.visible) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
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
    final child = _latchedChild;
    if (child == null || (!widget.visible && _controller.isDismissed)) {
      return const SizedBox.shrink();
    }
    return AnimatedBuilder(
      animation: _controller,
      child: child,
      builder: (context, cached) {
        final t = _controller.value;
        final settledOpen = widget.visible && _controller.isCompleted;
        final eased = settledOpen
            ? 1.0
            : OrchestratorMotion.enterCurve.transform(t);
        return IgnorePointer(
          ignoring: !widget.visible,
          child: ClipRect(
            clipBehavior: settledOpen ? Clip.none : Clip.hardEdge,
            child: Align(
              alignment: Alignment.bottomCenter,
              heightFactor: eased.clamp(0.0, 1.0),
              child: Opacity(
                opacity: eased.clamp(0.0, 1.0),
                alwaysIncludeSemantics: true,
                child: cached,
              ),
            ),
          ),
        );
      },
    );
  }
}
