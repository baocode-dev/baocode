part of '../theme_optical_widgets.dart';

// ---------------------------------------------------------------------------
// Frame-coalesced pointer sync scope (0 idle tickers, adaptive refresh rate)
// ---------------------------------------------------------------------------

class OpticalSyncData {
  const OpticalSyncData({required this.globalPointer, required this.opacity});
  final ValueListenable<Offset?> globalPointer;
  final ValueListenable<double> opacity;
}

class _SyncInherited extends InheritedWidget {
  const _SyncInherited({required this.data, required super.child});
  final OpticalSyncData? data;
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
    implements _AnimClient, _HoverClient {
  final _ptr = ValueNotifier<Offset?>(null);
  final _op = ValueNotifier<double>(0.0);
  late final _data = OpticalSyncData(globalPointer: _ptr, opacity: _op);
  double _raw = 0, _tgt = 0;
  bool _hovered = false;
  bool _hasPending = false, _pendingEnter = false;
  Offset? _pendingPos;
  Duration? _lastTs;

  void _queuePtr(Offset? pos, bool enter) {
    if (!enter &&
        !_hasPending &&
        _hovered &&
        pos != null &&
        _ptr.value != null &&
        (pos - _ptr.value!).distanceSquared < 0.56) {
      return;
    }
    _hasPending = true;
    _pendingPos = pos;
    _pendingEnter = enter;
    _MotionHub.add(this);
  }

  void _commitPending() {
    if (!_hasPending) return;
    final pos = _pendingPos, enter = _pendingEnter;
    _hasPending = _pendingEnter = false;
    _pendingPos = null;
    if (pos == null) {
      _hovered = false;
      _MotionHub.untrackHover(this);
      _fadeTo(0.0);
      return;
    }
    final p = _ptr.value;
    if (!enter && _hovered && p != null && (pos - p).distanceSquared < 0.56) {
      return;
    }
    _hovered = true;
    _MotionHub.trackHover(this);
    _fadeTo(1.0, pos);
  }

  void _fadeTo(double t, [Offset? pos]) {
    if (pos != null) _ptr.value = pos;
    if (mounted && MediaQuery.disableAnimationsOf(context)) {
      _lastTs = null;
      _raw = _tgt = _op.value = t;
      if (t == 0) _ptr.value = null;
    } else if (_tgt != t || (_raw - t).abs() > 1e-4) {
      _tgt = t;
      _lastTs = null;
    } else if (t == 0) {
      _ptr.value = null;
    }
  }

  @override
  void onWindowBackgrounded({required bool immediate}) {
    _hasPending = _pendingEnter = _hovered = false;
    _pendingPos = null;
    _MotionHub.untrackHover(this);
    if (immediate) {
      _MotionHub.remove(this);
      _lastTs = null;
      _raw = _tgt = _op.value = 0;
      _ptr.value = null;
    } else if (_raw > 0 || _tgt > 0 || _ptr.value != null) {
      _tgt = 0;
      _lastTs = null;
      _MotionHub.add(this);
    }
  }

  @override
  bool tick(Duration ts) {
    _commitPending();
    if ((_raw - _tgt).abs() <= 1e-4) {
      _lastTs = null;
      if (_tgt == 0 && !_hovered) _ptr.value = null;
      return false;
    }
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

  bool _resetFlushScheduled = false;

  void _resetTracking({bool deferNotifiers = false}) {
    _MotionHub.remove(this);
    _MotionHub.untrackHover(this);
    _hovered = _hasPending = _pendingEnter = false;
    _raw = _tgt = 0;
    _lastTs = null;
    _pendingPos = null;
    if (!deferNotifiers) {
      _op.value = 0;
      _ptr.value = null;
      return;
    }
    if ((_op.value != 0 || _ptr.value != null) && !_resetFlushScheduled) {
      _resetFlushScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _resetFlushScheduled = false;
        if (!mounted || ThemeSurfaceStyle.current != null) return;
        _op.value = 0;
        _ptr.value = null;
      });
    }
  }

  @override
  void deactivate() {
    _resetTracking();
    super.deactivate();
  }

  @override
  void dispose() {
    _MotionHub.remove(this);
    _MotionHub.untrackHover(this);
    _op.dispose();
    _ptr.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = ThemeSurfaceStyle.current != null;
    if (!active &&
        (_hovered ||
            _hasPending ||
            _raw != 0 ||
            _op.value != 0 ||
            _ptr.value != null)) {
      _resetTracking(deferNotifiers: true);
    }
    // Keep the outer widget structure stable across theme switches so toggling
    // between optical and non-optical themes never unmounts child subtrees.
    // Use translucent with default opaque:true so hover still fires over
    // empty space while hit-testing propagates to ancestor Listeners (e.g.
    // side-panel focus) when a child is hit.
    return MouseRegion(
      hitTestBehavior: HitTestBehavior.translucent,
      onEnter: active ? (e) => _queuePtr(e.position, true) : null,
      onHover: active ? (e) => _queuePtr(e.position, false) : null,
      onExit: active ? (_) => _queuePtr(null, false) : null,
      child: _SyncInherited(data: active ? _data : null, child: widget.child),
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
    this.softPillSpecular = false,
    this.syncWithScope = false,
    bool? isolateRepaints,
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
  }) : isolateRepaints = isolateRepaints ?? scale == SpecularScale.surface,
       _bits =
           (showStaticRim ? 1 : 0) |
           (showTopHighlight ? 2 : 0) |
           (showInnerTopHighlight ? 4 : 0) |
           (showLeftSelectionArc && selected ? 8 : 0) |
           (showLeftSelectionGlow && selected ? 16 : 0),
       super(
         child: (isolateRepaints ?? scale == SpecularScale.surface)
             ? OpticalRepaintBoundary._auto(child: child)
             : child,
       );

