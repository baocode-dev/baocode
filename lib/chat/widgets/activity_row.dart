import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../base/step_clock.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_surface_style.dart';
import '../chat_models.dart';
import 'agent_step.dart' show AgentStep;
import 'fade_curve.dart';
import 'markdown_view.dart';
import 'step_header.dart';
import 'thinking_spark.dart';
import '../selection/chat_selection.dart';

/// One concrete step entry for typewriter playback in [ActivityRow].
///
/// When [since] is non-null (e.g. a live thinking block), [ActivityRow]
/// appends the live elapsed duration (`"正在思考 6秒"`) and re-types only
/// the duration suffix each second while keeping [text] steady.
typedef ActivityStep = ({Object id, String text, DateTime? since});

/// What the agent is busy with out of sight, after Claude's spark: typed
/// out, then dots counting up behind it ("Compacting conversation..").
/// [whimsical] (a wait with nothing to name, the model yet to answer), it
/// muses instead, a passing phrase at a time: mostly on the step just done,
/// if [cue] says what that was, else on anything.
class ActivityRow extends StatelessWidget {
  const ActivityRow({
    super.key,
    required this.label,
    this.whimsical = false,
    this.visible = true,
    this.cue,
    this.random,
    this.steps,
    this.minDisplayDuration,
  });

  final String label;
  final bool whimsical;

  /// Whether it shows: it opens and fades in, or folds and fades out.
  final bool visible;

  /// The step just done, to muse on.
  final MusingCue? cue;

  /// Picks the phrases; tests seed it.
  final math.Random? random;

  /// Ordered real step lines from the current folded run. When non-null and
  /// non-empty, newly appended steps (keyed by [ActivityStep.id]) stay visible
  /// for at least [minDisplayDuration]; if multiple new steps arrive during
  /// that hold, intermediate ones are skipped and only the latest plays next.
  final List<ActivityStep>? steps;

  /// Minimum time each displayed label stays on screen before advancing to the
  /// latest incoming update (skipping intermediate bursts). Null disables
  /// dwell throttling (original immediate behavior).
  final Duration? minDisplayDuration;

  /// What it muses, in no order.
  static const musings = [
    'Pondering',
    'Noodling',
    'Percolating',
    'Cogitating',
    'Simmering',
    'Marinating',
    'Tinkering',
    'Grokking',
    'Mulling it over',
    'Connecting the dots',
    'Chasing a hunch',
    'Brewing a plan',
    'Hatching a plan',
    'Weighing the options',
    'Untangling threads',
    'Herding tokens',
    'Summoning context',
    'Asking the rubber duck',
    'Reading the tea leaves',
    'Sketching on a napkin',
    'Doodling in the margins',
    'Squinting at the diff',
    'Counting parentheses',
    'Befriending the compiler',
    'Negotiating with types',
    'Wrangling edge cases',
    'Tracing the stack',
    'Flipping through the docs',
    'Spelunking the codebase',
    'Lining up the ducks',
    'Shaking the magic 8-ball',
    'Warming up the neurons',
    'Folding thoughts',
    'Binding the monad',
    'Asking the oracle',
    'Stirring the pot',
    'Polishing the plan',
  ];

  /// [musings] in [l10n]'s language.
  static List<String> musingsFor(AppLocalizations l10n) =>
      l10n.activityMusings.split('\n');

  /// What it muses on [cue], in [l10n]'s language.
  static List<String> cuedMusingsFor(MusingCue cue, AppLocalizations l10n) {
    final name = cue.name;
    return switch (cue.topic) {
      MusingTopic.command => l10n.activityMusingsCommand(name),
      MusingTopic.commandFailed => l10n.activityMusingsCommandFailed(name),
      MusingTopic.read => l10n.activityMusingsRead(name),
      MusingTopic.edit => l10n.activityMusingsEdit(name),
      MusingTopic.search => l10n.activityMusingsSearch(name),
      MusingTopic.folder => l10n.activityMusingsFolder(name),
      MusingTopic.web => l10n.activityMusingsWeb(name),
      MusingTopic.agent => l10n.activityMusingsAgent(name),
      MusingTopic.mcp => l10n.activityMusingsMcp(name),
      MusingTopic.browser => l10n.activityMusingsBrowser,
      MusingTopic.image => l10n.activityMusingsImage,
      MusingTopic.denied => l10n.activityMusingsDenied,
    }.split('\n');
  }

