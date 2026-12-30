/// Standard 5-field cron expression parser and local-time schedule calculator
/// (`minute hour day-of-month month day-of-week`), plus relative delay (`--in`)
/// and absolute timestamp (`--at`) parsers for BaoCode's built-in scheduler.
class CronExpression {
  CronExpression._(
    this.source,
    this._minutes,
    this._hours,
    this._daysOfMonth,
    this._months,
    this._daysOfWeek, {
    required this.anyDayOfMonth,
    required this.anyDayOfWeek,
  });

  static const _monthNames = <String, int>{
    'JAN': 1,
    'FEB': 2,
    'MAR': 3,
    'APR': 4,
    'MAY': 5,
    'JUN': 6,
    'JUL': 7,
    'AUG': 8,
    'SEP': 9,
    'OCT': 10,
    'NOV': 11,
    'DEC': 12,
  };

  static const _weekdayNames = <String, int>{
    'SUN': 0,
    'MON': 1,
    'TUE': 2,
    'WED': 3,
    'THU': 4,
    'FRI': 5,
    'SAT': 6,
  };

  /// Parses a standard 5-field cron expression (`min hour dom month dow`).
  ///
  /// Supports `*`, `*/n`, `a`, `a-b`, `a,b`, `a-b/n`, `a/n`, `0` and `7` for
  /// Sunday, and standard 3-letter month/weekday names (`JAN`-`DEC`,
  /// `SUN`-`SAT`). Throws an actionable [FormatException] on invalid syntax.
  factory CronExpression.parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException(
        'Cron expression cannot be empty. Expected 5 fields: '
        '"minute hour day-of-month month day-of-week" (e.g. "*/15 * * * *").',
      );
    }
    final fields = trimmed.split(RegExp(r'\s+'));
    if (fields.length != 5) {
      throw FormatException(
        'Invalid cron expression "$trimmed": expected 5 fields '
        '(minute hour day-of-month month day-of-week), got ${fields.length}. '
        'Example: "0 9 * * 1-5".',
      );
    }
    final minutes = _parseField(fields[0], 0, 59, 'minute', trimmed);
    final hours = _parseField(fields[1], 0, 23, 'hour', trimmed);
    final daysOfMonth = _parseField(fields[2], 1, 31, 'day-of-month', trimmed);
    final months = _parseField(
      fields[3],
      1,
      12,
      'month',
      trimmed,
      names: _monthNames,
    );
    final rawWeekdays = _parseField(
      fields[4],
      0,
      7,
      'day-of-week',
      trimmed,
      names: _weekdayNames,
    );
    final daysOfWeek = <int>{for (final day in rawWeekdays) day == 7 ? 0 : day};
    return CronExpression._(
      fields.join(' '),
      Set.unmodifiable(minutes),
      Set.unmodifiable(hours),
      Set.unmodifiable(daysOfMonth),
      Set.unmodifiable(months),
      Set.unmodifiable(daysOfWeek),
      anyDayOfMonth: fields[2] == '*',
      anyDayOfWeek: fields[4] == '*',
    );
  }

  /// Normalized 5-field cron expression text.
  final String source;
  final Set<int> _minutes;
  final Set<int> _hours;
  final Set<int> _daysOfMonth;
  final Set<int> _months;
  final Set<int> _daysOfWeek;

  /// Whether the day-of-month field was an unrestricted wildcard `*`.
  final bool anyDayOfMonth;

  /// Whether the day-of-week field was an unrestricted wildcard `*`.
  final bool anyDayOfWeek;

  static Set<int> _parseField(
    String field,
    int min,
    int max,
    String label,
    String fullExpr, {
    Map<String, int>? names,
  }) {
    final values = <int>{};
    final parts = field.split(',');
    for (final rawPart in parts) {
      if (rawPart.isEmpty) {
        throw FormatException(
          'Invalid $label field "$field" in cron "$fullExpr": empty list '
          'element. Allowed range is $min-$max.',
        );
      }
      final slashParts = rawPart.split('/');
      if (slashParts.length > 2) {
        throw FormatException(
          'Invalid $label field "$field" in cron "$fullExpr": too many "/" '
          'step separators.',
        );
      }
      final step = slashParts.length == 2 ? int.tryParse(slashParts[1]) : 1;
      if (step == null || step < 1) {
        throw FormatException(
          'Invalid $label step "${slashParts[1]}" in cron "$fullExpr": '
          'step must be a positive integer (e.g. "*/5").',
        );
      }
      final base = slashParts[0];
      if (base.isEmpty) {
        throw FormatException(
          'Invalid $label field "$field" in cron "$fullExpr": missing range '
          'before "/$step".',
        );
      }

      late final int start;
      late final int end;
      if (base == '*') {
        start = min;
        end = max;
      } else if (base.contains('-')) {
        final rangeParts = base.split('-');
        if (rangeParts.length != 2) {
          throw FormatException(
            'Invalid $label range "$base" in cron "$fullExpr": expected '
            '"start-end" within $min-$max.',
          );
        }
        final parsedStart = _parseAtom(rangeParts[0], names);
        final parsedEnd = _parseAtom(rangeParts[1], names);
        if (parsedStart == null || parsedEnd == null) {
          throw FormatException(
            'Invalid $label range "$base" in cron "$fullExpr": allowed range '
            'is $min-$max.',
          );
        }
        if (parsedStart < min ||
            parsedStart > max ||
            parsedEnd < min ||
            parsedEnd > max) {
          throw FormatException(
            'Invalid $label range "$base" in cron "$fullExpr": values must '
            'be between $min and $max.',
          );
        }
        if (parsedStart > parsedEnd) {
          throw FormatException(
            'Invalid $label range "$base" in cron "$fullExpr": range start '
            '$parsedStart is greater than end $parsedEnd.',
          );
        }
        start = parsedStart;
        end = parsedEnd;
      } else {
        final single = _parseAtom(base, names);
        if (single == null) {
          throw FormatException(
            'Invalid $label value "$base" in cron "$fullExpr": allowed range '
            'is $min-$max.',
          );
        }
        if (single < min || single > max) {
          throw FormatException(
            'Invalid $label value "$base" in cron "$fullExpr": allowed range '
            'is $min-$max.',
          );
        }
        start = single;
        end = slashParts.length == 2 ? max : single;
      }

      for (var v = start; v <= end; v += step) {
        values.add(v);
      }
    }
    if (values.isEmpty) {
      throw FormatException(
        'Invalid $label field "$field" in cron "$fullExpr": matched no values.',
      );
    }
    return values;
  }

  static int? _parseAtom(String token, Map<String, int>? names) {
    final numeric = int.tryParse(token);
    if (numeric != null) return numeric;
    if (names != null) {
      return names[token.toUpperCase()];
    }
    return null;
  }

  /// Whether [localTime] matches all five fields of this expression.
  bool matches(DateTime localTime) {
    final t = localTime.isUtc ? localTime.toLocal() : localTime;
    if (!_months.contains(t.month) ||
        !_hours.contains(t.hour) ||
        !_minutes.contains(t.minute)) {
      return false;
    }
    return _matchesDay(t);
  }

  bool _matchesDay(DateTime localTime) {
    final dom = _daysOfMonth.contains(localTime.day);
    final dow = _daysOfWeek.contains(localTime.weekday % 7);
    // Standard Vixie cron semantics: when both day-of-month and day-of-week
    // are restricted (neither is `*`), matching either satisfies the schedule.
    if (!anyDayOfMonth && !anyDayOfWeek) {
      return dom || dow;
    }
    return dom && dow;
  }

  /// Returns the earliest local [DateTime] strictly after [after] (aligned to
  /// the start of the matching minute) that matches this expression, or `null`
  /// if no matching calendar date exists within the next 8 years (e.g. Feb 30).
  DateTime? nextRunAfter(DateTime after) {
    final localAfter = after.isUtc ? after.toLocal() : after;
    // Start at the next whole minute strictly after `after`.
    var candidate = DateTime(
      localAfter.year,
      localAfter.month,
      localAfter.day,
      localAfter.hour,
      localAfter.minute,
    ).add(const Duration(minutes: 1));
    // Always advance strictly past `localAfter` (guards spring-forward DST).
    while (!candidate.isAfter(localAfter)) {
      candidate = candidate.add(const Duration(minutes: 1));
    }

    // 8 years covers leap-year cycles (including century non-leap years like
    // Feb 29 -> next Feb 29 within 8 years) without looping forever on Feb 30.
    final maxYear = localAfter.year + 8;
    var guard = 0;
    const maxSteps = 20000;

    while (candidate.year <= maxYear && guard++ < maxSteps) {
      if (!_months.contains(candidate.month)) {
        candidate = DateTime(candidate.year, candidate.month + 1, 1);
        continue;
      }
      if (!_matchesDay(candidate)) {
        candidate = DateTime(
          candidate.year,
          candidate.month,
          candidate.day + 1,
        );
        continue;
      }
      if (!_hours.contains(candidate.hour)) {
        final nextHour = _nextInSet(_hours, candidate.hour);
        if (nextHour == null) {
          candidate = DateTime(
            candidate.year,
            candidate.month,
            candidate.day + 1,
          );
        } else {
          final jumped = DateTime(
            candidate.year,
            candidate.month,
            candidate.day,
            nextHour,
          );
          if (jumped.isAfter(candidate)) {
            candidate = jumped;
          } else {
            candidate = candidate.add(const Duration(minutes: 1));
          }
        }
        continue;
      }
      if (!_minutes.contains(candidate.minute)) {
        final nextMinute = _nextInSet(_minutes, candidate.minute);
        if (nextMinute == null) {
          final nextHourTime = DateTime(
            candidate.year,
            candidate.month,
            candidate.day,
            candidate.hour + 1,
          );
          candidate = nextHourTime.isAfter(candidate)
              ? nextHourTime
              : candidate.add(const Duration(minutes: 1));
        } else {
          final jumped = DateTime(
            candidate.year,
            candidate.month,
            candidate.day,
            candidate.hour,
            nextMinute,
          );
          candidate = jumped.isAfter(candidate)
              ? jumped
              : candidate.add(const Duration(minutes: 1));
        }
        continue;
      }
      if (candidate.isAfter(localAfter) && matches(candidate)) {
        return candidate;
      }
      candidate = candidate.add(const Duration(minutes: 1));
    }
    return null;
  }

  /// Returns up to [count] upcoming local [DateTime] fire times strictly after
  /// [after].
  List<DateTime> nextRunsAfter(DateTime after, {int count = 3}) {
    if (count <= 0) return const [];
    final runs = <DateTime>[];
    var cursor = after;
    for (var i = 0; i < count; i++) {
      final next = nextRunAfter(cursor);
      if (next == null) break;
      runs.add(next);
      cursor = next;
    }
    return runs;
  }

  static int? _nextInSet(Set<int> values, int current) {
    int? best;
    for (final v in values) {
      if (v > current && (best == null || v < best)) {
        best = v;
      }
    }
    return best;
  }
}

