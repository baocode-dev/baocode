import 'dart:async';
import 'dart:io' show ProcessInfo;
import 'dart:ui' show FramePhase, FrameTiming, PlatformDispatcher;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../base/quiet_view.dart';
import '../platform/event_log.dart';
import 'hang_watch.dart';
import 'jank_sample.dart';

/// Writes to the event log ([appEvent], under `slow`) a frame that held
/// the UI thread [FrameWatch.slow] or longer, or took as long to draw:
/// what its parts took, and what the app had then (the semantics tree and
/// its size, the render tree's, the conversations shown, memory). And
/// when the semantics tree comes and goes: something reading the window
/// (Windows' input methods, a screen reader) turns it on.
///
/// What a hang report (windows/runner/hang_watchdog.h) does not tell: the
/// state it came in, and the slow frames before it. A line only for a slow
/// frame, and not more than one each [_gap] (but those of a second or
/// more) nor [_most] in a run: a few kilobytes where all is well.
///
/// And, under `jank`, a stretch of frames each too short for a line of its
/// own but slow one after another (scrolling that stutters for minutes, the
/// CPU busy): what they took, as [JankWindow] sums them up; on the
/// desktops, with a sample of the app's stacks then ([JankSampler]), which
/// names the code they were in.
class FrameWatch with WidgetsBindingObserver {
  /// Creates a standalone watcher instance for unit testing without attaching
  /// global binding listeners.
  @visibleForTesting
  factory FrameWatch.forTesting({
    Duration slow = const Duration(milliseconds: 250),
    int Function()? clockMicros,
  }) => FrameWatch._(slow.inMicroseconds, clockMicros);

  FrameWatch._(this.slow, [this._clockMicros]);

  final int Function()? _clockMicros;

  int get _nowMicros => _clockMicros?.call() ?? _clock.elapsedMicroseconds;

  @visibleForTesting
  void debugSceneSubmitted(int viewId) => _sceneSubmitted(viewId);

  @visibleForTesting
  void debugCheckPresentStall() => _checkPresentStall();

  @visibleForTesting
  void debugTimings(List<FrameTiming> timings) => _timings(timings);

  @visibleForTesting
  void debugDispose() {
    _presentTimer?.cancel();
    _presentTimer = null;
  }

  /// Notes on what the app shows, each by what shows it (a conversation's
  /// view: its size): read only for a slow frame's line. Never what the
  /// user wrote.
  static final Map<Object, String Function()> notes = {};

  /// How much the app holds that its work grows with (its agents, projects,
  /// bots), each by what holds it: read only for a slow frame's line, to
  /// tell an app grown slow over a long run.
  static final Map<Object, String Function()> counts = {};

  static FrameWatch? _current;

  /// Starts watching, once.
  static void start({Duration slow = const Duration(milliseconds: 250)}) {
    if (_current != null) return;
    final watch = _current = FrameWatch._(slow.inMicroseconds);
    final binding = WidgetsBinding.instance;
    binding.addObserver(watch);
    watch._syncPresentActive();
    QuietView.onCompositeFrame = watch._sceneSubmitted;
    // The dispatcher's frame callbacks are the scheduler's once it asks
    // for a frame: wrapped from the first.
    binding.addPersistentFrameCallback(watch._drawn);
    binding.addTimingsCallback(watch._timings);
    binding.addSemanticsEnabledListener(watch._semanticsChanged);
    if (binding.semanticsEnabled) watch._semanticsChanged();
  }

  static const _gap = Duration(seconds: 2);
  static const _most = 400;

  /// In microseconds.
  final int slow;

  final _clock = Stopwatch()..start();
  bool _wrapped = false;

  // This frame's times, in microseconds of [_clock]: its start, its
  // animations done, the build begun, built, laid out, painted and its
  // semantics sent (the scheduler's persistent callbacks run).
  int _begin = -1, _began = 0, _draw = 0, _built = 0;

  int _written = 0;
  int _lastWritten = -1 << 62;

