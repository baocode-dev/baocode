import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../base/step_clock.dart';
import 'theme_surface_style.dart';
import 'workbench_theme.dart' show themeColors;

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
ui.Shader _rSh(
  Offset c,
  double r,
  List<Color> cols,
  List<double> stops, [
  Float64List? m,
]) => ui.Gradient.radial(c, r, cols, stops, TileMode.clamp, m);
double _step(double cur, double tgt, double d) =>
    tgt > cur ? math.min(tgt, cur + d) : math.max(tgt, cur - d);
double _ease(double raw, double tgt) =>
    (tgt > 0.5 ? Curves.easeOutCubic : Curves.easeInCubic).transform(raw);

// Shared on-demand animation hub (zero idle tickers / AnimationControllers).
abstract interface class _AnimClient {
  bool tick(Duration ts);
}

final class _MotionHub {
  static final _active = <_AnimClient>{};
  static var _scheduled = false;

  static void add(_AnimClient c) {
    _active.add(c);
    if (!_scheduled) {
      _scheduled = true;
      SchedulerBinding.instance.scheduleFrameCallback(_frame);
    }
  }

  static void remove(_AnimClient c) => _active.remove(c);

  static void _frame(Duration ts) {
    _scheduled = false;
    for (final c in _active.toList(growable: false)) {
      if (_active.contains(c) && !c.tick(ts)) _active.remove(c);
    }
    if (_active.isNotEmpty && !_scheduled) {
      _scheduled = true;
      SchedulerBinding.instance.scheduleFrameCallback(_frame);
    }
  }
}

final class _Cache {
  static final _blur = <double, ui.ImageFilter>{};
  static final _shadows =
      Map<List<BoxShadow>, ({List<Paint> paints, double extent})>.identity();
  static final _frostedDecs = <(int, int), BoxDecoration>{};
  static final _clip = Path();

  static ui.ImageFilter blur(double s) => _blur.putIfAbsent(
    s,
    () => ui.ImageFilter.blur(sigmaX: s, sigmaY: s, tileMode: TileMode.clamp),
  );

  static ({List<Paint> paints, double extent}) shadowEntry(
    List<BoxShadow> sw,
  ) => _shadows[sw] ??= (() {
    if (_shadows.length >= 64) _shadows.clear();
    var ext = 4.0;
    final paints = <Paint>[];
    for (final s in sw) {
      paints.add(s.toPaint());
      final o = math.max(s.offset.dx.abs(), s.offset.dy.abs());
      final e = s.blurRadius * 2.6 + s.spreadRadius.abs() + o + 4;
      if (e > ext) ext = e;
    }
    return (paints: paints, extent: ext);
  })();

  static BoxDecoration frostedDecoration(Color top, Color bot) {
    final key = (top.toARGB32(), bot.toARGB32());
    return _frostedDecs[key] ??= (() {
      if (_frostedDecs.length >= 32) _frostedDecs.clear();
      return BoxDecoration(gradient: _vg(top, bot));
    })();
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
  Color? col,
  Clip clip = Clip.none,
  bool mat = false,
}) {
  final bare =
      (key ?? dec ?? col ?? w ?? h ?? cs ?? pad ?? mar ?? align) == null &&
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
          color: dec == null ? col : null,
          decoration: dec,
          clipBehavior: clip,
          child: child,
        );
  return mat ? Material(type: MaterialType.transparency, child: box) : box;
}

// ---------------------------------------------------------------------------
// Outset shadows, glows & static optical surfaces
// ---------------------------------------------------------------------------

RRect _rrectFor(Rect r, BorderRadius br, BoxShape sh, double stroke) {
  if (sh != BoxShape.circle) return br.toRRect(r).deflate(stroke * 0.5);
  final d = math.min(r.width, r.height), s = math.max(0.0, d - stroke);
  return RRect.fromRectAndRadius(
    Rect.fromCenter(center: r.center, width: s, height: s),
    Radius.circular(d * 0.5),
  );
}

void _paintOutset(
  Canvas c,
  Rect bounds,
  List<BoxShadow> sw,
  void Function(Path) hole,
  void Function(BoxShadow, Paint) draw,
) {
  if (sw.isEmpty || bounds.isEmpty) return;
  final entry = _Cache.shadowEntry(sw);
  final clip = _Cache._clip
    ..reset()
    ..fillType = PathFillType.evenOdd
    ..addRect(bounds.inflate(entry.extent));
  hole(clip);
  c
    ..save()
    ..clipPath(clip);
  for (var i = 0; i < sw.length; i++) {
    draw(sw[i], entry.paints[i]);
  }
  c.restore();
}

/// Paints [shadows] strictly outside [innerPath] using an even-odd clip.
void paintOpticalOutsetPathShadows(
  Canvas canvas,
  Path innerPath,
  Rect bounds,
  List<BoxShadow> shadows, {
  Path Function(BoxShadow shadow)? shadowPathBuilder,
}) => _paintOutset(
  canvas,
  bounds,
  shadows,
  (p) => p.addPath(innerPath, Offset.zero),
  (s, p) => canvas.drawPath(
    shadowPathBuilder?.call(s) ?? innerPath.shift(s.offset),
    p,
  ),
);

/// Paints [shadows] strictly outside a rounded rectangle or circle.
void paintOpticalOutsetShadows(
  Canvas canvas,
  Size size, {
  required BorderRadius borderRadius,
  required List<BoxShadow> shadows,
  BoxShape shape = BoxShape.rectangle,
}) {
  final rect = Offset.zero & size;
  _paintOutset(
    canvas,
    rect,
    shadows,
    (p) => p.addRRect(_rrectFor(rect, borderRadius, shape, 0)),
    (s, p) {
      final r = rect.shift(s.offset).inflate(s.spreadRadius);
      if (r.width > 0 && r.height > 0) {
        canvas.drawRRect(_rrectFor(r, borderRadius, shape, 0), p);
      }
    },
  );
}

class OpticalOutsetShadow extends StatelessWidget {
  const OpticalOutsetShadow({
    super.key,
    required this.borderRadius,
    required this.shadows,
    required this.child,
    this.shape = BoxShape.rectangle,
  });
  final BorderRadius borderRadius;
  final List<BoxShadow> shadows;
  final BoxShape shape;
  final Widget child;

  @override
  Widget build(BuildContext context) => shadows.isEmpty
      ? child
      : CustomPaint(
          painter: _ShadowPainter(borderRadius, shadows, shape),
          child: child,
        );
}

class _ShadowPainter extends CustomPainter {
  const _ShadowPainter(this.br, this.sw, this.sh);
  final BorderRadius br;
  final List<BoxShadow> sw;
  final BoxShape sh;
  @override
  void paint(Canvas c, Size sz) => paintOpticalOutsetShadows(
    c,
    sz,
    borderRadius: br,
    shadows: sw,
    shape: sh,
  );
  @override
  bool shouldRepaint(_ShadowPainter o) =>
      o.br != br || !_sameShadows(o.sw, sw) || o.sh != sh;
}

enum _GlowKind { backdrop, cardFrosted, cardMatte, dialogAura }

class _GlowPainter extends CustomPainter {
  const _GlowPainter(this.style, this.kind, {this.fillTop, this.fillBottom});
  final ThemeSurfaceStyle style;
  final _GlowKind kind;
  final Color? fillTop, fillBottom;

  // Dedicated shader-only Paint (never mutates .color, preserving alpha).
  static final _shaderP = Paint();

  static const _bg = [
    (0.50, -48.0, 0.56, 460.0, 0.44, 320.0, 0.74),
    (0.14, 0.08, 0.42, 460.0, 0.48, 320.0, 0.72),
    (0.84, 0.12, 0.44, 480.0, 0.50, 340.0, 0.74),
    (0.52, 0.96, 0.36, 400.0, 0.42, 280.0, 0.74),
  ];

  void _glow(
    Canvas c,
    double x,
    double y,
    double rx,
    double ry,
    Color col,
    double st,
  ) {
    if (rx <= 0 || ry <= 0 || col.a <= 0) return;
    final cl = _a(col, 0);
    _shaderP.shader = _rSh(Offset.zero, rx, [col, cl, cl], [0, st, 1]);
    c
      ..save()
      ..translate(x, y)
      ..scale(1, ry / rx)
      ..drawRect(Rect.fromCircle(center: Offset.zero, radius: rx), _shaderP)
      ..restore();
  }

