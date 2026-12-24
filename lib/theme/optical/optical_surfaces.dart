part of '../theme_optical_widgets.dart';

/// Clips [child] to [borderRadius] (optionally inset by [inset]) while keeping
/// rounded-rect clips on the GPU analytic path and keeping widget-tree depth
/// constant so animating corners (e.g. `topLeft` 0 ↔ 16) never unmounts [child].
///
/// A tabbed card with a square top-left corner and three equal circular corners
/// is decomposed into the exact intersection of two uniform-radius rounded
/// rects when the box is at least `2 * r` wide and tall, avoiding CPU mask
/// uploads with zero corner anti-aliasing overlap.
class OpticalRRectClip extends SingleChildRenderObjectWidget {
  const OpticalRRectClip({
    super.key,
    required this.borderRadius,
    this.inset = EdgeInsets.zero,
    this.clipBehavior = Clip.antiAlias,
    required Widget super.child,
  });

  final BorderRadius borderRadius;
  final EdgeInsets inset;
  final Clip clipBehavior;

  static double? _squareTopLeftRadius(BorderRadius br) {
    final tr = br.topRight;
    if (br.topLeft != Radius.zero || tr.x != tr.y || tr.x <= 0) return null;
    return tr == br.bottomLeft && tr == br.bottomRight ? tr.x : null;
  }

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderOpticalRRectClip(borderRadius, inset, clipBehavior);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderOpticalRRectClip)
      ..borderRadius = borderRadius
      ..inset = inset
      ..clipBehavior = clipBehavior;
  }
}

class _RenderOpticalRRectClip extends RenderProxyBox {
  _RenderOpticalRRectClip(this._borderRadius, this._inset, this._clipBehavior);

  BorderRadius _borderRadius;
  EdgeInsets _inset;
  Clip _clipBehavior;

  final _outerClip = LayerHandle<ClipRRectLayer>();
  final _innerClip = LayerHandle<ClipRRectLayer>();
  final _rectClip = LayerHandle<ClipRectLayer>();

  @visibleForTesting
  bool get debugUsesDualAnalyticClip =>
      _clipBehavior != Clip.none &&
      OpticalRRectClip._squareTopLeftRadius(_borderRadius) != null;

  set borderRadius(BorderRadius value) {
    if (_borderRadius == value) return;
    _borderRadius = value;
    markNeedsPaint();
  }

  set inset(EdgeInsets value) {
    if (_inset == value) return;
    _inset = value;
    markNeedsPaint();
  }

  set clipBehavior(Clip value) {
    if (_clipBehavior == value) return;
    _clipBehavior = value;
    markNeedsPaint();
  }

  void _clearLayers() {
    _outerClip.layer = null;
    _innerClip.layer = null;
    _rectClip.layer = null;
  }

  @override
  void detach() {
    _clearLayers();
    super.detach();
  }

  @override
  void dispose() {
    _clearLayers();
    super.dispose();
  }

  bool get _hasActiveClip =>
      _clipBehavior != Clip.none &&
      (_borderRadius != BorderRadius.zero || _inset != EdgeInsets.zero);

  Rect _clipRectFor(Size sz) => _inset.deflateRect(Offset.zero & sz);

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (_hasActiveClip) {
      final rect = _clipRectFor(size);
      if (rect.width <= 0 || rect.height <= 0 || !rect.contains(position)) {
        return false;
      }
      if (_borderRadius != BorderRadius.zero &&
          !_borderRadius.toRRect(rect).contains(position)) {
        return false;
      }
    }
    return super.hitTest(result, position: position);
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      _hasActiveClip ? _clipRectFor(size) : null;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) {
      _clearLayers();
      return;
    }
    if (!_hasActiveClip) {
      _clearLayers();
      super.paint(context, offset);
      return;
    }
    final rect = _clipRectFor(size);
    if (rect.width <= 0 || rect.height <= 0) {
      _clearLayers();
      return;
    }
    if (_borderRadius == BorderRadius.zero) {
      _outerClip.layer = null;
      _innerClip.layer = null;
      _rectClip.layer = context.pushClipRect(
        needsCompositing,
        offset,
        rect,
        super.paint,
        clipBehavior: _clipBehavior,
        oldLayer: _rectClip.layer,
      );
      return;
    }
    _rectClip.layer = null;
    final sqR = OpticalRRectClip._squareTopLeftRadius(_borderRadius);
    if (sqR != null && rect.width >= sqR * 2 && rect.height >= sqR * 2) {
      final cr = Radius.circular(sqR);
      final outer = RRect.fromRectAndRadius(
        Rect.fromLTRB(rect.left - sqR, rect.top, rect.right, rect.bottom),
        cr,
      );
      final inner = RRect.fromRectAndRadius(
        Rect.fromLTRB(rect.left, rect.top - sqR, rect.right + sqR, rect.bottom),
        cr,
      );
      if (needsCompositing) {
        _outerClip.layer = context.pushClipRRect(
          true,
          offset,
          rect,
          outer,
          (innerContext, innerOffset) {
            _innerClip.layer = innerContext.pushClipRRect(
              true,
              innerOffset,
              rect,
              inner,
              super.paint,
              clipBehavior: _clipBehavior,
              oldLayer: _innerClip.layer,
            );
          },
          clipBehavior: _clipBehavior,
          oldLayer: _outerClip.layer,
        );
      } else {
        _outerClip.layer = null;
        _innerClip.layer = null;
        final canvas = context.canvas..save();
        final saveLayer = _clipBehavior == Clip.antiAliasWithSaveLayer;
        final aa = _clipBehavior != Clip.hardEdge;
        if (saveLayer) {
          canvas.saveLayer(rect.shift(offset), Paint());
        }
        canvas
          ..clipRRect(outer.shift(offset), doAntiAlias: aa)
          ..clipRRect(inner.shift(offset), doAntiAlias: aa);
        super.paint(context, offset);
        if (saveLayer) {
          canvas.restore();
        }
        canvas.restore();
      }
      return;
    }
    _innerClip.layer = null;
    _outerClip.layer = context.pushClipRRect(
      needsCompositing,
      offset,
      rect,
      _borderRadius.toRRect(rect),
      super.paint,
      clipBehavior: _clipBehavior,
      oldLayer: _outerClip.layer,
    );
  }
}

