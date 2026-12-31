part of '../theme_optical_widgets.dart';

const _kCurve = Cubic(0.25, 0.46, 0.45, 0.94);

Color _a(Color c, double a) => c.withValues(alpha: a);
Color _mix(Color a, Color b, double t) => Color.lerp(a, b, t)!;
BoxShadow _bs(Color c, double b, [double sp = 0, double dy = 0]) =>
    BoxShadow(color: c, blurRadius: b, spreadRadius: sp, offset: Offset(0, dy));
LinearGradient _vg(Color t, Color b) => LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [t, b],
);
LinearGradient _hg(Color l, Color r) => LinearGradient(colors: [l, r]);
ui.Shader _vSh(double h, List<Color> c, [List<double>? st]) =>
    ui.Gradient.linear(Offset.zero, Offset(0, h), c, st);
ui.Shader _fiveStopLineShader(Offset p1, Offset p2, Color flank, Color core) {
  final cl = _a(flank, 0);
  return ui.Gradient.linear(
    p1,
    p2,
    [cl, flank, core, flank, cl],
    const [0.0, 0.24, 0.50, 0.76, 1.0],
  );
}

ui.Shader _rSh(
  Offset c,
  double r,
  List<Color> cols,
  List<double> stops, [
  Float64List? m,
]) => ui.Gradient.radial(c, r, cols, stops, TileMode.clamp, m);

void _disposeShader(ui.Shader? sh) {
  if (sh == null) return;
  try {
    sh.dispose();
  } catch (_) {}
}

/// Defers GPU resource disposal ([ui.Image] / [ui.Shader]) until after the
/// active compositing frame finishes, coalescing multiple retirements into a
/// single post-frame flush and disposing immediately when the scheduler is idle.
final class _RetireQueue<T> {
  _RetireQueue(this._dispose);
  final void Function(T) _dispose;
  final List<T> _pending = <T>[];
  var _scheduled = false;

  int get pendingCount => _pending.length;

  void retire(T resource) {
    try {
      final sb = SchedulerBinding.instance;
      final phase = sb.schedulerPhase;
      if ((phase == SchedulerPhase.idle ||
              phase == SchedulerPhase.postFrameCallbacks) &&
          !sb.hasScheduledFrame) {
        _dispose(resource);
        return;
      }
      if (!_scheduled) {
        sb.addPostFrameCallback((_) => flush());
        _scheduled = true;
      }
      _pending.add(resource);
    } catch (_) {
      try {
        _dispose(resource);
      } catch (_) {}
    }
  }

  void flush() {
    _scheduled = false;
    if (_pending.isEmpty) return;
    final batch = _pending.toList(growable: false);
    _pending.clear();
    for (final item in batch) {
      try {
        _dispose(item);
      } catch (_) {}
    }
  }
}

void _withShader(Paint p, ui.Shader sh, void Function() draw) {
  p.shader = sh;
  try {
    draw();
  } finally {
    p.shader = null;
    _disposeShader(sh);
  }
}

final _ellipticMat = Float64List(16)
  ..[0] = 1.0
  ..[10] = 1.0
  ..[15] = 1.0;

/// Creates an axis-aligned elliptical radial gradient shader using a shader
/// localMatrix instead of `Canvas.scale`, keeping rounded-rect clips on the
/// hardware analytic path.
ui.Shader createEllipticRadialShader(
  Offset center,
  double rx,
  double ry,
  List<Color> colors,
  List<double> stops,
) {
  final safeRx = rx.isFinite && rx > 1e-4 ? rx : 1.0;
  final safeRy = ry.isFinite && ry > 1e-4 ? ry : 1.0;
  if ((safeRx - safeRy).abs() <= 1e-4) {
    return _rSh(center, safeRx, colors, stops);
  }
  _ellipticMat
    ..[5] = safeRy / safeRx
    ..[12] = center.dx
    ..[13] = center.dy;
  return _rSh(Offset.zero, safeRx, colors, stops, _ellipticMat);
}