  @override
  void paint(Canvas c, Size sz) {
    if (sz.isEmpty) return;
    final rect = Offset.zero & sz, w = sz.width, h = sz.height;
    if (kind == _GlowKind.cardFrosted || kind == _GlowKind.cardMatte) {
      final f = kind == _GlowKind.cardFrosted;
      final cols = f ? style.cardFrostedColors : style.cardSurfaceColors;
      final stops = f ? const [0.0, 0.40, 1.0] : const [0.0, 0.35, 1.0];
      _shaderP.shader = _vSh(h, cols, stops);
      c.drawRect(rect, _shaderP);
    } else if (fillTop != null && fillBottom != null) {
      _shaderP.shader = _vSh(h, [fillTop!, fillBottom!]);
      c.drawRect(rect, _shaderP);
    }
    c
      ..save()
      ..clipRect(rect);
    if (kind == _GlowKind.backdrop) {
      for (var i = 0; i < _bg.length; i++) {
        final (fx, fy, rxF, mRx, ryF, mRy, st) = _bg[i];
        final rx = math.max(w * rxF, mRx), ry = math.max(h * ryF, mRy);
        _glow(
          c,
          w * fx,
          fy < 0 ? fy : h * fy,
          rx,
          ry,
          style.ambientColors[i],
          st,
        );
      }
      final scrimH = style.backdropTopScrimHeight;
      final scrimCols = style.backdropTopScrimColors;
      if (scrimH > 0 && scrimCols.length >= 2) {
        _shaderP.shader = _vSh(scrimH, scrimCols, style.backdropTopScrimStops);
        c.drawRect(Rect.fromLTWH(0, 0, w, scrimH), _shaderP);
      }
    } else {
      final d = kind == _GlowKind.dialogAura;
      final rx = math.max(w * (d ? 0.62 : 0.66), d ? 140.0 : 160.0);
      _glow(
        c,
        w * 0.5,
        d ? -24 : -28,
        rx,
        d ? 120 : 170,
        style.cardTopAuraColor,
        d ? 0.72 : 0.74,
      );
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_GlowPainter o) =>
      o.style != style ||
      o.kind != kind ||
      o.fillTop != fillTop ||
      o.fillBottom != fillBottom;
}

class OpticalAmbientBackdrop extends StatelessWidget {
  const OpticalAmbientBackdrop({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final s = ThemeSurfaceStyle.current;
    if (s == null) return child;
    final bg = RepaintBoundary(
      child: CustomPaint(painter: _GlowPainter(s, _GlowKind.backdrop)),
    );
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(child: IgnorePointer(child: bg)),
        child,
      ],
    );
  }
}

class OpticalCardSurface extends StatelessWidget {
  const OpticalCardSurface({
    super.key,
    required this.style,
    this.frosted = true,
    required this.child,
  });
  final ThemeSurfaceStyle style;
  final bool frosted;
  final Widget child;
  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _GlowPainter(
      style,
      frosted ? _GlowKind.cardFrosted : _GlowKind.cardMatte,
    ),
    child: child,
  );
}

class OpticalFrostedSurface extends StatelessWidget {
  const OpticalFrostedSurface({
    super.key,
    required this.borderRadius,
    required this.topColor,
    required this.bottomColor,
    required this.child,
    this.blurSigma = 18.0,
    this.enableBlur = true,
    this.shadows,
    this.auraStyle,
  });
  final BorderRadius borderRadius;
  final Color topColor, bottomColor;
  final double blurSigma;
  final bool enableBlur;
  final List<BoxShadow>? shadows;
  final ThemeSurfaceStyle? auraStyle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final fill = auraStyle != null
        ? CustomPaint(
            painter: _GlowPainter(
              auraStyle!,
              _GlowKind.dialogAura,
              fillTop: topColor,
              fillBottom: bottomColor,
            ),
            child: child,
          )
        : DecoratedBox(
            decoration: _Cache.frostedDecoration(topColor, bottomColor),
            child: child,
          );
    final blur = enableBlur && blurSigma > 0 && !themeColors.highContrast;
    final clip = ClipRRect(
      borderRadius: borderRadius,
      child: blur
          ? BackdropFilter(filter: _Cache.blur(blurSigma), child: fill)
          : fill,
    );
    final sw = shadows;
    return sw == null || sw.isEmpty
        ? clip
        : OpticalOutsetShadow(
            borderRadius: borderRadius,
            shadows: sw,
            child: clip,
          );
  }
}

class OpticalFadeDivider extends StatelessWidget {
  const OpticalFadeDivider({super.key, this.color});
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final line = color ?? ThemeSurfaceStyle.current?.cardHeaderDividerColor;
    if (line == null) return const SizedBox.shrink();
    final cl = _a(line, 0);
    final grad = LinearGradient(
      stops: const [0.0, 0.14, 0.86, 1.0],
      colors: [cl, line, line, cl],
    );
    return SizedBox(
      height: 1,
      child: DecoratedBox(decoration: BoxDecoration(gradient: grad)),
    );
  }
}

// ---------------------------------------------------------------------------
// Dialog, popup & input surfaces (direct field widgets, zero closure alloc)
// ---------------------------------------------------------------------------

class OpticalDialogSurface extends StatelessWidget {
  const OpticalDialogSurface({
    super.key,
    required this.style,
    required this.child,
    this.width,
    this.height,
    this.constraints,
    this.padding,
    this.borderRadius = const BorderRadius.all(Radius.circular(12)),
    this.blurSigma = 20.0,
    this.showTopHighlight = true,
    this.showTopAura = true,
    this.highlighted = false,
    this.withMaterial = false,
    this.enableHoverRim = true,
    this.topColor,
    this.bottomColor,
    this.shadows,
  }) : _popup = false;

  const OpticalDialogSurface._popup({
    required this.style,
    required this.child,
    this.padding,
    this.borderRadius = const BorderRadius.all(Radius.circular(8)),
  }) : width = null,
       height = null,
       constraints = null,
       blurSigma = 18.0,
       showTopHighlight = false,
       showTopAura = false,
       highlighted = false,
       withMaterial = false,
       enableHoverRim = true,
       topColor = null,
       bottomColor = null,
       shadows = null,
       _popup = true;

  final ThemeSurfaceStyle style;
  final Widget child;
  final double? width, height;
  final BoxConstraints? constraints;
  final EdgeInsetsGeometry? padding;
  final BorderRadius borderRadius;
  final double blurSigma;
  final bool showTopHighlight, showTopAura, highlighted, withMaterial;
  final bool enableHoverRim, _popup;
  final Color? topColor, bottomColor;
  final List<BoxShadow>? shadows;

  static Widget wrap({
    required Widget child,
    Widget Function(Widget child)? fallback,
    Decoration? fallbackDecoration,
    Clip fallbackClipBehavior = Clip.none,
    double? width,
    double? height,
    BoxConstraints? constraints,
    EdgeInsetsGeometry? padding,
    BorderRadius borderRadius = const BorderRadius.all(Radius.circular(12)),
    double blurSigma = 20.0,
    bool showTopHighlight = true,
    bool showTopAura = true,
    bool highlighted = false,
    bool withMaterial = false,
    bool enableHoverRim = true,
    Color? topColor,
    Color? bottomColor,
    List<BoxShadow>? shadows,
  }) {
    final s = ThemeSurfaceStyle.current;
    if (s == null) {
      return fallback != null
          ? fallback(child)
          : _fallback(
              child,
              w: width,
              h: height,
              cs: constraints,
              pad: padding,
              dec: fallbackDecoration,
              clip: fallbackClipBehavior,
              mat: withMaterial,
            );
    }
    return OpticalDialogSurface(
      style: s,
      width: width,
      height: height,
      constraints: constraints,
      padding: padding,
      borderRadius: borderRadius,
      blurSigma: blurSigma,
      showTopHighlight: showTopHighlight,
      showTopAura: showTopAura,
      highlighted: highlighted,
      withMaterial: withMaterial,
      enableHoverRim: enableHoverRim,
      topColor: topColor,
      bottomColor: bottomColor,
      shadows: shadows,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = style;
    final hc = themeColors.highContrast;
    final base = shadows ?? (_popup ? s.elev2Shadows : s.elev3Shadows);
    var body = padding == null
        ? child
        : Padding(padding: padding!, child: child);
    if (withMaterial) {
      body = Material(type: MaterialType.transparency, child: body);
    }
    return OpticalHoverRim(
      scale: _popup ? SpecularScale.compact : SpecularScale.surface,
      borderRadius: borderRadius,
      enabled: enableHoverRim && !hc,
      showStaticRim: true,
      staticRimTopColor: _popup
          ? null
          : (highlighted ? s.focusedRingTopColor : s.composerRimTop),
      staticRimBottomColor: _popup
          ? null
          : (highlighted ? s.focusedRingBottomColor : s.composerRimBottom),
      showTopHighlight: !_popup && showTopHighlight && !highlighted,
      showInnerTopHighlight: true,
      innerTopHighlightColor: _popup
          ? null
          : (highlighted
                ? s.composerFocusedInnerHighlight
                : s.innerTopHighlightColor),
      outsetShadows: hc
          ? null
          : (highlighted ? s.highlightedShadowsFor(base) : base),
      width: width,
      height: height,
      constraints: constraints,
      child: OpticalFrostedSurface(
        borderRadius: borderRadius,
        topColor: topColor ?? s.popoverSurfaceTop,
        bottomColor: bottomColor ?? s.popoverSurfaceBottom,
        blurSigma: blurSigma,
        auraStyle: !_popup && showTopAura && !hc ? s : null,
        child: body,
      ),
    );
  }
}

class OpticalPopupSurface extends StatelessWidget {
  const OpticalPopupSurface({
    super.key,
    required this.style,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(8)),
    this.padding,
  });

  final ThemeSurfaceStyle style;
  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;

  static Widget wrap({
    required Widget child,
    BorderRadius borderRadius = const BorderRadius.all(Radius.circular(8)),
    EdgeInsetsGeometry? padding,
    Decoration? fallbackDecoration,
  }) => switch (ThemeSurfaceStyle.current) {
    final s? => OpticalPopupSurface(
      style: s,
      borderRadius: borderRadius,
      padding: padding,
      child: child,
    ),
    null => _fallback(child, pad: padding, dec: fallbackDecoration),
  };

  @override
  Widget build(BuildContext context) => OpticalDialogSurface._popup(
    style: style,
    borderRadius: borderRadius,
    padding: padding,
    child: child,
  );
}