enum _GlowKind { backdrop, cardFrosted, cardMatte, dialogAura }

final class _GlowEntry {
  _GlowEntry(this.image) : byteSize = image.width * image.height * 4;
  final ui.Image image;
  final int byteSize;
}

/// Low-resolution baked texture atlas for large low-frequency optical gradients
/// (full-window 4-blob ambient backdrop and large island card frosted surface +
/// top radial aura). Because Porter-Duff srcOver in premultiplied alpha is
/// associative and these gradients span 170–1300px with gentle alpha curves,
/// baking them to compact 128–256px textures (<1 MB total) collapses 4–5
/// full-screen per-frame elliptic-radial fragment passes into 1 L2-cache-hot
/// bilinear texture fetch while keeping rounded corners 100% vector-sharp.
final class _GlowAtlas {
  static const _maxEntries = 10;
  static const _maxShaders = 16;

  static final _entries = <Object, _GlowEntry>{};
  static final _shaders = <Object, ui.ImageShader>{};
  static final _retiredShaders = _RetireQueue<ui.Shader>((sh) => sh.dispose());
  static var _totalBytes = 0;

  static bool get hasCachedTextures =>
      _entries.isNotEmpty || _shaders.isNotEmpty || _scrimShader != null;

  static ({int entries, int shaders, int totalBytes}) stats() => (
    entries: _entries.length,
    shaders: _shaders.length,
    totalBytes: _totalBytes,
  );

  static void _retireShader(ui.Shader sh) => _retiredShaders.retire(sh);

  static void _flushShaders() => _retiredShaders.flush();

  static void _evictOldestEntry() {
    if (_entries.isEmpty) return;
    final k = _entries.keys.first;
    final removed = _entries.remove(k)!;
    _totalBytes -= removed.byteSize;
    _dropShadersFor(k);
    _ShadowAtlas._retire(removed.image);
  }

  static void _dropShadersFor(Object entryKey) {
    final dead = <Object>[];
    for (final k in _shaders.keys) {
      if (k is (Object, int, int) && k.$1 == entryKey) dead.add(k);
    }
    for (final k in dead) {
      final sh = _shaders.remove(k);
      if (sh != null) _retireShader(sh);
    }
  }

  static _GlowEntry? getOrBake(
    Object key,
    int texW,
    int texH,
    double srcW,
    double srcH,
    void Function(Canvas, double, double) draw,
  ) {
    _ShadowAtlas._ensureThemeHook();
    final hit = _entries.remove(key);
    if (hit != null) {
      _entries[key] = hit;
      return hit;
    }
    try {
      final rec = ui.PictureRecorder();
      final bc = Canvas(rec)..scale(texW / srcW, texH / srcH);
      draw(bc, srcW, srcH);
      final pic = rec.endRecording();
      final ui.Image img;
      try {
        img = pic.toImageSync(texW, texH);
      } finally {
        pic.dispose();
      }
      while (_entries.length >= _maxEntries) {
        _evictOldestEntry();
      }
      final entry = _GlowEntry(img);
      _entries[key] = entry;
      _totalBytes += entry.byteSize;
      _MotionHub.syncObserver();
      return entry;
    } catch (_) {
      return null;
    }
  }

