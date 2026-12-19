part of '../theme_optical_widgets.dart';

/// Describes a custom path shape whose straight edges can be 8-sliced or
/// 4-sliced into cached GPU shadow textures instead of per-frame CPU masks.
final class OpticalShadowShape {
  const OpticalShadowShape({
    required this.tag,
    required this.cornerInsets,
    required this.innerPath,
    required this.shadowPath,
    this.edgeBandInsets = const EdgeInsets.all(1.0),
    this.extraPad = EdgeInsets.zero,
  });

  final Object tag;
  final EdgeInsets cornerInsets, edgeBandInsets, extraPad;
  final Path Function(Rect rect) innerPath;
  final Path Function(BoxShadow shadow, Rect rect) shadowPath;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is OpticalShadowShape &&
          other.tag == tag &&
          other.cornerInsets == cornerInsets &&
          other.edgeBandInsets == edgeBandInsets &&
          other.extraPad == extraPad);

  @override
  int get hashCode => Object.hash(tag, cornerInsets, edgeBandInsets, extraPad);
}

final class _ShadowSpec {
  _ShadowSpec._(
    this.shadows,
    this.drawable,
    this.paints,
    this.padL,
    this.padT,
    this.padR,
    this.padB,
    this.inL,
    this.inT,
    this.inR,
    this.inB,
    this.minSp,
    this.extent,
    this.hashCode,
  );

  final List<BoxShadow> shadows, drawable;
  final List<Paint> paints;
  final double padL, padT, padR, padB, inL, inT, inR, inB, minSp, extent;
  bool get hasVisible => drawable.isNotEmpty;
  @override
  final int hashCode;

  static final _byIdentity = Map<List<BoxShadow>, _ShadowSpec>.identity();
  static void clearCache() => _byIdentity.clear();

  static double _cutoff(BoxShadow s) {
    if (s.blurRadius <= 0 || s.color.a <= 0) return 1.0;
    final a = s.color.a;
    return s.blurSigma * (a >= 0.4 ? 3.25 : (a >= 0.15 ? 2.95 : 2.65)) + 1.0;
  }

  static _ShadowSpec of(List<BoxShadow> sw) {
    final hit = _byIdentity[sw];
    if (hit != null && _sameShadows(hit.shadows, sw)) {
      _byIdentity
        ..remove(sw)
        ..[sw] = hit;
      return hit;
    }
    if (hit != null) _byIdentity.remove(sw);
    while (_byIdentity.length >= 64) {
      _byIdentity.remove(_byIdentity.keys.first);
    }
    final snap = List<BoxShadow>.unmodifiable(sw);
    var pL = 1.0, pT = 1.0, pR = 1.0, pB = 1.0;
    var iL = 2.0, iT = 2.0, iR = 2.0, iB = 2.0, minSp = 0.0, ext = 4.0;
    final drawable = <BoxShadow>[];
    final paints = <Paint>[];
    for (final s in snap) {
      if (!s.blurRadius.isFinite ||
          s.blurRadius < 0 ||
          !s.spreadRadius.isFinite ||
          !s.offset.dx.isFinite ||
          !s.offset.dy.isFinite ||
          s.color.a <= 0) {
        continue;
      }
      drawable.add(s);
      paints.add(s.toPaint());
      final c = _cutoff(s), dx = s.offset.dx, dy = s.offset.dy;
      final sp = s.spreadRadius;
      if (sp < minSp) minSp = sp;
      pL = math.max(pL, c + sp - dx);
      pR = math.max(pR, c + sp + dx);
      pT = math.max(pT, c + sp - dy);
      pB = math.max(pB, c + sp + dy);
      iL = math.max(iL, math.max(0.0, dx - sp) + c);
      iR = math.max(iR, math.max(0.0, -dx - sp) + c);
      iT = math.max(iT, math.max(0.0, dy - sp) + c);
      iB = math.max(iB, math.max(0.0, -dy - sp) + c);
      ext = math.max(ext, c + sp.abs() + math.max(dx.abs(), dy.abs()) + 2.0);
    }
    return _byIdentity[sw] = _ShadowSpec._(
      snap,
      List<BoxShadow>.unmodifiable(drawable),
      List<Paint>.unmodifiable(paints),
      pL,
      pT,
      pR,
      pB,
      iL,
      iT,
      iR,
      iB,
      minSp,
      ext,
      Object.hashAll(snap),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is _ShadowSpec &&
          other.hashCode == hashCode &&
          _sameShadows(shadows, other.shadows));
}

enum _SliceMode { eightSlice, h4Slice, v4Slice, exact }

final class _ShadowSlice {
  _ShadowSlice(
    this.mode,
    this.image,
    this.scale,
    this.padL,
    this.padT,
    this.padR,
    this.padB,
    this.lCut,
    this.tCut,
    this.rSrc,
    this.bSrc,
    this.topBand,
    this.botBand,
    this.leftBand,
    this.rightBand,
    this.lastUsedMicros,
  );

