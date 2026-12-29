import 'package:baocode/scheduler/cron_expression.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CronExpression', () {
    test('parses wildcard, step, range, list, range-step, and value-step', () {
      final everyMinute = CronExpression.parse('* * * * *');
      expect(
        everyMinute.nextRunAfter(DateTime(2026, 6, 15, 10, 20, 45)),
        DateTime(2026, 6, 15, 10, 21),
      );

      final every15 = CronExpression.parse('*/15 * * * *');
      expect(
        every15.nextRunAfter(DateTime(2026, 6, 15, 10, 15)),
        DateTime(2026, 6, 15, 10, 30),
      );
      expect(
        every15.nextRunAfter(DateTime(2026, 6, 15, 10, 46)),
        DateTime(2026, 6, 15, 11, 0),
      );

      final rangeStep = CronExpression.parse('10-40/15 9-11 * * *');
      expect(
        rangeStep.nextRunAfter(DateTime(2026, 6, 15, 9, 10)),
        DateTime(2026, 6, 15, 9, 25),
      );
      expect(
        rangeStep.nextRunAfter(DateTime(2026, 6, 15, 9, 40)),
        DateTime(2026, 6, 15, 10, 10),
      );

      final valueStep = CronExpression.parse('5/20 8 * * *');
      expect(
        valueStep.nextRunAfter(DateTime(2026, 6, 15, 8, 5)),
        DateTime(2026, 6, 15, 8, 25),
      );
      expect(
        valueStep.nextRunAfter(DateTime(2026, 6, 15, 8, 25)),
        DateTime(2026, 6, 15, 8, 45),
      );

      final listExpr = CronExpression.parse('5,20,50 14,18 * * *');
      expect(
        listExpr.nextRunAfter(DateTime(2026, 6, 15, 14, 20)),
        DateTime(2026, 6, 15, 14, 50),
      );
      expect(
        listExpr.nextRunAfter(DateTime(2026, 6, 15, 14, 50)),
        DateTime(2026, 6, 15, 18, 5),
      );
    });

    test(
      'handles cross-day, cross-month, leap-year, and cross-year rollovers',
      () {
        final crossDay = CronExpression.parse('5 0 * * *');
        expect(
          crossDay.nextRunAfter(DateTime(2026, 6, 15, 23, 55)),
          DateTime(2026, 6, 16, 0, 5),
        );

        // Day 31 skips February (28 days) and April (30 days).
        final day31 = CronExpression.parse('0 9 31 * *');
        expect(
          day31.nextRunAfter(DateTime(2026, 1, 31, 9, 0)),
          DateTime(2026, 3, 31, 9, 0),
        );
        expect(
          day31.nextRunAfter(DateTime(2026, 3, 31, 9, 0)),
          DateTime(2026, 5, 31, 9, 0),
        );

        // Leap day Feb 29 jumps from 2026 to 2028.
        final leapDay = CronExpression.parse('0 12 29 2 *');
        expect(
          leapDay.nextRunAfter(DateTime(2026, 3, 1, 0, 0)),
          DateTime(2028, 2, 29, 12, 0),
        );

        // Cross-year rollover.
        final newYear = CronExpression.parse('0 0 1 1 *');
        expect(
          newYear.nextRunAfter(DateTime(2026, 12, 31, 23, 59)),
          DateTime(2027, 1, 1, 0, 0),
        );
      },
    );

    test(
      'handles weekday 0/7 Sunday, named aliases, and DOM/DOW OR semantics',
      () {
        // 2026-06-15 is Monday (weekday == 1).
        final sunday7 = CronExpression.parse('30 8 * * 7');
        final nextSun = sunday7.nextRunAfter(DateTime(2026, 6, 15, 9, 0));
        expect(nextSun, DateTime(2026, 6, 21, 8, 30));
        expect(nextSun!.weekday, DateTime.sunday);

        final named = CronExpression.parse('0 9 * JAN,JUN MON-FRI');
        expect(
          named.nextRunAfter(DateTime(2026, 6, 12, 9, 0)), // Friday
          DateTime(2026, 6, 15, 9, 0), // Monday
        );

        // Both DOM (15) and DOW (Wednesday = 3) restricted -> matches either.
        // 2026-06-15 is Monday; 2026-06-17 is Wednesday.
        final domOrDow = CronExpression.parse('0 12 15 * 3');
        expect(
          domOrDow.nextRunAfter(DateTime(2026, 6, 14, 12, 0)),
          DateTime(2026, 6, 15, 12, 0),
        );
        expect(
          domOrDow.nextRunAfter(DateTime(2026, 6, 15, 12, 0)),
          DateTime(2026, 6, 17, 12, 0),
        );
      },
    );

    test('returns null for impossible calendar date like Feb 30', () {
      final feb30 = CronExpression.parse('0 0 30 2 *');
      expect(feb30.nextRunAfter(DateTime(2026, 1, 1)), isNull);
    });

    test('throws actionable FormatException on invalid expressions', () {
      for (final (expr, expectedHint) in [
        ('', 'cannot be empty'),
        ('* * * *', 'expected 5 fields'),
        ('* * * * * *', 'expected 5 fields'),
        ('*/0 * * * *', 'positive integer'),
        ('60 * * * *', '0-59'),
        ('0 24 * * *', '0-23'),
        ('0 0 0 * *', '1-31'),
        ('0 0 32 * *', '1-31'),
        ('0 0 * 13 *', '1-12'),
        ('0 0 * * 8', '0-7'),
        ('10-5 * * * *', 'greater than end'),
        ('foo * * * *', '0-59'),
        ('1,,2 * * * *', 'empty list element'),
      ]) {
        expect(
          () => CronExpression.parse(expr),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains(expectedHint),
            ),
          ),
          reason: 'Expected "$expr" to fail with "$expectedHint"',
        );
      }
    });
  });

  group('ScheduleTimeParser', () {
    test('parses valid relative delays including compound durations', () {
      expect(
        ScheduleTimeParser.parseRelativeDelay('5s'),
        const Duration(seconds: 5),
      );
      expect(
        ScheduleTimeParser.parseRelativeDelay('30s'),
        const Duration(seconds: 30),
      );
      expect(
        ScheduleTimeParser.parseRelativeDelay('5m'),
        const Duration(minutes: 5),
      );
      expect(
        ScheduleTimeParser.parseRelativeDelay('2h'),
        const Duration(hours: 2),
      );
      expect(
        ScheduleTimeParser.parseRelativeDelay('1d'),
        const Duration(days: 1),
      );
      expect(
        ScheduleTimeParser.parseRelativeDelay('1h30m15s'),
        const Duration(hours: 1, minutes: 30, seconds: 15),
      );
    });

    test('rejects too-short or malformed relative delays with guidance', () {
      for (final bad in [
        '',
        '0s',
        '4s',
        '-10m',
        'abc',
        '5x',
        '10m foo',
        '99999d',
      ]) {
        expect(
          () => ScheduleTimeParser.parseRelativeDelay(bad),
          throwsA(isA<FormatException>()),
          reason: 'Expected "$bad" to be rejected',
        );
      }
    });

    test(
      'parses future ISO-8601 timestamps and rejects past/too-soon times',
      () {
        final now = DateTime(2026, 6, 15, 10, 0, 0);
        final target = ScheduleTimeParser.parseAbsoluteTime(
          '2026-06-15T10:05:00',
          now: now,
        );
        expect(target, DateTime(2026, 6, 15, 10, 5, 0));

        final utcTarget = ScheduleTimeParser.parseAbsoluteTime(
          now.add(const Duration(minutes: 10)).toUtc().toIso8601String(),
          now: now,
        );
        expect(utcTarget.difference(now), const Duration(minutes: 10));

        expect(
          () => ScheduleTimeParser.parseAbsoluteTime('not-a-date', now: now),
          throwsA(isA<FormatException>()),
        );
        expect(
          () => ScheduleTimeParser.parseAbsoluteTime(
            '2026-06-15T10:00:02',
            now: now,
          ),
          throwsA(isA<FormatException>()),
        );
        expect(
          () => ScheduleTimeParser.parseAbsoluteTime(
            '2025-01-01T00:00:00Z',
            now: now,
          ),
          throwsA(isA<FormatException>()),
        );
      },
    );
  });
}