  final SpecularScale scale;
  final BorderRadius borderRadius;
  final BoxShape shape;
  final bool selected, showStaticRim, showTopHighlight, showInnerTopHighlight;
  final bool showLeftSelectionArc, showLeftSelectionGlow, enabled;
  final bool softPillSpecular,
      syncWithScope,
      isolateRepaints,
      pressed,
      supportsPressScale;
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
    bool enabled = false,
    bool hovered = false,
    bool frosted = false,
    Color? accentColor,
    Color? backgroundColor,
    Decoration? fallbackDecoration,
  }) {
    final s = ThemeSurfaceStyle.current;
    if (s == null) {
      final clipped = clipBehavior != Clip.none
          ? ClipRRect(
              borderRadius: borderRadius,
              clipBehavior: clipBehavior,
              child: child,
            )
          : child;
      return _fallback(
        clipped,
        key: key,
        w: width,
        pad: padding,
        mar: margin,
        dec: fallbackDecoration,
      );
    }
    final hc = themeColors.highContrast;
    Widget body;
    if (backgroundColor != null) {
      body = Container(
        padding: padding,
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: borderRadius,
        ),
        clipBehavior: clipBehavior,
        child: child,
      );
    } else {
      body = clipBehavior != Clip.none
          ? ClipRRect(
              borderRadius: borderRadius,
              clipBehavior: clipBehavior,
              child: child,
            )
          : child;
    }
    final Gradient? bgGradient;
    if (backgroundColor != null) {
      bgGradient = null;
    } else if (frosted) {
      bgGradient = s.frostedCardGradient(hovered: hovered);
    } else {
      final top = hovered
          ? Color.alphaBlend(s.rowHoverTop, s.bubbleSurfaceTop)
          : s.bubbleSurfaceTop;
      final bot = hovered
          ? Color.alphaBlend(s.rowHoverBottom, s.bubbleSurfaceBottom)
          : s.bubbleSurfaceBottom;
      bgGradient = _vg(top, bot);
    }
    final rim = OpticalHoverRim(
      key: key,
      scale: scale,
      borderRadius: borderRadius,
      enabled: enabled && !hc,
      isolateRepaints: false,
      showStaticRim: true,
      staticRimTopColor: accentColor != null
          ? _a(accentColor, 0.56)
          : (frosted ? null : s.bubbleRimTop),
      staticRimBottomColor: accentColor != null
          ? _a(accentColor, 0.24)
          : (frosted ? null : s.bubbleRimBottom),
      showInnerTopHighlight: showInnerTopHighlight,
      semanticTint: accentColor,
      outsetShadows: null,
      backgroundGradient: bgGradient,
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
      MediaQuery.maybeDisableAnimationsOf(c) ?? false;

  double _dpr(BuildContext c) => _contextDpr(c);

  @override
  RenderOpticalBox createRenderObject(BuildContext context) =>
      RenderOpticalBox._(
        this,
        ThemeSurfaceStyle.current,
        syncWithScope ? OpticalSyncScope.maybeOf(context) : null,
        _still(context),
        _dir(context),
        _dpr(context),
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
    _dpr(context),
  );
}