  static ui.ImageShader shaderFor(
    Object entryKey,
    ui.Image img,
    double w,
    double h,
  ) {
    final sKey = (entryKey, (w * 2).round(), (h * 2).round());
    final hit = _shaders.remove(sKey);
    if (hit != null) {
      _shaders[sKey] = hit;
      return hit;
    }
    while (_shaders.length >= _maxShaders) {
      final old = _shaders.remove(_shaders.keys.first);
      if (old != null) _retireShader(old);
    }
    final m = Float64List(16)
      ..[0] = w / img.width
      ..[5] = h / img.height
      ..[10] = 1.0
      ..[15] = 1.0;
    final sh = ui.ImageShader(
      img,
      TileMode.clamp,
      TileMode.clamp,
      m,
      filterQuality: FilterQuality.low,
    );
    _shaders[sKey] = sh;
    return sh;
  }

  static ui.Shader? _scrimShader;
  static (ThemeSurfaceStyle, double)? _scrimKey;

  static ui.Shader? scrimShaderFor(ThemeSurfaceStyle style) {
    final h = style.backdropTopScrimHeight;
    final cols = style.backdropTopScrimColors;
    if (h <= 0 || cols.length < 2) return null;
    _ShadowAtlas._ensureThemeHook();
    final key = (style, h);
    if (_scrimShader != null && _scrimKey == key) return _scrimShader;
    if (_scrimShader case final prev?) _retireShader(prev);
    _scrimKey = key;
    final sh = _scrimShader = _vSh(h, cols, style.backdropTopScrimStops);
    _MotionHub.syncObserver();
    return sh;
  }

  static void clear({bool flush = false}) {
    if (_scrimShader case final scrim?) {
      _scrimShader = null;
      _scrimKey = null;
      _retireShader(scrim);
    }
    if (_shaders.isNotEmpty) {
      final shaders = _shaders.values.toList(growable: false);
      _shaders.clear();
      for (final sh in shaders) {
        _retireShader(sh);
      }
    }
    if (_entries.isNotEmpty) {
      final entries = _entries.values.toList(growable: false);
      _entries.clear();
      _totalBytes = 0;
      for (final e in entries) {
        _ShadowAtlas._retire(e.image);
      }
    } else {
      _totalBytes = 0;
    }
    if (flush) {
      _flushShaders();
      _ShadowAtlas._flushDisposals();
    }
    _MotionHub.syncObserver();
  }
}

@visibleForTesting
({int entries, int shaders, int totalBytes}) debugOpticalGlowCacheStats() =>
    _GlowAtlas.stats();

@visibleForTesting
void debugClearOpticalGlowCache({bool flush = false}) =>
    _GlowAtlas.clear(flush: flush);

/// Horizontal ambient-glow layout of [OpticalAmbientBackdrop] matching the
/// main window's sidebar / conversation / side-panel order.
enum OpticalBackdropArrangement {
  sidebarChatPanel,
  sidebarPanelChat,
  panelChatSidebar,
  chatPanelSidebar,
}

class _GlowPainter extends CustomPainter {
  const _GlowPainter(
    this.style,
    this.kind, {
    this.fillTop,
    this.fillBottom,
    this.borderRadius,
    this.arrangement = OpticalBackdropArrangement.sidebarChatPanel,
  });
  final ThemeSurfaceStyle style;
  final _GlowKind kind;
  final Color? fillTop, fillBottom;
  final BorderRadius? borderRadius;
  final OpticalBackdropArrangement arrangement;

  static final _shaderP = Paint();
  static final _blitP = Paint()..filterQuality = FilterQuality.low;
  static final _blitShaderP = Paint()..filterQuality = FilterQuality.low;
  // (fx, fy, rxF, minRx, ryF, minRy, stop) for the 4 ambient blobs:
  // [0] conversation top accent, [1] sidebar indigo-violet glow,
  // [2] side-panel cool-blue glow, [3] conversation bottom violet glow.
  // The two right-sidebar layouts are exact horizontal mirrors (x -> 1 - x).
  static const _bgSidebarChatPanel = [
    (0.50, -48.0, 0.56, 460.0, 0.44, 320.0, 0.74),
    (0.14, 0.08, 0.42, 460.0, 0.48, 320.0, 0.72),
    (0.84, 0.12, 0.44, 480.0, 0.50, 340.0, 0.74),
    (0.52, 0.96, 0.36, 400.0, 0.42, 280.0, 0.74),
  ];
  static const _bgSidebarPanelChat = [
    (0.76, -48.0, 0.48, 420.0, 0.44, 320.0, 0.74),
    (0.14, 0.08, 0.35, 400.0, 0.48, 320.0, 0.72),
    (0.42, 0.14, 0.28, 340.0, 0.46, 310.0, 0.74),
    (0.76, 0.96, 0.36, 400.0, 0.42, 280.0, 0.74),
  ];

  bool get _mirrored =>
      arrangement == OpticalBackdropArrangement.panelChatSidebar ||
      arrangement == OpticalBackdropArrangement.chatPanelSidebar;