double _step(double cur, double tgt, double d) =>
    tgt > cur ? math.min(tgt, cur + d) : math.max(tgt, cur - d);
double _ease(double raw, double tgt) =>
    (tgt > 0.5 ? Curves.easeOutCubic : Curves.easeInCubic).transform(raw);

// ---------------------------------------------------------------------------
// Shared on-demand animation, frame-coalescing & app lifecycle hub
// ---------------------------------------------------------------------------

abstract interface class _AnimClient {
  bool tick(Duration ts);
}

abstract interface class _HoverClient {
  void onWindowBackgrounded({required bool immediate});
}

final class _MotionHub with WidgetsBindingObserver {
  // On high-refresh-rate displays (>75Hz, e.g. 120Hz ProMotion macOS), pace
  // optical hover sweeps and 165ms rim fades to ~60Hz via Timer instead of
  // scheduling skipped vsync callbacks (which would trigger full-window Metal
  // redraws on macOS). First-frame response from idle stays 0ms, and 60Hz
  // displays / widget tests schedule frames directly so pumpAndSettle works
  // natively.
  static const _kHighRefreshPaceMicros = 15500;

  static final _instance = _MotionHub();
  static final _active = <_AnimClient>{};
  static final _hovering = <_HoverClient>{};
  static var _scheduled = false;
  static var _observing = false;
  static Timer? _paceTimer;
  static int? _lastDispatchMicros;
  static bool? _debugForceHighRefresh;

  static bool get _isHighRefresh {
    if (_debugForceHighRefresh case final forced?) return forced;
    try {
      for (final d in ui.PlatformDispatcher.instance.displays) {
        if (d.refreshRate > 75.0) return true;
      }
    } catch (_) {}
    return false;
  }

  static void _scheduleNextFrame() {
    if (_scheduled) return;
    _paceTimer?.cancel();
    _paceTimer = null;
    _scheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback(_frame);
  }

  static void _onPaceTimer() {
    _paceTimer = null;
    if (_active.isNotEmpty) _scheduleNextFrame();
  }

  static void add(_AnimClient c) {
    _active.add(c);
    if (_scheduled || _paceTimer != null) return;
    if (_isHighRefresh) {
      final prev = _lastDispatchMicros;
      if (prev != null) {
        final elapsed = clock.now().microsecondsSinceEpoch - prev;
        if (elapsed >= 0 && elapsed < _kHighRefreshPaceMicros) {
          _paceTimer = Timer(
            Duration(microseconds: _kHighRefreshPaceMicros - elapsed),
            _onPaceTimer,
          );
          return;
        }
      }
    }
    _scheduleNextFrame();
  }

  static void remove(_AnimClient c) {
    if (_active.remove(c) && _active.isEmpty) {
      _paceTimer?.cancel();
      _paceTimer = null;
    }
  }

  static void trackHover(_HoverClient c) {
    _hovering.add(c);
    syncObserver();
  }

  static void untrackHover(_HoverClient c) {
    if (_hovering.remove(c)) syncObserver();
  }

  static void syncObserver() {
    final need =
        _hovering.isNotEmpty ||
        _ShadowAtlas.hasCachedTextures ||
        _GlowAtlas.hasCachedTextures;
    if (need == _observing) return;
    try {
      final wb = WidgetsBinding.instance;
      need ? wb.addObserver(_instance) : wb.removeObserver(_instance);
      _observing = need;
    } catch (_) {}
  }