class OpticalInputSurface extends StatelessWidget {
  const OpticalInputSurface({
    super.key,
    required this.style,
    required this.focused,
    required this.child,
    this.hasError = false,
    this.borderRadius = const BorderRadius.all(Radius.circular(6)),
    this.width,
    this.height,
    this.constraints,
    this.padding,
  });

  final ThemeSurfaceStyle style;
  final bool focused, hasError;
  final Widget child;
  final BorderRadius borderRadius;
  final double? width, height;
  final BoxConstraints? constraints;
  final EdgeInsetsGeometry? padding;

  static const _focusSw = [
    BoxShadow(color: Color(0x2E808FFF), blurRadius: 12, spreadRadius: -3),
  ];
  static ThemeSurfaceStyle? _gStyle;
  static late LinearGradient _idleG, _focusG;
  static Color? _errC;
  static late List<BoxShadow> _errSw;

  static Widget wrap({
    required bool focused,
    required Widget child,
    bool hasError = false,
    BorderRadius borderRadius = const BorderRadius.all(Radius.circular(6)),
    double? width,
    double? height,
    BoxConstraints? constraints,
    EdgeInsetsGeometry? padding,
    Decoration? fallbackDecoration,
  }) {
    final s = ThemeSurfaceStyle.current;
    if (s == null) {
      return _fallback(
        child,
        w: width,
        h: height,
        cs: constraints,
        pad: padding,
        dec: fallbackDecoration,
      );
    }
    return OpticalInputSurface(
      style: s,
      focused: focused,
      hasError: hasError,
      borderRadius: borderRadius,
      width: width,
      height: height,
      constraints: constraints,
      padding: padding,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = style;
    final hc = themeColors.highContrast;
    final err = hasError ? themeColors['inputValidation.errorBorder'] : null;
    if (!identical(_gStyle, s)) {
      _gStyle = s;
      _idleG = _vg(s.composerSurfaceBottom, s.cardSurfaceMid);
      final top = _mix(s.composerSurfaceBottom, s.composerSurfaceTop, 0.45);
      _focusG = _vg(top, s.cardSurfaceMid);
    }
    if (err != null && _errC != err) {
      _errC = err;
      _errSw = [_bs(_a(err, 0.26), 12, -3)];
    }
    final rimT = err != null
        ? _a(err, focused ? 0.78 : 0.56)
        : (focused ? s.focusedRingTopColor : const Color(0x28FFFFFF));
    final rimB = err != null
        ? _a(err, focused ? 0.40 : 0.26)
        : (focused ? s.focusedRingBottomColor : const Color(0x12FFFFFF));
    final sw = hc
        ? null
        : (err != null && focused ? _errSw : (focused ? _focusSw : null));
    return OpticalHoverRim(
      borderRadius: borderRadius,
      selected: focused,
      enabled: !hc,
      showStaticRim: true,
      staticRimTopColor: rimT,
      staticRimBottomColor: rimB,
      showInnerTopHighlight: focused && err == null,
      innerTopHighlightColor: s.composerFocusedInnerHighlight,
      semanticTint: err,
      outsetShadows: sw,
      backgroundGradient: focused ? _focusG : _idleG,
      backgroundDuration: const Duration(milliseconds: 150),
      width: width,
      height: height,
      constraints: constraints,
      padding: padding,
      child: child,
    );
  }
}

// ---------------------------------------------------------------------------
// Array-indexed tier cache & OpticalControlSurface (7 canonical tiers)
// ---------------------------------------------------------------------------

enum OpticalControlTier {
  primary,
  destructive,
  glass,
  menuTrigger,
  ghost,
  chip,
  row,
}

final class _Tier {
  const _Tier([
    this.g,
    this.rim = false,
    this.iTop = false,
    this.rT,
    this.rB,
    this.iCol,
    this.sw,
    this.tint,
  ]);
  static const empty = _Tier();
  final Gradient? g;
  final bool rim, iTop;
  final Color? rT, rB, iCol, tint;
  final List<BoxShadow>? sw;
}

final class _TierCache {
  static ThemeSurfaceStyle? _style;
  static Color? _danger;
  static final _table = List<_Tier?>.filled(128, null);

  static _Tier resolve(
    ThemeSurfaceStyle s,
    OpticalControlTier tier,
    bool lit,
    bool sel,
    bool arc,
    bool micro,
    Color? tint,
  ) {
    if (!identical(_style, s)) {
      _style = s;
      _danger = null;
      _table.fillRange(0, 128, null);
    }
    Color? d;
    if (tier == OpticalControlTier.destructive) {
      d = themeColors['errorForeground'];
      if (_danger != d) {
        _danger = d;
        _table.fillRange(16, 32, null);
      }
    }
    if (tier == OpticalControlTier.chip && sel && tint != null) {
      final g = _vg(_a(tint, lit ? 0.28 : 0.22), _a(tint, lit ? 0.12 : 0.08));
      return _Tier(
        g,
        true,
        true,
        _a(tint, 0.56),
        _a(tint, 0.22),
        null,
        s.elev1Shadows,
        tint,
      );
    }
    final key =
        (tier.index << 4) |
        (lit ? 8 : 0) |
        (sel ? 4 : 0) |
        (arc ? 2 : 0) |
        (micro ? 1 : 0);
    return _table[key] ??= _build(s, tier, lit, sel, arc, micro, d);
  }

  static _Tier _build(
    ThemeSurfaceStyle s,
    OpticalControlTier tier,
    bool lit,
    bool sel,
    bool arc,
    bool micro,
    Color? d,
  ) {
    final rh = _vg(s.rowHoverTop, s.rowHoverBottom);
    final sf = s.selectedFillStart, se = s.selectedFillEnd;
    final ot = s.selectedOutlineTop, ob = s.selectedOutlineBottom;
    final sb = s.sendButtonTop, sbb = s.sendButtonBottom;
    switch (tier) {
      case OpticalControlTier.primary:
        final g = lit
            ? _vg(_mix(sb, Colors.white, 0.18), _mix(sbb, Colors.white, 0.12))
            : _vg(sb, sbb);
        final sw = lit
            ? [
                _bs(const Color(0x47000000), 3, 0, 1),
                _bs(_a(sb, 0.56), 14, -2, 3),
              ]
            : s.sendButtonShadows;
        return _Tier(
          g,
          false,
          true,
          null,
          null,
          s.sendButtonInnerHighlight,
          sw,
          sb,
        );
      case OpticalControlTier.destructive:
        final g = _vg(
          _mix(d!, Colors.white, lit ? 0.16 : 0.02),
          _mix(d, Colors.black, lit ? 0.06 : 0.22),
        );
        final sw = [
          _bs(_a(d, lit ? 0.44 : 0.10), lit ? 16 : 6, lit ? -1 : -2),
          _bs(const Color(0x52000000), 6, -1, 2),
        ];
        return _Tier(
          g,
          false,
          true,
          null,
          null,
          const Color(0x38FFFFFF),
          sw,
          d,
        );
      case OpticalControlTier.glass:
        final g = lit
            ? _vg(s.glassButtonHoverTop, s.glassButtonHoverBottom)
            : _vg(s.glassButtonTop, s.glassButtonBottom);
        return _Tier(
          g,
          true,
          true,
          sel ? ot : null,
          sel ? ob : null,
          null,
          s.elev1Shadows,
        );
      case OpticalControlTier.menuTrigger:
        return sel
            ? _Tier(_hg(_a(sf, 0.16), _a(se, 0.04)), true, true, ot, ob)
            : (lit ? _Tier(rh) : _Tier.empty);
      case OpticalControlTier.ghost:
        if (sel) {
          return _Tier(
            _vg(_a(sf, 0.18), _a(se, 0.06)),
            true,
            false,
            ot,
            ob,
            null,
            null,
            sb,
          );
        }
        if (!lit) return _Tier.empty;
        return _Tier(
          micro ? _vg(s.iconButtonHoverTop, s.iconButtonHoverBottom) : rh,
        );
      case OpticalControlTier.chip:
        if (!sel) {
          return _Tier(
            lit ? rh : null,
            true,
            false,
            const Color(0x1CFFFFFF),
            const Color(0x09FFFFFF),
          );
        }
        final g = _vg(_a(sf, lit ? 0.28 : 0.22), _a(sf, lit ? 0.12 : 0.08));
        return _Tier(g, true, true, ot, ob, null, s.elev1Shadows, sb);
      case OpticalControlTier.row:
        if (!sel) return lit ? _Tier(rh, false, true) : _Tier.empty;
        final g = arc ? _hg(sf, se) : _hg(_a(sf, 0.11), _a(se, 0.025));
        return _Tier(
          g,
          !arc,
          lit,
          arc ? null : _a(ot, 0.55),
          arc ? null : _a(ob, 0.35),
        );
    }
  }
}

class OpticalControlSurface extends StatelessWidget {
  const OpticalControlSurface({
    super.key,
    required this.tier,
    required this.child,
    this.hovered = false,
    this.pressed = false,
    this.selected = false,
    this.enabled = true,
    this.enableHoverRim = true,
    this.showSelectedOutline = true,
    this.borderRadius = const BorderRadius.all(Radius.circular(6)),
    this.scale,
    this.padding,
    this.margin,
    this.width,
    this.height,
    this.constraints,
    this.alignment,
    this.semanticTint,
    this.showLeftSelectionArc = false,
    this.fallbackDecoration,
    this.fallbackColor,
  });