  final _SliceMode mode;
  final ui.Image image;
  final double scale;
  final int padL, padT, padR, padB, lCut, tCut, rSrc, bSrc;
  final int topBand, botBand, leftBand, rightBand;
  int lastUsedMicros;

  int get byteSize => image.width * image.height * 4;

  static final _paint = Paint()
    ..isAntiAlias = false
    ..filterQuality = FilterQuality.low;

  void draw(Canvas c, Size sz) {
    final iW = image.width.toDouble(), iH = image.height.toDouble();
    final inv = 1.0 / scale, w = sz.width, h = sz.height;
    final dL = -padL * inv, dT = -padT * inv;
    final dR = w + padR * inv, dB = h + padB * inv;

    void blit(
      double sx1,
      double sy1,
      double sx2,
      double sy2,
      double dx1,
      double dy1,
      double dx2,
      double dy2,
    ) {
      if (sx2 > sx1 && sy2 > sy1 && dx2 > dx1 && dy2 > dy1) {
        c.drawImageRect(
          image,
          Rect.fromLTRB(sx1, sy1, sx2, sy2),
          Rect.fromLTRB(dx1, dy1, dx2, dy2),
          _paint,
        );
      }
    }

    void drawHBands(double lC, double rX, double x1, double x2, double botY) {
      blit(lC + 1, 0, rX - 1, topBand + 0.0, x1, dT, x2, dT + topBand * inv);
      blit(
        lC + 1,
        botBand + 0.0,
        rX - 1,
        iH,
        x1,
        botY - (iH - botBand) * inv,
        x2,
        botY,
      );
    }

    void drawVBands(double tC, double bY, double y1, double y2, double rightX) {
      blit(0, tC + 1, leftBand + 0.0, bY - 1, dL, y1, dL + leftBand * inv, y2);
      blit(
        rightBand + 0.0,
        tC + 1,
        iW,
        bY - 1,
        rightX - (iW - rightBand) * inv,
        y1,
        rightX,
        y2,
      );
    }

    switch (mode) {
      case _SliceMode.exact:
        blit(0, 0, iW, iH, dL, dT, dL + iW * inv, dT + iH * inv);
      case _SliceMode.eightSlice:
        final lC = lCut.toDouble(), tC = tCut.toDouble();
        final rX = rSrc.toDouble(), bY = bSrc.toDouble();
        final x1 = (lCut - padL) * inv, x2 = w - (iW - padR - rSrc) * inv;
        final y1 = (tCut - padT) * inv, y2 = h - (iH - padB - bSrc) * inv;
        blit(0, 0, lC, tC, dL, dT, x1, y1);
        blit(rX, 0, iW, tC, x2, dT, dR, y1);
        blit(0, bY, lC, iH, dL, y2, x1, dB);
        blit(rX, bY, iW, iH, x2, y2, dR, dB);
        drawHBands(lC, rX, x1, x2, dB);
        drawVBands(tC, bY, y1, y2, dR);
      case _SliceMode.h4Slice:
        final lC = lCut.toDouble(), rX = rSrc.toDouble();
        final x1 = (lCut - padL) * inv, x2 = w - (iW - padR - rSrc) * inv;
        final bot = dT + iH * inv;
        blit(0, 0, lC, iH, dL, dT, x1, bot);
        blit(rX, 0, iW, iH, x2, dT, dR, bot);
        drawHBands(lC, rX, x1, x2, bot);
      case _SliceMode.v4Slice:
        final tC = tCut.toDouble(), bY = bSrc.toDouble();
        final y1 = (tCut - padT) * inv, y2 = h - (iH - padB - bSrc) * inv;
        final right = dL + iW * inv;
        blit(0, 0, iW, tC, dL, dT, right, y1);
        blit(0, bY, iW, iH, dL, y2, right, dB);
        drawVBands(tC, bY, y1, y2, right);
    }
  }
}

final class _ShadowAtlas {
  static const _maxSliceEntries = 32;
  static const _maxSizedEntries = 48;
  static const _maxTotalBytes = 16 * 1024 * 1024;
  static const _maxTexPx = 1024;
  static const _midPx = 4;
  static const _transientIdleMicros = 45 * 1000 * 1000;