  void _drawn(Duration _) {
    _built = _clock.elapsedMicroseconds;
    if (_wrapped) return;
    final dispatcher = PlatformDispatcher.instance;
    final begin = dispatcher.onBeginFrame;
    final draw = dispatcher.onDrawFrame;
    if (begin == null || draw == null) return;
    _wrapped = true;
    dispatcher
      ..onBeginFrame = (timeStamp) {
        _begin = _clock.elapsedMicroseconds;
        begin(timeStamp);
        _began = _clock.elapsedMicroseconds;
      }
      ..onDrawFrame = () {
        _draw = _clock.elapsedMicroseconds;
        draw();
        _ended();
      };
  }

  final JankWindow _jank = JankWindow();
  final PresentStallTracker _present = PresentStallTracker();
  final SlowRasterProbe _rasterProbe = SlowRasterProbe();
  final Set<int> _presentViews = {};
  Timer? _presentTimer;
  bool _resyncRequested = false;
  int _jankWritten = 0;
  int _lastJankWritten = -1 << 62;

  /// At most one `jank` line each [_jankGap], [_jankMost] in a run.
  static const _jankGap = Duration(seconds: 30);
  static const _jankMost = 200;

  bool get _isPresentActive {
    final binding = WidgetsBinding.instance;
    if (!binding.framesEnabled) return false;
    return switch (binding.lifecycleState) {
      null || AppLifecycleState.resumed => true,
      AppLifecycleState.inactive ||
      AppLifecycleState.hidden ||
      AppLifecycleState.paused ||
      AppLifecycleState.detached => false,
    };
  }

