import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/kernel/output_meter.dart';

void main() {
  late DateTime now;
  late OutputMeter meter;

  setUp(() {
    now = DateTime(2026);
    meter = OutputMeter(clock: () => now)..begin();
  });

  void after(int ms) => now = now.add(Duration(milliseconds: ms));

  /// [chunks] of 30 ASCII characters (10 tokens guessed), one every [every]
  /// milliseconds.
  void stream(int chunks, {int every = 100}) {
    for (var i = 0; i < chunks; i++) {
      after(every);
      meter.streamed('a' * 30);
    }
  }

  test('guesses tokens from the text, Han heavier than ASCII', () {
    expect(OutputMeter.estimateTokens('a' * 30), 10);
    expect(OutputMeter.estimateTokens('秋天' * 5), closeTo(13, 1e-9));
  });

  test('no speed before it has written for a while', () {
    stream(5);
    expect(meter.output.tokens, 50);
    expect(meter.output.tokensPerSecond, isNull);
  });

  test('first Chinese message is estimated until counted, then calibrated '
      'immediately (#1644)', () {
    // 20 chunks of 26 Han chars (33.8 guessed each = 676 guessed) over 3.61s,
    // while DeepSeek actually counted 377 tokens (ratio ~0.56).
    meter.startBlock();
    for (var i = 0; i < 20; i++) {
      after(i == 19 ? 190 : 180);
      meter.streamed('秋天落叶微凉风吹过林间小路' * 2);
    }
    expect(meter.calibrated, isFalse);
    expect(meter.output.tokensPerSecond, isNull);
    expect(meter.output.estimatedTokensPerSecond, isNotNull);
    final rawEstimate = meter.output.estimatedTokensPerSecond!;

    meter.endMessage(tokens: 377, written: 377);
    expect(meter.calibrated, isTrue);
    expect(meter.output.estimatedTokensPerSecond, isNull);
    expect(meter.output.tokensPerSecond, isNotNull);
    // Calibrated speed reflects the updated ratio immediately, not the stale
    // uncalibrated sample.
    expect(meter.output.tokensPerSecond!, lessThan(rawEstimate));
    expect(meter.averageSpeed, closeTo(377 / 3.61, 1e-6));
    expect(meter.averageSpeedFor(377), closeTo(377 / 3.61, 1e-6));
  });

  test('averageSpeed uses exact written count even when ratio falls below the '
      'clamp (#1644)', () {
    // 740 Han chars (962 guessed) over 3.61s; actual 377 gives ratio ~0.39 < 0.5.
    meter.startBlock();
    after(3610);
    meter.streamed('秋天' * 370);
    meter.endMessage(tokens: 377, written: 377);
    expect(meter.averageSpeed, closeTo(377 / 3.61, 1e-6));
    expect(meter.averageSpeedFor(377), closeTo(377 / 3.61, 1e-6));
  });

  test('averageSpeedFor handles thinking models with and without written split '
      'and excludes waits (#1644)', () {
    // With written split: thoughts do not pollute text speed.
    meter.startMessage();
    for (var i = 0; i < 10; i++) {
      after(100);
      meter.streamed('a' * 30, timed: false);
    }
    meter.startBlock();
    after(2000);
    meter.streamed('a' * 600);
    meter.endMessage(tokens: 500, written: 200);
    expect(meter.averageSpeed, closeTo(200 / 2.0, 1e-6));
    expect(meter.averageSpeedFor(500), closeTo(200 / 2.0, 1e-6));

    // Without written split: divide total output_tokens by full active time
    // (thoughts + text), excluding tool waits between messages.
    meter.begin();
    meter.startMessage();
    for (var i = 0; i < 10; i++) {
      after(100);
      meter.streamed('a' * 30, timed: false);
    }
    meter.startBlock();
    after(2000);
    meter.streamed('a' * 600);
    meter.endMessage(tokens: 500);
    after(5000); // tool wait excluded
    meter.startMessage();
    meter.startBlock();
    after(1000);
    meter.streamed('a' * 300);
    meter.endMessage(tokens: 200);
    // Active span: 0.9s thought (100..1000ms) + 2s text + 1s tool/text = 3.9s.
    expect(meter.averageSpeedFor(700), closeTo(700 / 3.9, 1e-6));
    // Null or non-positive usage falls back to averageSpeed.
    expect(meter.averageSpeedFor(null), meter.averageSpeed);
    expect(meter.averageSpeedFor(0), meter.averageSpeed);
  });

  test(
    'averageSpeedFor prefers reported outputTokens when an uncounted '
    'thinking message is followed by a tiny uncalibrated message (#1644)',
    () {
      // Message 1: sustained thoughts + long Chinese text, no written split
      // (650 guessed timed tokens recorded in _uncountedTimed).
      meter.startMessage();
      for (var i = 0; i < 10; i++) {
        after(100);
        meter.streamed('a' * 30, timed: false);
      }
      meter.startBlock();
      after(2000);
      meter.streamed('秋天' * 250);
      meter.endMessage(tokens: 450);

      // Message 2: short non-thinking follow-up (<50 guessed timed tokens, so
      // meter remains uncalibrated even though _countedTimed > 0).
      meter.startMessage();
      meter.startBlock();
      after(1000);
      meter.streamed('ok');
      meter.endMessage(tokens: 10, written: 10);

      expect(meter.calibrated, isFalse);
      // Total active span: 0.9s thought (100..1000ms) + 2s text + 1s follow-up = 3.9s.
      expect(meter.averageSpeedFor(460), closeTo(460 / 3.9, 1e-6));
    },
  );

  test('in-flight and uncounted messages contribute to averageSpeed once '
      'calibrated', () {
    // Message 1 ended without written split (timed = 200).
    meter.startMessage();
    stream(20);
    meter.endMessage(tokens: 200);
    // Message 2 calibrated (written = 400, guessed = 200 -> ratio 2.0).
    meter.startMessage();
    stream(20);
    meter.endMessage(tokens: 400, written: 400);
    // Message 3 still in flight (timed = 100 over 0.9s).
    meter.startMessage();
    stream(10);
    // (400 + (200 + 100) * 2.0) / (1.9 + 1.9 + 0.9) = 1000 / 4.7.
    expect(meter.averageSpeed, closeTo(1000 / 4.7, 1e-6));
  });

  test('sustained untimed tiny thoughts do not crash when rolling speed is '
      'still null', () {
    meter.startMessage();
    after(100);
    meter.streamed('a', timed: false);
    after(400);
    meter.streamed('a', timed: false);
    expect(meter.output.tokensPerSecond, isNull);
  });

  test('the speed it writes at, not the burst it began with', () {
    // What the upstream held back, all at once, then 100 tokens a second.
    meter.streamed('a' * 3000);
    stream(30);
    expect(meter.output.tokensPerSecond, isNull);
    expect(meter.output.estimatedTokensPerSecond, closeTo(100, 1e-6));
    expect(meter.output.tokens, 1300);
  });

  test('deltas close together all along are timed each', () {
    // A burst of what was held back, then a delta every 20ms.
    for (var i = 0; i < 5; i++) {
      after(2);
      meter.streamed('a' * 300);
    }
    stream(150, every: 20);
    expect(meter.output.tokensPerSecond, isNull);
    expect(meter.output.estimatedTokensPerSecond, closeTo(500, 1e-6));
  });

  test('deltas read off in batches are timed by the batch', () {
    for (var batch = 0; batch < 30; batch++) {
      after(100);
      for (var i = 0; i < 4; i++) {
        meter.streamed('a' * 30);
      }
    }
    expect(meter.output.tokensPerSecond, isNull);
    expect(meter.output.estimatedTokensPerSecond, closeTo(400, 1e-6));
  });

  test('follows the pace as it changes', () {
    stream(30);
    stream(60, every: 50);
    expect(meter.output.tokensPerSecond, isNull);
    expect(meter.output.estimatedTokensPerSecond, closeTo(200, 1e-6));
  });

  test('the last sample between messages; the counts replace the '
      'guesses', () {
    stream(20);
    meter.endMessage(tokens: 300, written: 200);
    expect(meter.output.tokensPerSecond, closeTo(100, 1e-6));
    expect(meter.output.tokens, 300);
    meter.startMessage();
    // Guessed 200 for 200 written: the guess stands.
    stream(5);
    expect(meter.output.tokens, 350);
    // Too short to sample yet: the last sample.
    expect(meter.output.tokensPerSecond, closeTo(100, 1e-6));
  });

  test('short messages, a wait between each, are timed all together', () {
    // Half a second of 100 a second each: none sampled alone.
    for (var i = 0; i < 4; i++) {
      meter.startMessage();
      stream(6);
      meter.endMessage(tokens: 60);
      after(3000);
    }
    expect(meter.output.tokensPerSecond, isNull);
    expect(meter.output.estimatedTokensPerSecond, closeTo(100, 1e-6));
    expect(meter.averageSpeed, closeTo(100, 1e-6));
  });

  test('a tool call\'s input all at once as it ends: timed from the '
      'call\'s start, after a thought', () {
    meter.startMessage();
    // A thought for a second, untimed.
    for (var i = 0; i < 10; i++) {
      after(100);
      meter.streamed('a' * 30, timed: false);
    }
    meter.startBlock();
    after(1000);
    // 100 tokens of input, written over that second.
    meter.streamed('a' * 300);
    // The next call's, with its start, at once.
    after(5);
    meter.startBlock();
    meter.streamed('a' * 300);
    meter.endMessage(tokens: 300);
    expect(meter.output.tokensPerSecond, isNull);
    expect(meter.output.estimatedTokensPerSecond, closeTo(200 / 1.005, 1e-6));
  });

  test('a block held back, its start and deltas at once: not timed', () {
    meter.startMessage();
    after(3000);
    meter.startBlock();
    meter.streamed('a' * 3000);
    after(10);
    meter.streamed('a' * 3000);
    meter.endMessage(tokens: 2000);
    expect(meter.output.tokensPerSecond, isNull);
  });

  test('the last sample, not the average, after a faster message', () {
    stream(21);
    meter.endMessage(tokens: 210);
    meter.startMessage();
    stream(41, every: 50);
    meter.endMessage(tokens: 410);
    expect(meter.output.tokensPerSecond, isNull);
    expect(meter.output.estimatedTokensPerSecond, closeTo(200, 1));
    expect(meter.averageSpeed, closeTo(150, 1));
  });

  test('guesses as the counts went', () {
    stream(20);
    // Twice what it guessed.
    meter.endMessage(tokens: 400, written: 400);
    stream(20);
    expect(meter.output.tokens, 800);
    expect(meter.output.tokensPerSecond, closeTo(200, 1e-6));
  });

  test("thoughts are counted, not timed", () {
    after(100);
    meter.streamed('a' * 300, timed: false);
    after(2000);
    meter.streamed('a' * 300, timed: false);
    expect(meter.output.tokens, 200);
    expect(meter.output.tokensPerSecond, isNull);
  });

  test('averages the tokens timed over the time written, the waits left '
      'out', () {
    expect(meter.averageSpeed, isNull);
    // 100 a second for 2s, and then, after a wait, 200 for 2s.
    stream(21);
    meter.endMessage(tokens: 210);
    after(5000);
    meter.startMessage();
    stream(41, every: 50);
    meter.endMessage(tokens: 410);
    expect(meter.averageSpeed, closeTo(150, 1));
    // A turn of messages too short to time has none.
    meter.begin();
    stream(3);
    meter.endMessage(tokens: 30);
    expect(meter.averageSpeed, isNull);
  });

  test('estimates output speed from streamed thoughts before warm-up, then hands off to timed estimate', () {
    // 7 chunks of 10 tokens every 100 ms (600 ms active span, first chunk is burst).
    for (var i = 0; i < 7; i++) {
      after(100);
      meter.streamed('a' * 30, timed: false);
    }
    expect(meter.output.tokens, 70);
    expect(meter.output.tokensPerSecond, isNull);
    expect(meter.output.estimatedTokensPerSecond, closeTo(100, 1e-6));

    // Once timed text streams past warm-up (still uncalibrated), the timed
    // estimate replaces the thought estimate.
    meter.startMessage();
    stream(15);
    expect(meter.output.tokensPerSecond, isNull);
    expect(meter.output.estimatedTokensPerSecond, closeTo(100, 1e-6));
  });

  test('sustained untimed thoughts after a timed message update live rolling '
      'speed instead of freezing on the previous message speed', () {
    // Message 1 writes fast timed text (~200 tok/s).
    meter.startMessage();
    stream(40, every: 50);
    meter.endMessage(tokens: 400, written: 400);
    expect(meter.output.tokensPerSecond, closeTo(200, 5));

    // Message 2 streams a single short thinking burst (< 300 ms): keeps exact speed.
    meter.startMessage();
    after(100);
    meter.streamed('a' * 30, timed: false);
    expect(meter.output.tokensPerSecond, closeTo(200, 5));
    expect(meter.output.estimatedTokensPerSecond, isNull);

    // Continued thinking at ~50 tok/s for 3 seconds switches to live rolling
    // estimated speed and tracks the new pace instead of freezing at 200 tok/s.
    for (var i = 0; i < 15; i++) {
      after(200);
      meter.streamed('a' * 30, timed: false);
    }
    expect(meter.output.tokensPerSecond, isNull);
    expect(meter.output.estimatedTokensPerSecond, closeTo(50, 5));

    // When a timed text block begins in the same message, exact speed returns
    // and averageSpeed stays strictly based on timed output.
    meter.startBlock();
    stream(25, every: 100);
    expect(meter.output.tokensPerSecond, closeTo(100, 5));
    expect(meter.output.estimatedTokensPerSecond, isNull);
    expect(meter.averageSpeed, closeTo((400 + 250) / 4.45, 10));
    meter.endMessage(tokens: 250, written: 250);
    expect(meter.averageSpeed, closeTo((400 + 250) / 4.45, 10));
  });
}