  final OpticalControlTier tier;
  final Widget child;
  final bool hovered, pressed, selected, enabled, showLeftSelectionArc;
  final bool enableHoverRim, showSelectedOutline;
  final BorderRadius borderRadius;
  final SpecularScale? scale;
  final EdgeInsetsGeometry? padding, margin;
  final double? width, height;
  final BoxConstraints? constraints;
  final AlignmentGeometry? alignment;
  final Color? semanticTint, fallbackColor;
  final Decoration? fallbackDecoration;

  /// Theme-scoped tab/toggle pill surface with zero-overhead fallback.
  static Widget tab({
    required Widget child,
    BorderRadius borderRadius = const BorderRadius.all(Radius.circular(6)),
    SpecularScale scale = SpecularScale.compact,
    bool hovered = false,
    bool selected = false,
    bool enabled = true,
    double? height,
    BoxConstraints? constraints,
    EdgeInsetsGeometry? padding,
    EdgeInsetsGeometry? margin,
    AlignmentGeometry? alignment,
    Decoration? fallbackDecoration,
  }) {
    final s = ThemeSurfaceStyle.current;
    if (s == null) {
      return _fallback(
        child,
        h: height,
        cs: constraints,
        pad: padding,
        mar: margin,
        align: alignment,
        dec: fallbackDecoration,
      );
    }
    final hc = themeColors.highContrast, lit = selected || (hovered && enabled);
    final bg = lit
        ? _vg(
            selected ? s.activeTabTop : s.iconButtonHoverTop,
            selected ? s.activeTabBottom : s.iconButtonHoverBottom,
          )
        : null;
    final rim = OpticalHoverRim(
      scale: scale,
      borderRadius: borderRadius,
      selected: selected,
      enabled: enabled && !hc,
      showStaticRim: selected,
      showInnerTopHighlight: lit,
      outsetShadows: selected && !hc ? s.elev1Shadows : null,
      backgroundGradient: bg,
      height: height,
      constraints: constraints,
      padding: padding,
      alignment: alignment,
      child: child,
    );
    return margin == null ? rim : Padding(padding: margin, child: rim);
  }

  @override
  Widget build(BuildContext context) {
    final s = ThemeSurfaceStyle.current;
    if (s == null) {
      return _fallback(
        child,
        w: width,
        h: height,
        cs: constraints,
        pad: padding,
        mar: margin,
        align: alignment,
        dec: fallbackDecoration,
        col: fallbackColor,
      );
    }
    final hc = themeColors.highContrast;
    final sc =
        scale ??
        (tier == OpticalControlTier.ghost
            ? SpecularScale.micro
            : SpecularScale.compact);
    final ts = _TierCache.resolve(
      s,
      tier,
      hovered && enabled,
      selected,
      showLeftSelectionArc,
      sc == SpecularScale.micro,
      semanticTint,
    );
    final strong =
        tier == OpticalControlTier.primary ||
        tier == OpticalControlTier.destructive;
    final hideSelectedRim =
        !showSelectedOutline &&
        tier == OpticalControlTier.row &&
        selected &&
        !showLeftSelectionArc;
    Widget w = OpticalHoverRim(
      scale: sc,
      borderRadius: borderRadius,
      selected: selected,
      enabled: enabled && enableHoverRim && !hc,
      showStaticRim: hideSelectedRim ? false : ts.rim,
      staticRimTopColor: hideSelectedRim ? null : ts.rT,
      staticRimBottomColor: hideSelectedRim ? null : ts.rB,
      showInnerTopHighlight: ts.iTop,
      innerTopHighlightColor: ts.iCol,
      showLeftSelectionArc: showLeftSelectionArc,
      showLeftSelectionGlow: showLeftSelectionArc,
      outsetShadows: hc ? null : ts.sw,
      semanticTint: semanticTint ?? ts.tint,
      backgroundGradient: ts.g,
      pressed: pressed,
      supportsPressScale:
          enabled && (strong || tier == OpticalControlTier.glass),
      width: width,
      height: height,
      constraints: constraints,
      padding: padding,
      alignment: alignment,
      child: child,
    );
    if (!enabled && strong) w = Opacity(opacity: 0.5, child: w);
    return margin == null ? w : Padding(padding: margin!, child: w);
  }
}

// ---------------------------------------------------------------------------
// Shared pointer sync scope (0 idle tickers)
// ---------------------------------------------------------------------------

class OpticalSyncData {
  const OpticalSyncData({required this.globalPointer, required this.opacity});
  final ValueListenable<Offset?> globalPointer;
  final ValueListenable<double> opacity;
}

class _SyncInherited extends InheritedWidget {
  const _SyncInherited({required this.data, required super.child});
  final OpticalSyncData data;
  @override
  bool updateShouldNotify(_SyncInherited old) => old.data != data;
}

class OpticalSyncScope extends StatefulWidget {
  const OpticalSyncScope({super.key, required this.child});
  final Widget child;
  static OpticalSyncData? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SyncInherited>()?.data;
  @override
  State<OpticalSyncScope> createState() => _OpticalSyncScopeState();
}

class _OpticalSyncScopeState extends State<OpticalSyncScope>
    implements _AnimClient {
  final _ptr = ValueNotifier<Offset?>(null);
  final _op = ValueNotifier<double>(0.0);
  late final _data = OpticalSyncData(globalPointer: _ptr, opacity: _op);
  double _raw = 0, _tgt = 0;
  bool _hovered = false;
  Duration? _lastTs;

  @override
  bool tick(Duration ts) {
    final dt = _lastTs == null ? 0 : (ts - _lastTs!).inMicroseconds;
    _lastTs = ts;
    if (dt > 0) _raw = _step(_raw, _tgt, dt / 180000);
    final done = (_raw - _tgt).abs() <= 1e-4;
    if (done) _raw = _tgt;
    _op.value = done ? _tgt : _ease(_raw, _tgt);
    if (!done) return true;
    _lastTs = null;
    if (_tgt == 0 && !_hovered) _ptr.value = null;
    return false;
  }

  void _fadeTo(double t, [Offset? pos]) {
    if (pos != null) _ptr.value = pos;
    if (MediaQuery.disableAnimationsOf(context)) {
      _MotionHub.remove(this);
      _lastTs = null;
      _raw = _tgt = _op.value = t;
      if (t == 0) _ptr.value = null;
    } else if (_tgt != t || (_raw - t).abs() > 1e-4) {
      _tgt = t;
      _lastTs = null;
      _MotionHub.add(this);
    } else if (t == 0) {
      _ptr.value = null;
    }
  }

  void _onPtr(Offset pos, bool enter) {
    final p = _ptr.value;
    if (!enter && _hovered && p != null && (pos - p).distanceSquared < 0.56) {
      return;
    }
    _hovered = true;
    _fadeTo(1.0, pos);
  }

  @override
  void deactivate() {
    _MotionHub.remove(this);
    _hovered = false;
    _raw = _tgt = _op.value = 0;
    _lastTs = null;
    _ptr.value = null;
    super.deactivate();
  }

  @override
  void dispose() {
    _MotionHub.remove(this);
    _op.dispose();
    _ptr.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (ThemeSurfaceStyle.current == null) return widget.child;
    return MouseRegion(
      opaque: false,
      onEnter: (e) => _onPtr(e.position, true),
      onHover: (e) => _onPtr(e.position, false),
      onExit: (_) {
        _hovered = false;
        _fadeTo(0.0);
      },
      child: _SyncInherited(data: _data, child: widget.child),
    );
  }
}

// ---------------------------------------------------------------------------
// Single-RenderObject OpticalHoverRim & RenderOpticalBox
// ---------------------------------------------------------------------------

class OpticalHoverRim extends SingleChildRenderObjectWidget {
  OpticalHoverRim({
    super.key,
    required Widget child,
    this.scale = SpecularScale.compact,
    this.borderRadius = BorderRadius.zero,
    this.shape = BoxShape.rectangle,
    this.selected = false,
    this.showStaticRim = false,
    this.showTopHighlight = false,
    this.showInnerTopHighlight = false,
    this.showLeftSelectionArc = false,
    this.showLeftSelectionGlow = false,
    this.leftSelectionGlowAlphaScale = 1.0,
    this.innerTopHighlightColor,
    this.staticRimTopColor,
    this.staticRimBottomColor,
    this.outsetShadows,
    this.enabled = true,
    this.syncWithScope = false,
    this.topBorderGap,
    this.semanticTint,
    this.backgroundGradient,
    this.backgroundDuration = const Duration(milliseconds: 130),
    this.pressed = false,
    this.supportsPressScale = false,
    this.width,
    this.height,
    this.constraints,
    this.padding,
    this.alignment,
  }) : _bits =
           (showStaticRim ? 1 : 0) |
           (showTopHighlight ? 2 : 0) |
           (showInnerTopHighlight ? 4 : 0) |
           (showLeftSelectionArc && selected ? 8 : 0) |
           (showLeftSelectionGlow && selected ? 16 : 0),
       super(
         child: scale == SpecularScale.surface
             ? RepaintBoundary(child: child)
             : child,
       );

  final SpecularScale scale;
  final BorderRadius borderRadius;
  final BoxShape shape;
  final bool selected, showStaticRim, showTopHighlight, showInnerTopHighlight;
  final bool showLeftSelectionArc, showLeftSelectionGlow, enabled;
  final bool syncWithScope, pressed, supportsPressScale;
  final ValueListenable<({double left, double right})?>? topBorderGap;
  final int _bits;
  final double leftSelectionGlowAlphaScale;
  final Color? innerTopHighlightColor,
      staticRimTopColor,
      staticRimBottomColor,
      semanticTint;
  final List<BoxShadow>? outsetShadows;
  final Gradient? backgroundGradient;
  final Duration backgroundDuration;
  final double? width, height;
  final BoxConstraints? constraints;
  final EdgeInsetsGeometry? padding;
  final AlignmentGeometry? alignment;

