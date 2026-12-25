import 'package:flutter/material.dart';

/// Visual activity state for [PixelBeeAvatar].
enum BeeAvatarState { working, waiting, stopped, killed }

/// Curated hues for member avatars so distinct workers remain immediately
/// recognizable without clashing against monochrome BaoCode surfaces.
const List<double> _memberPaletteHues = <double>[
  38, // honey amber
  198, // sky cyan
  152, // mint emerald
  268, // lavender violet
  16, // coral orange
  332, // rose berry
  174, // sea teal
  224, // cobalt blue
  88, // meadow olive
  294, // orchid
];

/// Deterministic FNV-1a 32-bit hash for member names.
int _hashMemberName(String name) {
  var hash = 0x811c9dc5;
  final normalized = name.trim().toLowerCase();
  for (var i = 0; i < normalized.length; i++) {
    hash ^= normalized.codeUnitAt(i);
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash;
}

/// Whether [name] refers to the orchestration coordinator.
bool isCoordinatorMemberName(String name) {
  final n = name.trim().toLowerCase();
  return n == 'coordinator' || n == '指挥官' || n == 'leader' || n == '主控';
}

/// Deterministic accent color for a member across the avatar, board feed, and
/// communication graph.
Color orchestratorMemberColor(
  String name, {
  bool? isCoordinator,
  Brightness brightness = Brightness.dark,
  BeeAvatarState state = BeeAvatarState.working,
}) {
  final coord = isCoordinator ?? isCoordinatorMemberName(name);
  final dark = brightness == Brightness.dark;
  if (state == BeeAvatarState.killed) {
    return dark ? const Color(0xFF7A7E86) : const Color(0xFF8C9099);
  }
  final double hue;
  if (coord) {
    hue = 42;
  } else {
    final hash = _hashMemberName(name);
    hue = _memberPaletteHues[hash % _memberPaletteHues.length];
  }
  final (double sat, double light) = switch (state) {
    BeeAvatarState.working => dark ? (0.74, 0.62) : (0.72, 0.45),
    BeeAvatarState.waiting => dark ? (0.54, 0.56) : (0.52, 0.46),
    BeeAvatarState.stopped => dark ? (0.22, 0.52) : (0.20, 0.48),
    BeeAvatarState.killed => (0.0, 0.5),
  };
  return HSLColor.fromAHSL(1.0, hue, sat, light).toColor();
}

/// Crisp custom-painted pixel bee avatar (default 18×14 on a 9×7 logical grid).
///
/// Working bees flutter their wings gently; resting/stopped/killed bees run no
/// ticker so idle panels incur zero frame cost.
class PixelBeeAvatar extends StatefulWidget {
  const PixelBeeAvatar({
    super.key,
    required this.name,
    this.state = BeeAvatarState.waiting,
    this.isCoordinator,
    this.width = 18,
    this.height = 14,
    this.animate = true,
  });

  final String name;
  final BeeAvatarState state;
  final bool? isCoordinator;
  final double width;
  final double height;
  final bool animate;

  @override
  State<PixelBeeAvatar> createState() => _PixelBeeAvatarState();
}

class _PixelBeeAvatarState extends State<PixelBeeAvatar>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  bool _shouldAnimate(BuildContext context) {
    if (!widget.animate || widget.state != BeeAvatarState.working) {
      return false;
    }
    return !MediaQuery.disableAnimationsOf(context);
  }

  void _syncAnimation(BuildContext context) {
    final active = _shouldAnimate(context);
    if (active) {
      if (_controller == null) {
        _controller = AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 560),
        )..repeat();
      } else if (!_controller!.isAnimating) {
        _controller!.repeat();
      }
    } else {
      _controller?.stop(canceled: false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation(context);
  }

  @override
  void didUpdateWidget(covariant PixelBeeAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state ||
        oldWidget.animate != widget.animate) {
      _syncAnimation(context);
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final isCoord = widget.isCoordinator ?? isCoordinatorMemberName(widget.name);
    final bodyColor = orchestratorMemberColor(
      widget.name,
      isCoordinator: isCoord,
      brightness: brightness,
      state: widget.state,
    );
    final opacity = switch (widget.state) {
      BeeAvatarState.working => 1.0,
      BeeAvatarState.waiting => 0.90,
      BeeAvatarState.stopped => 0.62,
      BeeAvatarState.killed => 0.42,
    };

    Widget paintFor(double phase) {
      return SizedBox(
        width: widget.width,
        height: widget.height,
        child: CustomPaint(
          painter: _PixelBeePainter(
            bodyColor: bodyColor,
            brightness: brightness,
            state: widget.state,
            isCoordinator: isCoord,
            flapUp: widget.state == BeeAvatarState.working && phase >= 0.5,
            opacity: opacity,
          ),
        ),
      );
    }

    final controller = _controller;
    if (controller == null) {
      return paintFor(0);
    }
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) => paintFor(controller.value),
    );
  }
}