  static final _clock = Stopwatch()..start();
  static final _sliceCache = <Object, _ShadowSlice>{};
  static final _sizedCache = <Object, _ShadowSlice>{};
  static final _pendingDispose = <ui.Image>[];
  static var _totalBytes = 0;
  static var _disposeScheduled = false;
  static var _hookRegistered = false;
  static var _lastSweepMicros = 0;
  static String? _lastThemeId;

  static bool get hasCachedTextures =>
      _sliceCache.isNotEmpty || _sizedCache.isNotEmpty;

  static void _ensureThemeHook() {
    if (_hookRegistered) return;
    _hookRegistered = true;
    _lastThemeId = WorkbenchThemeService.instance.colorTheme.settingsId;
    WorkbenchThemeService.registerActiveThemeHook(() {
      final nextId = WorkbenchThemeService.instance.colorTheme.settingsId;
      if (nextId != _lastThemeId) {
        _lastThemeId = nextId;
        clear();
        _GlowAtlas.clear();
      }
    });
  }

  static void _retire(ui.Image img) {
    try {
      final sb = SchedulerBinding.instance;
      final phase = sb.schedulerPhase;
      if ((phase == SchedulerPhase.idle ||
              phase == SchedulerPhase.postFrameCallbacks) &&
          !sb.hasScheduledFrame) {
        img.dispose();
        return;
      }
      _pendingDispose.add(img);
      if (_disposeScheduled) return;
      _disposeScheduled = true;
      sb.addPostFrameCallback((_) => _flushDisposals());
    } catch (_) {
      try {
        img.dispose();
      } catch (_) {}
    }
  }

  static void _flushDisposals() {
    _disposeScheduled = false;
    if (_pendingDispose.isEmpty) return;
    final batch = _pendingDispose.toList(growable: false);
    _pendingDispose.clear();
    for (final img in batch) {
      try {
        img.dispose();
      } catch (_) {}
    }
  }

  static void trimTransient({bool flush = false}) {
    if (_sizedCache.isEmpty) return;
    for (final e in _sizedCache.values) {
      _totalBytes -= e.byteSize;
      _retire(e.image);
    }
    _sizedCache.clear();
    if (_totalBytes < 0) _totalBytes = 0;
    if (flush) _flushDisposals();
    _MotionHub.syncObserver();
  }

  static void _sweepExpiredTransient(int now) {
    if (_sizedCache.isEmpty || now - _lastSweepMicros < 15 * 1000 * 1000) {
      return;
    }
    _lastSweepMicros = now;
    final cutoff = now - _transientIdleMicros;
    final stale = [
      for (final e in _sizedCache.entries)
        if (e.value.lastUsedMicros < cutoff) e.key,
    ];
    for (final k in stale) {
      _drop(_sizedCache, k);
    }
  }

  static void clear({bool flush = false}) {
    for (final e in _sliceCache.values) {
      _retire(e.image);
    }
    _sliceCache.clear();
    for (final e in _sizedCache.values) {
      _retire(e.image);
    }
    _sizedCache.clear();
    _totalBytes = 0;
    _ShadowSpec.clearCache();
    if (flush) _flushDisposals();
    _MotionHub.syncObserver();
  }

  static ({
    int sliceEntries,
    int sizedEntries,
    int pendingDisposals,
    int totalBytes,
  })
  stats() => (
    sliceEntries: _sliceCache.length,
    sizedEntries: _sizedCache.length,
    pendingDisposals: _pendingDispose.length,
    totalBytes: _totalBytes,
  );

