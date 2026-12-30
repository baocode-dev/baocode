import 'package:path/path.dart' as p;

import '../l10n/l10n.dart';
import 'cron_expression.dart';
import 'scheduled_task.dart';

/// Quick-pick cron preset surfaced in the schedule editor.
typedef CronPreset = ({
  String expression,
  String Function(AppLocalizations l10n) label,
});

/// Quick-pick one-time target preset surfaced in the schedule editor.
typedef OncePreset = ({
  String Function(AppLocalizations l10n) label,
  DateTime Function(DateTime now) resolve,
});

/// Curated, high-frequency cron presets for quick creation.
final List<CronPreset> scheduleCronPresets = [
  (expression: '*/15 * * * *', label: (l10n) => l10n.schedulesPresetEvery15m),
  (expression: '0 * * * *', label: (l10n) => l10n.schedulesPresetHourly),
  (expression: '0 9 * * *', label: (l10n) => l10n.schedulesPresetDaily9),
  (expression: '0 9 * * 1-5', label: (l10n) => l10n.schedulesPresetWeekdays9),
  (expression: '0 9 * * 1', label: (l10n) => l10n.schedulesPresetMonday9),
];

/// Curated relative/near-future presets for one-time schedules.
final List<OncePreset> scheduleOncePresets = [
  (
    label: (l10n) => l10n.schedulesOnceIn5m,
    resolve: (now) => _ceilToMinute(now.add(const Duration(minutes: 5))),
  ),
  (
    label: (l10n) => l10n.schedulesOnceIn15m,
    resolve: (now) => _ceilToMinute(now.add(const Duration(minutes: 15))),
  ),
  (
    label: (l10n) => l10n.schedulesOnceIn30m,
    resolve: (now) => _ceilToMinute(now.add(const Duration(minutes: 30))),
  ),
  (
    label: (l10n) => l10n.schedulesOnceIn1h,
    resolve: (now) => _ceilToMinute(now.add(const Duration(hours: 1))),
  ),
  (
    label: (l10n) => l10n.schedulesOnceTomorrow9,
    resolve: (now) => DateTime(now.year, now.month, now.day + 1, 9, 0),
  ),
];

DateTime _ceilToMinute(DateTime dt) {
  final local = dt.isUtc ? dt.toLocal() : dt;
  final base = DateTime(
    local.year,
    local.month,
    local.day,
    local.hour,
    local.minute,
  );
  return local.second > 0 || local.millisecond > 0
      ? base.add(const Duration(minutes: 1))
      : base;
}

/// Human-readable cadence summary for [task] (e.g. "Daily 09:00",
/// "Every 15 min", or "Once · Today 14:30").
String describeSchedule(
  ScheduledTask task,
  AppLocalizations l10n, {
  DateTime? now,
}) {
  switch (task.kind) {
    case ScheduleKind.cron:
      return describeCron(task.cron!, l10n);
    case ScheduleKind.once:
      final when = formatScheduleTime(
        task.runAt!,
        l10n,
        now: now,
        includeRelative: false,
      );
      return l10n.schedulesHumanOnce(when);
  }
}

