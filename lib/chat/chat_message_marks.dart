import 'dart:async';

import 'package:flutter/foundation.dart';

import '../settings/user_settings.dart';
import 'chat_models.dart';

/// Messages the user marked for review, per conversation: settings.json's
/// `chat.messageMarks`, `{ sessionId: [messageKey, ...] }`.
abstract final class ChatMessageMarks {
  static const settingKey = 'chat.messageMarks';

  /// The marks now, by session id.
  static final ValueNotifier<Map<String, Set<String>>> current = ValueNotifier(
    const {},
  );

  /// Sets [current] from [read] now and whenever [changes] notifies.
  static void follow(Listenable changes, Object? Function() read) {
    void update() => current.value = parse(read());
    update();
    changes.addListener(update);
  }

  static Map<String, Set<String>> parse(Object? value) {
    final marks = <String, Set<String>>{};
    if (value is Map) {
      value.forEach((session, keys) {
        if (keys is List) {
          marks['$session'] = {for (final key in keys) '$key'};
        }
      });
    }
    return marks;
  }

  static Object? setting(Map<String, Set<String>> marks) => {
    for (final entry in marks.entries)
      if (entry.value.isNotEmpty) entry.key: entry.value.toList(),
  };

  /// A stable key for [message] within its conversation: when it was sent,
  /// and a hash of its text.
  static String keyOf(UserMessageItem message) {
    var hash = 0xcbf29ce484222325;
    for (final unit in message.text.codeUnits) {
      hash ^= unit;
      hash *= 0x100000001b3;
    }
    final at = message.sentAt?.microsecondsSinceEpoch ?? 0;
    return '$at:${hash.toUnsigned(64).toRadixString(16)}';
  }

  static bool isMarked(String? sessionId, UserMessageItem message) {
    if (sessionId == null) return false;
    return current.value[sessionId]?.contains(keyOf(message)) ?? false;
  }

  /// Marks [message], or unmarks it if it was marked.
  static void toggle(String sessionId, UserMessageItem message) {
    final key = keyOf(message);
    final next = {
      for (final entry in current.value.entries) entry.key: {...entry.value},
    };
    final keys = next.putIfAbsent(sessionId, () => <String>{});
    if (!keys.remove(key)) keys.add(key);
    if (keys.isEmpty) next.remove(sessionId);
    current.value = next;
    unawaited(
      SettingsFiles.instance.settings
          .update(settingKey, setting(next))
          .catchError((Object error) {
            debugPrint('$settingKey not kept: $error');
          }),
    );
  }
}