class RenderOpticalBox extends RenderProxyBox
    implements MouseTrackerAnnotation, _AnimClient, _HoverClient {
  RenderOpticalBox._(
    this._w,
    this._style,
    this._sync,
    this._still,
    this._dir,
    this._dpr,
  ) : _targetGrad = _w.backgroundGradient,
      _dispGrad = _w.backgroundGradient {
    _press = targetPressScale;
  }

  static final _fillP = Paint();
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
  bool _syncActive = false, _syncInRange = false, _boundaryActive = false;
  bool _hasPendingHover = false, _pendingEnter = false;
  Offset? _pendingPos;
  double _lastSyncOp = 0;
  TextDirection _dir;
  double _dpr;
  double _fadeRaw = 0, _fadeTgt = 0, _fadeVal = 0;
  double _gradT = 1, _press = 1, _restOp = -1, _restAlpha = -1;
  Gradient? _targetGrad, _fromGrad, _dispGrad;
  Offset? _cursor;
  Duration? _lastTs;
  Offset _childOff = Offset.zero;
  Size? _geomSz, _specSz, _restSz, _bgShSz;
  RRect? _clipRR, _rimRR;
  Path? _openRimPath, _openRimPathAlt, _closedRimPath, _closedRimPathAlt;
  (Size, double, double, double, BorderRadius)? _openRimKey, _openRimKeyAlt;
  (Size, double, BorderRadius)? _closedRimKey, _closedRimKeyAlt;
  bool _lastUsedQuadArcRimPath = false;
  SpecularMetrics? _metrics;
  Color? _peakC, _midC, _clearC, _washC;
  ui.Shader? _restSh, _rimSh, _topHLSh, _inlineHLSh, _bgSh;
  ui.Shader? _selGlowSh, _selOutlineSh, _selArcSh;
  Gradient? _bgShGrad;
  (double, int, int, int)? _rimKey;
  (double, double, double, int, int, double, double, double)? _topHLKey;
  (double, double, int, int, double)? _inlineHLKey;
  (double, int)? _selGlowKey;
  (double, int, int)? _selOutlineKey;
  (double, double, int)? _selArcKey;

  Gradient? get targetGradient => _targetGrad;
  @visibleForTesting
  bool get debugLastUsedQuadArcRimPath => _lastUsedQuadArcRimPath;
  bool get _trackHover => _style != null && _w.enabled && _sync == null;
  double get targetPressScale =>
      (_style != null &&
          _w.supportsPressScale &&
          (_down || _w.pressed) &&
          !_still)
      ? 0.97
      : 1.0;

  static const _kMaxBoundaryPixels = 4 * 1024 * 1024;
  static const _kMaxBoundaryLogicalHeight = 1600.0;

  _RenderOpticalBoundary? get _childBoundary =>
      child is _RenderOpticalBoundary ? child! as _RenderOpticalBoundary : null;

  bool get _withinBoundaryBudget {
    if (!hasSize || size.isEmpty) return true;
    if (size.height > _kMaxBoundaryLogicalHeight) return false;
    return size.width * size.height * _dpr * _dpr <= _kMaxBoundaryPixels;
  }

  bool get _wantsBoundary =>
      attached &&
      _style != null &&
      _w.isolateRepaints &&
      _w.enabled &&
      _withinBoundaryBudget &&
      (_fadeVal > 0.001 ||
          _fadeTgt > 0.001 ||
          _syncActive ||
          _gradT < 1 ||
          (_press - 1).abs() > 1e-4);

  void _syncBoundary({bool notifyParent = true}) {
    final want = _wantsBoundary;
    _childBoundary?.enabled = want;
    if (_boundaryActive == want) return;
    _boundaryActive = want;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
    if (notifyParent) parent?.markNeedsPaint();
  }

  void _clearCachedShaders() {
    _disposeShader(_restSh);
    _disposeShader(_rimSh);
    _disposeShader(_topHLSh);
    _disposeShader(_inlineHLSh);
    _disposeShader(_bgSh);
    _disposeShader(_selGlowSh);
    _disposeShader(_selOutlineSh);
    _disposeShader(_selArcSh);
    _restSh = _rimSh = _topHLSh = _inlineHLSh = _bgSh = null;
    _selGlowSh = _selOutlineSh = _selArcSh = null;
    _restSz = _bgShSz = null;
    _bgShGrad = null;
    _restOp = _restAlpha = -1;
    _rimKey = null;
    _topHLKey = null;
    _inlineHLKey = null;
    _selGlowKey = null;
    _selOutlineKey = null;
    _selArcKey = null;
    _openRimPath = _openRimPathAlt = null;
    _openRimKey = _openRimKeyAlt = null;
    _closedRimPath = _closedRimPathAlt = null;
    _closedRimKey = _closedRimKeyAlt = null;
  }

  @override
  bool get isRepaintBoundary => _boundaryActive;

  @override
  Rect get paintBounds {
    final base = super.paintBounds;
    if (_style == null || base.isEmpty) return base;
    final sw = _w.outsetShadows;
    if (sw != null && sw.isNotEmpty) {
      final spec = _ShadowSpec.of(sw);
      if (spec.hasVisible) {
        return Rect.fromLTRB(
          base.left - spec.padL.ceilToDouble() - 1,
          base.top - spec.padT.ceilToDouble() - 1,
          base.right + spec.padR.ceilToDouble() + 1,
          base.bottom + spec.padB.ceilToDouble() + 1,
        );
      }
    }
    return base.inflate(2.0);
  }

  @override
  void adoptChild(RenderObject child) {
    super.adoptChild(child);
    if (child is _RenderOpticalBoundary) child.enabled = _boundaryActive;
  }

  @override
  void reassemble() {
    _ShadowAtlas.clear();
    _GlowAtlas.clear();
    _geomSz = _specSz = null;
    _clearCachedShaders();
    super.reassemble();
  }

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
      final softPill = _w.softPillSpecular;
      _metrics = softPill
          ? SpecularMetrics(
              radius: (math.max(1.0, sz.shortestSide) * 1.15).clamp(24.0, 36.0),
              strokeWidth: 1.0,
              peakAlpha: 0.09,
              midAlpha: 0.045,
              restRimAlpha: 0.0,
              surfaceGlowAlpha: 0.025,
            )
          : SpecularMetrics.resolve(_w.scale, sz, selected: _w.selected);
      final tint = _w.semanticTint;
      final basePeak = softPill
          ? s.compactPillSpecularPeakColor
          : s.specularPeakColor;
      _peakC = tint != null ? _mix(basePeak, tint, 0.35) : basePeak;
      _midC = tint ?? s.specularMidColor;
      _clearC = _a(_midC!, 0);
      _washC = tint ?? s.surfaceGlowColor;
    }
    return _metrics!;
  }

  bool _inDeadZone(Offset p, double r) =>
      p.dx > r && size.width - p.dx > r && p.dy > r && size.height - p.dy > r;

  bool _inSpecularRange(Offset cur, Size sz, SpecularMetrics m) {
    final surfaceOnly =
        _w.scale == SpecularScale.surface && m.surfaceGlowAlpha <= 0;
    final r = surfaceOnly
        ? m.radius + 4
        : m.radius * (_w.scale == SpecularScale.micro ? 1.1 : 1.05) + 4;
    if (cur.dx < -r ||
        cur.dx > sz.width + r ||
        cur.dy < -r ||
        cur.dy > sz.height + r) {
      return false;
    }
    return !surfaceOnly || !_inDeadZone(cur, r);
  }

  void _onSync() {
    final s = _style, sync = _sync;
    if (!attached || s == null || sync == null || !_w.enabled) return;
    if (!hasSize || size.isEmpty) return;
    final op = sync.opacity.value, gp = sync.globalPointer.value;
    if (op <= 0.001 || gp == null) {
      if (!_syncActive) return;
      _syncActive = _syncInRange = false;
      _lastSyncOp = 0;
      _syncBoundary();
      markNeedsPaint();
      return;
    }
    final sz = size, m = _ensureSpecMetrics(sz, s);
    final inRange = _inSpecularRange(globalToLocal(gp), sz, m);
    final restChanged = m.restRimAlpha > 0 && (op - _lastSyncOp).abs() > 1e-4;
    if (!inRange && !_syncInRange && !restChanged) return;
    _syncInRange = inRange;
    _syncActive = inRange || m.restRimAlpha > 0;
    _lastSyncOp = op;
    _syncBoundary();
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
    double dpr,
  ) {
    final p = _w, prevPress = targetPressScale;
    final styleChanged = !identical(_style, style);
    final layoutDirty =
        p.width != w.width ||
        p.height != w.height ||
        p.constraints != w.constraints ||
        p.padding != w.padding ||
        p.alignment != w.alignment ||
        _dir != dir;
    var dirty =
        styleChanged ||
        _dpr != dpr ||
        p._bits != w._bits ||
        p.leftSelectionGlowAlphaScale != w.leftSelectionGlowAlphaScale ||
        p.innerTopHighlightColor != w.innerTopHighlightColor ||
        p.staticRimTopColor != w.staticRimTopColor ||
        p.staticRimBottomColor != w.staticRimBottomColor ||
        !_sameShadows(p.outsetShadows, w.outsetShadows);
    if (styleChanged || _dpr != dpr) {
      _geomSz = null;
      _specSz = null;
      _clearCachedShaders();
    }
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
        p.softPillSpecular != w.softPillSpecular ||
        p.semanticTint != w.semanticTint) {
      _specSz = null;
      dirty = true;
    }
    final styleCleared = style == null && _style != null;
    if (p.enabled != w.enabled || styleCleared) {
      _hovered = _dead = _syncActive = _syncInRange = _hasPendingHover = false;
      _pendingEnter = false;
      _pendingPos = _cursor = null;
      _MotionHub.untrackHover(this);
      if (styleCleared) {
        _MotionHub.remove(this);
        _down = false;
        _press = 1.0;
        _fromGrad = null;
        _gradT = 1;
        _dispGrad = _targetGrad = w.backgroundGradient;
        _lastTs = null;
      }
      _lastSyncOp = _fadeRaw = _fadeTgt = _fadeVal = 0;
      dirty = true;
    }
    _w = w;
    _style = style;
    _still = still;
    _dir = dir;
    _dpr = dpr;
    if (!w.supportsPressScale) _down = false;

    final immediate = still || style == null;
    final nextPress = targetPressScale;
    if (prevPress != nextPress || (immediate && _press != nextPress)) {
      immediate ? _press = nextPress : _schedule();
      dirty = true;
    }
    if (!identical(_targetGrad, w.backgroundGradient) &&
        _targetGrad != w.backgroundGradient) {
      _fromGrad = immediate ? null : _dispGrad;
      _targetGrad = w.backgroundGradient;
      _gradT = immediate ? 1 : 0;
      immediate ? _dispGrad = w.backgroundGradient : _schedule();
      dirty = true;
    }
    layoutDirty ? markNeedsLayout() : (dirty ? markNeedsPaint() : null);
    _syncBoundary();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _bindSync(_sync, true);
    _bindGap(_w.topBorderGap, true);
    _syncBoundary(notifyParent: false);
  }

  @override
  void detach() {
    _MotionHub.remove(this);
    _MotionHub.untrackHover(this);
    _bindSync(_sync, false);
    _bindGap(_w.topBorderGap, false);
    _clearCachedShaders();
    _hovered = _down = _dead = _syncActive = _syncInRange = false;
    final wasBoundary = _boundaryActive;
    _boundaryActive = _hasPendingHover = _pendingEnter = false;
    _childBoundary?.enabled = false;
    if (wasBoundary) markNeedsCompositingBitsUpdate();
    _lastSyncOp = _fadeRaw = _fadeTgt = _fadeVal = 0;
    _pendingPos = _cursor = _fromGrad = _lastTs = null;
    _gradT = 1;
    _dispGrad = _targetGrad;
    _press = targetPressScale;
    super.detach();
  }

  @override
  void dispose() {
    _MotionHub.remove(this);
    _MotionHub.untrackHover(this);
    _clearCachedShaders();
    super.dispose();
  }

  bool get _hasLayout =>
      (_w.width ?? _w.height ?? _w.constraints ?? _w.padding ?? _w.alignment) !=
      null;
  EdgeInsets get _padding => _w.padding?.resolve(_dir) ?? EdgeInsets.zero;

  BoxConstraints _outerConstraints(BoxConstraints incoming) {
    final box = _w.constraints?.enforce(incoming) ?? incoming;
    return (_w.width == null && _w.height == null)
        ? box
        : BoxConstraints.tightFor(
            width: _w.width,
            height: _w.height,
          ).enforce(box);
  }

  BoxConstraints _innerConstraints(BoxConstraints outer, EdgeInsets pad) {
    final inner = outer.deflate(pad);
    return _w.alignment == null ? inner : inner.loosen();
  }

  Offset _childOffset(Size outer, Size inner, EdgeInsets pad) {
    final rem = Offset(
      math.max(0.0, outer.width - pad.horizontal) - inner.width,
      math.max(0.0, outer.height - pad.vertical) - inner.height,
    );
    return pad.topLeft +
        (_w.alignment?.resolve(_dir).alongOffset(rem) ?? Offset.zero);
  }

  double _intrinsic(
    double cross, {
    required bool horizontal,
    required bool max,
  }) {
    final pad = _padding, outer = _outerConstraints(const BoxConstraints());
    if (horizontal) {
      if (outer.hasBoundedWidth && outer.hasTightWidth) return outer.minWidth;
      final ih = math.max(0.0, outer.constrainHeight(cross) - pad.vertical);
      final w =
          (max
              ? super.computeMaxIntrinsicWidth(ih)
              : super.computeMinIntrinsicWidth(ih)) +
          pad.horizontal;
      return outer.hasInfiniteWidth ? w : outer.constrainWidth(w);
    }
    if (outer.hasBoundedHeight && outer.hasTightHeight) return outer.minHeight;
    final iw = math.max(0.0, outer.constrainWidth(cross) - pad.horizontal);
    final h =
        (max
            ? super.computeMaxIntrinsicHeight(iw)
            : super.computeMinIntrinsicHeight(iw)) +
        pad.vertical;
    return outer.hasInfiniteHeight ? h : outer.constrainHeight(h);
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _intrinsic(height, horizontal: true, max: false);
  @override
  double computeMaxIntrinsicWidth(double height) =>
      _intrinsic(height, horizontal: true, max: true);
  @override
  double computeMinIntrinsicHeight(double width) =>
      _intrinsic(width, horizontal: false, max: false);
  @override
  double computeMaxIntrinsicHeight(double width) =>
      _intrinsic(width, horizontal: false, max: true);

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    if (!_hasLayout) return super.computeDryLayout(constraints);
    final pad = _padding, outer = _outerConstraints(constraints);
    final inner =
        child?.getDryLayout(_innerConstraints(outer, pad)) ?? Size.zero;
    return outer.constrain(pad.inflateSize(inner));
  }

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    if (!_hasLayout) return super.computeDryBaseline(constraints, baseline);
    final box = child;
    if (box == null) return null;
    final pad = _padding, outer = _outerConstraints(constraints);
    final inner = _innerConstraints(outer, pad);
    final dist = box.getDryBaseline(inner, baseline);
    if (dist == null) return null;
    final cSz = box.getDryLayout(inner);
    return dist +
        _childOffset(outer.constrain(pad.inflateSize(cSz)), cSz, pad).dy;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    final dist = super.computeDistanceToActualBaseline(baseline);
    return dist == null ? null : dist + _childOff.dy;
  }

  @override
  void performLayout() {
    if (!_hasLayout) {
      _childOff = Offset.zero;
      super.performLayout();
    } else {
      final pad = _padding, outer = _outerConstraints(constraints), box = child;
      box?.layout(_innerConstraints(outer, pad), parentUsesSize: true);
      final cSz = box?.size ?? Size.zero;
      size = outer.constrain(pad.inflateSize(cSz));
      _childOff = box == null ? Offset.zero : _childOffset(size, cSz, pad);
    }
    final want = _wantsBoundary;
    if (_boundaryActive != want ||
        (_childBoundary?.isRepaintBoundary ?? want) != want) {
      _syncBoundary(notifyParent: false);
    }
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (_pressTransform case final t?) transform.multiply(t);
    transform.translateByDouble(_childOff.dx, _childOff.dy, 0, 1);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final c = child;
    if (c == null) return false;
    if (_pressTransform case final t?) {
      t.translateByDouble(_childOff.dx, _childOff.dy, 0, 1);
      return result.addWithPaintTransform(
        transform: t,
        position: position,
        hitTest: (r, p) => c.hitTest(r, position: p),
      );
    }
    return _childOff == Offset.zero
        ? c.hitTest(result, position: position)
        : result.addWithPaintOffset(
            offset: _childOff,
            position: position,
            hitTest: (r, p) => c.hitTest(r, position: p),
          );
  }

  void _fadeOut({
    required bool immediate,
    bool clearCursor = true,
    bool scheduleFade = false,
  }) {
    if (immediate || _still) {
      final had =
          _fadeRaw > 0 ||
          _fadeTgt > 0 ||
          _fadeVal > 0 ||
          (clearCursor && _cursor != null);
      _fadeRaw = _fadeTgt = _fadeVal = 0;
      if (clearCursor) _cursor = null;
      _syncBoundary();
      if (had) markNeedsPaint();
    } else if (_fadeRaw > 0 || _fadeTgt > 0) {
      _fadeTgt = 0;
      if (scheduleFade) _schedule();
      _syncBoundary();
      markNeedsPaint();
    } else {
      if (clearCursor) _cursor = null;
      _syncBoundary();
    }
  }

  @override
  void onWindowBackgrounded({required bool immediate}) {
    if (!attached) return;
    _hasPendingHover = _pendingEnter = _hovered = _dead = false;
    _pendingPos = null;
    _MotionHub.untrackHover(this);
    _fadeOut(immediate: immediate, clearCursor: true, scheduleFade: true);
  }

  bool _isSurfaceDeadZone(Offset pos) {
    final s = _style;
    if (_w.scale != SpecularScale.surface || s == null || !hasSize) {
      return false;
    }
    final m = _ensureSpecMetrics(size, s);
    return m.surfaceGlowAlpha <= 0 && _inDeadZone(pos, m.radius + 12);
  }

  void _queueHover(Offset? pos, bool enter) {
    _hasPendingHover = true;
    _pendingPos = pos;
    _pendingEnter = enter;
    _schedule();
  }

  void _commitPendingHover() {
    if (!_hasPendingHover) return;
    final pos = _pendingPos, enter = _pendingEnter;
    _hasPendingHover = _pendingEnter = false;
    _pendingPos = null;
    _applyHover(pos, enter);
  }

  void _applyHover(Offset? pos, bool enter) {
    if (pos == null) {
      _hovered = _dead = false;
      _MotionHub.untrackHover(this);
      _fadeOut(immediate: false, clearCursor: true);
      return;
    }
    if (_isSurfaceDeadZone(pos)) {
      _dead = _hovered = true;
      _cursor = pos;
      _MotionHub.untrackHover(this);
      _fadeOut(immediate: false, clearCursor: false);
      return;
    }
    final prev = _cursor;
    if (!enter &&
        _hovered &&
        !_dead &&
        prev != null &&
        (pos - prev).distanceSquared < 0.56) {
      return;
    }
    _dead = false;
    _hovered = true;
    _cursor = pos;
    _MotionHub.trackHover(this);
    if (_still) {
      _fadeRaw = _fadeTgt = _fadeVal = 1;
    } else if (_fadeTgt != 1 || _fadeRaw < 1) {
      _fadeTgt = 1;
    }
    _syncBoundary();
    markNeedsPaint();
  }

  @override
  bool tick(Duration ts) {
    if (!attached) return false;
    _commitPendingHover();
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
        _gradT = math.min(
          1,
          _gradT + dt / math.max(1, _w.backgroundDuration.inMicroseconds),
        );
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
    _syncBoundary();
    return keep;
  }

  @override
  MouseCursor get cursor => MouseCursor.defer;
  @override
  bool get validForMouseTracker => attached;
  @override
  PointerEnterEventListener? get onEnter =>
      _trackHover ? (e) => _queueHover(e.localPosition, true) : null;
  @override
  PointerExitEventListener? get onExit =>
      _trackHover ? (_) => _queueHover(null, false) : null;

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
      final pos = event.localPosition;
      // Steady-state dead-zone interior hover: discard in O(1) without waking
      // _MotionHub or scheduling any frame callback.
      if (_dead &&
          !_hasPendingHover &&
          _fadeRaw == 0 &&
          _fadeTgt == 0 &&
          _isSurfaceDeadZone(pos)) {
        _cursor = pos;
        return;
      }
      if (!_hasPendingHover &&
          _hovered &&
          !_dead &&
          _cursor != null &&
          (pos - _cursor!).distanceSquared < 0.56) {
        return;
      }
      _queueHover(pos, false);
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
      _syncBoundary();
      markNeedsPaint();
    } else {
      _schedule();
      _syncBoundary();
    }
  }

  RRect _geom(Size sz, bool rim) {
    if (_geomSz != sz) {
      _geomSz = sz;
      _clipRR = _rimRR = null;
      _openRimPath = _openRimPathAlt = null;
      _openRimKey = _openRimKeyAlt = null;
      _closedRimPath = _closedRimPathAlt = null;
      _closedRimKey = _closedRimKeyAlt = null;
    }
    final rect = Offset.zero & sz;
    final sw = _style?.rimStrokeWidthFor(_dpr) ?? 1.0;
    return rim
        ? (_rimRR ??= _rrectFor(rect, _w.borderRadius, _w.shape, sw))
        : (_clipRR ??= _rrectFor(rect, _w.borderRadius, _w.shape, 0));
  }

  static bool _canOpenTopRim(RRect rr, double gL, double gR) {
    final s = _normalizeOpticalRRect(rr);
    final tlX = s.tlRadiusX > 0 && s.tlRadiusY > 0 ? s.tlRadiusX : 0.0;
    final trX = s.trRadiusX > 0 && s.trRadiusY > 0 ? s.trRadiusX : 0.0;
    return gL >= s.left + tlX && gR <= s.right - trX;
  }

  /// Builds a 2-slot cached clockwise quadratic-Bézier open-top rounded-rect
  /// path skipping `[gL, gR]`, avoiding both `ClipOp.difference` (Metal stencil
  /// attachment), `kConic_Verb` (Skia Metal `HairlineConicOp` bug), and
  /// same-frame cache thrashing when static rim and specular stroke widths
  /// differ (e.g. `dpr == 1.0` with `SpecularScale.micro`).
  Path _openRimFor(Size sz, RRect rr, double stroke, double gL, double gR) {
    final key = (sz, stroke, gL, gR, _w.borderRadius);
    if (_openRimPath != null && _openRimKey == key) return _openRimPath!;
    if (_openRimPathAlt != null && _openRimKeyAlt == key) {
      final path = _openRimPathAlt!;
      _openRimPathAlt = _openRimPath;
      _openRimKeyAlt = _openRimKey;
      _openRimPath = path;
      _openRimKey = key;
      return path;
    }
    final built = _buildOpticalRRectPath(rr, topGapLeft: gL, topGapRight: gR);
    _openRimPathAlt = _openRimPath;
    _openRimKeyAlt = _openRimKey;
    _openRimPath = built;
    _openRimKey = key;
    return built;
  }

  /// Builds a 2-slot cached clockwise quadratic-Bézier closed rounded-rect path
  /// for non-uniform corner radii (e.g. `topLeft: 0` under a flush tab or while
  /// animating `0 <-> 16`), because Skia Ganesh Metal falls back from
  /// `GrRRectOp` to conic `HairlineConicOp` on non-uniform `RRect` strokes.
  Path _closedRimFor(Size sz, RRect rr, double stroke) {
    final key = (sz, stroke, _w.borderRadius);
    if (_closedRimPath != null && _closedRimKey == key) return _closedRimPath!;
    if (_closedRimPathAlt != null && _closedRimKeyAlt == key) {
      final path = _closedRimPathAlt!;
      _closedRimPathAlt = _closedRimPath;
      _closedRimKeyAlt = _closedRimKey;
      _closedRimPath = path;
      _closedRimKey = key;
      return path;
    }
    final built = _buildOpticalRRectPath(rr);
    _closedRimPathAlt = _closedRimPath;
    _closedRimKeyAlt = _closedRimKey;
    _closedRimPath = built;
    _closedRimKey = key;
    return built;
  }

  /// Returns a quadratic-arc rim [Path] whenever an open top gap is active or
  /// [rr] has non-uniform corners; returns `null` for uniform circular closed
  /// [RRect]s so they stay on Skia's fast analytic `GrRRectOp` path.
  Path? _rimPathFor(Size sz, RRect rr, double stroke, double? gL, double? gR) {
    if (rr.isEmpty) return null;
    if (gL != null && gR != null) {
      _lastUsedQuadArcRimPath = true;
      return _openRimFor(sz, rr, stroke, gL, gR);
    }
    if (_w.shape != BoxShape.circle && !_isUniformCircularRRect(rr)) {
      _lastUsedQuadArcRimPath = true;
      return _closedRimFor(sz, rr, stroke);
    }
    _lastUsedQuadArcRimPath = false;
    return null;
  }

  void _strokeCached(
    Canvas c,
    RRect rr,
    ui.Shader sh, [
    double sw = 1,
    Path? rimPath,
  ]) {
    if (rr.isEmpty) return;
    _strokeP
      ..strokeWidth = sw
      ..shader = sh;
    try {
      rimPath != null
          ? c.drawPath(rimPath, _strokeP)
          : c.drawRRect(rr, _strokeP);
    } finally {
      _strokeP.shader = null;
    }
  }

  void _drawLineCached(
    Canvas c,
    Offset p1,
    Offset p2,
    ui.Shader sh,
    double sw,
  ) {
    _strokeP
      ..strokeWidth = sw
      ..shader = sh;
    try {
      c.drawLine(p1, p2, _strokeP);
    } finally {
      _strokeP.shader = null;
    }
  }

  void _strokeTemp(
    Canvas c,
    RRect rr,
    ui.Shader sh, [
    double sw = 1,
    Path? rimPath,
  ]) {
    if (rr.isEmpty) {
      _disposeShader(sh);
      return;
    }
    _strokeP.strokeWidth = sw;
    _withShader(
      _strokeP,
      sh,
      () => rimPath != null
          ? c.drawPath(rimPath, _strokeP)
          : c.drawRRect(rr, _strokeP),
    );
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
        devicePixelRatio: _dpr,
      );
    }
    if ((w._bits & 16) != 0 && w.leftSelectionGlowAlphaScale > 0) {
      final g = _a(
        s.selectedRadialGlow,
        (s.selectedRadialGlow.a * w.leftSelectionGlowAlphaScale).clamp(
          0.0,
          1.0,
        ),
      );
      final key = (sz.height, g.toARGB32());
      if (_selGlowSh == null || _selGlowKey != key) {
        _disposeShader(_selGlowSh);
        _selGlowKey = key;
        _selGlowSh = createEllipticRadialShader(
          Offset(0, sz.height * 0.5),
          64,
          math.max(sz.height, 16),
          [g, _a(g, g.a * 0.30), _a(g, 0)],
          const [0.0, 0.55, 1.0],
        );
      }
      _fillP.shader = _selGlowSh;
      try {
        c.drawRRect(_geom(sz, false), _fillP);
      } finally {
        _fillP.shader = null;
      }
    }
    if (_dispGrad case final grad?) {
      if (_gradT >= 1) {
        if (_bgSh == null ||
            _bgShSz != sz ||
            (!identical(_bgShGrad, grad) && _bgShGrad != grad)) {
          _disposeShader(_bgSh);
          _bgShSz = sz;
          _bgShGrad = grad;
          _bgSh = grad.createShader(Offset.zero & sz);
        }
        _fillP.shader = _bgSh;
        try {
          c.drawRRect(_geom(sz, false), _fillP);
        } finally {
          _fillP.shader = null;
        }
      } else {
        _withShader(
          _fillP,
          grad.createShader(Offset.zero & sz),
          () => c.drawRRect(_geom(sz, false), _fillP),
        );
      }
    }
  }

  void _paintFg(Canvas c, Size sz, ThemeSurfaceStyle s, double op) {
    final w = _w, br = w.borderRadius, bits = w._bits;
    final circle = w.shape == BoxShape.circle;
    final rimStroke = s.rimStrokeWidthFor(_dpr);
    final rimHalf = rimStroke * 0.5;
    var clippedGap = false;
    var openGap = false;
    double? gapLeft;
    double? gapRight;
    if (w.topBorderGap?.value case final gap?
        when !circle &&
            sz.width > 0 &&
            gap.left.isFinite &&
            gap.right.isFinite) {
      final gL = gap.left.clamp(0.0, sz.width);
      final gR = gap.right.clamp(gL, sz.width);
      if (gR > gL) {
        gapLeft = gL;
        gapRight = gR;
        final rimRR = _geom(sz, true);
        if ((bits & 8) == 0 && _canOpenTopRim(rimRR, gL, gR)) {
          openGap = true;
        } else {
          c
            ..save()
            ..clipRect(
              Rect.fromLTRB(gL, -2, gR, 2.0),
              clipOp: ui.ClipOp.difference,
              doAntiAlias: false,
            );
          clippedGap = true;
        }
      }
    }
    if ((bits & 1) != 0) {
      final custom =
          w.staticRimTopColor != null || w.staticRimBottomColor != null;
      final c0 = custom
          ? (w.staticRimTopColor ?? s.rimTopColor)
          : s.rimColors[0];
      final c1 = custom
          ? (w.staticRimBottomColor ?? s.rimColors[2])
          : s.rimColors[1];
      final c2 = custom ? 0 : s.rimColors[2].toARGB32();
      final key = (sz.height, c0.toARGB32(), c1.toARGB32(), custom ? -1 : c2);
      if (_rimSh == null || _rimKey != key) {
        _disposeShader(_rimSh);
        _rimKey = key;
        _rimSh = _vSh(
          sz.height,
          custom ? [c0, c1] : s.rimColors,
          custom ? null : const [0.0, 0.38, 1.0],
        );
      }
      final rimRR = _geom(sz, true);
      final rimPath = _rimPathFor(
        sz,
        rimRR,
        rimStroke,
        openGap ? gapLeft : null,
        openGap ? gapRight : null,
      );
      _strokeCached(c, rimRR, _rimSh!, rimStroke, rimPath);
    }
    if ((bits & 4) != 0 && (bits & 2) == 0 && !circle && sz.width > 12) {
      final core = w.innerTopHighlightColor ?? s.innerTopHighlightColor;
      if (core.a > 0.001) {
        final l = math.max(br.topLeft.x * 0.85, 4.0);
        final r = math.max(br.topRight.x * 0.85, 4.0);
        final endX = sz.width - r;
        if (endX - l > 6) {
          final flank = s.topHighlightFlankColor.a > 0.001
              ? _a(
                  s.topHighlightFlankColor,
                  (s.topHighlightFlankColor.a * 0.85).clamp(0.0, 1.0),
                )
              : _a(core, core.a * 0.55);
          final p1 = Offset(l, rimHalf), p2 = Offset(endX, rimHalf);
          final key = (l, endX, core.toARGB32(), flank.toARGB32(), rimHalf);
          if (_inlineHLSh == null || _inlineHLKey != key) {
            _disposeShader(_inlineHLSh);
            _inlineHLKey = key;
            _inlineHLSh = _fiveStopLineShader(p1, p2, flank, core);
          }
          if (openGap) {
            final gL = gapLeft!, gR = gapRight!;
            if (gL > l) {
              _drawLineCached(
                c,
                p1,
                Offset(math.min(gL, endX), rimHalf),
                _inlineHLSh!,
                rimStroke,
              );
            }
            if (gR < endX) {
              _drawLineCached(
                c,
                Offset(math.max(gR, l), rimHalf),
                p2,
                _inlineHLSh!,
                rimStroke,
              );
            }
          } else {
            _drawLineCached(c, p1, p2, _inlineHLSh!, rimStroke);
          }
        }
      }
    }
    if ((bits & 2) != 0 && !circle && sz.width > 48) {
      final l = math.max(br.topLeft.x, sz.width * 0.05);
      final r = math.max(br.topRight.x, sz.width * 0.05);
      if (sz.width - l - r > 16) {
        final f = s.topHighlightFlankColor, tc = s.topHighlightColor;
        final p1 = Offset(l, rimHalf), p2 = Offset(sz.width - r, rimHalf);
        final key = (
          l,
          sz.width - r,
          sz.width,
          f.toARGB32(),
          tc.toARGB32(),
          rimHalf,
          gapLeft ?? -1.0,
          gapRight ?? -1.0,
        );
        if (_topHLSh == null || _topHLKey != key) {
          _disposeShader(_topHLSh);
          _topHLKey = key;
          if (gapLeft == null || gapRight == null) {
            _topHLSh = _fiveStopLineShader(p1, p2, f, tc);
          } else {
            final cl = _a(f, 0);
            const fadeW = 28.0;
            final span = (sz.width - r) - l;
            final gL = gapLeft;
            final gR = gapRight;
            Color sampleBase(double t) {
              if (t <= 0.24) return Color.lerp(cl, f, t / 0.24)!;
              if (t <= 0.50) return Color.lerp(f, tc, (t - 0.24) / 0.26)!;
              if (t <= 0.76) return Color.lerp(tc, f, (t - 0.50) / 0.26)!;
              return Color.lerp(f, cl, (t - 0.76) / 0.24)!;
            }

            double gapMask(double x) {
              if (x >= gL && x <= gR) return 0.0;
              if (x < gL && x > gL - fadeW) {
                final u = (gL - x) / fadeW;
                return u * u * (3.0 - 2.0 * u);
              }
              if (x > gR && x < gR + fadeW) {
                final u = (x - gR) / fadeW;
                return u * u * (3.0 - 2.0 * u);
              }
              return 1.0;
            }

            final rawTs = <double>[0.0, 0.24, 0.50, 0.76, 1.0];
            for (var i = 0; i <= 6; i++) {
              final k = i / 6.0;
              rawTs
                ..add(((gL - fadeW * (1.0 - k) - l) / span).clamp(0.0, 1.0))
                ..add(((gR + fadeW * k - l) / span).clamp(0.0, 1.0));
            }
            rawTs.sort();
            final stops = <double>[];
            for (final t in rawTs) {
              if (stops.isEmpty || (t - stops.last) > 1e-4) stops.add(t);
            }
            if (stops.last < 1.0) stops.add(1.0);
            final colors = [
              for (final t in stops)
                (() {
                  final base = sampleBase(t);
                  final m = gapMask(l + t * span);
                  return _a(base, base.a * m);
                })(),
            ];
            _topHLSh = ui.Gradient.linear(p1, p2, colors, stops);
          }
        }
        _drawLineCached(c, p1, p2, _topHLSh!, rimStroke);
      }
    }
    if ((bits & 8) != 0 && !circle) {
      final outlineKey = (
        sz.height,
        s.selectedOutlineTop.toARGB32(),
        s.selectedOutlineBottom.toARGB32(),
      );
      if (_selOutlineSh == null || _selOutlineKey != outlineKey) {
        _disposeShader(_selOutlineSh);
        _selOutlineKey = outlineKey;
        _selOutlineSh = _vSh(sz.height, [
          s.selectedOutlineTop,
          s.selectedOutlineBottom,
        ]);
      }
      final selRR = _geom(sz, true);
      _strokeCached(
        c,
        selRR,
        _selOutlineSh!,
        rimStroke,
        _rimPathFor(sz, selRR, rimStroke, null, null),
      );
      final cy = sz.height * 0.5, sy = math.max(sz.height * 0.92, 18.0) / 28.0;
      final arcW = s.selectedArcStrokeWidth;
      final arcKey = (cy, sy, s.selectedArcColors.first.toARGB32());
      if (_selArcSh == null || _selArcKey != arcKey) {
        _disposeShader(_selArcSh);
        _selArcKey = arcKey;
        _arcMat[5] = sy;
        _arcMat[13] = cy * (1 - sy);
        _selArcSh = _rSh(Offset(0, cy), 28, s.selectedArcColors, const [
          0.0,
          0.28,
          0.62,
          0.86,
          1.0,
        ], _arcMat);
      }
      _strokeCached(
        c,
        _rrectFor(Offset.zero & sz, br, w.shape, arcW),
        _selArcSh!,
        arcW,
      );
    }
    if (op > 0.001) {
      _paintSpecular(
        c,
        sz,
        s,
        op,
        openGapLeft: openGap ? gapLeft : null,
        openGapRight: openGap ? gapRight : null,
      );
    }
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
    if (_pressTransform case final t?) {
      context.pushTransform(needsCompositing, offset, t, _paintContent);
    } else {
      _paintContent(context, offset);
    }
  }

  void _paintSpecular(
    Canvas canvas,
    Size sz,
    ThemeSurfaceStyle s,
    double op, {
    double? openGapLeft,
    double? openGapRight,
  }) {
    final sync = _sync, g = sync?.globalPointer.value;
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
      _withShader(
        _fillP,
        _rSh(cur, wr, _washCols, const [0.0, 0.56, 1.0]),
        () => canvas.drawRRect(_geom(sz, false), _fillP),
      );
    }
    final rimStroke = s.rimStrokeWidthFor(_dpr);
    final specStroke = math.min(m.strokeWidth, rimStroke);
    final brr = specStroke == rimStroke
        ? _geom(sz, true)
        : _rrectFor(Offset.zero & sz, _w.borderRadius, _w.shape, specStroke);
    final useOpenGap =
        openGapLeft != null &&
        openGapRight != null &&
        _canOpenTopRim(brr, openGapLeft, openGapRight);
    final rimPath = _rimPathFor(
      sz,
      brr,
      specStroke,
      useOpenGap ? openGapLeft : null,
      useOpenGap ? openGapRight : null,
    );
    if (m.restRimAlpha > 0) {
      if (_restSh == null ||
          _restSz != sz ||
          _restOp != op ||
          _restAlpha != m.restRimAlpha) {
        _disposeShader(_restSh);
        _restSz = sz;
        _restOp = op;
        _restAlpha = m.restRimAlpha;
        _restCols[0] = _a(const Color(0xFFFFFFFF), m.restRimAlpha * op);
        _restCols[1] = _a(const Color(0xFFFFFFFF), m.restRimAlpha * 0.35 * op);
        _restSh = _vSh(sz.height, _restCols);
      }
      _strokeCached(canvas, brr, _restSh!, specStroke, rimPath);
    }
    _specCols[0] = _a(_peakC!, m.peakAlpha * op);
    _specCols[1] = _a(_midC!, m.midAlpha * op);
    _specCols[2] = _specCols[3] = _clearC!;
    _strokeTemp(
      canvas,
      brr,
      _rSh(cur, m.radius, _specCols, const [0.0, 0.42, 0.74, 1.0]),
      specStroke,
      rimPath,
    );
  }
}
