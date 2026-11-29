import 'package:flutter/foundation.dart';

import '../l10n/l10n.dart';

/// settings.json's `chat.showMessageTimes`: whether messages in a conversation
/// show when they were sent or finished (and date dividers across days), as
/// Settings → Appearance turns it on or off. Unset: on.
abstract final class MessageTimes {
  static const settingKey = 'chat.showMessageTimes';

  /// Whether conversations show message timestamps now; main() keeps it to
  /// settings.json ([follow]).
  static final ValueNotifier<bool> shown = ValueNotifier(true);

  /// [value] as settings.json has it.
  static bool parse(Object? value) => value != false;

  /// [on] as settings.json keeps it; null (not written) for on.
  static Object? setting(bool on) => on ? null : false;

  /// Sets [shown] from [read] now and whenever [changes] notifies.
  static void follow(Listenable changes, Object? Function() read) {
    void update() => shown.value = parse(read());
    update();
    changes.addListener(update);
  }

  /// Whether [a] and [b] fall on the same local calendar day.
  static bool isSameLocalDay(DateTime a, DateTime b) {
    final la = a.toLocal();
    final lb = b.toLocal();
    return la.year == lb.year && la.month == lb.month && la.day == lb.day;
  }

  /// Compact local timestamp scaled by distance from [now]:
  /// - Today: `10:24`
  /// - Earlier this year: `10-28 10:24`
  /// - Another year: `2025-12-31 10:24`
  static String formatShort(DateTime time, {DateTime? now}) {
    final local = time.toLocal();
    final ref = (now ?? DateTime.now()).toLocal();
    final hhmm = '${_two(local.hour)}:${_two(local.minute)}';
    if (local.year == ref.year &&
        local.month == ref.month &&
        local.day == ref.day) {
      return hhmm;
    }
    final mmdd = '${_two(local.month)}-${_two(local.day)}';
    if (local.year == ref.year) {
      return '$mmdd $hhmm';
    }
    return '${_four(local.year)}-$mmdd $hhmm';
  }

  /// Full local timestamp with seconds: `2026-11-29 10:24:35`.
  static String formatFull(DateTime time) {
    final local = time.toLocal();
    return '${_four(local.year)}-${_two(local.month)}-${_two(local.day)} '
        '${_two(local.hour)}:${_two(local.minute)}:${_two(local.second)}';
  }

  /// Full local calendar date: `2026-11-29`.
  static String formatFullDate(DateTime time) {
    final local = time.toLocal();
    return '${_four(local.year)}-${_two(local.month)}-${_two(local.day)}';
  }

  /// Localized label for a date divider between days.
  static String formatDateDivider(
    DateTime time, {
    DateTime? now,
    AppLocalizations? l10n,
  }) {
    final strings = l10n ?? englishLocalizations;
    final local = time.toLocal();
    final ref = (now ?? DateTime.now()).toLocal();
    final today = DateTime(ref.year, ref.month, ref.day);
    final day = DateTime(local.year, local.month, local.day);
    final diffDays = today.difference(day).inDays;
    if (diffDays == 0) return strings.sidebarToday;
    if (diffDays == 1) return strings.sidebarYesterday;
    if (local.year == ref.year) {
      return strings.sidebarMonthDay('${local.month}', local.day);
    }
    return strings.chatDateYearMonthDay(
      local.year,
      '${local.month}',
      local.day,
    );
  }

  static String _two(int n) => n.toString().padLeft(2, '0');
  static String _four(int n) => n.toString().padLeft(4, '0');
}