  /// Theme-scoped elevated optical card with zero-overhead fallback.
  static Widget card({
    Key? key,
    required Widget child,
    BorderRadius borderRadius = const BorderRadius.all(Radius.circular(8)),
    SpecularScale scale = SpecularScale.surface,
    double? width,
    EdgeInsetsGeometry? padding,
    EdgeInsetsGeometry? margin,
    Clip clipBehavior = Clip.none,
    bool showInnerTopHighlight = false,
    bool enabled = true,
    bool hovered = false,
    bool frosted = false,
    Color? accentColor,
    Color? backgroundColor,
    Decoration? fallbackDecoration,
  }) {
    final s = ThemeSurfaceStyle.current;
    if (s == null) {
      return _fallback(
        child,
        key: key,
        w: width,
        pad: padding,
        mar: margin,
        dec: fallbackDecoration,
        clip: clipBehavior,
      );
    }
    final hc = themeColors.highContrast;
    var body = clipBehavior != Clip.none
        ? ClipRRect(
            borderRadius: borderRadius,
            clipBehavior: clipBehavior,
            child: child,
          )
        : child;
    if (backgroundColor != null) {
      final dec = BoxDecoration(
        color: backgroundColor,
        borderRadius: borderRadius,
      );
      body = Container(padding: padding, decoration: dec, child: body);
    }
    final top = frosted
        ? s.cardFrostedTop
        : (hovered
              ? Color.alphaBlend(s.rowHoverTop, s.bubbleSurfaceTop)
              : s.bubbleSurfaceTop);
    final bot = frosted
        ? s.cardFrostedBottom
        : (hovered
              ? Color.alphaBlend(s.rowHoverBottom, s.bubbleSurfaceBottom)
              : s.bubbleSurfaceBottom);
    final rimT = accentColor != null
        ? _a(accentColor, 0.56)
        : (frosted ? null : s.bubbleRimTop);
    final rimB = accentColor != null
        ? _a(accentColor, 0.24)
        : (frosted ? null : s.bubbleRimBottom);
    final rim = OpticalHoverRim(
      key: key,
      scale: scale,
      borderRadius: borderRadius,
      enabled: enabled && !hc,
      showStaticRim: true,
      staticRimTopColor: rimT,
      staticRimBottomColor: rimB,
      showInnerTopHighlight: showInnerTopHighlight,
      semanticTint: accentColor,
      outsetShadows: hc ? null : s.elev1Shadows,
      backgroundGradient: backgroundColor != null ? null : _vg(top, bot),
      width: width,
      padding: backgroundColor != null ? null : padding,
      child: body,
    );
    return margin == null ? rim : Padding(padding: margin, child: rim);
  }

  TextDirection _dir(BuildContext c) =>
      ((padding != null && padding is! EdgeInsets) ||
          (alignment != null && alignment is! Alignment))
      ? (Directionality.maybeOf(c) ?? TextDirection.ltr)
      : TextDirection.ltr;

  bool _still(BuildContext c) =>
      c.getInheritedWidgetOfExactType<MediaQuery>()?.data.disableAnimations ??
      false;