class _PixelBeePainter extends CustomPainter {
  const _PixelBeePainter({
    required this.bodyColor,
    required this.brightness,
    required this.state,
    required this.isCoordinator,
    required this.flapUp,
    required this.opacity,
  });

  final Color bodyColor;
  final Brightness brightness;
  final BeeAvatarState state;
  final bool isCoordinator;
  final bool flapUp;
  final double opacity;

  static const int _cols = 9;
  static const int _rows = 7;

  @override
  void paint(Canvas canvas, Size size) {
    final pxW = size.width / _cols;
    final pxH = size.height / _rows;
    final dark = brightness == Brightness.dark;

    void px(int x, int y, Color color) {
      final paint = Paint()
        ..color = color.withValues(alpha: color.a * opacity)
        ..isAntiAlias = false;
      canvas.drawRect(Rect.fromLTWH(x * pxW, y * pxH, pxW + 0.2, pxH + 0.2), paint);
    }

    final stripeColor = dark
        ? const Color(0xFF1D1F24)
        : const Color(0xFF282B33);
    final eyeColor = dark ? const Color(0xFF111318) : const Color(0xFF17191E);
    final wingColor = dark
        ? const Color(0xC8DCEBFF)
        : const Color(0xB89CC2E8);
    final crownColor = dark
        ? const Color(0xFFF6C84C)
        : const Color(0xFFD69E18);
    final highlightColor = Color.lerp(bodyColor, Colors.white, 0.25)!;

    // Wings (y = 0..1)
    if (flapUp) {
      px(1, 0, wingColor);
      px(2, 0, wingColor);
      px(3, 0, wingColor);
      px(4, 0, wingColor);
      px(2, 1, wingColor);
      px(3, 1, wingColor);
    } else {
      px(2, 0, wingColor);
      px(3, 0, wingColor);
      px(2, 1, wingColor);
      px(3, 1, wingColor);
      if (!isCoordinator) {
        px(4, 1, wingColor);
      }
    }

    // Coordinator gold crown above head (x = 5..7, y = 0..1)
    if (isCoordinator) {
      px(5, 0, crownColor);
      px(7, 0, crownColor);
      px(5, 1, crownColor);
      px(6, 1, crownColor);
      px(7, 1, crownColor);
    }

    // Body top row (y = 2)
    px(2, 2, highlightColor);
    px(3, 2, stripeColor);
    px(4, 2, highlightColor);
    px(5, 2, stripeColor);
    px(6, 2, highlightColor);

    // Body upper-middle row (y = 3)
    px(1, 3, bodyColor);
    px(2, 3, bodyColor);
    px(3, 3, stripeColor);
    px(4, 3, bodyColor);
    px(5, 3, stripeColor);
    px(6, 3, bodyColor);
    px(7, 3, eyeColor);

    // Body lower-middle row (y = 4) + stinger at x = 0
    px(0, 4, stripeColor);
    px(1, 4, bodyColor);
    px(2, 4, bodyColor);
    px(3, 4, stripeColor);
    px(4, 4, bodyColor);
    px(5, 4, stripeColor);
    px(6, 4, bodyColor);
    px(7, 4, bodyColor);

    // Body bottom row (y = 5)
    px(2, 5, bodyColor);
    px(3, 5, stripeColor);
    px(4, 5, bodyColor);
    px(5, 5, stripeColor);
    px(6, 5, bodyColor);

    // Subtle feet when resting (not flying)
    if (state != BeeAvatarState.working) {
      px(3, 6, stripeColor.withValues(alpha: 0.7));
      px(5, 6, stripeColor.withValues(alpha: 0.7));
    }
  }

  @override
  bool shouldRepaint(covariant _PixelBeePainter oldDelegate) {
    return oldDelegate.bodyColor != bodyColor ||
        oldDelegate.brightness != brightness ||
        oldDelegate.state != state ||
        oldDelegate.isCoordinator != isCoordinator ||
        oldDelegate.flapUp != flapUp ||
        oldDelegate.opacity != opacity;
  }
}
