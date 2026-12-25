import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Four-stop non-uniform sample table approximating [Curves.easeInOut] within
/// 0.019 max error (<5/255), so a two-sided mask stays within Skia's 8-stop
/// GPU-analytic linear gradient fast path (zero CPU 1D LUT texture uploads).
const List<(double, double)> easedFade4 = [
  (0.0, 0.0),
  (0.23, 0.09),
  (0.77, 0.91),
  (1.0, 1.0),
];

/// Samples of a soft fade for a gradient mask: `(t, opacity)` from fully
/// hidden at `t == 0` to fully shown at `t == 1`, eased at both ends so the
/// fade has no visible start, end or kink. Defaults to 6 intervals (7 stops)
/// to stay within Skia's 8-stop GPU-analytic gradient limit.
Iterable<(double, double)> easedFade({int samples = 6}) sync* {
  for (var i = 0; i <= samples; i++) {
    final t = i / samples;
    yield (t, Curves.easeInOut.transform(t));
  }
}

final List<Color> _bottomFadeColors = List<Color>.unmodifiable([
  for (final (_, opacity) in easedFade().toList(growable: false).reversed)
    Color.fromRGBO(255, 255, 255, opacity),
]);

final List<double> _bottomFadeStops = List<double>.unmodifiable([
  for (final (t, _) in easedFade().toList(growable: false).reversed) 1.0 - t,
]);

/// Creates a 7-stop vertical bottom-fade [ui.Shader] over [fade] using
/// precomputed stop tables so Skia stays on its GPU-analytic uniform path.
ui.Shader createBottomFadeShader(Rect fade) => ui.Gradient.linear(
  fade.topCenter,
  fade.bottomCenter,
  _bottomFadeColors,
  _bottomFadeStops,
);

final List<ui.Shader> _pendingRetiredShaders = <ui.Shader>[];
var _retiredShaderFlushScheduled = false;

void _flushRetiredShaders() {
  _retiredShaderFlushScheduled = false;
  if (_pendingRetiredShaders.isEmpty) return;
  final batch = _pendingRetiredShaders.toList(growable: false);
  _pendingRetiredShaders.clear();
  for (final sh in batch) {
    try {
      sh.dispose();
    } catch (_) {}
  }
}

/// Safely disposes [shader] after the current compositing frame finishes so
/// any [ShaderMaskLayer] referencing it is never invalidated mid-frame.
/// Batches multiple retirements within the same frame into a single post-frame
/// flush, and disposes immediately when the scheduler is idle with no pending
/// frame.
void retireShader(ui.Shader? shader) {
  if (shader == null) return;
  try {
    final sb = SchedulerBinding.instance;
    final phase = sb.schedulerPhase;
    if ((phase == SchedulerPhase.idle ||
            phase == SchedulerPhase.postFrameCallbacks) &&
        !sb.hasScheduledFrame) {
      shader.dispose();
      return;
    }
    if (!_retiredShaderFlushScheduled) {
      sb.addPostFrameCallback((_) => _flushRetiredShaders());
      _retiredShaderFlushScheduled = true;
    }
    _pendingRetiredShaders.add(shader);
  } catch (_) {
    try {
      shader.dispose();
    } catch (_) {}
  }
}

/// Repaint-only shader mask driven by a [Listenable] clock.
///
/// Updates [ShaderMaskLayer.shader] directly during [RenderObject.paint]
/// without rebuilding the widget subtree or re-laying out text, and disposes
/// every retired [ui.Shader] via [retireShader].
class OpticalShimmerMask extends SingleChildRenderObjectWidget {
  const OpticalShimmerMask({
    super.key,
    required this.repaint,
    required this.blendMode,
    required this.shaderBuilder,
    required super.child,
  });

  final Listenable? repaint;
  final BlendMode blendMode;
  final ui.Shader Function(Rect bounds) shaderBuilder;

  @override
  RenderOpticalShimmerMask createRenderObject(BuildContext context) =>
      RenderOpticalShimmerMask(repaint, blendMode, shaderBuilder);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderOpticalShimmerMask renderObject,
  ) {
    renderObject
      ..repaint = repaint
      ..blendMode = blendMode
      ..shaderBuilder = shaderBuilder;
  }
}

class RenderOpticalShimmerMask extends RenderProxyBox {
  RenderOpticalShimmerMask(this._repaint, this._blendMode, this._shaderBuilder);

  Listenable? _repaint;
  BlendMode _blendMode;
  ui.Shader Function(Rect bounds) _shaderBuilder;
  final _maskLayer = LayerHandle<ShaderMaskLayer>();
  ui.Shader? _shader;

  @visibleForTesting
  ShaderMaskLayer? get debugMaskLayer => _maskLayer.layer;

  Listenable? get repaint => _repaint;
  set repaint(Listenable? value) {
    if (identical(_repaint, value)) return;
    if (attached) _repaint?.removeListener(markNeedsPaint);
    _repaint = value;
    if (attached) _repaint?.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  BlendMode get blendMode => _blendMode;
  set blendMode(BlendMode value) {
    if (_blendMode == value) return;
    _blendMode = value;
    markNeedsPaint();
  }

  ui.Shader Function(Rect bounds) get shaderBuilder => _shaderBuilder;
  set shaderBuilder(ui.Shader Function(Rect bounds) value) {
    _shaderBuilder = value;
    markNeedsPaint();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  bool get alwaysNeedsCompositing => child != null;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _repaint?.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _repaint?.removeListener(markNeedsPaint);
    _maskLayer.layer = null;
    retireShader(_shader);
    _shader = null;
    super.detach();
    markNeedsPaint();
  }

  @override
  void dispose() {
    _repaint?.removeListener(markNeedsPaint);
    retireShader(_shader);
    _shader = null;
    _maskLayer.layer = null;
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || size.isEmpty) {
      retireShader(_shader);
      _shader = null;
      _maskLayer.layer = null;
      return;
    }
    final prev = _shader;
    final next = _shader = _shaderBuilder(Offset.zero & size);
    retireShader(prev);
    final mask = (_maskLayer.layer ?? ShaderMaskLayer())
      ..shader = next
      ..maskRect = offset & size
      ..blendMode = _blendMode;
    _maskLayer.layer = mask;
    context.pushLayer(mask, super.paint, offset);
  }
}