  static _ShadowSlice? _touch(
    Map<Object, _ShadowSlice> map,
    Object key,
    int now,
  ) {
    final hit = map.remove(key);
    if (hit != null) {
      hit.lastUsedMicros = now;
      map[key] = hit;
    }
    return hit;
  }

  static void _evictOldest(Map<Object, _ShadowSlice> map, Object? keepKey) {
    for (final k in map.keys) {
      if (k == keepKey) continue;
      _drop(map, k);
      return;
    }
  }

  static _ShadowSlice _store(
    Map<Object, _ShadowSlice> map,
    int limit,
    Object key,
    _ShadowSlice slice,
  ) {
    _drop(map, key);
    while (map.length >= limit) {
      _evictOldest(map, null);
    }
    map[key] = slice;
    _totalBytes += slice.byteSize;
    while (_totalBytes > _maxTotalBytes) {
      final before = _totalBytes;
      if (_sizedCache.isNotEmpty) _evictOldest(_sizedCache, key);
      if (_totalBytes > _maxTotalBytes && _sliceCache.isNotEmpty) {
        _evictOldest(_sliceCache, key);
      }
      if (_totalBytes == before) break;
    }
    _MotionHub.syncObserver();
    return slice;
  }

  static void _drop(Map<Object, _ShadowSlice> map, Object key) {
    final removed = map.remove(key);
    if (removed != null) {
      _totalBytes -= removed.byteSize;
      _retire(removed.image);
    }
  }

  static bool _isGridRadius(BorderRadius br) {
    bool ok(double v) =>
        v.isFinite && (v >= 900 || (v * 2.0 - (v * 2.0).round()).abs() < 1e-3);
    return ok(br.topLeft.x) &&
        ok(br.topLeft.y) &&
        ok(br.topRight.x) &&
        ok(br.topRight.y) &&
        ok(br.bottomLeft.x) &&
        ok(br.bottomLeft.y) &&
        ok(br.bottomRight.x) &&
        ok(br.bottomRight.y);
  }

  static void _paintDirect(
    Canvas c,
    Rect bounds,
    _ShadowSpec spec,
    void Function(Path) hole,
    void Function(Canvas, BoxShadow, Paint) draw,
  ) {
    final clip = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(bounds.inflate(spec.extent));
    hole(clip);
    c
      ..save()
      ..clipPath(clip);
    for (var i = 0; i < spec.drawable.length; i++) {
      draw(c, spec.drawable[i], spec.paints[i]);
    }
    c.restore();
  }