/// Translates common 5-field cron expressions into concise localized text,
/// falling back to the normalized expression itself for complex patterns so it
/// never misleads.
String describeCron(String rawExpression, AppLocalizations l10n) {
  final CronExpression parsed;
  try {
    parsed = CronExpression.parse(rawExpression);
  } on FormatException {
    return rawExpression.trim();
  }
  final fields = parsed.source.split(' ');
  if (fields.length != 5) return parsed.source;
  final minField = fields[0];
  final hourField = fields[1];
  final domField = fields[2];
  final monthField = fields[3];
  final dowField = fields[4];

  if (monthField != '*') return parsed.source;

  // Every minute / every N minutes.
  if (hourField == '*' && domField == '*' && dowField == '*') {
    if (minField == '*' || minField == '*/1') {
      return l10n.schedulesHumanEveryMinute;
    }
    final step = _parseStarStep(minField);
    if (step != null && step > 1) {
      return l10n.schedulesHumanEveryNMinutes(step);
    }
    final singleMinute = _parseSimpleInt(minField, 0, 59);
    if (singleMinute != null) {
      return singleMinute == 0
          ? l10n.schedulesHumanHourly
          : l10n.schedulesHumanHourlyAt(_two(singleMinute));
    }
    return parsed.source;
  }

  // Every N hours on the hour.
  if (minField == '0' && domField == '*' && dowField == '*') {
    final step = _parseStarStep(hourField);
    if (step != null) {
      return step == 1
          ? l10n.schedulesHumanHourly
          : l10n.schedulesHumanEveryNHours(step);
    }
  }

  // Fixed HH:MM schedules.
  final minute = _parseSimpleInt(minField, 0, 59);
  final hour = _parseSimpleInt(hourField, 0, 23);
  if (minute == null || hour == null) return parsed.source;
  final hm = '${_two(hour)}:${_two(minute)}';

  if (domField == '*' && dowField == '*') {
    return l10n.schedulesHumanDaily(hm);
  }

  if (domField == '*' && dowField != '*') {
    final upperDow = dowField.toUpperCase();
    if (upperDow == '1-5' || upperDow == 'MON-FRI') {
      return l10n.schedulesHumanWeekdays(hm);
    }
    if (upperDow == '0,6' ||
        upperDow == '6,0' ||
        upperDow == '6,7' ||
        upperDow == '7,6' ||
        upperDow == 'SAT,SUN' ||
        upperDow == 'SUN,SAT') {
      return l10n.schedulesHumanWeekends(hm);
    }
    final singleDow = _parseSingleWeekday(upperDow);
    if (singleDow != null) {
      return l10n.schedulesHumanWeekly(_weekdayLabel(singleDow, l10n), hm);
    }
    return parsed.source;
  }

  if (domField != '*' && dowField == '*') {
    final singleDom = _parseSimpleInt(domField, 1, 31);
    if (singleDom != null) {
      return l10n.schedulesHumanMonthly(singleDom, hm);
    }
  }

  return parsed.source;
}

/// Formats a schedule timestamp (next run, last run, or preview occurrence)
/// concisely in local time.
String formatScheduleTime(
  DateTime target,
  AppLocalizations l10n, {
  DateTime? now,
  bool includeRelative = true,
}) {
  final localNow = (now ?? DateTime.now()).toLocal();
  final localTarget = target.isUtc ? target.toLocal() : target;
  final hm = '${_two(localTarget.hour)}:${_two(localTarget.minute)}';

  if (includeRelative) {
    final diff = localTarget.difference(localNow);
    if (diff >= Duration.zero && diff < const Duration(hours: 1)) {
      final mins = diff.inMinutes;
      final rel = mins < 1
          ? l10n.schedulesTimeInLessThanMinute
          : l10n.schedulesTimeInMinutes(mins);
      return '$hm ($rel)';
    }
    if (diff < Duration.zero && diff > const Duration(hours: -1)) {
      final mins = diff.abs().inMinutes;
      return mins < 1
          ? l10n.schedulesTimeJustNow
          : l10n.schedulesTimeMinutesAgo(mins);
    }
  }

  // Compute calendar-day delta in UTC so 23h/25h DST transitions never shift
  // "Tomorrow" to "Today" or skip a day.
  final today = DateTime.utc(localNow.year, localNow.month, localNow.day);
  final targetDay = DateTime.utc(
    localTarget.year,
    localTarget.month,
    localTarget.day,
  );
  final dayDelta = targetDay.difference(today).inDays;

  if (dayDelta == 0) return l10n.schedulesTimeToday(hm);
  if (dayDelta == 1) return l10n.schedulesTimeTomorrow(hm);
  if (localTarget.year == localNow.year) {
    return '${_two(localTarget.month)}-${_two(localTarget.day)} $hm';
  }
  return '${localTarget.year}-${_two(localTarget.month)}-${_two(localTarget.day)} $hm';
}