  void _syncPresentActive() {
    final active = _isPresentActive;
    _present.setActive(active);
    if (!active) {
      _presentTimer?.cancel();
      _presentTimer = null;
      _presentViews.clear();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _syncPresentActive();
  }

  void _sceneSubmitted(int viewId) {
    _syncPresentActive();
    if (!_present.isActive) return;
    final now = _nowMicros;
    _presentViews.add(viewId);
    _present.onSceneSubmitted(now);
    if (_presentTimer != null) return;
    if (_present.check(now) case final stall?) {
      _reportPresentStall(stall);
      return;
    }
    final remaining = _present.remainingUntilCheck(now);
    if (remaining != null) {
      _presentTimer = Timer(remaining, _checkPresentStall);
    }
  }

  void _checkPresentStall() {
    _presentTimer?.cancel();
    _presentTimer = null;
    _syncPresentActive();
    if (!_present.isActive) return;
    final now = _nowMicros;
    if (_present.check(now) case final stall?) {
      _reportPresentStall(stall);
      return;
    }
    final remaining = _present.remainingUntilCheck(now);
    if (remaining != null) {
      _presentTimer = Timer(remaining, _checkPresentStall);
    }
  }

  void _reportPresentStall(({Duration stalled, int submitted}) stall) {
    final views = _presentViews.toList()..sort();
    final seconds = (stall.stalled.inMilliseconds / 1000).toStringAsFixed(1);
    final state = describeState();
    appEvent(
      'present',
      'no frame timings for $seconds s after ${stall.submitted} submitted '
          'frames (views $views); $state',
    );
    _resyncRequested = true;
    unawaited(
      reportPresentStall(
        stalled: stall.stalled,
        submittedFrames: stall.submitted,
        viewIds: views,
      ),
    );
    if (_present.canReportMore) {
      _presentTimer = Timer(_present.cooldown, _checkPresentStall);
    }
  }

  void _ended() {
    if (_begin < 0) return;
    final end = _clock.elapsedMicroseconds;
    final took = end - _begin;
    _jank.addParts(
      took: took,
      animations: _began - _begin,
      microtasks: _draw - _began,
      build: _built - _draw,
      after: end - _built,
    );
    if (took < slow) return;
    String ms(int micros) => '${(micros / 1000).round()}';
    _write(
      took,
      'frame ${ms(took)} ms: animations ${ms(_began - _begin)}, '
      'microtasks ${ms(_draw - _began)}, '
      'build to semantics ${ms(_built - _draw)}, '
      'after ${ms(end - _built)}',
    );
  }

  void _timings(List<FrameTiming> timings) {
    final now = _nowMicros;
    if (timings.isNotEmpty) {
      _presentTimer?.cancel();
      _presentTimer = null;
      final recovered = _present.onFrameTiming(now);
      _presentViews.clear();
      if (_resyncRequested) {
        _resyncRequested = false;
        unawaited(cancelPresentResync());
      }
      if (recovered != null) {
        final seconds = (recovered.inMilliseconds / 1000).toStringAsFixed(1);
        appEvent(
          'present',
          'presenting again after $seconds s; ${describeState()}',
        );
      }
    }
    for (final timing in timings) {
      // The frame's own time, not now: a release build's engine tells of
      // them a second's worth at a time, each batch a "pause" since the
      // last, and no span was ever whole (E0A7T8YQ: none in weeks).
      final summary = _jank.add(
        timing.timestampInMicroseconds(FramePhase.vsyncStart),
        ui: timing.buildDuration.inMicroseconds,
        raster: timing.rasterDuration.inMicroseconds,
      );
      if (summary != null) _writeJank(summary);
      final raster = timing.rasterDuration.inMicroseconds;
      if (_rasterProbe.shouldProbe(raster, now)) {
        unawaited(
          probeGpu(reason: 'raster ${timing.rasterDuration.inMilliseconds} ms'),
        );
      }
      if (raster < slow) continue;
      _write(
        raster,
        'raster ${timing.rasterDuration.inMilliseconds} ms '
        '(build ${timing.buildDuration.inMilliseconds} ms)',
      );
    }
  }

  void _write(int took, String what) {
    final now = _nowMicros;
    if (_written >= _most) return;
    if (took < Duration.microsecondsPerSecond &&
        now - _lastWritten < _gap.inMicroseconds) {
      return;
    }
    _written++;
    _lastWritten = now;
    appEvent('slow', '$what; ${describeState()}');
  }

  void _writeJank(String summary) {
    final now = _nowMicros;
    if (_jankWritten >= _jankMost ||
        now - _lastJankWritten < _jankGap.inMicroseconds) {
      return;
    }
    _jankWritten++;
    _lastJankWritten = now;
    final state = describeState();
    // Which code it is, a sample of the app's stacks says: taken as it
    // goes on.
    final sampler = _sampler ??= switch (EventLog.current?.directory) {
      final folder? => JankSampler(folder),
      null => null,
    };
    unawaited(() async {
      final sample = await sampler?.sample();
      appEvent(
        'jank',
        [summary, if (sample != null) 'sample $sample', state].join('; '),
      );
    }());
  }

  JankSampler? _sampler;

  void _semanticsChanged() {
    final on = WidgetsBinding.instance.semanticsEnabled;
    appEvent('semantics', on ? 'on' : 'off');
  }

  /// The trees' sizes, the conversations shown, memory, the app's state,
  /// and in a tree past [heavyObjects], where most of it is: a slow
  /// frame's, and a hang's as it ends (hang_watch.dart).
  static String describeState() {
    final binding = WidgetsBinding.instance;
    var objects = 0, nodes = 0;
    void visit(RenderObject object) {
      objects++;
      object.visitChildren(visit);
    }

    bool count(SemanticsNode node) {
      nodes++;
      node.visitChildren(count);
      return true;
    }

    for (final view in binding.renderViews) {
      visit(view);
      if (view.owner?.semanticsOwner?.rootSemanticsNode case final root?) {
        count(root);
      }
    }
    final shown = [
      for (final note in notes.values)
        if (note() case final text when text.isNotEmpty) text,
    ];
    final root = binding.rootElement;
    return [
      binding.semanticsEnabled ? 'semantics on, $nodes nodes' : 'semantics off',
      '$objects render objects',
      if (shown.isNotEmpty) 'chats ${shown.join(' / ')}',
      for (final count in counts.values)
        if (count() case final text when text.isNotEmpty) text,
      '${ProcessInfo.currentRss >> 20} MB',
      binding.lifecycleState?.name ?? 'no lifecycle',
      if (root != null && objects >= heavyObjects && _heavyDue())
        'heaviest ${heaviest(root)}',
    ].join('; ');
  }

  /// Past this many render objects, [describeState] also says where most of
  /// them are ([heaviest]). Some page of 1.8.0's held 42,000 (ZR8D6WP1, 15,000
  /// semantics nodes, frames of 1.5 s) and nothing told which.
  static const heavyObjects = 20000;

  /// [heaviest] walks the whole element tree: not more than once each
  /// [_heavyGap], [_heavyMost] in a run.
  static const _heavyGap = Duration(seconds: 30);
  static const _heavyMost = 20;
  static final _heavyClock = Stopwatch()..start();
  static int _heavyAt = -1 << 62;
  static int _heavyWritten = 0;

  static bool _heavyDue() {
    final now = _heavyClock.elapsedMicroseconds;
    if (_heavyWritten >= _heavyMost ||
        now - _heavyAt < _heavyGap.inMicroseconds) {
      return false;
    }
    _heavyWritten++;
    _heavyAt = now;
    return true;
  }

  /// Where most of the element tree under [root] is: down the child that
  /// holds half or more of it each time, to where none does (a list of
  /// many, a page of parts). The closest [names] widgets over that one
  /// (those built by code, the app's and the framework's), it, and its
  /// children's widgets, the largest [kinds] of them:
  /// `12000 elements, under A > B > C: Column, 9000 in 1500 children
  /// (_Row ×1500 8900, …)`.
  static String heaviest(Element root, {int names = 10, int kinds = 3}) {
    final sizes = Map<Element, int>.identity();
    int measure(Element element) {
      var size = 1;
      element.visitChildren((child) => size += measure(child));
      sizes[element] = size;
      return size;
    }

    final total = measure(root);
    final path = <String>[];
    var at = root;
    while (true) {
      final size = sizes[at]!;
      Element? top;
      var topSize = 0;
      at.visitChildren((child) {
        final childSize = sizes[child]!;
        if (childSize > topSize) {
          top = child;
          topSize = childSize;
        }
      });
      final next = top;
      if (next == null || topSize * 2 < size) break;
      if (at is StatelessElement || at is StatefulElement) {
        final name = at.widget.runtimeType.toString();
        if (path.isEmpty || path.last != name) path.add(name);
      }
      at = next;
    }
    final byKind = <String, (int, int)>{};
    var children = 0;
    at.visitChildren((child) {
      children++;
      final kind = child.widget.runtimeType.toString();
      final (count, size) = byKind[kind] ?? (0, 0);
      byKind[kind] = (count + 1, size + sizes[child]!);
    });
    final ranked = byKind.entries.toList()
      ..sort((a, b) => b.value.$2.compareTo(a.value.$2));
    final over = path.length > names ? path.sublist(path.length - names) : path;
    return [
      '$total elements',
      if (over.isNotEmpty) ', under ${over.join(' > ')}',
      ': ${at.widget.runtimeType}, ${sizes[at]} in $children children',
      if (ranked.isNotEmpty)
        ' (${[for (final MapEntry(key: kind, value: (count, size)) in ranked.take(kinds)) '$kind ×$count $size', if (ranked.length > kinds) '…'].join(', ')})',
    ].join();
  }
}

/// Frames summed up [span] at a time: a summary of a span in which at
/// least [least] of them, and a quarter, were slow (over [slowFrame] on the
/// UI thread or in raster), else nothing. A pause of [pause] or more without
/// frames starts it over: the app at rest is not slow.
class JankWindow {
  JankWindow({
    this.span = const Duration(seconds: 5),
    this.slowFrame = const Duration(milliseconds: 32),
    this.least = 10,
    this.pause = const Duration(seconds: 1),
  });

