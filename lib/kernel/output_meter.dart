import '../chat/chat_models.dart';

/// Meters what a turn's model writes as it streams: how much so far, how
/// fast it writes now (as last sampled), and how fast it wrote on average.
///
/// Its tokens are known as each message ends; until then they are guessed
/// from the text, and the guess is kept in line with the counts of the
/// messages before.
///
/// The speed is the tokens of the last [window] of writing over the time
/// they took, on a clock that runs only while a message writes: from the
/// start of its first block of text or tool call ([startBlock]; else its
/// first delta) to its last delta, the turn's messages one after another,
/// the waits between them (a tool running, a request) left out. A turn of
/// short messages, a line and a tool call each, is timed all the same; so
/// is a tool call whose input comes all at once as it ends, as BaoCode's
/// proxy sends an OpenAI upstream's. Not the deltas that came with that
/// start: the upstream holds back what the model writes until it sends
/// anything (a tool call's input, a thought), and those tokens came out of
/// no time we see. Nor before it has written for
/// [warmUp] in all: as short as that says nothing of the pace. Thoughts do
/// not count, their text being but a summary, if any.
class OutputMeter {
  OutputMeter({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  static const window = Duration(seconds: 2);
  static const warmUp = Duration(seconds: 1);

  /// Deltas this close to a message's first came with it: what the
  /// upstream held back.
  static const _burst = Duration(milliseconds: 50);

  /// Tokens [text] is likely to be: a third of its ASCII characters, and
  /// more than one each for the others (Han, mostly), as Claude's tokenizer
  /// cuts them.
  static double estimateTokens(String text) {
    var ascii = 0;
    var other = 0;
    for (final rune in text.runes) {
      rune < 0x80 ? ascii++ : other++;
    }
    return ascii / 3 + other * 1.3;
  }

  /// Tokens of the messages ended, as counted.
  int _counted = 0;

  /// The message under way's, guessed: all of it, and what is timed.
  double _guessed = 0;
  double _timed = 0;

  /// The counts of the timed tokens to their guesses, the turn so far.
  double _countedTimed = 0;
  double _guessedTimed = 0;

  /// The time written, on the clock that runs only while a message writes:
  /// of the messages ended.
  Duration _written = Duration.zero;
  Duration _activeWritten = Duration.zero;

  /// When the message under way began to write, and its last delta,
  /// while it has.
  DateTime? _first;
  DateTime? _last;

  /// The tokens timed, the turn so far, the bursts left out.
  double _sampled = 0;

  /// When, on that clock, the timed tokens came, and how many by then; the
  /// first is the latest before [window], or the turn's first.
  final List<(Duration, double)> _samples = [];

  /// The speed as last sampled, uncorrected; none before [warmUp].
  double? _rawSpeed;

  /// Active writing clock and non-burst tokens across *all* streamed deltas
  /// (including thoughts), for live rolling estimated speed when untimed
  /// deltas (e.g. extended thinking) stream for longer than [_estimateWarmUp]
  /// or before [_rawSpeed] is sampled.
  DateTime? _turnStartedAt;
  Duration _anyWritten = Duration.zero;
  DateTime? _anyFirst;
  DateTime? _anyLast;
  double _anySampled = 0;
  final List<(Duration, double)> _anySamples = [];
  double? _rawAnySpeed;
  bool _streamingUntimed = false;

  /// Minimum active streaming span before estimating from active pace.
  static const _estimateWarmUp = Duration(milliseconds: 300);

  /// The timed tokens of the messages ended whose text and calls were not
  /// told apart from their thoughts: guessed, and kept in line with the
  /// counts of the messages before.
  double _uncountedTimed = 0;

  /// Whether the interface has counted the timed tokens of any message of
  /// the turn: until it has, the correction [_ratio] stands at 1 and every
  /// speed is but an estimate (#1644).
  bool get calibrated => _guessedTimed >= 50;

  /// The guess's correction: counted over guessed, within reason.
  double get _ratio => !calibrated
      ? 1
      : (_countedTimed / _guessedTimed).clamp(0.5, 2).toDouble();

  double? get _speed => switch (_rawSpeed) {
    final speed? => speed * _ratio,
    null => null,
  };

  double? get _anySpeed => switch (_rawAnySpeed) {
    final speed? => speed * _ratio,
    null => null,
  };

  static Duration _span(DateTime? first, DateTime? last) =>
      switch ((first, last)) {
        (final f?, final l?) => l.difference(f),
        _ => Duration.zero,
      };

  Duration get _timedElapsed => _written + _span(_first, _last);

  Duration get _anyElapsed => _anyWritten + _span(_anyFirst, _anyLast);

  Duration get _activeElapsed {
    final timed = _span(_first, _last);
    final any = _span(_anyFirst, _anyLast);
    return _activeWritten + (any > timed ? any : timed);
  }

  /// A turn begins: nothing written yet.
  void begin() {
    _startMessage();
    _samples.clear();
    _written = _activeWritten = Duration.zero;
    _sampled = 0;
    _counted = 0;
    _countedTimed = _guessedTimed = 0;
    _rawSpeed = null;
    _turnStartedAt = _clock();
    _anyWritten = Duration.zero;
    _anyFirst = _anyLast = null;
    _anySampled = 0;
    _anySamples.clear();
    _rawAnySpeed = null;
    _streamingUntimed = false;
    _uncountedTimed = 0;
  }

  /// A message begins (any it did not end gave way).
  void startMessage() => _startMessage();

  /// A block of text or a tool call begins: the message writes from here,
  /// whenever its deltas come.
  void startBlock() {
    _streamingUntimed = false;
    if (_first != null) return;
    _first = _last = _clock();
    _sample(_written);
  }

  void _startMessage() {
    final timed = _span(_first, _last);
    final any = _span(_anyFirst, _anyLast);
    _written += timed;
    _anyWritten += any;
    _activeWritten += any > timed ? any : timed;
    _first = _last = _anyFirst = _anyLast = null;
    _streamingUntimed = false;
    _guessed = _timed = 0;
  }

  /// [text] came, of the text or a tool call's input; or, not [timed], of a
  /// thought.
  void streamed(String text, {bool timed = true}) {
    final tokens = estimateTokens(text);
    _guessed += tokens;
    if (tokens == 0) return;
    final now = _clock();
    final anyFirst = _anyFirst ??= now;
    _anyLast = now;
    final anyAt = _anyWritten + now.difference(anyFirst);
    if (now.difference(anyFirst) >= _burst) _anySampled += tokens;
    _sampleInto(_anySamples, anyAt, _anySampled);
    while (_anySamples.length > 1 && anyAt - _anySamples[1].$1 >= window) {
      _anySamples.removeAt(0);
    }
    final (anyFrom, anyBefore) = _anySamples.first;
    final (anyTo, anyAfter) = _anySamples.last;
    final anySpan = anyTo - anyFrom;
    final anyDelta = anyAfter - anyBefore;
    if (anySpan >= _estimateWarmUp && anyDelta >= 10) {
      _rawAnySpeed = anyDelta / _seconds(anySpan);
    }
    if (!timed) {
      if (_first == null && now.difference(anyFirst) >= _estimateWarmUp) {
        _streamingUntimed = true;
      }
      return;
    }
    _streamingUntimed = false;
    _timed += tokens;
    final first = _first ??= now;
    _last = now;
    final at = _written + now.difference(first);
    // Within [_burst] of its start: of what was held back. Only there:
    // deltas as close all along are the model writing fast.
    if (now.difference(first) >= _burst) _sampled += tokens;
    _sample(at);
    while (_samples.length > 1 && at - _samples[1].$1 >= window) {
      _samples.removeAt(0);
    }
    final (from, before) = _samples.first;
    final (to, after) = _samples.last;
    final span = to - from;
    if (span >= warmUp) _rawSpeed = (after - before) / _seconds(span);
  }

  /// The tokens timed by [at], on the clock that runs while it writes.
  void _sample(Duration at) => _sampleInto(_samples, at, _sampled);

  static void _sampleInto(
    List<(Duration, double)> samples,
    Duration at,
    double total,
  ) {
    if (samples.lastOrNull case (final last, _) when last == at) {
      samples.last = (at, total);
    } else {
      samples.add((at, total));
    }
  }

  static double _seconds(Duration time) => time.inMicroseconds / 1e6;

  /// The message ended, having written [tokens] in all as counted (null:
  /// not counted), [written] of them its text and tool calls (null: not
  /// told apart from its thoughts).
  void endMessage({int? tokens, int? written}) {
    if (written == null && _timed > 0) _uncountedTimed += _timed;
    _counted += tokens ?? (_guessed * _ratio).round();
    if (written != null && _timed > 0) {
      _countedTimed += written;
      _guessedTimed += _timed;
    }
    _startMessage();
  }

  /// Fallback estimated speed (tok/s) when [_rawSpeed] has not been sampled
  /// yet (e.g. while only thoughts or short bursts have arrived): prefers
  /// the rolling active streaming pace excluding tool waits once >= 300 ms,
  /// else falls back to total tokens over turn elapsed time once >= 1 s.
  double? get estimatedSpeed {
    if (_rawSpeed != null) return null;
    if (_anySpeed case final rolling?) return rolling;
    final total = _counted + (_guessed * _ratio).round();
    if (total < 10) return null;
    final active = _anyElapsed;
    if (active >= _estimateWarmUp && _anySampled >= 10) {
      return _anySampled * _ratio / _seconds(active);
    }
    if (_turnStartedAt case final started?) {
      final elapsed = _clock().difference(started);
      if (elapsed >= warmUp) return total / _seconds(elapsed);
    }
    return null;
  }

  /// What is written so far, and how fast, as last sampled: between its
  /// messages too. While untimed deltas (such as sustained extended thinking)
  /// are actively streaming before any timed block in the current message,
  /// surfaces the live rolling estimate instead of freezing on a previous
  /// message's exact speed.
  TurnOutput get output {
    final liveUntimed = _streamingUntimed ? _anySpeed : null;
    final speed = _speed;
    final measured = calibrated && liveUntimed == null ? speed : null;
    return TurnOutput(
      tokens: _counted + (_guessed * _ratio).round(),
      tokensPerSecond: measured,
      estimatedTokensPerSecond:
          liveUntimed ?? (measured == null ? speed ?? estimatedSpeed : null),
    );
  }

  /// The tokens timed over all the time written, the turn so far: the
  /// interface's counts where any came, the guess's where none did (#1644).
  /// Null before [warmUp] of it.
  double? get averageSpeed {
    final time = _timedElapsed;
    if (time < warmUp) return null;
    final tokens = _countedTimed > 0
        ? _countedTimed + (_uncountedTimed + _timed) * _ratio
        : _sampled * _ratio;
    return tokens / _seconds(time);
  }

  /// How fast the turn wrote on average, on the interface's count of its
  /// output tokens where the meter has no timed count of its own (#1644):
  /// for a turn whose result alone counted it, or whose messages told no
  /// usage apart from their thoughts. Null before [warmUp] of the active
  /// writing it.
  double? averageSpeedFor(int? outputTokens) {
    if (_countedTimed > 0 && (_uncountedTimed == 0 || calibrated)) {
      return averageSpeed;
    }
    if (outputTokens == null || outputTokens <= 0) return averageSpeed;
    final active = _activeElapsed;
    return active < warmUp ? null : outputTokens / _seconds(active);
  }
}