/// Formats a local [DateTime] into editable `YYYY-MM-DD HH:mm` (or
/// `YYYY-MM-DD HH:mm:ss` when seconds are non-zero so sub-minute precision is
/// never silently truncated).
String formatDateTimeInput(DateTime dt) {
  final local = dt.isUtc ? dt.toLocal() : dt;
  final base =
      '${local.year.toString().padLeft(4, '0')}-'
      '${_two(local.month)}-${_two(local.day)} '
      '${_two(local.hour)}:${_two(local.minute)}';
  return local.second == 0 ? base : '$base:${_two(local.second)}';
}

/// Parses user-entered `YYYY-MM-DD HH:mm` (or ISO-8601) into local [DateTime].
DateTime? parseDateTimeInput(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final simple = RegExp(
    r'^(\d{4})-(\d{1,2})-(\d{1,2})[ T](\d{1,2}):(\d{2})(?::(\d{2}))?$',
  ).firstMatch(trimmed);
  if (simple != null) {
    final year = int.parse(simple.group(1)!);
    final month = int.parse(simple.group(2)!);
    final day = int.parse(simple.group(3)!);
    final hour = int.parse(simple.group(4)!);
    final minute = int.parse(simple.group(5)!);
    final second = simple.group(6) != null ? int.parse(simple.group(6)!) : 0;
    if (month < 1 ||
        month > 12 ||
        day < 1 ||
        day > 31 ||
        hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59 ||
        second < 0 ||
        second > 59) {
      return null;
    }
    final dt = DateTime(year, month, day, hour, minute, second);
    // Guard against calendar rollover such as 2026-02-30 -> 2026-03-02.
    if (dt.year != year || dt.month != month || dt.day != day) return null;
    return dt;
  }
  return DateTime.tryParse(trimmed)?.toLocal();
}

/// Compact display label for a local directory path.
String compactDirectoryLabel(String cwd) {
  final trimmed = cwd.trim();
  if (trimmed.isEmpty) return '';
  final base = p.basename(trimmed);
  return base.isEmpty ? trimmed : base;
}

/// Whether [task] can currently be resumed directly without editing its time.
bool canResumeSchedule(ScheduledTask task, {DateTime? now}) {
  if (task.enabled) return true;
  if (task.isExhausted) return false;
  if (task.kind == ScheduleKind.once) {
    final target = task.runAt;
    if (target == null) return false;
    final current = (now ?? DateTime.now()).toLocal();
    return target.isAfter(current);
  }
  return true;
}

int? _parseStarStep(String field) {
  if (!field.startsWith('*/')) return null;
  final step = int.tryParse(field.substring(2));
  return step != null && step > 0 ? step : null;
}

int? _parseSimpleInt(String field, int min, int max) {
  if (!RegExp(r'^\d+$').hasMatch(field)) return null;
  final value = int.tryParse(field);
  if (value == null || value < min || value > max) return null;
  return value;
}

int? _parseSingleWeekday(String upper) {
  const names = <String, int>{
    'SUN': 0,
    'MON': 1,
    'TUE': 2,
    'WED': 3,
    'THU': 4,
    'FRI': 5,
    'SAT': 6,
  };
  if (names[upper] case final mapped?) return mapped;
  final numeric = _parseSimpleInt(upper, 0, 7);
  if (numeric == null) return null;
  return numeric == 7 ? 0 : numeric;
}

String _weekdayLabel(int dow, AppLocalizations l10n) => switch (dow) {
  0 => l10n.schedulesWeekdaySun,
  1 => l10n.schedulesWeekdayMon,
  2 => l10n.schedulesWeekdayTue,
  3 => l10n.schedulesWeekdayWed,
  4 => l10n.schedulesWeekdayThu,
  5 => l10n.schedulesWeekdayFri,
  6 => l10n.schedulesWeekdaySat,
  _ => '$dow',
};

String _two(int n) => n.toString().padLeft(2, '0');
