part of '../theme_optical_widgets.dart';

// ---------------------------------------------------------------------------
// GPU-analytic 8-stop OpticalRunningBorder (single sweep shader + cached rim)
// ---------------------------------------------------------------------------

final class _RRectAngleLut {
  static const _slots = 256, _twoPi = math.pi * 2.0, _invTwoPi = 1.0 / _twoPi;

  _RRectAngleLut(this.sz, this.br, this.rrect)
    : halfW = sz.width * 0.5,
      halfH = sz.height * 0.5,
      sy = sz.height / sz.width {
    final l = rrect.left, t = rrect.top, r = rrect.right, b = rrect.bottom;
    if (r <= l || b <= t) {
      total = 0.0;
      return;
    }
    final w = r - l, h = b - t;
    final mr = math.min(w, h) * 0.5;
    final rtl = rrect.tlRadiusX.clamp(0.0, mr);
    final rtr = rrect.trRadiusX.clamp(0.0, mr);
    final rbr = rrect.brRadiusX.clamp(0.0, mr);
    final rbl = rrect.blRadiusX.clamp(0.0, mr);
    const q = math.pi * 0.5;
    final s1 = math.max(0.0, h - rbl - rtl), s2 = s1 + q * rtl;
    final s3 = s2 + math.max(0.0, w - rtl - rtr), s4 = s3 + q * rtr;
    final s5 = s4 + math.max(0.0, h - rtr - rbr), s6 = s5 + q * rbr;
    final s7 = s6 + math.max(0.0, w - rbr - rbl);
    total = s7 + q * rbl;
    final ay = sz.width / sz.height;
    var prev = 0.0;
    for (var i = 0; i <= _slots; i++) {
      final s = total * (i / _slots);
      final (x, y) = s <= s1
          ? (l, b - rbl - s)
          : s <= s2
          ? _arc(l + rtl, t + rtl, rtl, math.pi + (s - s1) / rtl)
          : s <= s3
          ? (l + rtl + (s - s2), t)
          : s <= s4
          ? _arc(r - rtr, t + rtr, rtr, math.pi * 1.5 + (s - s3) / rtr)
          : s <= s5
          ? (r, t + rtr + (s - s4))
          : s <= s6
          ? _arc(r - rbr, b - rbr, rbr, (s - s5) / rbr)
          : s <= s7
          ? (r - rbr - (s - s6), b)
          : _arc(l + rbl, b - rbl, rbl, math.pi * 0.5 + (s - s7) / rbl);
      var a = math.atan2((y - halfH) * ay, x - halfW);
      if (i > 0) {
        while (a < prev) {
          a += _twoPi;
        }
      }
      rad[i] = prev = a;
      norm[i] = a * _invTwoPi;
    }
    for (var i = 1; i <= 128; i++) {
      norm[_slots + i] = norm[i] + 1.0;
    }
  }

  static (double, double) _arc(double cx, double cy, double r, double a) =>
      (cx + r * math.cos(a), cy + r * math.sin(a));

  final Size sz;
  final BorderRadius br;
  final RRect rrect;
  final double halfW, halfH, sy;
  late final double total;
  final Float64List rad = Float64List(_slots + 1);
  final Float64List norm = Float64List(_slots + 129);
}

class OpticalRunningBorder extends StatefulWidget {
  const OpticalRunningBorder({
    super.key,
    required this.running,
    required this.focused,
    required this.borderRadius,
    required this.child,
    this.sweepPeriod = period,
    this.alwaysActive = false,
    this.accentColor,
    this.drawBaseRim = true,
  });
  final bool running, focused;
  final BorderRadius borderRadius;
  final Widget child;
  final Duration sweepPeriod;

  /// When `true`, renders the perimeter sweep across every workbench theme
  /// (using [ThemeSurfaceStyle.runningBeamColors] on Obsidian Indigo and
  /// deriving a matching 8-stop luminous beam from [accentColor] otherwise).
  /// Defaults to `false` so non-optical themes keep the zero-overhead
  /// `ThemeSurfaceStyle.current == null` short-circuit.
  final bool alwaysActive;

  /// Accent color used to derive the 8-stop sweep beam when [alwaysActive] is
  /// `true` on non-optical themes.
  final Color? accentColor;