  final Duration span;
  final Duration slowFrame;
  final int least;
  final Duration pause;

  int _start = -1;
  int _last = -1;
  int _frames = 0;
  int _slow = 0;
  int _uiSum = 0, _uiMax = 0;
  int _rasterSum = 0, _rasterMax = 0;

  // Where the slow frames' UI time went, as FrameWatch measures it.
  int _parted = 0;
  int _animations = 0, _microtasks = 0, _build = 0, _after = 0;

  /// A frame drawn at [now] (microseconds, of any clock), and what it took
  /// on the UI thread and in raster: the span's summary once it is over and
  /// was slow.
  String? add(int now, {required int ui, required int raster}) {
    if (_start >= 0 && now - _last >= pause.inMicroseconds) _reset(-1);
    if (_start < 0) _reset(now);
    _last = now;
    _frames++;
    final threshold = slowFrame.inMicroseconds;
    if (ui >= threshold || raster >= threshold) _slow++;
    _uiSum += ui;
    _rasterSum += raster;
    if (ui > _uiMax) _uiMax = ui;
    if (raster > _rasterMax) _rasterMax = raster;
    if (now - _start < span.inMicroseconds) return null;
    final summary = _slow >= least && _slow * 4 >= _frames
        ? _summary(now)
        : null;
    _reset(-1);
    return summary;
  }