  static void _frame(Duration ts) {
    _scheduled = false;
    _lastDispatchMicros = clock.now().microsecondsSinceEpoch;
    try {
      for (final c in _active.toList(growable: false)) {
        if (_active.contains(c) && !c.tick(ts)) _active.remove(c);
      }
    } finally {
      if (_active.isNotEmpty && !_scheduled) {
        if (_isHighRefresh) {
          _paceTimer ??= Timer(
            const Duration(microseconds: _kHighRefreshPaceMicros),
            _onPaceTimer,
          );
        } else {
          _scheduleNextFrame();
        }
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    final hidden = state != AppLifecycleState.inactive;
    for (final c in _hovering.toList(growable: false)) {
      c.onWindowBackgrounded(immediate: hidden);
    }
    if (hidden) {
      _ShadowAtlas.trimTransient();
      _GlowAtlas.clear();
    }
  }

  @override
  void didHaveMemoryPressure() {
    _ShadowAtlas.clear();
    _GlowAtlas.clear();
    _Cache.clear();
    _RunningBorderPainter.clearStaticCaches();
  }
}

@visibleForTesting
set debugOpticalHighRefreshOverride(bool? value) {
  _MotionHub._debugForceHighRefresh = value;
  _MotionHub._lastDispatchMicros = null;
}

final class _Cache {
  static final _frostedDecs = <(int, int), BoxDecoration>{};
  static final _blurFilters = <double, ui.ImageFilter>{};

  static BoxDecoration frostedDecoration(Color top, Color bot) {
    final key = (top.toARGB32(), bot.toARGB32());
    return _frostedDecs[key] ??= (() {
      if (_frostedDecs.length >= 32) _frostedDecs.clear();
      return BoxDecoration(gradient: _vg(top, bot));
    })();
  }

  static ui.ImageFilter blurFilter(double sigma) =>
      _blurFilters[sigma] ??= ui.ImageFilter.blur(
        sigmaX: sigma,
        sigmaY: sigma,
        tileMode: ui.TileMode.clamp,
      );

  static void clear() {
    _frostedDecs.clear();
    _blurFilters.clear();
  }
}

bool _sameShadows(List<BoxShadow>? a, List<BoxShadow>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Widget _fallback(
  Widget child, {
  Key? key,
  double? w,
  double? h,
  BoxConstraints? cs,
  EdgeInsetsGeometry? pad,
  EdgeInsetsGeometry? mar,
  AlignmentGeometry? align,
  Decoration? dec,
  Clip clip = Clip.none,
  bool mat = false,
}) {
  final bare =
      (key ?? dec ?? w ?? h ?? cs ?? pad ?? mar ?? align) == null &&
      clip == Clip.none;
  final box = bare
      ? child
      : Container(
          key: key,
          width: w,
          height: h,
          constraints: cs,
          padding: pad,
          margin: mar,
          alignment: align,
          decoration: dec,
          clipBehavior: clip,
          child: child,
        );
  return mat ? Material(type: MaterialType.transparency, child: box) : box;
}

RRect _rrectFor(Rect r, BorderRadius br, BoxShape sh, double stroke) {
  if (sh != BoxShape.circle) {
    final inset = stroke * 0.5;
    if (r.width <= stroke || r.height <= stroke) return RRect.zero;
    return br.toRRect(r).deflate(inset);
  }
  final d = math.min(r.width, r.height), s = math.max(0.0, d - stroke);
  return RRect.fromRectAndRadius(
    Rect.fromCenter(center: r.center, width: s, height: s),
    Radius.circular(d * 0.5),
  );
}

/// Whether all four corners of [rr] share an identical circular radius (so
/// Skia Ganesh keeps `Canvas.drawRRect` on its analytic `GrRRectOp` path
/// instead of falling back to `AAHairLinePathRenderer` with conic arcs).
bool _isUniformCircularRRect(RRect rr) {
  final r = rr.tlRadiusX;
  return rr.tlRadiusY == r &&
      rr.trRadiusX == r &&
      rr.trRadiusY == r &&
      rr.brRadiusX == r &&
      rr.brRadiusY == r &&
      rr.blRadiusX == r &&
      rr.blRadiusY == r;
}

/// Appends a clockwise 90° elliptical quarter-arc around ([cx], [cy]) with
/// radii ([rx], [ry]) from [startAngle] to ([endX], [endY]) using four
/// C1-continuous quadratic Bézier segments (22.5° each, max radial error
/// ~0.00019 * r, i.e. < 0.006 px at r = 16 @ 2x).
///
/// Emitting quadratic curves (`kQuad_Verb`) instead of conics (`Path.arcToPoint`
/// / `Path.arcTo`) avoids Skia Ganesh Metal's `HairlineConicOp` defect where
/// 1-physical-pixel stroked paths drop radial specular shaders and dim linear
/// rim shaders across rounded corners.
void addOpticalQuarterArc(
  Path path,
  double cx,
  double cy,
  double rx,
  double ry,
  double startAngle,
  double endX,
  double endY,
) {
  if (rx <= 0 || ry <= 0) {
    path.lineTo(endX, endY);
    return;
  }
  const segs = 4;
  const step = math.pi * 0.5 / segs;
  const secHalf = 1.0195911582625209; // 1 / cos(pi / 16)
  for (var i = 0; i < segs; i++) {
    final aMid = startAngle + (i + 0.5) * step;
    final cpx = cx + rx * secHalf * math.cos(aMid);
    final cpy = cy + ry * secHalf * math.sin(aMid);
    if (i == segs - 1) {
      path.quadraticBezierTo(cpx, cpy, endX, endY);
    } else {
      final aEnd = startAngle + (i + 1) * step;
      path.quadraticBezierTo(
        cpx,
        cpy,
        cx + rx * math.cos(aEnd),
        cy + ry * math.sin(aEnd),
      );
    }
  }
}

/// Normalizes single-axis-zero elliptical corners (`rx <= 0 || ry <= 0`) to
/// `Radius.zero` before scaling radii to fit [rr], matching Skia's `SkRRect`
/// semantics where any corner with a non-positive axis degenerates to square.
RRect _normalizeOpticalRRect(RRect rr) {
  final tlDeg = (rr.tlRadiusX <= 0) != (rr.tlRadiusY <= 0);
  final trDeg = (rr.trRadiusX <= 0) != (rr.trRadiusY <= 0);
  final brDeg = (rr.brRadiusX <= 0) != (rr.brRadiusY <= 0);
  final blDeg = (rr.blRadiusX <= 0) != (rr.blRadiusY <= 0);
  if (!tlDeg && !trDeg && !brDeg && !blDeg) return rr.scaleRadii();
  return RRect.fromLTRBAndCorners(
    rr.left,
    rr.top,
    rr.right,
    rr.bottom,
    topLeft: tlDeg ? Radius.zero : rr.tlRadius,
    topRight: trDeg ? Radius.zero : rr.trRadius,
    bottomRight: brDeg ? Radius.zero : rr.brRadius,
    bottomLeft: blDeg ? Radius.zero : rr.blRadius,
  ).scaleRadii();
}

/// Builds a clockwise rounded-rectangle [Path] using quadratic Bézier corner
/// arcs (zero `kConic_Verb`), optionally omitting the flat top segment
/// `[topGapLeft, topGapRight]` so tabbed islands skip the tab foot without
/// `ClipOp.difference` (which would force a Metal stencil attachment).
Path _buildOpticalRRectPath(
  RRect rr, {
  double? topGapLeft,
  double? topGapRight,
}) {
  final s = _normalizeOpticalRRect(rr);
  final tlX = s.tlRadiusX > 0 && s.tlRadiusY > 0 ? s.tlRadiusX : 0.0;
  final tlY = tlX > 0 ? s.tlRadiusY : 0.0;
  final trX = s.trRadiusX > 0 && s.trRadiusY > 0 ? s.trRadiusX : 0.0;
  final trY = trX > 0 ? s.trRadiusY : 0.0;
  final brX = s.brRadiusX > 0 && s.brRadiusY > 0 ? s.brRadiusX : 0.0;
  final brY = brX > 0 ? s.brRadiusY : 0.0;
  final blX = s.blRadiusX > 0 && s.blRadiusY > 0 ? s.blRadiusX : 0.0;
  final blY = blX > 0 ? s.blRadiusY : 0.0;
  final openTop = topGapLeft != null && topGapRight != null;
  final startX = openTop ? topGapRight : s.left + tlX;
  final path = Path()..moveTo(startX, s.top);
  if (s.right - trX > startX) {
    path.lineTo(s.right - trX, s.top);
  }
  if (trX > 0) {
    addOpticalQuarterArc(
      path,
      s.right - trX,
      s.top + trY,
      trX,
      trY,
      -math.pi * 0.5,
      s.right,
      s.top + trY,
    );
  }
  if (s.bottom - brY > s.top + trY) {
    path.lineTo(s.right, s.bottom - brY);
  }
  if (brX > 0) {
    addOpticalQuarterArc(
      path,
      s.right - brX,
      s.bottom - brY,
      brX,
      brY,
      0.0,
      s.right - brX,
      s.bottom,
    );
  }
  if (s.right - brX > s.left + blX) {
    path.lineTo(s.left + blX, s.bottom);
  }
  if (blX > 0) {
    addOpticalQuarterArc(
      path,
      s.left + blX,
      s.bottom - blY,
      blX,
      blY,
      math.pi * 0.5,
      s.left,
      s.bottom - blY,
    );
  }
  if (s.bottom - blY > s.top + tlY) {
    path.lineTo(s.left, s.top + tlY);
  }
  if (tlX > 0) {
    addOpticalQuarterArc(
      path,
      s.left + tlX,
      s.top + tlY,
      tlX,
      tlY,
      math.pi,
      s.left + tlX,
      s.top,
    );
  }
  if (openTop) {
    if (topGapLeft > s.left + tlX) {
      path.lineTo(topGapLeft, s.top);
    }
  } else {
    path.close();
  }
  return path;
}

@visibleForTesting
Path debugBuildOpticalRRectPath(
  RRect rr, {
  double? topGapLeft,
  double? topGapRight,
}) => _buildOpticalRRectPath(
  rr,
  topGapLeft: topGapLeft,
  topGapRight: topGapRight,
);

double _defaultDpr() =>
    ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 2.0;

double _contextDpr(BuildContext context) =>
    MediaQuery.maybeDevicePixelRatioOf(context) ?? _defaultDpr();

// ---------------------------------------------------------------------------
// Dynamic repaint boundary
// ---------------------------------------------------------------------------

/// Repaint boundary that toggles [RenderObject.isRepaintBoundary] in place
/// without altering widget-tree depth or unmounting child subtrees.
class OpticalRepaintBoundary extends SingleChildRenderObjectWidget {
  const OpticalRepaintBoundary({
    super.key,
    required this.enabled,
    this.paintOutset = EdgeInsets.zero,
    required Widget super.child,
  }) : _auto = false;

  const OpticalRepaintBoundary._auto({required Widget super.child})
    : enabled = false,
      paintOutset = EdgeInsets.zero,
      _auto = true;

  final bool enabled, _auto;
  final EdgeInsets paintOutset;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderOpticalBoundary(enabled, paintOutset);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    if (_auto) return;
    (renderObject as _RenderOpticalBoundary)
      ..enabled = enabled
      ..paintOutset = paintOutset;
  }
}

class _RenderOpticalBoundary extends RenderProxyBox {
  _RenderOpticalBoundary(this._enabled, [this._paintOutset = EdgeInsets.zero]);
  bool _enabled;
  EdgeInsets _paintOutset;

  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
    parent?.markNeedsPaint();
  }

  set paintOutset(EdgeInsets value) {
    if (_paintOutset == value) return;
    _paintOutset = value;
    if (_enabled) markNeedsPaint();
  }

  @override
  bool get isRepaintBoundary => _enabled;

  @override
  Rect get paintBounds {
    final base = super.paintBounds;
    if (_paintOutset == EdgeInsets.zero || base.isEmpty) return base;
    return Rect.fromLTRB(
      base.left - _paintOutset.left,
      base.top - _paintOutset.top,
      base.right + _paintOutset.right,
      base.bottom + _paintOutset.bottom,
    );
  }
}