  @override
  RenderOpticalBox createRenderObject(BuildContext context) =>
      RenderOpticalBox._(
        this,
        ThemeSurfaceStyle.current,
        syncWithScope ? OpticalSyncScope.maybeOf(context) : null,
        _still(context),
        _dir(context),
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderOpticalBox renderObject,
  ) => renderObject._update(
    this,
    ThemeSurfaceStyle.current,
    syncWithScope ? OpticalSyncScope.maybeOf(context) : null,
    _still(context),
    _dir(context),
  );
}

class RenderOpticalBox extends RenderProxyBox
    implements MouseTrackerAnnotation, _AnimClient {
  RenderOpticalBox._(this._w, this._style, this._sync, this._still, this._dir)
    : _targetGrad = _w.backgroundGradient,
      _dispGrad = _w.backgroundGradient {
    _press = targetPressScale;
  }

  static final _fillP = Paint();
  static final _lineP = Paint()..strokeWidth = 1;
  static final _strokeP = Paint()..style = PaintingStyle.stroke;
  static final _washCols = List<Color>.filled(3, const Color(0x00000000));
  static final _restCols = List<Color>.filled(2, const Color(0x00000000));
  static final _specCols = List<Color>.filled(4, const Color(0x00000000));
  static final _arcMat = Float64List(16)
    ..[0] = 1
    ..[10] = 1
    ..[15] = 1;

  OpticalHoverRim _w;
  ThemeSurfaceStyle? _style;
  OpticalSyncData? _sync;
  bool _still, _hovered = false, _down = false, _dead = false;
  bool _syncActive = false, _syncInRange = false;
  double _lastSyncOp = 0;
  TextDirection _dir;
  double _fadeRaw = 0, _fadeTgt = 0, _fadeVal = 0;
  double _gradT = 1, _press = 1, _restOp = -1;
  Gradient? _targetGrad, _fromGrad, _dispGrad;
  Offset? _cursor;
  Duration? _lastTs;
  Offset _childOff = Offset.zero;
  Size? _geomSz, _specSz, _restSz;
  RRect? _clipRR, _rimRR;
  SpecularMetrics? _metrics;
  Color? _peakC, _midC, _clearC, _washC;
  ui.Shader? _restSh;

  Gradient? get targetGradient => _targetGrad;
  bool get _trackHover => _style != null && _w.enabled && _sync == null;
  double get targetPressScale =>
      (_style != null &&
          _w.supportsPressScale &&
          (_down || _w.pressed) &&
          !_still)
      ? 0.97
      : 1.0;

  void _bindSync(OpticalSyncData? s, bool add) {
    if (s == null) return;
    if (add) {
      s.globalPointer.addListener(_onSync);
      s.opacity.addListener(_onSync);
    } else {
      s.globalPointer.removeListener(_onSync);
      s.opacity.removeListener(_onSync);
    }
  }

  void _bindGap(
    ValueListenable<({double left, double right})?>? gap,
    bool add,
  ) {
    if (gap == null) return;
    add ? gap.addListener(_onGap) : gap.removeListener(_onGap);
  }

  void _onGap() {
    if (attached) markNeedsPaint();
  }

  SpecularMetrics _ensureSpecMetrics(Size sz, ThemeSurfaceStyle s) {
    if (_specSz != sz || _metrics == null) {
      _specSz = sz;
      _metrics = SpecularMetrics.resolve(_w.scale, sz, selected: _w.selected);
      final tint = _w.semanticTint;
      _peakC = tint != null
          ? _mix(s.specularPeakColor, tint, 0.35)
          : s.specularPeakColor;
      _midC = tint ?? s.specularMidColor;
      _clearC = _a(_midC!, 0);
      _washC = tint ?? s.surfaceGlowColor;
    }
    return _metrics!;
  }

  bool _inSpecularRange(
    Offset cur,
    Size sz,
    SpecularMetrics m, {
    double pad = 4,
  }) {
    if (_w.scale == SpecularScale.surface && m.surfaceGlowAlpha <= 0) {
      final r = m.radius + pad;
      return cur.dx >= -r &&
          cur.dx <= sz.width + r &&
          cur.dy >= -r &&
          cur.dy <= sz.height + r &&
          !_inDeadZone(cur, r);
    }
    final r = m.radius * (_w.scale == SpecularScale.micro ? 1.1 : 1.05) + pad;
    return cur.dx >= -r &&
        cur.dx <= sz.width + r &&
        cur.dy >= -r &&
        cur.dy <= sz.height + r;
  }

  void _onSync() {
    final s = _style, sync = _sync;
    if (!attached || s == null || sync == null || !_w.enabled) return;
    if (!hasSize || size.isEmpty) return;
    final op = sync.opacity.value;
    final gp = sync.globalPointer.value;
    if (op <= 0.001 || gp == null) {
      if (!_syncActive) return;
      _syncActive = _syncInRange = false;
      _lastSyncOp = 0;
      markNeedsPaint();
      return;
    }
    final sz = size;
    final m = _ensureSpecMetrics(sz, s);
    final cur = globalToLocal(gp);
    final inRange = _inSpecularRange(cur, sz, m);
    final restChanged = m.restRimAlpha > 0 && (op - _lastSyncOp).abs() > 1e-4;
    if (!inRange && !_syncInRange && !restChanged) return;
    _syncInRange = inRange;
    _syncActive = inRange || m.restRimAlpha > 0;
    _lastSyncOp = op;
    markNeedsPaint();
  }

  void _schedule() {
    if (attached) _MotionHub.add(this);
  }

  void _update(
    OpticalHoverRim w,
    ThemeSurfaceStyle? style,
    OpticalSyncData? sync,
    bool still,
    TextDirection dir,
  ) {
    final p = _w, prevPress = targetPressScale;
    final layoutDirty =
        p.width != w.width ||
        p.height != w.height ||
        p.constraints != w.constraints ||
        p.padding != w.padding ||
        p.alignment != w.alignment ||
        _dir != dir;
    var dirty =
        !identical(_style, style) ||
        p._bits != w._bits ||
        p.leftSelectionGlowAlphaScale != w.leftSelectionGlowAlphaScale ||
        p.innerTopHighlightColor != w.innerTopHighlightColor ||
        p.staticRimTopColor != w.staticRimTopColor ||
        p.staticRimBottomColor != w.staticRimBottomColor ||
        !_sameShadows(p.outsetShadows, w.outsetShadows);
    if (!identical(_sync, sync)) {
      if (attached) {
        _bindSync(_sync, false);
        _bindSync(sync, true);
      }
      _sync = sync;
      _syncActive = _syncInRange = false;
      _lastSyncOp = 0;
      dirty = true;
    }
    if (!identical(p.topBorderGap, w.topBorderGap)) {
      if (attached) {
        _bindGap(p.topBorderGap, false);
        _bindGap(w.topBorderGap, true);
      }
      dirty = true;
    }
    if (p.borderRadius != w.borderRadius || p.shape != w.shape) {
      _geomSz = null;
      dirty = true;
    }
    if (p.scale != w.scale ||
        p.selected != w.selected ||
        p.semanticTint != w.semanticTint) {
      _specSz = null;
      dirty = true;
    }
    if (p.enabled != w.enabled) {
      _hovered = _dead = _syncActive = _syncInRange = false;
      _lastSyncOp = 0;
      _fadeRaw = _fadeTgt = _fadeVal = 0;
      _cursor = null;
      dirty = true;
    }
    _w = w;
    _style = style;
    _still = still;
    _dir = dir;
    if (!w.supportsPressScale) _down = false;

    final nextPress = targetPressScale;
    if (prevPress != nextPress || (still && _press != nextPress)) {
      still ? _press = nextPress : _schedule();
      dirty = true;
    }
    if (!identical(_targetGrad, w.backgroundGradient) &&
        _targetGrad != w.backgroundGradient) {
      _fromGrad = still ? null : _dispGrad;
      _targetGrad = w.backgroundGradient;
      _gradT = still ? 1 : 0;
      if (still) {
        _dispGrad = w.backgroundGradient;
      } else {
        _schedule();
      }
      dirty = true;
    }
    if (layoutDirty) {
      markNeedsLayout();
    } else if (dirty) {
      markNeedsPaint();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _bindSync(_sync, true);
    _bindGap(_w.topBorderGap, true);
  }

  @override
  void detach() {
    _MotionHub.remove(this);
    _bindSync(_sync, false);
    _bindGap(_w.topBorderGap, false);
    _restSh = null;
    _restSz = null;
    _restOp = -1;
    _hovered = _down = _dead = _syncActive = _syncInRange = false;
    _lastSyncOp = 0;
    _fadeRaw = _fadeTgt = _fadeVal = 0;
    _cursor = _fromGrad = _lastTs = null;
    _gradT = 1;
    _dispGrad = _targetGrad;
    _press = targetPressScale;
    super.detach();
  }

  bool get _hasLayout =>
      (_w.width ?? _w.height ?? _w.constraints ?? _w.padding ?? _w.alignment) !=
      null;

  EdgeInsets get _padding => _w.padding?.resolve(_dir) ?? EdgeInsets.zero;

  BoxConstraints _outerConstraints(BoxConstraints incoming) {
    final box = _w.constraints?.enforce(incoming) ?? incoming;
    if (_w.width == null && _w.height == null) return box;
    return BoxConstraints.tightFor(
      width: _w.width,
      height: _w.height,
    ).enforce(box);
  }

  BoxConstraints _innerConstraints(BoxConstraints outer, EdgeInsets padding) {
    final inner = outer.deflate(padding);
    return _w.alignment == null ? inner : inner.loosen();
  }

  Offset _childOffset(Size outer, Size inner, EdgeInsets padding) {
    final remainder = Offset(
      math.max(0.0, outer.width - padding.horizontal) - inner.width,
      math.max(0.0, outer.height - padding.vertical) - inner.height,
    );
    return padding.topLeft +
        (_w.alignment?.resolve(_dir).alongOffset(remainder) ?? Offset.zero);
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _intrinsicWidth(height, max: false);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _intrinsicWidth(height, max: true);

  double _intrinsicWidth(double height, {required bool max}) {
    final padding = _padding;
    final outer = _outerConstraints(const BoxConstraints());
    if (outer.hasBoundedWidth && outer.hasTightWidth) return outer.minWidth;
    final innerHeight = math.max(
      0.0,
      outer.constrainHeight(height) - padding.vertical,
    );
    final innerWidth = max
        ? super.computeMaxIntrinsicWidth(innerHeight)
        : super.computeMinIntrinsicWidth(innerHeight);
    final width = innerWidth + padding.horizontal;
    return outer.hasInfiniteWidth ? width : outer.constrainWidth(width);
  }

  @override
  double computeMinIntrinsicHeight(double width) =>
      _intrinsicHeight(width, max: false);

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _intrinsicHeight(width, max: true);

  double _intrinsicHeight(double width, {required bool max}) {
    final padding = _padding;
    final outer = _outerConstraints(const BoxConstraints());
    if (outer.hasBoundedHeight && outer.hasTightHeight) return outer.minHeight;
    final innerWidth = math.max(
      0.0,
      outer.constrainWidth(width) - padding.horizontal,
    );
    final innerHeight = max
        ? super.computeMaxIntrinsicHeight(innerWidth)
        : super.computeMinIntrinsicHeight(innerWidth);
    final height = innerHeight + padding.vertical;
    return outer.hasInfiniteHeight ? height : outer.constrainHeight(height);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    if (!_hasLayout) return super.computeDryLayout(constraints);
    final padding = _padding;
    final outer = _outerConstraints(constraints);
    final inner =
        child?.getDryLayout(_innerConstraints(outer, padding)) ?? Size.zero;
    return outer.constrain(padding.inflateSize(inner));
  }

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    if (!_hasLayout) return super.computeDryBaseline(constraints, baseline);
    final box = child;
    if (box == null) return null;
    final padding = _padding;
    final outer = _outerConstraints(constraints);
    final inner = _innerConstraints(outer, padding);
    final distance = box.getDryBaseline(inner, baseline);
    if (distance == null) return null;
    final childSize = box.getDryLayout(inner);
    final outerSize = outer.constrain(padding.inflateSize(childSize));
    return distance + _childOffset(outerSize, childSize, padding).dy;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    final distance = super.computeDistanceToActualBaseline(baseline);
    return distance == null ? null : distance + _childOff.dy;
  }

  @override
  void performLayout() {
    if (!_hasLayout) {
      _childOff = Offset.zero;
      super.performLayout();
      return;
    }
    final padding = _padding;
    final outer = _outerConstraints(constraints);
    final box = child;
    box?.layout(_innerConstraints(outer, padding), parentUsesSize: true);
    final childSize = box?.size ?? Size.zero;
    size = outer.constrain(padding.inflateSize(childSize));
    _childOff = box == null
        ? Offset.zero
        : _childOffset(size, childSize, padding);
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final scale = _pressTransform;
    if (scale != null) transform.multiply(scale);
    transform.translateByDouble(_childOff.dx, _childOff.dy, 0, 1);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final c = child;
    if (c == null) return false;
    if (_pressTransform case final transform?) {
      transform.translateByDouble(_childOff.dx, _childOff.dy, 0, 1);
      return result.addWithPaintTransform(
        transform: transform,
        position: position,
        hitTest: (result, position) => c.hitTest(result, position: position),
      );
    }
    return _childOff == Offset.zero
        ? c.hitTest(result, position: position)
        : result.addWithPaintOffset(
            offset: _childOff,
            position: position,
            hitTest: (result, position) =>
                c.hitTest(result, position: position),
          );
  }

  @override
  bool tick(Duration ts) {
    if (!attached) return false;
    final dt = _lastTs == null ? 0 : (ts - _lastTs!).inMicroseconds;
    _lastTs = ts;
    var keep = false, changed = false;

    if ((_fadeRaw - _fadeTgt).abs() > 1e-4) {
      if (dt > 0) _fadeRaw = _step(_fadeRaw, _fadeTgt, dt / 165000);
      if ((_fadeRaw - _fadeTgt).abs() <= 1e-4) {
        _fadeRaw = _fadeVal = _fadeTgt;
        if (_fadeTgt == 0 && !_hovered) {
          _cursor = null;
          _dead = false;
        }
      } else {
        _fadeVal = _ease(_fadeRaw, _fadeTgt);
        keep = true;
      }
      changed = true;
    }
    if (_gradT < 1) {
      if (dt > 0) {
        final dur = math.max(1, _w.backgroundDuration.inMicroseconds);
        _gradT = math.min(1, _gradT + dt / dur);
        _dispGrad = Gradient.lerp(
          _fromGrad,
          _targetGrad,
          _kCurve.transform(_gradT),
        );
      }
      if (_gradT >= 1) {
        _dispGrad = _targetGrad;
        _fromGrad = null;
      } else {
        keep = true;
      }
      changed = true;
    }
    final pt = targetPressScale;
    if ((_press - pt).abs() > 1e-4) {
      if (dt > 0) _press = _step(_press, pt, (dt / 90000) * 0.03);
      if ((_press - pt).abs() <= 1e-4) {
        _press = pt;
      } else {
        keep = true;
      }
      changed = true;
    }
    if (changed) markNeedsPaint();
    if (!keep) _lastTs = null;
    return keep;
  }

  @override
  MouseCursor get cursor => MouseCursor.defer;
  @override
  bool get validForMouseTracker => attached;
  @override
  PointerEnterEventListener? get onEnter =>
      _trackHover ? (e) => _setHover(e.localPosition, true) : null;
  @override
  PointerExitEventListener? get onExit =>
      _trackHover ? (_) => _setHover(null, false) : null;

  bool _inDeadZone(Offset p, double r) =>
      p.dx > r && size.width - p.dx > r && p.dy > r && size.height - p.dy > r;

  void _setHover(Offset? pos, bool enter) {
    if (pos == null) {
      _hovered = _dead = false;
      if (_still) {
        _fadeRaw = _fadeTgt = _fadeVal = 0;
        _cursor = null;
      } else if (_fadeRaw > 0 || _fadeTgt > 0) {
        _fadeTgt = 0;
        _schedule();
      } else {
        _cursor = null;
      }
      markNeedsPaint();
      return;
    }
    final s = _style;
    final dead =
        _w.scale == SpecularScale.surface &&
        hasSize &&
        s != null &&
        _inDeadZone(pos, _ensureSpecMetrics(size, s).radius + 12);
    final prev = _cursor;
    final skip =
        (dead && _dead) ||
        (prev != null && (pos - prev).distanceSquared < 0.56);
    if (!enter && _hovered && skip) return;
    _dead = dead;
    _hovered = true;
    _cursor = pos;
    if (_still) {
      _fadeRaw = _fadeTgt = _fadeVal = 1;
    } else if (_fadeTgt != 1 || _fadeRaw < 1) {
      _fadeTgt = 1;
      _schedule();
    }
    markNeedsPaint();
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) return false;
    final hit = hitTestChildren(result, position: position);
    if (_trackHover || (_style != null && _w.supportsPressScale)) {
      result.add(BoxHitTestEntry(this, position));
    }
    return hit;
  }

  @override
  void handleEvent(PointerEvent event, BoxHitTestEntry entry) {
    if (_trackHover && event is PointerHoverEvent) {
      _setHover(event.localPosition, false);
      return;
    }
    if (_style == null || !_w.supportsPressScale) return;
    final next = event is PointerDownEvent
        ? true
        : (event is PointerUpEvent || event is PointerCancelEvent
              ? false
              : null);
    if (next == null || next == _down) return;
    _down = next;
    if (_still) {
      _press = targetPressScale;
      markNeedsPaint();
    } else {
      _schedule();
    }
  }

  RRect _geom(Size sz, bool rim) {
    if (_geomSz != sz) {
      _geomSz = sz;
      _clipRR = _rimRR = null;
    }
    final rect = Offset.zero & sz;
    return rim
        ? (_rimRR ??= _rrectFor(rect, _w.borderRadius, _w.shape, 1))
        : (_clipRR ??= _rrectFor(rect, _w.borderRadius, _w.shape, 0));
  }

  void _strokeRR(Canvas c, RRect rr, ui.Shader sh, [double sw = 1]) {
    _strokeP
      ..strokeWidth = sw
      ..shader = sh;
    c.drawRRect(rr, _strokeP);
  }

  void _paintBg(Canvas c, Size sz, ThemeSurfaceStyle s) {
    final w = _w, sw = w.outsetShadows;
    if (sw != null && sw.isNotEmpty) {
      paintOpticalOutsetShadows(
        c,
        sz,
        borderRadius: w.borderRadius,
        shadows: sw,
        shape: w.shape,
      );
    }
    if ((w._bits & 16) != 0 && w.leftSelectionGlowAlphaScale > 0) {
      final a = (s.selectedRadialGlow.a * w.leftSelectionGlowAlphaScale).clamp(
        0.0,
        1.0,
      );
      final g = _a(s.selectedRadialGlow, a);
      _fillP.shader = _rSh(
        Offset.zero,
        64,
        [g, _a(g, g.a * 0.30), _a(g, 0)],
        const [0.0, 0.55, 1.0],
      );
      c
        ..save()
        ..clipRRect(_geom(sz, false))
        ..translate(0, sz.height * 0.5)
        ..scale(1, math.max(sz.height, 16) / 64)
        ..drawRect(const Rect.fromLTRB(-64, -64, 64, 64), _fillP)
        ..restore();
    }
    if (_dispGrad case final grad?) {
      _fillP.shader = grad.createShader(Offset.zero & sz);
      c.drawRRect(_geom(sz, false), _fillP);
    }
  }

  void _paintFg(Canvas c, Size sz, ThemeSurfaceStyle s, double op) {
    final w = _w, br = w.borderRadius, bits = w._bits;
    final circle = w.shape == BoxShape.circle;
    var clippedGap = false;
    if (w.topBorderGap?.value case final gap? when !circle && sz.width > 0) {
      final gL = gap.left.clamp(0.0, sz.width);
      final gR = gap.right.clamp(gL, sz.width);
      if (gR > gL) {
        final clip = _Cache._clip
          ..reset()
          ..fillType = PathFillType.evenOdd
          ..addRect(Rect.fromLTRB(-2, -2, sz.width + 2, sz.height + 2))
          ..addRect(Rect.fromLTRB(gL, -2, gR, 2.0));
        c
          ..save()
          ..clipPath(clip);
        clippedGap = true;
      }
    }
    if ((bits & 1) != 0) {
      final custom =
          w.staticRimTopColor != null || w.staticRimBottomColor != null;
      final cols = custom
          ? [
              w.staticRimTopColor ?? s.rimTopColor,
              w.staticRimBottomColor ?? s.rimColors[2],
            ]
          : s.rimColors;
      _strokeRR(
        c,
        _geom(sz, true),
        _vSh(sz.height, cols, custom ? null : const [0.0, 0.38, 1.0]),
      );
    }
    if ((bits & 4) != 0 && !circle && sz.width > 12) {
      final l = math.max(br.topLeft.x * 0.7, 3.0);
      final r = math.max(br.topRight.x * 0.7, 3.0);
      if (sz.width - l - r > 4) {
        _lineP.color = w.innerTopHighlightColor ?? s.innerTopHighlightColor;
        c.drawLine(Offset(l, 1.25), Offset(sz.width - r, 1.25), _lineP);
      }
    }
    if ((bits & 2) != 0 && !circle && sz.width > 48) {
      final l = math.max(br.topLeft.x, sz.width * 0.05);
      final r = math.max(br.topRight.x, sz.width * 0.05);
      if (sz.width - l - r > 16) {
        final f = s.topHighlightFlankColor, cl = _a(f, 0);
        final p1 = Offset(l, 0.5), p2 = Offset(sz.width - r, 0.5);
        _strokeP
          ..strokeWidth = 1
          ..shader = ui.Gradient.linear(
            p1,
            p2,
            [cl, f, s.topHighlightColor, f, cl],
            const [0.0, 0.24, 0.50, 0.76, 1.0],
          );
        c.drawLine(p1, p2, _strokeP);
      }
    }
    if ((bits & 8) != 0 && !circle) {
      final outline = [s.selectedOutlineTop, s.selectedOutlineBottom];
      _strokeRR(c, _geom(sz, true), _vSh(sz.height, outline));
      final cy = sz.height * 0.5, sy = math.max(sz.height * 0.92, 18.0) / 28.0;
      _arcMat[5] = sy;
      _arcMat[13] = cy * (1 - sy);
      final sh = _rSh(Offset(0, cy), 28, s.selectedArcColors, const [
        0.0,
        0.28,
        0.62,
        0.86,
        1.0,
      ], _arcMat);
      _strokeRR(c, _rrectFor(Offset.zero & sz, br, w.shape, 1.6), sh, 1.6);
    }
    if (op > 0.001) _paintSpecular(c, sz, s, op);
    if (clippedGap) c.restore();
  }

  void _paintContent(PaintingContext ctx, Offset off) {
    final s = _style!, w = _w, sz = size, bits = w._bits;
    final moved = off != Offset.zero;
    final hasBg =
        _dispGrad != null ||
        (w.outsetShadows?.isNotEmpty ?? false) ||
        ((bits & 16) != 0 && w.leftSelectionGlowAlphaScale > 0);
    if (hasBg) {
      final c = ctx.canvas;
      if (moved) {
        c
          ..save()
          ..translate(off.dx, off.dy);
      }
      _paintBg(c, sz, s);
      if (moved) c.restore();
    }
    if (child case final ch?) ctx.paintChild(ch, off + _childOff);
    final op = w.enabled ? (_sync?.opacity.value ?? _fadeVal) : 0.0;
    if ((bits & 15) != 0 || op > 0.001) {
      final c = ctx.canvas;
      if (moved) {
        c
          ..save()
          ..translate(off.dx, off.dy);
      }
      _paintFg(c, sz, s, op);
      if (moved) c.restore();
    }
  }

  Matrix4? get _pressTransform {
    if (_style == null || (_press - 1).abs() <= 1e-4 || size.isEmpty) {
      return null;
    }
    final center = size.center(Offset.zero);
    return Matrix4.identity()
      ..translateByDouble(center.dx, center.dy, 0, 1)
      ..scaleByDouble(_press, _press, 1, 1)
      ..translateByDouble(-center.dx, -center.dy, 0, 1);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_style == null || size.isEmpty) {
      if (child case final c?) context.paintChild(c, offset + _childOff);
      return;
    }
    if (_pressTransform case final transform?) {
      context.pushTransform(needsCompositing, offset, transform, _paintContent);
    } else {
      _paintContent(context, offset);
    }
  }