  static void _paintSliced({
    required Canvas canvas,
    required Size sz,
    required _ShadowSpec spec,
    required double dpr,
    required Object sliceKey,
    required Object sizedKey,
    required Object exactKey,
    required double cL,
    required double cT,
    required double cR,
    required double cB,
    required EdgeInsets edgeBand,
    required EdgeInsets extraPad,
    required bool allowSlice,
    required bool stableSlice,
    required ({bool x, bool y, bool both}) Function(double sW, double sH)? gate,
    required void Function(Path, Rect) holeFor,
    required void Function(Canvas, Rect, BoxShadow, Paint) drawFor,
  }) {
    final now = _clock.elapsedMicroseconds;
    _sweepExpiredTransient(now);
    final safeDpr = dpr.isFinite && dpr > 0 ? dpr.clamp(0.5, 4.0) : 2.0;
    final dprQ = (safeDpr * 100.0).round(), scale = dprQ / 100.0;
    final intScale = scale == scale.roundToDouble() ? scale.toInt() : 0;
    int pxCeil(double v) =>
        intScale > 0 ? v.ceil() * intScale : (v * scale).ceil();
    final padL = pxCeil(spec.padL + extraPad.left);
    final padT = pxCeil(spec.padT + extraPad.top);
    final padR = pxCeil(spec.padR + extraPad.right);
    final padB = pxCeil(spec.padB + extraPad.bottom);

    void directFallback() {
      final r = Offset.zero & sz;
      _paintDirect(
        canvas,
        r,
        spec,
        (p) => holeFor(p, r),
        (c, s, p) => drawFor(c, r, s, p),
      );
    }

    bool tryCached(
      Map<Object, _ShadowSlice> cache,
      int limit,
      Object key,
      _SliceMode mode,
      int imgW,
      int imgH,
      double sW,
      double sH, {
      int lCut = 0,
      int tCut = 0,
      int rSrc = 0,
      int bSrc = 0,
    }) {
      if (imgW > _maxTexPx || imgH > _maxTexPx) return false;
      try {
        final slice =
            _touch(cache, key, now) ??
            _store(cache, limit, key, () {
              final rec = ui.PictureRecorder();
              final bc = Canvas(rec)
                ..translate(padL.toDouble(), padT.toDouble())
                ..scale(scale, scale);
              final r = Rect.fromLTWH(0, 0, sW, sH);
              _paintDirect(
                bc,
                r,
                spec,
                (p) => holeFor(p, r),
                (c, s, p) => drawFor(c, r, s, p),
              );
              final pic = rec.endRecording();
              final ui.Image img;
              try {
                img = pic.toImageSync(imgW, imgH);
              } finally {
                pic.dispose();
              }
              final eL = (edgeBand.left * scale).ceil();
              final eT = (edgeBand.top * scale).ceil();
              final eR = (edgeBand.right * scale).ceil();
              final eB = (edgeBand.bottom * scale).ceil();
              final topB = mode == _SliceMode.h4Slice
                  ? math.min(imgH, padT + eT)
                  : math.min(tCut, padT + eT);
              final botB = mode == _SliceMode.h4Slice
                  ? math.max(
                      topB,
                      padT + ((sH - edgeBand.bottom) * scale).floor(),
                    )
                  : math.max(bSrc, imgH - padB - eB);
              final leftB = mode == _SliceMode.v4Slice
                  ? math.min(imgW, padL + eL)
                  : math.min(lCut, padL + eL);
              final rightB = mode == _SliceMode.v4Slice
                  ? math.max(
                      leftB,
                      padL + ((sW - edgeBand.right) * scale).floor(),
                    )
                  : math.max(rSrc, imgW - padR - eR);
              return _ShadowSlice(
                mode,
                img,
                scale,
                padL,
                padT,
                padR,
                padB,
                lCut,
                tCut,
                rSrc,
                bSrc,
                topB,
                botB,
                leftB,
                rightB,
                now,
              );
            }());
        slice.draw(canvas, sz);
        return true;
      } catch (_) {
        _drop(cache, key);
        directFallback();
        return true;
      }
    }

    if (allowSlice) {
      final lIn = ((cL + spec.inL) * scale).ceil();
      final rIn = ((cR + spec.inR) * scale).ceil();
      final tIn = ((cT + spec.inT) * scale).ceil();
      final bIn = ((cB + spec.inB) * scale).ceil();
      final sW = (lIn + _midPx + rIn) / scale;
      final sH = (tIn + _midPx + bIn) / scale;
      final g = gate?.call(sW, sH) ?? (x: true, y: true, both: true);
      final canX = sz.width >= (lIn + rIn) / scale && g.x;
      final canY = sz.height >= (tIn + bIn) / scale && g.y;
      final wFull = padL + lIn + _midPx + rIn + padR;
      final hFull = padT + tIn + _midPx + bIn + padB;

      if (canX && canY && g.both) {
        if (tryCached(
          stableSlice ? _sliceCache : _sizedCache,
          stableSlice ? _maxSliceEntries : _maxSizedEntries,
          (0, dprQ, sliceKey, spec),
          _SliceMode.eightSlice,
          wFull,
          hFull,
          sW,
          sH,
          lCut: padL + lIn,
          tCut: padT + tIn,
          rSrc: padL + lIn + _midPx,
          bSrc: padT + tIn + _midPx,
        )) {
          return;
        }
      } else if (canX && sz.height >= 4.0 && sz.height <= 400.0) {
        final hQ = math.max(1, (sz.height * scale * 4.0).round());
        if (tryCached(
          _sizedCache,
          _maxSizedEntries,
          (1, dprQ, hQ, sizedKey, spec),
          _SliceMode.h4Slice,
          wFull,
          padT + ((hQ + 3) >> 2) + padB,
          sW,
          hQ / (scale * 4.0),
          lCut: padL + lIn,
          rSrc: padL + lIn + _midPx,
        )) {
          return;
        }
      } else if (canY && sz.width >= 4.0 && sz.width <= 400.0) {
        final wQ = math.max(1, (sz.width * scale * 4.0).round());
        if (tryCached(
          _sizedCache,
          _maxSizedEntries,
          (2, dprQ, wQ, sizedKey, spec),
          _SliceMode.v4Slice,
          padL + ((wQ + 3) >> 2) + padR,
          hFull,
          wQ / (scale * 4.0),
          sH,
          tCut: padT + tIn,
          bSrc: padT + tIn + _midPx,
        )) {
          return;
        }
      }
    }

    if (sz.width <= 400.0 && sz.height <= 400.0) {
      final wQ = math.max(1, (sz.width * scale * 4.0).round());
      final hQ = math.max(1, (sz.height * scale * 4.0).round());
      if (tryCached(
        _sizedCache,
        _maxSizedEntries,
        (3, dprQ, wQ, hQ, exactKey, spec),
        _SliceMode.exact,
        padL + ((wQ + 3) >> 2) + padR,
        padT + ((hQ + 3) >> 2) + padB,
        wQ / (scale * 4.0),
        hQ / (scale * 4.0),
      )) {
        return;
      }
    }

    directFallback();
  }