  /// Whether to paint the 1px base rim beneath the sweeping beam. Set to
  /// `false` when [child] already paints its own perimeter border.
  final bool drawBaseRim;

  static const period = Duration(milliseconds: 3800);

  @override
  State<OpticalRunningBorder> createState() => _OpticalRunningBorderState();
}

class _OpticalRunningBorderState extends State<OpticalRunningBorder> {
  late StepLoop _loop = StepLoop(widget.sweepPeriod);
  bool _still = false;
  _RunningBorderPainter? _painter;

  bool get _enabledForTheme =>
      widget.alwaysActive || ThemeSurfaceStyle.current != null;

  void _clearPainter() {
    _painter?.disposeShaders();
    _painter = null;
  }

  void _sync() {
    _still = MediaQuery.disableAnimationsOf(context);
    if (widget.running && !_still && _enabledForTheme) {
      _loop.isGoing ? _loop.keepTo(context) : _loop.start(context);
    } else if (_loop.isGoing) {
      _loop.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(OpticalRunningBorder old) {
    super.didUpdateWidget(old);
    if (old.sweepPeriod != widget.sweepPeriod) {
      _clearPainter();
      _loop.dispose();
      _loop = StepLoop(widget.sweepPeriod);
      _sync();
    } else if (old.running != widget.running ||
        old.alwaysActive != widget.alwaysActive) {
      _sync();
    }
  }

  @override
  void dispose() {
    _clearPainter();
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ThemeSurfaceStyle.current;
    _sync();
    final enabled = s != null || widget.alwaysActive;
    final active = enabled && (widget.running || widget.focused);
    final animated = enabled && widget.running && !_still;
    _RunningBorderPainter? p;
    if (!active) {
      _clearPainter();
    } else {
      final dpr = _contextDpr(context);
      final isDark = s != null
          ? true
          : Theme.of(context).brightness == Brightness.dark;
      final accent = s == null ? widget.accentColor : null;
      p = _painter;
      if (p == null ||
          !identical(p.style, s) ||
          !identical(p.loop, _loop) ||
          p.running != widget.running ||
          p.focused != widget.focused ||
          p.still != _still ||
          p.br != widget.borderRadius ||
          p.dpr != dpr ||
          p.accentColor != accent ||
          p.isDark != isDark ||
          p.drawBaseRim != widget.drawBaseRim) {
        _clearPainter();
        p = _painter = _RunningBorderPainter(
          s,
          _loop,
          widget.running,
          widget.focused,
          _still,
          widget.borderRadius,
          dpr,
          accentColor: accent,
          isDark: isDark,
          drawBaseRim: widget.drawBaseRim,
        );
      }
    }
    final outset = animated ? _runningOutset(s) : EdgeInsets.zero;
    return OpticalRepaintBoundary(
      enabled: animated,
      paintOutset: outset,
      child: CustomPaint(
        foregroundPainter: p,
        child: OpticalRepaintBoundary(
          enabled: animated,
          paintOutset: outset,
          child: widget.child,
        ),
      ),
    );
  }

  static EdgeInsets _runningOutset(ThemeSurfaceStyle? s) {
    const halo = 14.0;
    final sw = s?.composerRunningShadows;
    if (sw == null || sw.isEmpty) return const EdgeInsets.all(halo);
    final spec = _ShadowSpec.of(sw);
    return EdgeInsets.fromLTRB(
      math.max(spec.padL.ceilToDouble() + 2, halo),
      math.max(spec.padT.ceilToDouble() + 2, halo),
      math.max(spec.padR.ceilToDouble() + 2, halo),
      math.max(spec.padB.ceilToDouble() + 2, halo),
    );
  }
}

class _RunningBorderPainter extends CustomPainter {
  _RunningBorderPainter(
    this.style,
    this.loop,
    this.running,
    this.focused,
    this.still,
    this.br,
    this.dpr, {
    this.accentColor,
    this.isDark = true,
    this.drawBaseRim = true,
  }) : _beamColors = _resolveBeamColors(style, accentColor, isDark),
       super(repaint: running && !still ? loop : null);

  final ThemeSurfaceStyle? style;
  final StepLoop loop;
  final bool running, focused, still, isDark, drawBaseRim;
  final BorderRadius br;
  final double dpr;
  final Color? accentColor;
  final List<Color> _beamColors;

  static List<Color> _resolveBeamColors(
    ThemeSurfaceStyle? style,
    Color? accentColor,
    bool isDark,
  ) {
    if (style != null) return style.runningBeamColors;
    final base = (accentColor != null && accentColor.a > 0)
        ? accentColor.withValues(alpha: 1.0)
        : (isDark ? const Color(0xFF808FFF) : const Color(0xFF2563EB));
    if (isDark) {
      final mid = _mix(base, const Color(0xFFFFFFFF), 0.42);
      final core = _mix(base, const Color(0xFFFFFFFF), 0.82);
      return [
        _a(base, 0.00),
        _a(base, 0.14),
        _a(base, 0.40),
        _a(mid, 0.76),
        _a(core, 0.92),
        _a(mid, 0.62),
        _a(base, 0.18),
        _a(base, 0.00),
      ];
    }
    final mid = _mix(base, const Color(0xFFFFFFFF), 0.16);
    final core = _mix(base, const Color(0xFFFFFFFF), 0.36);
    return [
      _a(base, 0.00),
      _a(base, 0.16),
      _a(base, 0.46),
      _a(mid, 0.82),
      _a(core, 0.96),
      _a(mid, 0.68),
      _a(base, 0.22),
      _a(base, 0.00),
    ];
  }

  static final _lutCache = <(Size, BorderRadius), _RRectAngleLut>{};
  static void clearStaticCaches() => _lutCache.clear();

  static _RRectAngleLut _cachedLut(Size size, BorderRadius br) =>
      _lutCache[(size, br)] ??= (() {
        if (_lutCache.length >= 16) _lutCache.clear();
        return _RRectAngleLut(
          size,
          br,
          br.toRRect(Offset.zero & size).deflate(0.6),
        );
      })();

  static const _beamOffsets = [
    0.0,
    19.2,
    43.2,
    69.12,
    82.56,
    90.24,
    94.56,
    96.0,
  ];
  static final _baseP = Paint()..style = PaintingStyle.stroke;
  static final _haloPaints = <Paint>[
    Paint()
      ..color = const Color(0x0EFFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 11.2,
    Paint()
      ..color = const Color(0x21FFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5.0,
  ];
  static final _beamP = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.3;

  final _stops8 = Float32List(8);
  final _mat = Float64List(16)
    ..[10] = 1
    ..[15] = 1;
  _RRectAngleLut? _lut;
  ui.Shader? _baseSh;
  (double, int, int)? _baseKey;
  Path? _basePath;
  RRect? _basePathRr;

  void disposeShaders() {
    _disposeShader(_baseSh);
    _baseSh = null;
    _baseKey = null;
    _basePath = null;
    _basePathRr = null;
  }

  void _drawBaseRim(
    Canvas canvas,
    RRect rr,
    double h,
    Color top,
    Color bot,
    double sw,
  ) {
    final key = (h, top.toARGB32(), bot.toARGB32());
    if (_baseSh == null || _baseKey != key) {
      _disposeShader(_baseSh);
      _baseKey = key;
      _baseSh = _vSh(h, [top, bot]);
    }
    _baseP
      ..strokeWidth = sw
      ..shader = _baseSh;
    try {
      if (_isUniformCircularRRect(rr)) {
        canvas.drawRRect(rr, _baseP);
      } else {
        if (_basePath == null || _basePathRr != rr) {
          _basePathRr = rr;
          _basePath = _buildOpticalRRectPath(rr);
        }
        canvas.drawPath(_basePath!, _baseP);
      }
    } finally {
      _baseP.shader = null;
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || !size.width.isFinite || !size.height.isFinite) return;

    final s = style;
    if (running && !still) {
      if (size.width <= 1.2 || size.height <= 1.2) return;
      var lut = _lut;
      if (lut == null ||
          lut.sz != size ||
          (!identical(lut.br, br) && lut.br != br)) {
        lut = _lut = _cachedLut(size, br);
        _mat[12] = lut.halfW;
        _mat[13] = lut.halfH;
      }
      if (drawBaseRim) {
        if (s != null) {
          _drawBaseRim(
            canvas,
            lut.rrect,
            size.height,
            s.composerRimTop,
            s.composerRimBottom,
            1,
          );
        } else {
          final base = (accentColor != null && accentColor!.a > 0)
              ? accentColor!.withValues(alpha: 1.0)
              : (isDark ? const Color(0xFF808FFF) : const Color(0xFF2563EB));
          _drawBaseRim(
            canvas,
            lut.rrect,
            size.height,
            _a(base, isDark ? 0.24 : 0.28),
            _a(base, isDark ? 0.10 : 0.14),
            1,
          );
        }
      }
      if (lut.total <= 0) return;

      final u = loop.value - 0.375;
      var frac = u - u.floor();
      if (frac < 0.0 || frac >= 1.0) frac = 0.0;
      final base = frac * 256.0;
      final bi = base.toInt().clamp(0, 255), bf = base - bi;
      final rad = lut.rad, norm = lut.norm;
      final tailA = rad[bi] + (rad[bi + 1] - rad[bi]) * bf;
      final tailN = norm[bi] + (norm[bi + 1] - norm[bi]) * bf;
      double sample(double o) {
        final pos = base + o, si = pos.toInt().clamp(0, norm.length - 2);
        return norm[si] + (norm[si + 1] - norm[si]) * (pos - si) - tailN;
      }

      final cols = _beamColors;
      final List<double> stops;
      if (cols.length == 8) {
        var prev = 0.0;
        _stops8[0] = 0.0;
        for (var i = 1; i < 8; i++) {
          prev = _stops8[i] = sample(_beamOffsets[i]).clamp(prev, 1.0);
        }
        stops = _stops8;
      } else {
        final end = sample(96.0).clamp(0.0, 1.0);
        final last = math.max(1, cols.length - 1);
        stops = [for (var i = 0; i < cols.length; i++) end * (i / last)];
      }

      final cosA = math.cos(tailA), sinA = math.sin(tailA), sy = lut.sy;
      _mat
        ..[0] = cosA
        ..[1] = sinA * sy
        ..[4] = -sinA
        ..[5] = cosA * sy;

      // Single 8-stop GPU-analytic sweep shader shared by halo strokes & beam.
      final sh = ui.Gradient.sweep(
        Offset.zero,
        cols,
        stops,
        TileMode.clamp,
        0,
        math.pi * 2.0,
        _mat,
      );
      try {
        for (final p in _haloPaints) {
          p.shader = sh;
          canvas.drawRRect(lut.rrect, p);
          p.shader = null;
        }
        _beamP
          ..strokeWidth = s != null ? 1.3 : 1.5
          ..shader = sh;
        canvas.drawRRect(lut.rrect, _beamP);
      } finally {
        for (final p in _haloPaints) {
          p.shader = null;
        }
        _beamP.shader = null;
        _disposeShader(sh);
      }
      return;
    }

    if (running || focused) {
      if (s != null) {
        final rimStroke = s.rimStrokeWidthFor(dpr);
        final sw = running ? math.max(rimStroke, 1.0) : rimStroke;
        if (size.width <= sw || size.height <= sw) return;
        final rr = br.toRRect(Offset.zero & size).deflate(sw * 0.5);
        final top = running
            ? _a(s.focusedRingTopColor, 0.42)
            : s.focusedRingTopColor;
        final bot = running
            ? _a(s.focusedRingBottomColor, 0.18)
            : s.focusedRingBottomColor;
        _drawBaseRim(canvas, rr, size.height, top, bot, sw);
      } else {
        const sw = 1.2;
        if (size.width <= sw || size.height <= sw) return;
        final rr = br.toRRect(Offset.zero & size).deflate(sw * 0.5);
        final base = (accentColor != null && accentColor!.a > 0)
            ? accentColor!.withValues(alpha: 1.0)
            : (isDark ? const Color(0xFF808FFF) : const Color(0xFF2563EB));
        _drawBaseRim(
          canvas,
          rr,
          size.height,
          _a(base, isDark ? 0.56 : 0.65),
          _a(base, isDark ? 0.24 : 0.30),
          sw,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_RunningBorderPainter o) =>
      o.style != style ||
      !identical(o.loop, loop) ||
      o.running != running ||
      o.focused != focused ||
      o.still != still ||
      o.br != br ||
      o.dpr != dpr ||
      o.accentColor != accentColor ||
      o.isDark != isDark ||
      o.drawBaseRim != drawBaseRim;
}