  List<(double, double, double, double, double, double, double)> get _bg =>
      switch (arrangement) {
        OpticalBackdropArrangement.sidebarChatPanel ||
        OpticalBackdropArrangement.panelChatSidebar => _bgSidebarChatPanel,
        OpticalBackdropArrangement.sidebarPanelChat ||
        OpticalBackdropArrangement.chatPanelSidebar => _bgSidebarPanelChat,
      };

  void _fillShape(Canvas c, Rect rect, RRect? rr, ui.Shader sh) =>
      _withShader(_shaderP, sh, () {
        rr != null ? c.drawRRect(rr, _shaderP) : c.drawRect(rect, _shaderP);
      });

  void _paintBackdropBlobs(Canvas c, double w, double h) {
    final rect = Rect.fromLTWH(0, 0, w, h);
    final mirrored = _mirrored;
    for (var i = 0; i < _bg.length; i++) {
      final (fx, fy, rxF, mRx, ryF, mRy, st) = _bg[i];
      final col = style.ambientColors[i];
      final rx = math.max(w * rxF, mRx), ry = math.max(h * ryF, mRy);
      if (rx <= 0 || ry <= 0 || col.a <= 0) continue;
      final x = w * (mirrored ? 1.0 - fx : fx), y = fy < 0 ? fy : h * fy;
      final ex = rx * st + 2.0, ey = ry * st + 2.0;
      final vis = rect.intersect(Rect.fromLTRB(x - ex, y - ey, x + ex, y + ey));
      if (vis.isEmpty) continue;
      final cl = _a(col, 0);
      _withShader(
        _shaderP,
        createEllipticRadialShader(
          Offset(x, y),
          rx,
          ry,
          [col, cl, cl],
          [0, st, 1],
        ),
        () => c.drawRect(vis, _shaderP),
      );
    }
  }

  void _paintCardLayer(Canvas c, double w, double h, RRect? rr) {
    final rect = Rect.fromLTWH(0, 0, w, h);
    if (kind == _GlowKind.cardFrosted || kind == _GlowKind.cardMatte) {
      final f = kind == _GlowKind.cardFrosted;
      _fillShape(
        c,
        rect,
        rr,
        _vSh(
          h,
          f ? style.cardFrostedColors : style.cardSurfaceColors,
          f ? const [0.0, 0.40, 1.0] : const [0.0, 0.35, 1.0],
        ),
      );
    } else if (fillTop != null && fillBottom != null) {
      _fillShape(c, rect, rr, _vSh(h, [fillTop!, fillBottom!]));
    }
    final d = kind == _GlowKind.dialogAura;
    final col = style.cardTopAuraColor;
    final rx = math.max(w * (d ? 0.62 : 0.66), d ? 140.0 : 160.0);
    final ry = d ? 120.0 : 170.0, y = d ? -24.0 : -28.0, st = d ? 0.72 : 0.74;
    final auraBot = math.min(rect.bottom, y + ry * st + 2.0);
    if (col.a <= 0 || auraBot <= rect.top) return;
    final cl = _a(col, 0);
    final band = Rect.fromLTRB(rect.left, rect.top, rect.right, auraBot);
    _withShader(
      _shaderP,
      createEllipticRadialShader(
        Offset(w * 0.5, y),
        rx,
        ry,
        [col, cl, cl],
        [0, st, 1],
      ),
      () {
        if (rr != null) {
          c
            ..save()
            ..clipRect(band)
            ..drawRRect(rr, _shaderP)
            ..restore();
        } else {
          c.drawRect(band, _shaderP);
        }
      },
    );
  }