  static void paintRect(
    Canvas canvas,
    Size sz,
    BorderRadius br,
    BoxShape shape,
    List<BoxShadow> sw,
    double dpr,
  ) {
    if (sw.isEmpty || sz.isEmpty || !sz.width.isFinite || !sz.height.isFinite) {
      return;
    }
    final spec = _ShadowSpec.of(sw);
    if (!spec.hasVisible) return;
    _ensureThemeHook();

    final isRect = shape == BoxShape.rectangle;
    final norm = isRect ? br.toRRect(Offset.zero & sz).scaleRadii() : null;
    final maxX = math.max(
      br.topLeft.x + br.topRight.x,
      br.bottomLeft.x + br.bottomRight.x,
    );
    final maxY = math.max(
      br.topLeft.y + br.bottomLeft.y,
      br.topRight.y + br.bottomRight.y,
    );
    final sym = maxX == maxY;

    _paintSliced(
      canvas: canvas,
      sz: sz,
      spec: spec,
      dpr: dpr,
      sliceKey: br,
      sizedKey: br,
      exactKey: isRect ? (shape, br) : shape,
      cL: norm == null ? 0 : math.max(norm.tlRadiusX, norm.blRadiusX),
      cT: norm == null ? 0 : math.max(norm.tlRadiusY, norm.trRadiusY),
      cR: norm == null ? 0 : math.max(norm.trRadiusX, norm.brRadiusX),
      cB: norm == null ? 0 : math.max(norm.blRadiusY, norm.brRadiusY),
      edgeBand: const EdgeInsets.all(1.0),
      extraPad: EdgeInsets.zero,
      allowSlice: isRect,
      stableSlice: !isRect || _isGridRadius(br),
      gate: (sW, sH) {
        final xUn = maxX <= sW + 2 * spec.minSp;
        final yUn = maxY <= sH + 2 * spec.minSp;
        return (
          x: sW + 2 * spec.minSp > 0 && (xUn || (sym && sW >= sz.height)),
          y: sH + 2 * spec.minSp > 0 && (yUn || (sym && sH >= sz.width)),
          both: xUn && yUn,
        );
      },
      holeFor: (p, r) => p.addRRect(_rrectFor(r, br, shape, 0)),
      drawFor: (c, r, s, p) {
        final sr = r.shift(s.offset).inflate(s.spreadRadius);
        if (sr.width > 0 && sr.height > 0) {
          c.drawRRect(_rrectFor(sr, br, shape, 0), p);
        }
      },
    );
  }