  void _paintSpecular(Canvas canvas, Size sz, ThemeSurfaceStyle s, double op) {
    final sync = _sync;
    final g = sync?.globalPointer.value;
    final cur = sync != null ? (g == null ? null : globalToLocal(g)) : _cursor;
    if (cur == null) return;
    final m = _ensureSpecMetrics(sz, s);
    final inRange = _inSpecularRange(cur, sz, m);
    if (_w.scale == SpecularScale.surface &&
        m.surfaceGlowAlpha <= 0 &&
        !inRange) {
      return;
    }
    if (sync != null) {
      _syncInRange = inRange;
      _syncActive = inRange || m.restRimAlpha > 0;
      _lastSyncOp = op;
    }
    if (m.surfaceGlowAlpha > 0) {
      _washCols[0] = _a(_washC!, m.surfaceGlowAlpha * op);
      _washCols[1] = Color.fromRGBO(255, 255, 255, 0.022 * op);
      _washCols[2] = _a(_washC!, 0);
      final wr = m.radius * (_w.scale == SpecularScale.micro ? 1.1 : 1.05);
      _fillP.shader = _rSh(cur, wr, _washCols, const [0.0, 0.56, 1.0]);
      canvas.drawRRect(_geom(sz, false), _fillP);
    }
    final brr = m.strokeWidth == 1
        ? _geom(sz, true)
        : _rrectFor(Offset.zero & sz, _w.borderRadius, _w.shape, m.strokeWidth);
    if (m.restRimAlpha > 0) {
      if (_restSh == null || _restSz != sz || _restOp != op) {
        _restSz = sz;
        _restOp = op;
        _restCols[0] = _a(const Color(0xFFFFFFFF), m.restRimAlpha * op);
        _restCols[1] = _a(const Color(0xFFFFFFFF), m.restRimAlpha * 0.35 * op);
        _restSh = _vSh(sz.height, _restCols);
      }
      _strokeRR(canvas, brr, _restSh!, m.strokeWidth);
    }
    _specCols[0] = _a(_peakC!, m.peakAlpha * op);
    _specCols[1] = _a(_midC!, m.midAlpha * op);
    _specCols[2] = _specCols[3] = _clearC!;
    final spec = _rSh(cur, m.radius, _specCols, const [0.0, 0.42, 0.74, 1.0]);
    _strokeRR(canvas, brr, spec, m.strokeWidth);
  }
}

