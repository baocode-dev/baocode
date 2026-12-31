import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'fade_curve.dart';

/// Fades [child] out towards its [top] and/or [bottom] edge, through its alpha
/// (like a CSS `mask-image`), so whatever is behind it shows through. Each
/// fade starts [fadeOffset] in from the edge (hidden up to there) and shows
/// the content in full [fadeLength] further in ([topFadeLength] at the top,
/// when given).
///
/// The mask reaches 2px past each edge, hidden there: on screen an edge can
/// fall mid-pixel, and a scroll view's clip keeps that whole row of pixels while
/// a mask ending at the edge only partly covers it, leaving a row of glyphs
/// at close to full strength (seen on the web, at some scroll offsets).
///
/// With [topCover], something over the top of it (read at paint, which
/// [repaint] asks for) hides it down to there, and it fades in below over
/// [coverFade] instead: what shows around that is whatever is behind it,
/// not a color painted over it.
///
/// [topFadeAmount] eases the fade at the top, the edge's or the cover's, in
/// and out (read at paint as well).
///
/// Along a horizontal [axis], [top] and [bottom] are its left and right edges.
///
/// With [edges], which of them fade is read at paint instead (a scroll
/// view's position, as it is laid out), [top] and [bottom] as they were
/// last known.
///
/// With [opaqueBackdropColor], when the surface behind [child] is a known
/// solid color, paints only narrow edge gradient strips directly over [child]
/// instead of a full-viewport [ShaderMaskLayer] (`saveLayer` + `dstIn`).
class EdgeFadeMask extends SingleChildRenderObjectWidget {
  const EdgeFadeMask({
    super.key,
    required this.top,
    required this.bottom,
    this.edges,
    this.axis = Axis.vertical,
    this.fadeLength = 32,
    this.topFadeLength,
    this.fadeOffset = 4,
    this.topCover,
    this.coverFade = 16,
    this.topFadeAmount,
    this.repaint,
    this.opaqueBackdropColor,
    required super.child,
  });

  final bool top;
  final bool bottom;
  final ValueGetter<({bool top, bool bottom})?>? edges;
  final Axis axis;
  final double fadeLength;
  final double? topFadeLength;
  final double fadeOffset;

  /// How far down it is covered; null (or none) for not at all.
  final ValueGetter<double?>? topCover;
  final double coverFade;

  /// How much of the fade at the top there is, from none (shown in full
  /// there, if not covered) to all of it; all of it when null.
  final ValueGetter<double>? topFadeAmount;
  final Listenable? repaint;

  /// Optional solid backdrop color behind [child]. When non-null, edge fades
  /// are painted as narrow gradient strips over [child] with zero `saveLayer`.
  final Color? opaqueBackdropColor;

  @override
  RenderEdgeFadeMask createRenderObject(BuildContext context) =>
      RenderEdgeFadeMask(top, bottom, fadeLength, fadeOffset)
        ..topFadeLength = topFadeLength
        ..edges = edges
        ..axis = axis
        ..topCover = topCover
        ..coverFade = coverFade
        ..topFadeAmount = topFadeAmount
        ..repaint = repaint
        ..opaqueBackdropColor = opaqueBackdropColor;

  @override
  void updateRenderObject(
    BuildContext context,
    RenderEdgeFadeMask renderObject,
  ) {
    renderObject
      ..top = top
      ..bottom = bottom
      ..edges = edges
      ..axis = axis
      ..fadeLength = fadeLength
      ..topFadeLength = topFadeLength
      ..fadeOffset = fadeOffset
      ..topCover = topCover
      ..coverFade = coverFade
      ..topFadeAmount = topFadeAmount
      ..repaint = repaint
      ..opaqueBackdropColor = opaqueBackdropColor;
  }
}

class RenderEdgeFadeMask extends RenderProxyBox {
  RenderEdgeFadeMask(
    this._top,
    this._bottom,
    this._fadeLength,
    this._fadeOffset,
  );

  static const _overshoot = 2.0;