  static void paintCustomShape(
    Canvas canvas,
    Rect bounds,
    OpticalShadowShape shape,
    List<BoxShadow> sw,
    double dpr,
  ) {
    if (sw.isEmpty ||
        bounds.isEmpty ||
        !bounds.left.isFinite ||
        !bounds.top.isFinite ||
        !bounds.width.isFinite ||
        !bounds.height.isFinite) {
      return;
    }
    final spec = _ShadowSpec.of(sw);
    if (!spec.hasVisible) return;
    _ensureThemeHook();

    final moved = bounds.topLeft != Offset.zero;
    if (moved) {
      canvas
        ..save()
        ..translate(bounds.left, bounds.top);
    }
    try {
      _paintSliced(
        canvas: canvas,
        sz: bounds.size,
        spec: spec,
        dpr: dpr,
        sliceKey: shape,
        sizedKey: shape,
        exactKey: shape,
        cL: shape.cornerInsets.left,
        cT: shape.cornerInsets.top,
        cR: shape.cornerInsets.right,
        cB: shape.cornerInsets.bottom,
        edgeBand: shape.edgeBandInsets,
        extraPad: shape.extraPad,
        allowSlice: true,
        stableSlice: true,
        gate: null,
        holeFor: (p, r) => p.addPath(shape.innerPath(r), Offset.zero),
        drawFor: (c, r, s, p) => c.drawPath(shape.shadowPath(s, r), p),
      );
    } finally {
      if (moved) canvas.restore();
    }
  }
}

@visibleForTesting
({int sliceEntries, int sizedEntries, int pendingDisposals, int totalBytes})
debugOpticalShadowCacheStats() => _ShadowAtlas.stats();

@visibleForTesting
void debugClearOpticalShadowCache({bool flush = false}) =>
    _ShadowAtlas.clear(flush: flush);

/// Paints [shadows] strictly outside [innerPath], using cached sliced GPU
/// textures when [sliceShape] is supplied.
void paintOpticalOutsetPathShadows(
  Canvas canvas,
  Path innerPath,
  Rect bounds,
  List<BoxShadow> shadows, {
  Path Function(BoxShadow shadow)? shadowPathBuilder,
  OpticalShadowShape? sliceShape,
  double? devicePixelRatio,
}) {
  if (shadows.isEmpty ||
      bounds.isEmpty ||
      !bounds.left.isFinite ||
      !bounds.top.isFinite ||
      !bounds.width.isFinite ||
      !bounds.height.isFinite) {
    return;
  }
  if (sliceShape != null) {
    _ShadowAtlas.paintCustomShape(
      canvas,
      bounds,
      sliceShape,
      shadows,
      devicePixelRatio ?? _defaultDpr(),
    );
    return;
  }
  final spec = _ShadowSpec.of(shadows);
  if (!spec.hasVisible) return;
  _ShadowAtlas._paintDirect(
    canvas,
    bounds,
    spec,
    (p) => p.addPath(innerPath, Offset.zero),
    (c, s, p) =>
        c.drawPath(shadowPathBuilder?.call(s) ?? innerPath.shift(s.offset), p),
  );
}

/// Paints [shadows] strictly outside a rounded rectangle or circle using
/// pre-baked GPU shadow textures (8-slice, 4-slice, or exact small bitmaps).
void paintOpticalOutsetShadows(
  Canvas canvas,
  Size size, {
  required BorderRadius borderRadius,
  required List<BoxShadow> shadows,
  BoxShape shape = BoxShape.rectangle,
  double? devicePixelRatio,
}) => _ShadowAtlas.paintRect(
  canvas,
  size,
  borderRadius,
  shape,
  shadows,
  devicePixelRatio ?? _defaultDpr(),
);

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
          painter: _ShadowPainter(
            borderRadius,
            shadows,
            shape,
            _contextDpr(context),
          ),
          child: child,
        );
}

class _ShadowPainter extends CustomPainter {
  const _ShadowPainter(this.br, this.sw, this.sh, this.dpr);
  final BorderRadius br;
  final List<BoxShadow> sw;
  final BoxShape sh;
  final double dpr;
  @override
  void paint(Canvas c, Size sz) => paintOpticalOutsetShadows(
    c,
    sz,
    borderRadius: br,
    shadows: sw,
    shape: sh,
    devicePixelRatio: dpr,
  );
  @override
  bool shouldRepaint(_ShadowPainter o) =>
      o.br != br || !_sameShadows(o.sw, sw) || o.sh != sh || o.dpr != dpr;
}