  @override
  Widget build(BuildContext context) {
    return _Reveal(visible: visible, child: _row(context.l10n));
  }

  Widget _row(AppLocalizations l10n) {
    return Align(
      alignment: Alignment.centerLeft,
      // Lined up with the steps around it.
      child: Padding(
        padding: const EdgeInsets.only(top: 9, bottom: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ChatUnselectable(child: ThinkingSpark(size: 15)),
            const SizedBox(width: 6),
            Flexible(
              child: _Musing(
                whimsical
                    ? musingsFor(l10n)
                    : [localizedActivityLabel(label, l10n)],
                cued: switch (cue) {
                  final cue? when whimsical => cuedMusingsFor(cue, l10n),
                  _ => const [],
                },
                // Folding away, it goes on as it was.
                frozen: !visible,
                random: random,
                steps: steps,
                minDisplayDuration: minDisplayDuration,
                l10n: l10n,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// [child] opening and fading in while [visible], folding and fading out
/// while not; not built at all once folded, so it begins anew each time it
/// shows. At once where motion is turned down.
class _Reveal extends StatefulWidget {
  const _Reveal({required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  State<_Reveal> createState() => _RevealState();
}

class _RevealState extends State<_Reveal> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  late final Animation<double> _eased = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow();
  }

  @override
  void didUpdateWidget(_Reveal old) {
    super.didUpdateWidget(old);
    if (old.visible != widget.visible) _follow();
  }

  void _follow() {
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = widget.visible ? 1 : 0;
    } else if (widget.visible) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) => _controller.isDismissed
          ? const SizedBox(width: double.infinity)
          : SizeTransition(
              sizeFactor: _eased,
              alignment: Alignment.topLeft,
              child: FadeTransition(opacity: _eased, child: child),
            ),
      child: widget.child,
    );
  }
}

/// [phrases], one at a time from any (or from [cued], [cuedShare] of the
/// time, when there are any): a caret types each out from the
/// start, a letter fading in at a time, unevenly, as a hand would; then dots
/// fade in behind it, up to three, twice; then it fades for the next. One
/// phrase is typed once, then only counts its dots. Still, and whole, where
/// motion is turned down.
///
/// The phrase and its dots are laid out whole from the start, what is yet to
/// show see-through: the line keeps its width, and the caret its places.
typedef _QueuedPhrases = ({List<String> phrases, List<String> cued});

class _Musing extends StatefulWidget {
  const _Musing(
    this.phrases, {
    this.cued = const [],
    this.frozen = false,
    this.random,
    this.steps,
    this.minDisplayDuration,
    required this.l10n,
  });

  final List<String> phrases;

  /// Phrases on the step just done.
  final List<String> cued;

  /// Whether it keeps to the phrases it has, whatever it is given.
  final bool frozen;

  final math.Random? random;

  /// Ordered concrete step entries; rapid bursts skip intermediates and play
  /// the latest once [minDisplayDuration] elapses.
  final List<ActivityStep>? steps;

  /// Minimum time each displayed phrase stays on screen before advancing to
  /// the latest pending update.
  final Duration? minDisplayDuration;

  final AppLocalizations l10n;

  /// How often it picks from [cued].
  static const cuedShare = 0.7;

  @override
  State<_Musing> createState() => _MusingState();
}

class _MusingState extends State<_Musing> {
  // Times in milliseconds.

  /// The caret alone at the start, before the first letter.
  static const _lead = 60;

  /// A letter's time to fade in, and the caret's to glide past it.
  static const _fadeIn = 70;
  static const _glide = 40;

  /// The caret at the end of the phrase: it blinks twice, and is gone.
  static const _blink = 500;
  static const _rest = _blink * 3 ~/ 2;

  /// A dot every step, three to a round, faded out at its end.
  static const _dotStep = 400;
  static const _dotFade = 140;
  static const _round = _dotStep * 4;
  static const _rounds = 2;

  /// The phrase fading for the next.
  static const _clear = 240;

  /// Quick fade-out at the end of [ActivityRow.minDisplayDuration] before the
  /// pending step starts typing.
  static const _queueFade = 120;

  /// Shorter cap for the initial pre-step placeholder ("Thinking") before the
  /// first concrete step takes over.
  static const _initialPlaceholderMaxMs = 500;

  /// Maximum typing duration for long tool labels when dwell throttling is on.
  static const _maxQueuedTypingMs = 420;

  static const _dots = '...';

  /// The agent's prose's color, at the size of the steps (e.g. Thinking).
  static TextStyle get _style => TextStyle(
    color: MarkdownView.baseStyle.color,
    fontSize: StepHeader.fontSize,
  );

  late final math.Random _random = widget.random ?? math.Random();
  late List<String> _phrases = widget.phrases;
  late List<String> _cued = widget.cued;
  String _phrase = '';
  _QueuedPhrases? _pendingEntry;
  final Set<Object> _seenStepIds = {};
  ActivityStep? _pendingStep;
  Object? _currentStepId;
  String _currentBaseText = '';
  DateTime? _currentSince;
  Timer? _sinceTimer;
  int _keepPrefix = 0;

  /// When each letter of the phrase is typed; empty once it has been, for a
  /// phrase that stays.
  List<int> _typed = const [];
  bool _still = false;

  // A step each of the shared clock's frames, not every vsync: on a 170Hz
  // screen that would draw the window 170 times a second, all the while
  // the agent works.
  final StepClock _clock = StepClock(StepClock.frame);

  /// The clock's time when the current typing pass began.
  Duration _from = Duration.zero;

  /// The clock's time when the current step entered (not reset by per-second
  /// duration suffix re-typing, so dwell checks never starve pending steps).
  Duration _stepSince = Duration.zero;

  /// Told when what shows changes: of the clock's frames, only those (a
  /// dot or the caret at rest is drawn once, not 30 times a second).
  final _Redraw _redraw = _Redraw();

  /// What showed when last drawn, coarsely (see [_lookAt]); the time it
  /// was drawn at.
  List<int>? _look;
  double _drawnAt = 0;

  bool get _rolls => _phrases.length + _cued.length > 1;
  bool get _typing => _typed.isNotEmpty;

  static bool _sameEntry(_QueuedPhrases a, _QueuedPhrases b) =>
      listEquals(a.phrases, b.phrases) && listEquals(a.cued, b.cued);

  String _formatStepText(String base, DateTime? since) {
    if (since == null) return base;
    final secs = math.max(1, DateTime.now().difference(since).inSeconds);
    final duration = AgentStep.formatDuration(
      Duration(seconds: secs),
      l10n: widget.l10n,
    );
    return '$base $duration';
  }

  void _syncSinceTimer() {
    _sinceTimer?.cancel();
    _sinceTimer = null;
    final since = _currentSince;
    if (since == null || widget.frozen || _still) return;
    final elapsedMs = DateTime.now().difference(since).inMilliseconds;
    final waitMs = elapsedMs < 0 ? 1000 : 1000 - (elapsedMs % 1000);
    _sinceTimer = Timer(Duration(milliseconds: waitMs), () {
      if (!mounted) return;
      _onSinceTick();
      _syncSinceTimer();
    });
  }

  void _onSinceTick() {
    final since = _currentSince;
    if (since == null || widget.frozen) return;
    // Skip starting a suffix re-type if we're already fading into the next step.
    if (_queueAdvanceAt case final advanceAt?
        when _stepAge >= math.max(0, advanceAt - _queueFade)) {
      return;
    }
    final nextText = _formatStepText(_currentBaseText, since);
    if (nextText == _phrase) return;
    final prefix = nextText.startsWith('$_currentBaseText ')
        ? _currentBaseText.length + 1
        : 0;
    setState(() {
      _phrases = [nextText];
      _pick(nextText, keepPrefix: prefix);
      _start();
      _drawnAt = 0;
    });
  }

  int? get _holdMs {
    final minHold = widget.minDisplayDuration;
    if (minHold == null) return null;
    if (_pendingStep != null && _currentStepId == null) {
      return math.min(minHold.inMilliseconds, _initialPlaceholderMaxMs);
    }
    return minHold.inMilliseconds;
  }

  int? get _queueAdvanceAt {
    if (_pendingStep == null && _pendingEntry == null) return null;
    return _holdMs;
  }

  /// When the caret is gone and the dots begin.
  int get _dotsAt => _typing ? _typed.last + _glide + _rest : 0;
  int get _clearAt => _dotsAt + _round * _rounds;
  int get _cycle => _clearAt + (_rolls ? _clear : 0);

  @override
  void initState() {
    super.initState();
    _clock.addListener(_tick);
    if (widget.steps case final steps? when steps.isNotEmpty) {
      for (final step in steps) {
        _seenStepIds.add(step.id);
      }
      _applyStep(steps.last);
    } else {
      _pick(_draw());
    }
  }

  void _applyEntry(_QueuedPhrases entry) {
    _currentStepId = null;
    _currentBaseText = '';
    _currentSince = null;
    _syncSinceTimer();
    _phrases = entry.phrases;
    _cued = entry.cued;
    _pick(_draw());
    _startStep();
    _drawnAt = 0;
  }

  void _applyStep(ActivityStep step) {
    _currentStepId = step.id;
    _currentBaseText = step.text;
    _currentSince = step.since;
    final full = _formatStepText(step.text, step.since);
    _phrases = [full];
    _cued = const [];
    _syncSinceTimer();
    if (full == _phrase) return;
    // If transitioning from bare "正在思考" to "正在思考 1秒", keep the prefix
    // steady and type only the trailing duration suffix.
    final keep = _phrase.isNotEmpty && full.startsWith('$_phrase ')
        ? _phrase.length
        : 0;
    _pick(full, keepPrefix: keep);
    _startStep();
    _drawnAt = 0;
  }

  @override
  void didUpdateWidget(_Musing old) {
    super.didUpdateWidget(old);
    if (widget.frozen) {
      // Hiding (e.g. prose streaming or approval prompt): drop any pending
      // step so nothing replays once the row collapses.
      _pendingEntry = null;
      _pendingStep = null;
      _syncSinceTimer();
      return;
    }
    if (old.frozen) _syncSinceTimer();
    if (widget.steps case final steps? when steps.isNotEmpty) {
      _pendingEntry = null;
      final minHold = widget.minDisplayDuration;
      if (minHold == null || _still) {
        for (final step in steps) {
          _seenStepIds.add(step.id);
        }
        final latest = steps.last;
        if (_currentStepId != latest.id) {
          _pendingStep = null;
          _applyStep(latest);
        }
        return;
      }
      ActivityStep? latestNew;
      for (final step in steps) {
        if (_seenStepIds.add(step.id)) {
          latestNew = step;
        } else if (_pendingStep?.id == step.id) {
          _pendingStep = step;
        } else if (_currentStepId == step.id && _currentSince != step.since) {
          _currentSince = step.since;
          _syncSinceTimer();
        }
      }
      if (latestNew != null) {
        final holdMs = _currentStepId == null
            ? math.min(minHold.inMilliseconds, _initialPlaceholderMaxMs)
            : minHold.inMilliseconds;
        if (_pendingStep == null && _stepAge >= holdMs) {
          _applyStep(latestNew);
        } else {
          // Skip intermediate bursts: keep only the latest unseen step.
          _pendingStep = latestNew;
        }
      }
      return;
    }
    final incoming = (phrases: widget.phrases, cued: widget.cued);
    if (_pendingEntry == null) {
      if (listEquals(incoming.phrases, _phrases) &&
          listEquals(incoming.cued, _cued)) {
        return;
      }
      // Said on to its end while it still holds.
      if (incoming.phrases.contains(_phrase) ||
          incoming.cued.contains(_phrase)) {
        _phrases = incoming.phrases;
        _cued = incoming.cued;
        return;
      }
    } else if (_sameEntry(_pendingEntry!, incoming)) {
      return;
    }

    final minHold = widget.minDisplayDuration;
    if (minHold == null || _still) {
      _pendingEntry = null;
      _applyEntry(incoming);
      return;
    }
    if (_pendingEntry == null && _stepAge >= minHold.inMilliseconds) {
      _applyEntry(incoming);
      return;
    }
    // Keep only the latest pending entry, skipping intermediate bursts.
    _pendingEntry = incoming;
  }

  /// A phrase to say: from [_Musing.cued] as often as it says, if any; not
  /// [not] where there are others.
  String _draw({String? not}) {
    final from = _cued.isNotEmpty && _random.nextDouble() < _Musing.cuedShare
        ? _cued
        : _phrases;
    final avoid = not == null ? -1 : from.indexOf(not);
    if (avoid < 0 || from.length < 2) return from[_random.nextInt(from.length)];
    final pick = _random.nextInt(from.length - 1);
    return from[pick < avoid ? pick : pick + 1];
  }

  /// Shows [phrase] next, typed out: a letter every 12 to 28ms, a beat
  /// longer after a space. Long tool labels scale down to finish typing
  /// within [_maxQueuedTypingMs] when dwell throttling is on. Characters
  /// before [keepPrefix] remain immediately opaque so only the trailing
  /// suffix (e.g. "7秒") re-types.
  void _pick(String phrase, {int keepPrefix = 0}) {
    _phrase = phrase;
    final keep = keepPrefix.clamp(0, _phrase.length);
    _keepPrefix = keep;
    final rawSteps = <int>[
      for (var i = keep; i < _phrase.length; i++)
        12 + _random.nextInt(16) + (_phrase[i] == ' ' ? 25 : 0),
    ];
    final totalRaw = rawSteps.fold(0, (a, b) => a + b);
    final scale =
        widget.minDisplayDuration != null && totalRaw > _maxQueuedTypingMs
        ? _maxQueuedTypingMs / totalRaw
        : 1.0;
    final typed = <int>[for (var i = 0; i < keep; i++) -_fadeIn];
    var acc = (keep > 0 ? 0 : _lead).toDouble();
    for (var i = keep; i < _phrase.length; i++) {
      typed.add(acc.round());
      acc += rawSteps[i - keep] * scale;
    }
    _typed = typed;
  }

  /// The time into the current typing pass, in milliseconds.
  double get _t => (_clock.time - _from).inMicroseconds / 1000;

  /// The total time the current step has stayed on screen, in milliseconds.
  double get _stepAge => (_clock.time - _stepSince).inMicroseconds / 1000;

  void _start() {
    _from = _clock.time;
    _look = null;
  }

  void _startStep() {
    _from = _clock.time;
    _stepSince = _clock.time;
    _look = null;
  }

  void _tick() {
    final t = _t;
    final age = _stepAge;
    if (_queueAdvanceAt case final advanceAt? when age >= advanceAt) {
      setState(() {
        if (_pendingStep case final step?) {
          _pendingStep = null;
          _applyStep(step);
        } else if (_pendingEntry case final entry?) {
          _pendingEntry = null;
          _applyEntry(entry);
        }
      });
      return;
    }
    if (t >= _cycle && _currentSince == null) {
      setState(() {
        if (_pendingStep case final step?) {
          _pendingStep = null;
          _applyStep(step);
        } else if (_pendingEntry case final entry?) {
          _pendingEntry = null;
          _applyEntry(entry);
        } else {
          if (_rolls) {
            _pick(_draw(not: _phrase));
          } else {
            _typed = const [];
          }
          _start();
          _drawnAt = 0;
        }
      });
      return;
    }
    final look = _lookAt(t);
    if (listEquals(look, _look)) return;
    _look = look;
    _drawnAt = t;
    _redraw.ping();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final running = _clock.isRunning;
    _still = _clock.keepTo(context);
    if (_still) {
      _syncSinceTimer();
      if (_pendingStep case final step?) {
        _pendingStep = null;
        _applyStep(step);
      } else if (_pendingEntry case final entry?) {
        _pendingEntry = null;
        _applyEntry(entry);
      }
    } else {
      _syncSinceTimer();
    }
    if (_clock.isRunning && !running) _startStep();
  }

  @override
  void dispose() {
    _sinceTimer?.cancel();
    _clock.dispose();
    _redraw.dispose();
    super.dispose();
  }

  // Where the caret goes after each letter, and its line: laid out again
  // only when the phrase, its style or its room change.
  (String, TextStyle, TextScaler, double)? _laidOutFor;
  List<double> _carets = const [];
  double _baseline = 0;
  double _fontSize = 0;
  double _maxWidth = double.infinity;

  void _layOut(String text, TextStyle style, TextScaler scaler, double width) {
    final key = (text, style, scaler, width);
    if (key == _laidOutFor) return;
    _laidOutFor = key;
    _maxWidth = width;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: width);
    _carets = [
      for (var i = 0; i <= _phrase.length; i++)
        painter.getOffsetForCaret(TextPosition(offset: i), Rect.zero).dx,
    ];
    _baseline = painter.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    _fontSize = scaler.scale(style.fontSize ?? StepHeader.fontSize);
    painter.dispose();
  }

  static double _unit(num value) => value.clamp(0, 1).toDouble();

  // What shows [t] ms into the phrase.

  /// The phrase's opacity: fading for the next pending update or roll at end.
  double _fadeAt(double t) {
    if (_queueAdvanceAt case final advanceAt?) {
      final fadeStart = math.max(0, advanceAt - _queueFade);
      final age = _stepAge;
      if (age >= fadeStart) return 1 - _unit((age - fadeStart) / _queueFade);
      return 1;
    }
    return _rolls ? 1 - _unit((t - _clearAt) / _clear) : 1;
  }

  /// Letter [i]'s opacity, fading in as it is typed.
  double _letterAt(int i, double t) =>
      _typing ? _unit((t - _typed[i]) / _fadeIn) : 1;

  /// Dot [k]'s opacity: in the round under way; none before, and gone
  /// after. Suppressed while a live duration suffix ticks every second.
  double _dotAt(int k, double t) {
    if (_currentSince != null) return 0;
    final round = t - _dotsAt;
    if (round < 0 || round >= _round * _rounds) return 0;
    final inRound = round % _round;
    return _unit((inRound - (k + 1) * _dotStep) / _dotFade) *
        _unit((_round - inRound) / 100);
  }

  bool _caretShown(double t) =>
      _typing && (_currentSince != null || t < _dotsAt);

  /// The caret after the last letter typed, gliding on from the one before.
  double _caretX(double t) {
    if (_carets.isEmpty) return 0;
    // Laid out for the phrase before until the next frame builds: none come
    // while the window is hidden, though the clock goes on.
    if (_carets.length != _typed.length + 1) return _carets.last;
    final last = _typed.lastIndexWhere((at) => at <= t);
    return last < 0
        ? _carets.first
        : _carets[last] +
              (_carets[last + 1] - _carets[last]) *
                  Curves.easeOutCubic.transform(
                    _unit((t - _typed[last]) / _glide),
                  );
  }

  /// Fading in at the start, then steady while it types, then blinking at
  /// its rest, on for half of each blink, its edges soft.
  double _caretOpacity(double t) {
    final resting = t - (_dotsAt - _rest);
    final blink = resting % _blink;
    final leadIn = _keepPrefix > 0 ? 1.0 : _unit(t / 80);
    return _fadeAt(t) *
        leadIn *
        (resting < 0
            ? 1
            : blink < _blink / 2
            ? _unit((_blink / 2 - blink) / 60)
            : _unit((blink - (_blink - 60)) / 60));
  }

  /// What shows [t] ms in, as finely as the eye tells: opacities in 64ths,
  /// the caret's place in half pixels. A frame that shows the same as the
  /// last is not drawn.
  List<int> _lookAt(double t) {
    int seen(double opacity) => (opacity * 64).round();
    final fade = _fadeAt(t);
    return [
      for (var i = 0; i < _phrase.length; i++) seen(fade * _letterAt(i, t)),
      for (var k = 0; k < _dots.length; k++) seen(fade * _dotAt(k, t)),
      if (_caretShown(t)) ...[(_caretX(t) * 2).round(), seen(_caretOpacity(t))],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final surfaceStyle = ThemeSurfaceStyle.current;
    final style = DefaultTextStyle.of(context).style
        .merge(_style)
        .copyWith(color: surfaceStyle != null ? AppColors.textMuted : null);
    if (_still) {
      return Text(
        _phrase,
        style: style,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    final scaler = MediaQuery.textScalerOf(context);
    final baseColor = style.color ?? AppColors.text;
    final glyphColor = surfaceStyle != null ? Colors.white : baseColor;
    return LayoutBuilder(
      builder: (context, constraints) {
        final text = '$_phrase$_dots';
        _layOut(text, style, scaler, constraints.maxWidth);
        Widget textLayer = AnimatedBuilder(
          animation: _redraw,
          builder: (context, _) {
            final t = math.min(_drawnAt, _cycle.toDouble());
            final fade = _fadeAt(t);
            final spans = [
              for (var i = 0; i < _phrase.length; i++)
                TextSpan(
                  text: _phrase[i],
                  style: TextStyle(
                    color: glyphColor.withValues(
                      alpha: glyphColor.a * fade * _letterAt(i, t),
                    ),
                  ),
                ),
              for (var k = 0; k < _dots.length; k++)
                TextSpan(
                  text: _dots[k],
                  style: TextStyle(
                    color: glyphColor.withValues(
                      alpha: glyphColor.a * fade * _dotAt(k, t),
                    ),
                  ),
                ),
            ];
            return Text.rich(
              TextSpan(children: spans),
              style: style,
              textScaler: scaler,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            );
          },
        );
        if (surfaceStyle != null) {
          // srcATop preserves per-glyph typing/dot alpha while sweeping the
          // indigo-to-white optical shimmer across the live label without
          // rebuilding TextSpans or re-laying out glyphs at 30Hz.
          textLayer = OpticalShimmerMask(
            repaint: _clock,
            blendMode: BlendMode.srcATop,
            shaderBuilder: (bounds) => surfaceStyle
                .shimmerGradient(_clock.time, base: baseColor, still: false)
                .createShader(bounds),
            child: RepaintBoundary(child: textLayer),
          );
        }
        final stack = AnimatedBuilder(
          animation: _redraw,
          child: textLayer,
          builder: (context, child) {
            final t = math.min(_drawnAt, _cycle.toDouble());
            return Stack(
              clipBehavior: Clip.none,
              children: [child!, if (_caretShown(t)) _caret(t, surfaceStyle)],
            );
          },
        );
        return RepaintBoundary(child: stack);
      },
    );
  }

  /// The caret at [_caretX], as tall as the letters and centered on them,
  /// from the baseline: the line's box has room below them (and more,
  /// falling back on a font for Han).
  Widget _caret(double t, ThemeSurfaceStyle? surfaceStyle) {
    final height = _fontSize;
    final rawLeft = _caretX(t) + 3;
    final left = _maxWidth.isFinite
        ? math.min(rawLeft, math.max(0.0, _maxWidth - 3))
        : rawLeft;
    return Positioned(
      key: const ValueKey('cursor'),
      left: left,
      top: _baseline - _fontSize * 0.35 - height / 2,
      child: Opacity(
        opacity: _caretOpacity(t),
        child: Container(
          width: 2,
          height: height,
          decoration: BoxDecoration(
            color: surfaceStyle?.shimmerAccentColor ?? _style.color,
            borderRadius: BorderRadius.circular(1),
          ),
        ),
      ),
    );
  }
}

/// Tells its listeners when pinged.
class _Redraw extends ChangeNotifier {
  void ping() => notifyListeners();
}

/// A session's activity label (chat_session.dart names them in English) in
/// [l10n]'s language; others as given.
String localizedActivityLabel(String label, AppLocalizations l10n) =>
    switch (label) {
      'Compacting conversation' => l10n.activityCompacting,
      'Planning next move' => l10n.activityPlanning,
      'Retrying request' => l10n.activityRetrying,
      'Running tool' => l10n.activityRunningTool,
      'Waiting for subagent' => l10n.activityWaitingSubagent,
      _ => label,
    };