  Axis _axis = Axis.vertical;
  set axis(Axis value) {
    if (value == _axis) return;
    _axis = value;
    markNeedsPaint();
  }

  double _fadeLength;
  set fadeLength(double value) {
    if (value == _fadeLength) return;
    _fadeLength = value;
    markNeedsPaint();
  }

  double? _topFadeLength;
  set topFadeLength(double? value) {
    if (value == _topFadeLength) return;
    _topFadeLength = value;
    markNeedsPaint();
  }

  /// The eased start of a fade is faint but not zero, and right at the edge
  /// that faint trace of glyphs would still show.
  double _fadeOffset;
  set fadeOffset(double value) {
    if (value == _fadeOffset) return;
    _fadeOffset = value;
    markNeedsPaint();
  }

  bool _top;
  set top(bool value) {
    if (value == _top) return;
    _top = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  bool _bottom;
  set bottom(bool value) {
    if (value == _bottom) return;
    _bottom = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  ValueGetter<({bool top, bool bottom})?>? _edges;
  set edges(ValueGetter<({bool top, bool bottom})?>? value) {
    if (value == _edges) return;
    final composited = _edges != null;
    _edges = value;
    if (composited != (value != null)) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  ValueGetter<double?>? _topCover;
  set topCover(ValueGetter<double?>? value) {
    if (value == _topCover) return;
    final composited = _topCover != null;
    _topCover = value;
    if (composited != (value != null)) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  double _coverFade = 16;
  set coverFade(double value) {
    if (value == _coverFade) return;
    _coverFade = value;
    markNeedsPaint();
  }

  ValueGetter<double>? _topFadeAmount;
  set topFadeAmount(ValueGetter<double>? value) {
    if (value == _topFadeAmount) return;
    _topFadeAmount = value;
    markNeedsPaint();
  }

  Listenable? _repaint;
  set repaint(Listenable? value) {
    if (identical(value, _repaint)) return;
    if (attached) _repaint?.removeListener(markNeedsPaint);
    _repaint = value;
    if (attached) _repaint?.addListener(markNeedsPaint);
  }

  Color? _opaqueBackdropColor;
  set opaqueBackdropColor(Color? value) {
    if (value == _opaqueBackdropColor) return;
    final wasComposited = alwaysNeedsCompositing;
    _opaqueBackdropColor = value;
    if (wasComposited != alwaysNeedsCompositing) {
      markNeedsCompositingBitsUpdate();
    }
    _releaseOverlayShaders();
    markNeedsPaint();
  }

  ui.Shader? _cachedShader;
  Object? _shaderKey;
  ui.Shader? _cachedTopOverlayShader;
  Object? _topOverlayKey;
  ui.Shader? _cachedBottomOverlayShader;
  Object? _bottomOverlayKey;
  final Paint _overlayPaint = Paint()..style = PaintingStyle.fill;
  bool _debugPaintedOpaqueOverlay = false;

  /// Whether the most recent [paint] used the zero-`saveLayer` solid backdrop
  /// gradient strip path instead of a [ShaderMaskLayer].
  @visibleForTesting
  bool get debugPaintedOpaqueOverlay => _debugPaintedOpaqueOverlay;

  void _releaseShader() {
    retireShader(_cachedShader);
    _cachedShader = null;
    _shaderKey = null;
  }

  void _releaseOverlayShaders() {
    retireShader(_cachedTopOverlayShader);
    _cachedTopOverlayShader = null;
    _topOverlayKey = null;
    retireShader(_cachedBottomOverlayShader);
    _cachedBottomOverlayShader = null;
    _bottomOverlayKey = null;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _repaint?.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _repaint?.removeListener(markNeedsPaint);
    layer = null;
    _releaseShader();
    _releaseOverlayShaders();
    super.detach();
  }

  @override
  void dispose() {
    layer = null;
    _releaseShader();
    _releaseOverlayShaders();
    super.dispose();
  }

  // Covered or not is only known at paint: with a cover, masked throughout;
  // so with the edges read then. Solid-backdrop overlay strips avoid
  // compositing entirely.
  bool get _masked =>
      child != null && (_top || _bottom || _topCover != null || _edges != null);

  @override
  bool get alwaysNeedsCompositing => _masked && _opaqueBackdropColor == null;

  /// Over the child's [size] plus [_overshoot] before and after along [_axis];
  /// hidden down to [cover] when there is one, the fade at the top eased
  /// [amount] of the way in.
  ///
  /// Always produces <= 8 gradient stops (relying on `TileMode.clamp` beyond
  /// the first/last stop) so Skia stays on its GPU-analytic uniform shader
  /// path with zero per-frame CPU 1D LUT texture uploads.
  ui.Shader _shader(
    Size size,
    double? cover,
    double amount, {
    required bool top,
    required bool bottom,
  }) {
    final hasCover = cover != null && cover > 0;
    final key = (
      size,
      _axis,
      hasCover ? cover : null,
      amount,
      top,
      bottom,
      _fadeLength,
      _topFadeLength,
      _fadeOffset,
      _coverFade,
    );
    if (_cachedShader != null && _shaderKey == key) return _cachedShader!;

    final vertical = _axis == Axis.vertical;
    final extent = vertical ? size.height : size.width;
    final height = extent + 2 * _overshoot;
    // Short children: the two fades meet in the middle rather than overlap.
    final offset = math.min(_fadeOffset, extent / 2);
    final length = math.min(_fadeLength, extent / 2 - offset);
    final topLength = math.min(
      _topFadeLength ?? _fadeLength,
      extent / 2 - offset,
    );
    // From each end of the mask, hidden up to here.
    final hidden = _overshoot + offset;
    final colors = <Color>[];
    final stops = <double>[];
    void stop(double y, double opacity) {
      colors.add(Color.fromRGBO(255, 255, 255, opacity));
      // In order, should a cover reach into the bottom fade.
      stops.add(
        math.max((y / height).clamp(0.0, 1.0), stops.lastOrNull ?? 0.0),
      );
    }

    double atTop(double opacity) => 1 - amount * (1 - opacity);
    final hasTop = hasCover || top;
    final coverStep = hasCover && amount < 1.0;
    final topEnd = hidden + topLength;
    final coverY = hasCover ? _overshoot + cover : 0.0;
    // When a cover retreats into the viewport's top edge fade, keep the top
    // edge fade active below the cover so exposed content does not snap opaque
    // before the cover clears.
    final coverInTopFade = hasCover && top && topLength > 0 && coverY < topEnd;
    double combinedTopOpacity(double y) {
      final topT = ((y - hidden) / topLength).clamp(0.0, 1.0);
      final topOp = Curves.easeInOut.transform(topT);
      final coverT = _coverFade > 0
          ? ((y - coverY) / _coverFade).clamp(0.0, 1.0)
          : 1.0;
      return topOp * atTop(Curves.easeInOut.transform(coverT));
    }

    if (hasTop && bottom) {
      // Two-sided mask: keep total stops strictly <= 8 (4 top + 4 bottom).
      if (coverInTopFade) {
        final yStart = math.max(coverY, hidden);
        final yEnd = amount > 0
            ? math.max(topEnd, coverY + _coverFade)
            : topEnd;
        final startOp = combinedTopOpacity(yStart);
        if (coverY > hidden && startOp > 0) {
          stop(yStart, 0);
          stop(yStart, startOp);
          final mid = (yStart + yEnd) / 2;
          stop(mid, combinedTopOpacity(mid));
          stop(yEnd, 1);
        } else {
          for (final (t, _) in easedFade4) {
            final y = yStart + t * (yEnd - yStart);
            stop(y, combinedTopOpacity(y));
          }
        }
      } else if (coverStep) {
        stop(coverY, 0);
        stop(coverY, atTop(0));
        stop(coverY + 0.5 * _coverFade, atTop(0.5));
        stop(coverY + _coverFade, 1);
      } else if (hasCover) {
        for (final (t, opacity) in easedFade4) {
          stop(coverY + t * _coverFade, atTop(opacity));
        }
      } else {
        for (final (t, opacity) in easedFade4) {
          stop(hidden + t * topLength, atTop(opacity));
        }
      }
      for (var i = easedFade4.length - 1; i >= 0; i--) {
        final (t, opacity) = easedFade4[i];
        stop(height - hidden - t * length, opacity);
      }
    } else if (hasTop) {
      // Top-only mask: <= 7 stops (TileMode.clamp holds 0 above and 1 below).
      if (coverInTopFade) {
        final yStart = math.max(coverY, hidden);
        final yEnd = amount > 0
            ? math.max(topEnd, coverY + _coverFade)
            : topEnd;
        final startOp = combinedTopOpacity(yStart);
        if (coverY > hidden && startOp > 0) {
          stop(yStart, 0);
          for (final (t, _) in easedFade(samples: 5)) {
            final y = yStart + t * (yEnd - yStart);
            stop(y, combinedTopOpacity(y));
          }
        } else {
          for (final (t, _) in easedFade(samples: 6)) {
            final y = yStart + t * (yEnd - yStart);
            stop(y, combinedTopOpacity(y));
          }
        }
      } else {
        final y0 = hasCover ? coverY : hidden;
        final span = hasCover ? _coverFade : topLength;
        if (coverStep) {
          stop(y0, 0);
          for (final (t, opacity) in easedFade(samples: 5)) {
            stop(y0 + t * span, atTop(opacity));
          }
        } else {
          for (final (t, opacity) in easedFade(samples: 6)) {
            stop(y0 + t * span, atTop(opacity));
          }
        }
      }
    } else {
      // Bottom-only mask: 7 stops (TileMode.clamp holds 1 above and 0 below).
      final pts = easedFade(samples: 6).toList(growable: false);
      for (var i = pts.length - 1; i >= 0; i--) {
        final (t, opacity) = pts[i];
        stop(height - hidden - t * length, opacity);
      }
    }

    assert(stops.length <= 8);
    _releaseShader();
    _shaderKey = key;
    return _cachedShader =
        LinearGradient(
          begin: vertical ? Alignment.topCenter : Alignment.centerLeft,
          end: vertical ? Alignment.bottomCenter : Alignment.centerRight,
          colors: colors,
          stops: stops,
        ).createShader(
          Offset.zero &
              (vertical ? Size(size.width, height) : Size(height, size.height)),
        );
  }

  ui.Shader _topOverlayShader(
    Size size,
    Color backdrop,
    double? cover,
    double amount, {
    required bool top,
    required double stripEnd,
    required double offsetInset,
    required double topLength,
  }) {
    final hasCover = cover != null && cover > 0;
    final key = (
      size,
      _axis,
      backdrop.toARGB32(),
      hasCover ? cover : null,
      amount,
      top,
      stripEnd,
      offsetInset,
      topLength,
      _coverFade,
    );
    if (_cachedTopOverlayShader != null && _topOverlayKey == key) {
      return _cachedTopOverlayShader!;
    }

    final vertical = _axis == Axis.vertical;
    final colors = <Color>[];
    final stops = <double>[];
    void stop(double pos, double contentOpacity) {
      final coverAlpha = (1.0 - contentOpacity).clamp(0.0, 1.0);
      colors.add(backdrop.withValues(alpha: backdrop.a * coverAlpha));
      stops.add(
        math.max((pos / stripEnd).clamp(0.0, 1.0), stops.lastOrNull ?? 0.0),
      );
    }

    double atTop(double opacity) => 1 - amount * (1 - opacity);
    final coverY = hasCover ? cover : 0.0;
    final topEnd = offsetInset + topLength;
    final coverInTopFade = hasCover && top && topLength > 0 && coverY < topEnd;
    double combinedTopOpacity(double y) {
      final topT = topLength > 0
          ? ((y - offsetInset) / topLength).clamp(0.0, 1.0)
          : 1.0;
      final topOp = Curves.easeInOut.transform(topT);
      final coverT = _coverFade > 0
          ? ((y - coverY) / _coverFade).clamp(0.0, 1.0)
          : 1.0;
      return topOp * atTop(Curves.easeInOut.transform(coverT));
    }

    if (coverInTopFade) {
      final yStart = math.max(coverY, offsetInset);
      final yEnd = amount > 0 ? math.max(topEnd, coverY + _coverFade) : topEnd;
      final startOp = combinedTopOpacity(yStart);
      if (coverY > offsetInset && startOp > 0) {
        stop(yStart, 0);
        for (final (t, _) in easedFade(samples: 5)) {
          final y = yStart + t * (yEnd - yStart);
          stop(y, combinedTopOpacity(y));
        }
      } else {
        for (final (t, _) in easedFade(samples: 6)) {
          final y = yStart + t * (yEnd - yStart);
          stop(y, combinedTopOpacity(y));
        }
      }
    } else {
      final y0 = hasCover ? coverY : offsetInset;
      final span = hasCover ? _coverFade : topLength;
      if (hasCover && amount < 1.0) {
        stop(y0, 0);
        for (final (t, opacity) in easedFade(samples: 5)) {
          stop(y0 + t * span, atTop(opacity));
        }
      } else {
        for (final (t, opacity) in easedFade(samples: 6)) {
          stop(y0 + t * span, atTop(opacity));
        }
      }
    }

    assert(stops.length <= 8);
    retireShader(_cachedTopOverlayShader);
    _topOverlayKey = key;
    return _cachedTopOverlayShader =
        LinearGradient(
          begin: vertical ? Alignment.topCenter : Alignment.centerLeft,
          end: vertical ? Alignment.bottomCenter : Alignment.centerRight,
          colors: colors,
          stops: stops,
        ).createShader(
          Offset.zero &
              (vertical
                  ? Size(size.width, stripEnd)
                  : Size(stripEnd, size.height)),
        );
  }

  ui.Shader _bottomOverlayShader(
    Size size,
    Color backdrop, {
    required double stripStart,
    required double stripLen,
    required double offsetInset,
    required double bottomLength,
  }) {
    final key = (
      size,
      _axis,
      backdrop.toARGB32(),
      stripStart,
      stripLen,
      offsetInset,
      bottomLength,
    );
    if (_cachedBottomOverlayShader != null && _bottomOverlayKey == key) {
      return _cachedBottomOverlayShader!;
    }

    final vertical = _axis == Axis.vertical;
    final colors = <Color>[];
    final stops = <double>[];
    final pts = easedFade(samples: 6).toList(growable: false);
    for (var i = pts.length - 1; i >= 0; i--) {
      final (t, opacity) = pts[i];
      final localPos = stripLen - offsetInset - t * bottomLength;
      final coverAlpha = (1.0 - opacity).clamp(0.0, 1.0);
      colors.add(backdrop.withValues(alpha: backdrop.a * coverAlpha));
      stops.add(
        math.max(
          (localPos / stripLen).clamp(0.0, 1.0),
          stops.lastOrNull ?? 0.0,
        ),
      );
    }

    assert(stops.length <= 8);
    retireShader(_cachedBottomOverlayShader);
    _bottomOverlayKey = key;
    final rect = vertical
        ? Rect.fromLTWH(0, stripStart, size.width, stripLen)
        : Rect.fromLTWH(stripStart, 0, stripLen, size.height);
    return _cachedBottomOverlayShader = LinearGradient(
      begin: vertical ? Alignment.topCenter : Alignment.centerLeft,
      end: vertical ? Alignment.bottomCenter : Alignment.centerRight,
      colors: colors,
      stops: stops,
    ).createShader(rect);
  }

  bool _paintOpaqueBackdropFade(
    Canvas canvas,
    Offset offset,
    Color backdrop, {
    required double? cover,
    required double amount,
    required bool top,
    required bool bottom,
  }) {
    if (size.isEmpty) return false;
    final vertical = _axis == Axis.vertical;
    final extent = vertical ? size.height : size.width;
    if (extent <= 0) return false;

    final offsetInset = math.min(_fadeOffset, extent / 2);
    final bottomLength = math.min(_fadeLength, extent / 2 - offsetInset);
    final topLength = math.min(
      _topFadeLength ?? _fadeLength,
      extent / 2 - offsetInset,
    );
    final hasCover = cover != null && cover > 0;
    final hasTop = hasCover || (top && amount > 0);
    var painted = false;

    canvas.save();
    canvas.translate(offset.dx, offset.dy);

    if (hasTop) {
      final rawTopEnd = hasCover
          ? math.max(
              cover + (amount > 0 ? _coverFade : 0.0),
              top ? offsetInset + topLength : 0.0,
            )
          : offsetInset + topLength;
      final stripEnd = rawTopEnd.clamp(0.0, extent);
      if (stripEnd > 0) {
        _overlayPaint.shader = _topOverlayShader(
          size,
          backdrop,
          cover,
          amount,
          top: top,
          stripEnd: stripEnd,
          offsetInset: offsetInset,
          topLength: topLength,
        );
        canvas.drawRect(
          vertical
              ? Rect.fromLTWH(0, 0, size.width, stripEnd)
              : Rect.fromLTWH(0, 0, stripEnd, size.height),
          _overlayPaint,
        );
        painted = true;
      }
    } else if (_cachedTopOverlayShader != null) {
      retireShader(_cachedTopOverlayShader);
      _cachedTopOverlayShader = null;
      _topOverlayKey = null;
    }

    if (bottom) {
      final stripLen = (offsetInset + bottomLength).clamp(0.0, extent);
      final stripStart = extent - stripLen;
      if (stripLen > 0) {
        _overlayPaint.shader = _bottomOverlayShader(
          size,
          backdrop,
          stripStart: stripStart,
          stripLen: stripLen,
          offsetInset: offsetInset,
          bottomLength: bottomLength,
        );
        canvas.drawRect(
          vertical
              ? Rect.fromLTWH(0, stripStart, size.width, stripLen)
              : Rect.fromLTWH(stripStart, 0, stripLen, size.height),
          _overlayPaint,
        );
        painted = true;
      }
    } else if (_cachedBottomOverlayShader != null) {
      retireShader(_cachedBottomOverlayShader);
      _cachedBottomOverlayShader = null;
      _bottomOverlayKey = null;
    }

    _overlayPaint.shader = null;
    canvas.restore();
    return painted;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final cover = _topCover?.call();
    final amount = (_topFadeAmount?.call() ?? 1).clamp(0.0, 1.0);
    final (:top, :bottom) = _edges?.call() ?? (top: _top, bottom: _bottom);
    // Nothing faded: painted as it is.
    if (!_masked ||
        ((cover == null || cover <= 0) && (!top || amount == 0) && !bottom)) {
      layer = null;
      _releaseShader();
      _releaseOverlayShaders();
      _debugPaintedOpaqueOverlay = false;
      super.paint(context, offset);
      return;
    }
    if (_opaqueBackdropColor case final backdrop?) {
      layer = null;
      _releaseShader();
      super.paint(context, offset);
      _debugPaintedOpaqueOverlay = _paintOpaqueBackdropFade(
        context.canvas,
        offset,
        backdrop,
        cover: cover,
        amount: amount,
        top: top,
        bottom: bottom,
      );
      return;
    }
    _releaseOverlayShaders();
    _debugPaintedOpaqueOverlay = false;
    final mask = (layer as ShaderMaskLayer?) ?? ShaderMaskLayer();
    mask
      ..shader = _shader(size, cover, amount, top: top, bottom: bottom)
      ..maskRect = _axis == Axis.vertical
          ? Rect.fromLTRB(
              offset.dx,
              offset.dy - _overshoot,
              offset.dx + size.width,
              offset.dy + size.height + _overshoot,
            )
          : Rect.fromLTRB(
              offset.dx - _overshoot,
              offset.dy,
              offset.dx + size.width + _overshoot,
              offset.dy + size.height,
            )
      ..blendMode = BlendMode.dstIn;
    layer = mask;
    context.pushLayer(mask, super.paint, offset);
  }
}