  /// A frame's UI time in its parts (see FrameWatch): kept for the slow ones.
  void addParts({
    required int took,
    required int animations,
    required int microtasks,
    required int build,
    required int after,
  }) {
    if (took < slowFrame.inMicroseconds) return;
    _parted++;
    _animations += animations;
    _microtasks += microtasks;
    _build += build;
    _after += after;
  }

  void _reset(int start) {
    _start = start;
    _last = start;
    _frames = _slow = 0;
    _uiSum = _uiMax = _rasterSum = _rasterMax = 0;
    _parted = _animations = _microtasks = _build = _after = 0;
  }

  String _summary(int now) {
    String ms(int micros) => '${(micros / 1000).round()}';
    String average(int sum, int count) => ms(count == 0 ? 0 : sum ~/ count);
    final seconds = ((now - _start) / Duration.microsecondsPerSecond).round();
    return [
      '$seconds s: $_frames frames, $_slow over ${slowFrame.inMilliseconds} ms',
      'ui avg ${average(_uiSum, _frames)} max ${ms(_uiMax)} ms',
      'raster avg ${average(_rasterSum, _frames)} max ${ms(_rasterMax)} ms',
      if (_parted > 0)
        'slow ui frames avg: animations ${average(_animations, _parted)}, '
            'microtasks ${average(_microtasks, _parted)}, '
            'build to semantics ${average(_build, _parted)}, '
            'after ${average(_after, _parted)}',
    ].join('; ');
  }
}

/// Rate-limits proactive GPU sentinel probes triggered by slow raster frames
/// approaching Windows' 2 s TDR timeout.
class SlowRasterProbe {
  SlowRasterProbe({
    this.threshold = const Duration(milliseconds: 1800),
    this.cooldown = const Duration(seconds: 10),
  });

  final Duration threshold;
  final Duration cooldown;

  int _lastProbeMicros = -1 << 62;

  bool shouldProbe(int rasterMicros, int nowMicros) {
    if (rasterMicros < threshold.inMicroseconds) return false;
    if (nowMicros - _lastProbeMicros < cooldown.inMicroseconds) return false;
    _lastProbeMicros = nowMicros;
    return true;
  }
}

/// Detects when Dart keeps submitting composited scenes while active
/// (`resumed` / pre-lifecycle) but the engine stops returning [FrameTiming]
/// callbacks (for example, a wedged Windows SwapChain or rasterizer thread).
///
/// The first time [threshold] elapses without a [FrameTiming], the tracker
/// enters a short [confirmWindow] instead of reporting immediately. When the UI
/// thread wakes up from a long block, an expired 4 s timer often fires a few
/// milliseconds before already-queued [FrameTiming] messages arrive; confirming
/// relative to wake time lets those timings cancel the false alarm cleanly.
class PresentStallTracker {
  PresentStallTracker({
    this.threshold = const Duration(seconds: 4),
    this.confirmWindow = const Duration(milliseconds: 300),
    this.minSubmitted = 2,
    this.cooldown = const Duration(seconds: 30),
    this.maxReports = 20,
  }) : assert(minSubmitted >= 1);

  final Duration threshold;
  final Duration confirmWindow;
  final int minSubmitted;
  final Duration cooldown;
  final int maxReports;