  @override
  void paint(Canvas c, Size sz) {
    if (sz.isEmpty || !sz.width.isFinite || !sz.height.isFinite) return;
    final rect = Offset.zero & sz, w = sz.width, h = sz.height;
    final rr = borderRadius?.toRRect(rect);
    final useAtlas = w >= 160 && h >= 120;

    if (kind == _GlowKind.backdrop) {
      var painted = false;
      if (useAtlas) {
        final wQ = (w / 32.0).round().clamp(5, 256);
        final hQ = (h / 32.0).round().clamp(4, 256);
        final key = (0, style, arrangement.index, wQ, hQ);
        final longSide = math.max(w, h);
        final scale = 160.0 / longSide;
        final texW = (w * scale).round().clamp(48, 160);
        final texH = (h * scale).round().clamp(48, 160);
        final entry = _GlowAtlas.getOrBake(
          key,
          texW,
          texH,
          wQ * 32.0,
          hQ * 32.0,
          _paintBackdropBlobs,
        );
        if (entry != null) {
          final img = entry.image;
          c.drawImageRect(
            img,
            Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
            rect,
            _blitP,
          );
          painted = true;
        }
      }
      if (!painted) _paintBackdropBlobs(c, w, h);
      if (_GlowAtlas.scrimShaderFor(style) case final scrim?) {
        _shaderP.shader = scrim;
        try {
          c.drawRect(
            Rect.fromLTWH(0, 0, w, math.min(style.backdropTopScrimHeight, h)),
            _shaderP,
          );
        } finally {
          _shaderP.shader = null;
        }
      }
      return;
    }

    if (useAtlas) {
      final wQ = (w / 32.0).round().clamp(5, 256);
      final hQ = (h / 32.0).round().clamp(4, 256);
      final key = (
        kind.index + 1,
        style,
        fillTop?.toARGB32() ?? 0,
        fillBottom?.toARGB32() ?? 0,
        wQ,
        hQ,
      );
      final texW = 64;
      final texH = (h / 6.0).ceil().clamp(48, 128);
      final entry = _GlowAtlas.getOrBake(
        key,
        texW,
        texH,
        wQ * 32.0,
        hQ * 32.0,
        (bc, sw, sh) => _paintCardLayer(bc, sw, sh, null),
      );
      if (entry != null) {
        final img = entry.image;
        if (rr != null) {
          _blitShaderP.shader = _GlowAtlas.shaderFor(key, img, w, h);
          try {
            c.drawRRect(rr, _blitShaderP);
          } finally {
            _blitShaderP.shader = null;
          }
        } else {
          c.drawImageRect(
            img,
            Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
            rect,
            _blitP,
          );
        }
        return;
      }
    }
    _paintCardLayer(c, w, h, rr);
  }

  @override
  bool shouldRepaint(_GlowPainter o) =>
      o.style != style ||
      o.kind != kind ||
      o.fillTop != fillTop ||
      o.fillBottom != fillBottom ||
      o.borderRadius != borderRadius ||
      o.arrangement != arrangement;
}

class OpticalAmbientBackdrop extends SingleChildRenderObjectWidget {
  const OpticalAmbientBackdrop({
    super.key,
    this.arrangement = OpticalBackdropArrangement.sidebarChatPanel,
    required Widget super.child,
  });

  final OpticalBackdropArrangement arrangement;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderOpticalAmbientBackdrop(ThemeSurfaceStyle.current, arrangement);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderOpticalAmbientBackdrop).update(
        ThemeSurfaceStyle.current,
        arrangement,
      );
}

class _RenderOpticalAmbientBackdrop extends RenderProxyBox {
  _RenderOpticalAmbientBackdrop(this._style, this._arrangement)
    : _painter = _style == null
          ? null
          : _GlowPainter(_style, _GlowKind.backdrop, arrangement: _arrangement);

  ThemeSurfaceStyle? _style;
  OpticalBackdropArrangement _arrangement;
  _GlowPainter? _painter;

  void update(
    ThemeSurfaceStyle? style,
    OpticalBackdropArrangement arrangement,
  ) {
    if (identical(_style, style) && _arrangement == arrangement) return;
    _style = style;
    _arrangement = arrangement;
    _painter = style == null
        ? null
        : _GlowPainter(style, _GlowKind.backdrop, arrangement: arrangement);
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final p = _painter;
    if (p != null && !size.isEmpty) {
      final c = context.canvas;
      if (offset != Offset.zero) {
        c.save();
        c.translate(offset.dx, offset.dy);
        p.paint(c, size);
        c.restore();
      } else {
        p.paint(c, size);
      }
    }
    super.paint(context, offset);
  }
}

class OpticalCardSurface extends StatelessWidget {
  const OpticalCardSurface({
    super.key,
    required this.style,
    this.frosted = true,
    this.borderRadius = BorderRadius.zero,
    this.clipChild = true,
    required this.child,
  });
  final ThemeSurfaceStyle style;
  final bool frosted, clipChild;
  final BorderRadius borderRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final hasRadius = borderRadius != BorderRadius.zero;
    return CustomPaint(
      painter: _GlowPainter(
        style,
        frosted ? _GlowKind.cardFrosted : _GlowKind.cardMatte,
        borderRadius: hasRadius ? borderRadius : null,
      ),
      child: clipChild && hasRadius
          ? OpticalRRectClip(borderRadius: borderRadius, child: child)
          : child,
    );
  }
}