// ---------------------------------------------------------------------------
// Unrolled polar-angle LUT + single shared sweep shader OpticalRunningBorder
// ---------------------------------------------------------------------------

final class _RRectAngleLut {
  static const _slots = 256, _twoPi = math.pi * 2.0, _invTwoPi = 1.0 / _twoPi;

  _RRectAngleLut(this.sz, this.br, this.rrect)
    : halfW = sz.width * 0.5,
      halfH = sz.height * 0.5,
      sy = sz.height / sz.width {
    final l = rrect.left, t = rrect.top, r = rrect.right, b = rrect.bottom;
    final w = math.max(0.0, r - l), h = math.max(0.0, b - t);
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
  });
  final bool running, focused;
  final BorderRadius borderRadius;
  final Widget child;
  static const period = Duration(milliseconds: 3800);

  @override
  State<OpticalRunningBorder> createState() => _OpticalRunningBorderState();
}

class _OpticalRunningBorderState extends State<OpticalRunningBorder> {
  final _loop = StepLoop(OpticalRunningBorder.period);
  bool _still = false;
  _RunningBorderPainter? _painter;

  void _sync() {
    _still = MediaQuery.disableAnimationsOf(context);
    if (widget.running && !_still && ThemeSurfaceStyle.current != null) {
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
    if (old.running != widget.running) _sync();
  }

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ThemeSurfaceStyle.current;
    _sync();
    if (s == null) {
      _painter = null;
      return widget.child;
    }
    final active = widget.running || widget.focused;
    final animated = widget.running && !_still;
    _RunningBorderPainter? p;
    if (!active) {
      _painter = null;
    } else {
      p = _painter;
      if (p == null ||
          !identical(p.style, s) ||
          p.running != widget.running ||
          p.focused != widget.focused ||
          p.still != _still ||
          p.br != widget.borderRadius) {
        p = _painter = _RunningBorderPainter(
          s,
          _loop,
          widget.running,
          widget.focused,
          _still,
          widget.borderRadius,
        );
      }
    }
    // Keep a constant widget topology across idle/focused/running transitions
    // so child elements, RenderOpticalBox state, and BackdropFilter layers are
    // never unmounted; toggle composited repaint boundaries dynamically only
    // while the running sweep is actively animating.
    return _OpticalBoundary(
      enabled: animated,
      child: CustomPaint(
        foregroundPainter: p,
        child: _OpticalBoundary(enabled: animated, child: widget.child),
      ),
    );
  }
}

class _OpticalBoundary extends SingleChildRenderObjectWidget {
  const _OpticalBoundary({required this.enabled, required super.child});
  final bool enabled;

  @override
  _RenderOpticalBoundary createRenderObject(BuildContext context) =>
      _RenderOpticalBoundary(enabled);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderOpticalBoundary renderObject,
  ) {
    renderObject.enabled = enabled;
  }
}

class _RenderOpticalBoundary extends RenderProxyBox {
  _RenderOpticalBoundary(this._enabled);
  bool _enabled;

  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
    parent?.markNeedsPaint();
  }

  @override
  bool get isRepaintBoundary => _enabled;
}

class _RunningBorderPainter extends CustomPainter {
  _RunningBorderPainter(
    this.style,
    this.loop,
    this.running,
    this.focused,
    this.still,
    this.br,
  ) : super(repaint: running && !still ? loop : null);

  final ThemeSurfaceStyle style;
  final StepLoop loop;
  final bool running, focused, still;
  final BorderRadius br;

  static final _lutCache = <(Size, BorderRadius), _RRectAngleLut>{};
  static _RRectAngleLut _cachedLut(Size size, BorderRadius br) {
    final key = (size, br);
    return _lutCache[key] ??= (() {
      if (_lutCache.length >= 8) _lutCache.clear();
      return _RRectAngleLut(
        size,
        br,
        br.toRRect(Offset.zero & size).deflate(0.6),
      );
    })();
  }

  final _stops = Float32List(8);
  final _mat = Float64List(16)
    ..[10] = 1
    ..[15] = 1;
  final _baseP = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1;
  final _haloP = Paint()
    ..color = const Color(0x88FFFFFF)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.6
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.8);
  final _beamP = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.3;
  _RRectAngleLut? _lut;
  Size? _baseSz;
  RRect? _staticRR;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    if (running && !still) {
      var lut = _lut;
      if (lut == null ||
          lut.sz != size ||
          (!identical(lut.br, br) && lut.br != br)) {
        lut = _lut = _cachedLut(size, br);
        _mat[12] = lut.halfW;
        _mat[13] = lut.halfH;
      }
      if (_baseSz != size) {
        _baseSz = size;
        final cols = [style.composerRimTop, style.composerRimBottom];
        _baseP
          ..strokeWidth = 1
          ..shader = _vSh(size.height, cols);
      }
      canvas.drawRRect(lut.rrect, _baseP);
      if (lut.total <= 0) return;

      final u = loop.value - 0.375;
      final base = (u - u.floor()) * 256.0;
      final bi = base.toInt(), bf = base - bi;
      final rad = lut.rad, norm = lut.norm;
      final tailA = rad[bi] + (rad[bi + 1] - rad[bi]) * bf;
      final tailN = norm[bi] + (norm[bi + 1] - norm[bi]) * bf;
      double sample(double o) {
        final s = base + o, si = s.toInt();
        return norm[si] + (norm[si + 1] - norm[si]) * (s - si) - tailN;
      }

      _stops[0] = 0;
      _stops[1] = sample(19.2);
      _stops[2] = sample(43.2);
      _stops[3] = sample(69.12);
      _stops[4] = sample(82.56);
      _stops[5] = sample(90.24);
      _stops[6] = sample(94.56);
      _stops[7] = sample(96.0);
      final cosA = math.cos(tailA), sinA = math.sin(tailA), sy = lut.sy;
      _mat
        ..[0] = cosA
        ..[1] = sinA * sy
        ..[4] = -sinA
        ..[5] = cosA * sy;
      final sh = ui.Gradient.sweep(
        Offset.zero,
        style.runningBeamColors,
        _stops,
        TileMode.clamp,
        0,
        math.pi * 2.0,
        _mat,
      );
      _haloP.shader = sh;
      canvas.drawRRect(lut.rrect, _haloP);
      _beamP.shader = sh;
      canvas.drawRRect(lut.rrect, _beamP);
      return;
    }

    if (running || focused) {
      if (_baseSz != size) {
        _baseSz = size;
        _staticRR = br.toRRect(Offset.zero & size).deflate(0.6);
        final cols = running
            ? [
                _a(style.focusedRingTopColor, 0.42),
                _a(style.focusedRingBottomColor, 0.18),
              ]
            : [style.focusedRingTopColor, style.focusedRingBottomColor];
        _baseP
          ..strokeWidth = running ? 1.25 : 1
          ..shader = _vSh(size.height, cols);
      }
      canvas.drawRRect(_staticRR!, _baseP);
    }
  }

  @override
  bool shouldRepaint(_RunningBorderPainter o) =>
      o.style != style ||
      o.running != running ||
      o.focused != focused ||
      o.still != still ||
      o.br != br;
}
