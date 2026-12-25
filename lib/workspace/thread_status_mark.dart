import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../chat/widgets/pixel_loader.dart';
import '../theme/app_theme.dart' show AppColors;
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import 'workspace.dart';

/// Builds with [thread]'s status, again as it changes: a session not
/// opened has none to change; one that is may start, stop or ask while
/// shown.
class ThreadStatusBuilder extends StatelessWidget {
  const ThreadStatusBuilder(this.thread, this.builder, {super.key});

  final AgentThread thread;
  final Widget Function(BuildContext context, ThreadStatus status) builder;

  @override
  Widget build(BuildContext context) {
    if (!thread.isOpen) return builder(context, thread.shownStatus);
    return ListenableBuilder(
      listenable: thread.session,
      builder: (context, _) => builder(context, thread.shownStatus),
    );
  }
}

/// What an agent needs, as the sidebar shows it: a spinner while it runs,
/// an amber dot when it waits on a question, a blue dot when it finished
/// unseen; nothing when idle.
class ThreadStatusMark extends StatelessWidget {
  const ThreadStatusMark(this.status, {super.key});

  final ThreadStatus status;

  @override
  Widget build(BuildContext context) {
    final style = ThemeSurfaceStyle.current;
    return switch (status) {
      ThreadStatus.running => const PixelLoader.agent(),
      ThreadStatus.needsInput => _dot(
        themeColors['list.warningForeground'],
        glow: style?.statusWarnGlowColor,
      ),
      ThreadStatus.unread => _dot(AppColors.accent),
      ThreadStatus.idle => const SizedBox.shrink(),
    };
  }

  static Widget _dot(Color color, {Color? glow}) => SizedBox.square(
    dimension: 7,
    child: CustomPaint(painter: _StatusDotPainter(color, glow)),
  );
}

/// Pure GPU analytic status dot with an optional 4-stop radial halo fitted to
/// a 7px circle's `blurRadius: 6` Gaussian profile (max error ~1.1/255),
/// eliminating Skia's CPU `CreateCircleProfile` mask generation on repaints.
class _StatusDotPainter extends CustomPainter {
  const _StatusDotPainter(this.color, this.glow);

  final Color color;
  final Color? glow;

  static final _glowPaint = Paint();
  static final _dotPaint = Paint();
  static const _haloRadius = 13.5;
  static const _haloStops = [0.259, 0.52, 0.72, 1.0];

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    if (glow case final g? when g.a > 0) {
      final baseA = g.a;
      final shader = ui.Gradient.radial(center, _haloRadius, [
        g.withValues(alpha: baseA * 0.2345),
        g.withValues(alpha: baseA * 0.0885),
        g.withValues(alpha: baseA * 0.0265),
        g.withValues(alpha: 0),
      ], _haloStops);
      try {
        _glowPaint.shader = shader;
        canvas.drawCircle(center, _haloRadius, _glowPaint);
      } finally {
        _glowPaint.shader = null;
        shader.dispose();
      }
    }
    _dotPaint.color = color;
    canvas.drawCircle(center, size.shortestSide * 0.5, _dotPaint);
  }

  @override
  bool shouldRepaint(_StatusDotPainter old) =>
      old.color != color || old.glow != glow;
}