class OpticalFrostedSurface extends StatelessWidget {
  const OpticalFrostedSurface({
    super.key,
    required this.borderRadius,
    required this.topColor,
    required this.bottomColor,
    required this.child,
    this.shadows,
    this.auraStyle,
    this.blurSigma = 0.0,
  });
  final BorderRadius borderRadius;
  final Color topColor, bottomColor;
  final List<BoxShadow>? shadows;
  final ThemeSurfaceStyle? auraStyle;
  final double blurSigma;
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
    final surface = blurSigma > 0
        ? BackdropFilter(filter: _Cache.blurFilter(blurSigma), child: fill)
        : fill;
    final clip = ClipRRect(borderRadius: borderRadius, child: surface);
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
    return SizedBox(
      height: 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            stops: const [0.0, 0.14, 0.86, 1.0],
            colors: [cl, line, line, cl],
          ),
        ),
      ),
    );
  }
}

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
    this.showTopHighlight = true,
    this.showTopAura = true,
    this.highlighted = false,
    this.withMaterial = false,
    this.enableHoverRim = false,
    this.allowBackdropBlur = true,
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
       showTopHighlight = false,
       showTopAura = false,
       highlighted = false,
       withMaterial = false,
       enableHoverRim = false,
       allowBackdropBlur = true,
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
  final bool showTopHighlight, showTopAura, highlighted, withMaterial;
  final bool enableHoverRim, allowBackdropBlur, _popup;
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
    bool showTopHighlight = true,
    bool showTopAura = true,
    bool highlighted = false,
    bool withMaterial = false,
    bool enableHoverRim = false,
    bool allowBackdropBlur = true,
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
      showTopHighlight: showTopHighlight,
      showTopAura: showTopAura,
      highlighted: highlighted,
      withMaterial: withMaterial,
      enableHoverRim: enableHoverRim,
      allowBackdropBlur: allowBackdropBlur,
      topColor: topColor,
      bottomColor: bottomColor,
      shadows: shadows,
      child: child,
    );
  }

  Widget _buildSurface(BuildContext context, bool blurred) {
    final s = style, hc = themeColors.highContrast;
    final base = shadows ?? (_popup ? s.elev2Shadows : s.elev3Shadows);
    var body = padding == null
        ? child
        : Padding(padding: padding!, child: child);
    if (withMaterial) {
      body = Material(type: MaterialType.transparency, child: body);
    }
    final useBlur = blurred && !hc && s.popoverBlurSigma > 0;
    return OpticalHoverRim(
      scale: _popup ? SpecularScale.compact : SpecularScale.surface,
      borderRadius: borderRadius,
      enabled: enableHoverRim && !hc,
      isolateRepaints: false,
      showStaticRim: true,
      staticRimTopColor: _popup
          ? null
          : (highlighted ? s.focusedRingTopColor : s.composerRimTop),
      staticRimBottomColor: _popup
          ? null
          : (highlighted ? s.focusedRingBottomColor : s.composerRimBottom),
      showTopHighlight: !_popup && showTopHighlight && !highlighted,
      showInnerTopHighlight: false,
      outsetShadows: hc
          ? null
          : (highlighted ? s.highlightedShadowsFor(base) : base),
      width: width,
      height: height,
      constraints: constraints,
      child: OpticalFrostedSurface(
        borderRadius: borderRadius,
        topColor:
            topColor ??
            (useBlur ? s.popoverBlurredSurfaceTop : s.popoverSurfaceTop),
        bottomColor:
            bottomColor ??
            (useBlur ? s.popoverBlurredSurfaceBottom : s.popoverSurfaceBottom),
        auraStyle: !_popup && showTopAura && !hc ? s : null,
        blurSigma: useBlur ? s.popoverBlurSigma : 0.0,
        child: body,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canBlur =
        allowBackdropBlur &&
        !themeColors.highContrast &&
        topColor == null &&
        bottomColor == null;
    if (!canBlur) return _buildSurface(context, false);
    return ValueListenableBuilder<bool>(
      valueListenable: WindowBlur.enabled,
      builder: (context, blurred, _) => _buildSurface(context, blurred),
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
  }) => switch (ThemeSurfaceStyle.current) {
    final s? => OpticalInputSurface(
      style: s,
      focused: focused,
      hasError: hasError,
      borderRadius: borderRadius,
      width: width,
      height: height,
      constraints: constraints,
      padding: padding,
      child: child,
    ),
    null => _fallback(
      child,
      w: width,
      h: height,
      cs: constraints,
      pad: padding,
      dec: fallbackDecoration,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final s = style, hc = themeColors.highContrast;
    final err = hasError ? themeColors['inputValidation.errorBorder'] : null;
    if (!identical(_gStyle, s)) {
      _gStyle = s;
      _idleG = _vg(s.composerSurfaceBottom, s.cardSurfaceMid);
      _focusG = _vg(
        _mix(s.composerSurfaceBottom, s.composerSurfaceTop, 0.45),
        s.cardSurfaceMid,
      );
    }
    if (err != null && _errC != err) {
      _errC = err;
      _errSw = [_bs(_a(err, 0.26), 12, -3)];
    }
    return OpticalHoverRim(
      borderRadius: borderRadius,
      selected: focused,
      enabled: !hc,
      showStaticRim: true,
      staticRimTopColor: err != null
          ? _a(err, focused ? 0.78 : 0.56)
          : (focused ? s.focusedRingTopColor : const Color(0x28FFFFFF)),
      staticRimBottomColor: err != null
          ? _a(err, focused ? 0.40 : 0.26)
          : (focused ? s.focusedRingBottomColor : const Color(0x12FFFFFF)),
      showInnerTopHighlight: false,
      semanticTint: err,
      outsetShadows: hc
          ? null
          : (err != null && focused ? _errSw : (focused ? _focusSw : null)),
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
      return _Tier(
        _vg(_a(tint, lit ? 0.24 : 0.18), _a(tint, lit ? 0.10 : 0.06)),
        true,
        false,
        _a(tint, 0.44),
        _a(tint, 0.18),
        null,
        null,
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
    final hv = _Tier(
      _hg(s.hoverFillStart, s.hoverFillEnd),
      true,
      false,
      s.hoverRimTop,
      s.hoverRimBottom,
    );
    final sf = s.selectedFillStart, se = s.selectedFillEnd;
    final ot = s.selectedOutlineTop, ob = s.selectedOutlineBottom;
    final sb = s.sendButtonTop, sbb = s.sendButtonBottom;
    return switch (tier) {
      OpticalControlTier.primary => _Tier(
        lit
            ? _vg(_mix(sb, Colors.white, 0.18), _mix(sbb, Colors.white, 0.12))
            : _vg(sb, sbb),
        false,
        !micro,
        null,
        null,
        micro ? null : s.sendButtonInnerHighlight,
        micro
            ? null
            : (lit
                  ? [
                      _bs(const Color(0x42000000), 2, 0, 1),
                      _bs(_a(sb, 0.30), 6, -1, 1.5),
                    ]
                  : s.sendButtonShadows),
        sb,
      ),
      OpticalControlTier.destructive => _Tier(
        _vg(
          _mix(d!, Colors.white, lit ? 0.16 : 0.02),
          _mix(d, Colors.black, lit ? 0.06 : 0.22),
        ),
        false,
        !micro,
        null,
        null,
        micro ? null : const Color(0x38FFFFFF),
        micro
            ? null
            : [
                _bs(_a(d, lit ? 0.44 : 0.10), lit ? 16 : 6, lit ? -1 : -2),
                _bs(const Color(0x52000000), 6, -1, 2),
              ],
        d,
      ),
      OpticalControlTier.glass => _Tier(
        lit
            ? _vg(s.glassButtonHoverTop, s.glassButtonHoverBottom)
            : _vg(s.glassButtonTop, s.glassButtonBottom),
        true,
        false,
        sel ? ot : null,
        sel ? ob : null,
        null,
        null,
      ),
      OpticalControlTier.menuTrigger =>
        sel
            ? _Tier(_hg(_a(sf, 0.14), _a(se, 0.03)), true, false, ot, ob)
            : (lit ? hv : _Tier.empty),
      OpticalControlTier.ghost =>
        sel
            ? _Tier(
                _vg(_a(sf, 0.16), _a(se, 0.05)),
                true,
                false,
                ot,
                ob,
                null,
                null,
                sb,
              )
            : (!lit
                  ? _Tier.empty
                  : micro
                  ? _Tier(_vg(s.iconButtonHoverTop, s.iconButtonHoverBottom))
                  : hv),
      OpticalControlTier.chip =>
        !sel
            ? (lit
                  ? hv
                  : const _Tier(
                      null,
                      true,
                      false,
                      Color(0x18FFFFFF),
                      Color(0x08FFFFFF),
                    ))
            : _Tier(
                _vg(_a(sf, lit ? 0.24 : 0.18), _a(sf, lit ? 0.10 : 0.06)),
                true,
                false,
                ot,
                ob,
                null,
                null,
                sb,
              ),
      OpticalControlTier.row =>
        !sel
            ? (lit ? hv : _Tier.empty)
            : _Tier(
                arc
                    ? _hg(sf, se)
                    : _hg(s.menuSelectedFillStart, s.menuSelectedFillEnd),
                !arc,
                false,
                arc ? null : s.menuSelectedRimTop,
                arc ? null : s.menuSelectedRimBottom,
              ),
    };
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
    this.enableHoverRim,
    this.softPillHover = false,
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
  });

  final OpticalControlTier tier;
  final Widget child;
  final bool hovered, pressed, selected, enabled, showLeftSelectionArc;
  final bool? enableHoverRim;
  final bool softPillHover;
  final bool showSelectedOutline;
  final BorderRadius borderRadius;
  final SpecularScale? scale;
  final EdgeInsetsGeometry? padding, margin;
  final double? width, height;
  final BoxConstraints? constraints;
  final AlignmentGeometry? alignment;
  final Color? semanticTint;
  final Decoration? fallbackDecoration;

  /// Theme-scoped pill track for segmented controls with zero-overhead fallback.
  static Widget segmentedTrack({
    required Widget child,
    BorderRadius borderRadius = const BorderRadius.all(Radius.circular(999)),
    double? height,
    EdgeInsetsGeometry? padding,
    EdgeInsetsGeometry? fallbackPadding,
    required Decoration fallbackDecoration,
  }) {
    final s = ThemeSurfaceStyle.current;
    if (s == null || themeColors.highContrast) {
      return _fallback(
        child,
        h: height,
        pad: fallbackPadding ?? padding,
        dec: fallbackDecoration,
      );
    }
    return OpticalHoverRim(
      scale: SpecularScale.compact,
      borderRadius: borderRadius,
      enabled: false,
      showStaticRim: true,
      staticRimTopColor: s.segmentedTrackRimTop,
      staticRimBottomColor: s.segmentedTrackRimBottom,
      showInnerTopHighlight: false,
      backgroundGradient: _vg(s.segmentedTrackTop, s.segmentedTrackBottom),
      height: height,
      padding: padding,
      child: child,
    );
  }

  /// Theme-scoped segment pill inside [segmentedTrack], using a soft compact
  /// hover rim and specular so hovered inactive pills stay lighter than the
  /// selected pill.
  static Widget segmentedItem({
    required Widget child,
    required bool selected,
    required bool hovered,
    BorderRadius borderRadius = const BorderRadius.all(Radius.circular(999)),
    EdgeInsetsGeometry? padding,
    EdgeInsetsGeometry? fallbackPadding,
    AlignmentGeometry? alignment,
    required Decoration fallbackDecoration,
  }) {
    final s = ThemeSurfaceStyle.current;
    if (s == null || themeColors.highContrast) {
      return AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: fallbackPadding ?? padding,
        alignment: alignment,
        decoration: fallbackDecoration,
        child: child,
      );
    }
    final sf = s.selectedFillStart;
    return OpticalHoverRim(
      scale: SpecularScale.compact,
      borderRadius: borderRadius,
      selected: selected,
      softPillSpecular: true,
      enabled: true,
      showStaticRim: selected || hovered,
      staticRimTopColor: selected
          ? s.selectedOutlineTop
          : (hovered ? s.compactPillHoverRimTop : null),
      staticRimBottomColor: selected
          ? s.selectedOutlineBottom
          : (hovered ? s.compactPillHoverRimBottom : null),
      showInnerTopHighlight: false,
      backgroundDuration: const Duration(milliseconds: 120),
      backgroundGradient: selected
          ? _vg(_a(sf, hovered ? 0.24 : 0.18), _a(sf, hovered ? 0.10 : 0.06))
          : (hovered ? _hg(s.hoverFillStart, s.hoverFillEnd) : null),
      padding: padding,
      alignment: alignment,
      child: child,
    );
  }

  static ThemeSurfaceStyle? _tabStyle;
  static late LinearGradient _tabActiveG, _tabHoverG;

  /// Theme-scoped tab/toggle pill surface with zero-overhead fallback.
  static Widget tab({
    required Widget child,
    BorderRadius borderRadius = const BorderRadius.all(Radius.circular(6)),
    SpecularScale scale = SpecularScale.compact,
    bool hovered = false,
    bool selected = false,
    bool enabled = true,
    Duration backgroundDuration = const Duration(milliseconds: 130),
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
    if (!identical(_tabStyle, s)) {
      _tabStyle = s;
      _tabActiveG = _vg(s.activeTabTop, s.activeTabBottom);
      _tabHoverG = _vg(s.tabHoverTop, s.tabHoverBottom);
    }
    final lit = selected || (hovered && enabled);
    final hov = !selected && hovered && enabled;
    final hc = themeColors.highContrast;
    final rim = OpticalHoverRim(
      scale: scale,
      borderRadius: borderRadius,
      selected: selected,
      enabled: enabled && !hc,
      showStaticRim: lit,
      staticRimTopColor: selected
          ? s.tabActiveRimTop
          : (hov ? s.tabHoverRimTop : null),
      staticRimBottomColor: selected
          ? s.tabActiveRimBottom
          : (hov ? s.tabHoverRimBottom : null),
      showInnerTopHighlight: selected,
      outsetShadows: null,
      backgroundDuration: backgroundDuration,
      backgroundGradient: lit ? (selected ? _tabActiveG : _tabHoverG) : null,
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
    final allowRim = enableHoverRim ?? (sc != SpecularScale.micro);
    final hideRim =
        !showSelectedOutline &&
        tier == OpticalControlTier.row &&
        selected &&
        !showLeftSelectionArc;
    final softHover =
        softPillHover && !selected && hovered && enabled && !hideRim;
    Widget w = OpticalHoverRim(
      scale: sc,
      borderRadius: borderRadius,
      selected: selected,
      softPillSpecular: softPillHover,
      enabled: enabled && allowRim && !hc,
      showStaticRim: hideRim ? false : ts.rim,
      staticRimTopColor: hideRim
          ? null
          : (softHover ? s.compactPillHoverRimTop : ts.rT),
      staticRimBottomColor: hideRim
          ? null
          : (softHover ? s.compactPillHoverRimBottom : ts.rB),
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