  bool _active = false;
  int _armedAtMicros = -1;
  int _submittedSinceAck = 0;
  bool _confirming = false;
  int _confirmDeadlineMicros = -1;
  bool _stalled = false;
  int _stalledAtMicros = -1;
  int _lastReportedMicros = -1 << 62;
  int _reports = 0;

  bool get isActive => _active;
  bool get isConfirming => _confirming;
  bool get isStalled => _stalled;
  bool get isArmed => _armedAtMicros >= 0;
  int get pendingSubmitted => _submittedSinceAck;
  bool get canReportMore => _reports < maxReports;

  /// Updates whether presentation should be monitored. Leaving active clears
  /// unacknowledged submissions so unfocused, minimized, or locked periods
  /// never trigger a false stall.
  void setActive(bool active) {
    if (_active == active) return;
    _active = active;
    if (!active) {
      _armedAtMicros = -1;
      _submittedSinceAck = 0;
      _confirming = false;
      _confirmDeadlineMicros = -1;
      _stalled = false;
      _stalledAtMicros = -1;
    }
  }

  /// Records a scene submitted to the engine at [nowMicros]. The stall clock
  /// starts only once [minSubmitted] unacknowledged scenes have arrived, so an
  /// isolated frame followed much later by a second frame still gives that
  /// second frame a full [threshold] window to present.
  void onSceneSubmitted(int nowMicros) {
    if (!_active) return;
    _submittedSinceAck++;
    if (_armedAtMicros < 0 && _submittedSinceAck >= minSubmitted) {
      _armedAtMicros = nowMicros;
    }
  }

  /// Remaining duration until [check] could next report a stall, or null if
  /// not yet armed or the report cap has been reached.
  Duration? remainingUntilCheck(int nowMicros) {
    if (!_active || _armedAtMicros < 0 || !canReportMore) return null;
    if (_confirming) {
      final left = _confirmDeadlineMicros - nowMicros;
      return Duration(microseconds: left > 0 ? left : 0);
    }
    final untilThreshold =
        _armedAtMicros + threshold.inMicroseconds - nowMicros;
    final untilCooldown = _reports > 0
        ? _lastReportedMicros + cooldown.inMicroseconds - nowMicros
        : 0;
    final waitMicros = untilThreshold > untilCooldown
        ? untilThreshold
        : untilCooldown;
    return Duration(microseconds: waitMicros > 0 ? waitMicros : 0);
  }

  /// Checks at [nowMicros] whether submitted scenes have gone unacknowledged
  /// past [threshold] since arming (and past [confirmWindow] for the initial
  /// detection). Returns details when a stall should be reported, else null.
  ({Duration stalled, int submitted})? check(int nowMicros) {
    if (!_active || _armedAtMicros < 0) return null;
    final waited = nowMicros - _armedAtMicros;
    if (waited < threshold.inMicroseconds) return null;
    if (!canReportMore) return null;
    if (_reports > 0 &&
        nowMicros - _lastReportedMicros < cooldown.inMicroseconds) {
      return null;
    }
    if (confirmWindow > Duration.zero && !_stalled) {
      if (!_confirming) {
        _confirming = true;
        _confirmDeadlineMicros = nowMicros + confirmWindow.inMicroseconds;
        return null;
      }
      if (nowMicros < _confirmDeadlineMicros) {
        return null;
      }
      _confirming = false;
      _confirmDeadlineMicros = -1;
    }
    if (!_stalled) {
      _stalled = true;
      _stalledAtMicros = _armedAtMicros;
    }
    _reports++;
    _lastReportedMicros = nowMicros;
    return (
      stalled: Duration(microseconds: waited),
      submitted: _submittedSinceAck,
    );
  }

  /// Records a [FrameTiming] callback arriving from the engine at [nowMicros].
  /// Returns the stalled duration if a stall was active and just recovered.
  Duration? onFrameTiming(int nowMicros) {
    final recovered = _stalled && _stalledAtMicros >= 0
        ? Duration(microseconds: nowMicros - _stalledAtMicros)
        : null;
    _armedAtMicros = -1;
    _submittedSinceAck = 0;
    _confirming = false;
    _confirmDeadlineMicros = -1;
    _stalled = false;
    _stalledAtMicros = -1;
    return recovered;
  }
}