/// Parses relative duration strings (`30s`, `5m`, `2h`, `1d`, `1h30m`) and
/// absolute ISO-8601 timestamps for one-shot scheduled tasks.
abstract final class ScheduleTimeParser {
  /// Minimum allowed delay for one-shot schedules to prevent tight spam loops.
  static const minOnceDelay = Duration(seconds: 5);

  /// Maximum allowed delay (~10 years) to prevent overflow/unreasonable dates.
  static const maxOnceDelay = Duration(days: 3650);

  static final _segmentPattern = RegExp(
    r'(\d+)\s*([smhd])',
    caseSensitive: false,
  );

  /// Parses a relative delay string such as `30s`, `5m`, `2h`, `1d`, or
  /// compound forms like `1h30m` / `2m30s`.
  ///
  /// Throws an actionable [FormatException] when invalid or shorter than
  /// [minOnceDelay].
  static Duration parseRelativeDelay(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException(
        'Duration for --in cannot be empty. Use values like 30s, 5m, 2h, 1d, '
        'or 1h30m (minimum 5s).',
      );
    }
    final matches = _segmentPattern.allMatches(trimmed).toList();
    if (matches.isEmpty) {
      throw FormatException(
        'Invalid duration "$trimmed" for --in. Use positive units s, m, h, or '
        'd such as 30s, 5m, 2h, 1d, or 1h30m (minimum 5s).',
      );
    }
    var consumed = 0;
    var totalSeconds = 0;
    for (final match in matches) {
      final gap = trimmed.substring(consumed, match.start).trim();
      if (gap.isNotEmpty) {
        throw FormatException(
          'Invalid duration "$trimmed" for --in: unexpected "$gap". '
          'Use values like 30s, 5m, 2h, 1d, or 1h30m.',
        );
      }
      consumed = match.end;
      final amount = int.tryParse(match.group(1)!);
      final unit = match.group(2)!.toLowerCase();
      if (amount == null || amount <= 0) {
        throw FormatException(
          'Invalid duration "$trimmed" for --in: amounts must be positive '
          'integers.',
        );
      }
      final multiplier = switch (unit) {
        's' => 1,
        'm' => 60,
        'h' => 3600,
        'd' => 86400,
        _ => 0,
      };
      if (multiplier <= 0 ||
          amount > (maxOnceDelay.inSeconds - totalSeconds) ~/ multiplier) {
        throw FormatException(
          'Duration "$trimmed" exceeds the maximum allowed delay of 3650d.',
        );
      }
      totalSeconds += amount * multiplier;
    }
    if (trimmed.substring(consumed).trim().isNotEmpty) {
      throw FormatException(
        'Invalid duration "$trimmed" for --in. Use positive units s, m, h, or '
        'd such as 30s, 5m, 2h, 1d, or 1h30m.',
      );
    }
    final duration = Duration(seconds: totalSeconds);
    if (duration < minOnceDelay) {
      throw FormatException(
        'Duration "$trimmed" is too short: minimum one-shot delay is '
        '${minOnceDelay.inSeconds}s. Use e.g. --in 30s or --in 5m.',
      );
    }
    return duration;
  }

  /// Parses an ISO-8601 timestamp for `--at` (converted to local time) and
  /// validates that it is at least [minOnceDelay] after [now].
  static DateTime parseAbsoluteTime(String raw, {required DateTime now}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException(
        'Timestamp for --at cannot be empty. Use an ISO-8601 timestamp like '
        '"2026-12-31T09:00:00+08:00" or "2026-12-31T01:00:00Z".',
      );
    }
    final parsed = DateTime.tryParse(trimmed);
    if (parsed == null) {
      throw FormatException(
        'Invalid ISO-8601 timestamp "$trimmed" for --at. Example: '
        '"2026-12-31T09:00:00+08:00" or "2026-12-31T01:00:00Z".',
      );
    }
    final localTarget = parsed.isUtc ? parsed.toLocal() : parsed;
    final localNow = now.isUtc ? now.toLocal() : now;
    final delta = localTarget.difference(localNow);
    if (delta < minOnceDelay) {
      throw FormatException(
        'Timestamp "$trimmed" must be at least ${minOnceDelay.inSeconds}s in '
        'the future (current local time is ${localNow.toIso8601String()}).',
      );
    }
    if (delta > maxOnceDelay) {
      throw FormatException(
        'Timestamp "$trimmed" is more than ${maxOnceDelay.inDays} days in the '
        'future.',
      );
    }
    return localTarget;
  }
}
