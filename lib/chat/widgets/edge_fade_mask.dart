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

  @override
  RenderEdgeFadeMask createRenderObject(BuildContext context) =>
      RenderEdgeFadeMask(top, bottom, fadeLength, fadeOffset)
        ..topFadeLength = topFadeLength
        ..edges = edges
        ..axis = axis
        ..topCover = topCover
        ..coverFade = coverFade
        ..topFadeAmount = topFadeAmount
        ..repaint = repaint;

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
      ..repaint = repaint;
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

  ui.Shader? _cachedShader;
  Object? _shaderKey;

  void _releaseShader() {
    retireShader(_cachedShader);
    _cachedShader = null;
    _shaderKey = null;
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
    super.detach();
  }

  @override
  void dispose() {
    layer = null;
    _releaseShader();
    super.dispose();
  }

  // Covered or not is only known at paint: with a cover, masked throughout;
  // so with the edges read then.
  bool get _masked =>
      child != null && (_top || _bottom || _topCover != null || _edges != null);

  @override
  bool get alwaysNeedsCompositing => _masked;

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
      super.paint(context, offset);
      return;
    }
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
