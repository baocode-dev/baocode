import 'dart:async';

import 'package:flutter/foundation.dart';

import '../settings/user_settings.dart';
import 'chat_models.dart';

/// Messages the user marked for review, per conversation: settings.json's
/// `chat.messageMarks`, `{ sessionId: [messageKey, ...] }`.
abstract final class ChatMessageMarks {
  static const settingKey = 'chat.messageMarks';

  /// Bounds kept marks so `settings.json` cannot grow without limit.
  static const maxSessions = 200;
  static const maxMarksPerSession = 200;

  static const _fnvOffset = 0xcbf29ce484222325;
  static const _fnvPrime = 0x100000001b3;

  static final Expando<int> _imageHashes = Expando('chat mark image hashes');

  /// The marks now, by session id.
  static final ValueNotifier<Map<String, Set<String>>> current = ValueNotifier(
    const {},
  );

  /// Sets [current] from [read] now and whenever [changes] notifies,
  /// skipping updates whose parsed marks match [current] structurally so
  /// unrelated `settings.json` edits do not rebuild minimaps.
  static void follow(Listenable changes, Object? Function() read) {
    void update() {
      final next = parse(read());
      if (!_mapsEqual(current.value, next)) current.value = next;
    }

    update();
    changes.addListener(update);
  }

  static bool _mapsEqual(
    Map<String, Set<String>> a,
    Map<String, Set<String>> b,
  ) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      final other = b[entry.key];
      if (other == null || other.length != entry.value.length) return false;
      if (!other.containsAll(entry.value)) return false;
    }
    return true;
  }

  static Map<String, Set<String>> parse(Object? value) {
    final marks = <String, Set<String>>{};
    if (value is Map) {
      value.forEach((session, keys) {
        if (session is! String || session.isEmpty || keys is! List) return;
        final parsed = <String>{
          for (final key in keys)
            if (key is String && key.isNotEmpty) key,
        };
        if (parsed.isEmpty) return;
        marks[session] = parsed.length > maxMarksPerSession
            ? parsed.skip(parsed.length - maxMarksPerSession).toSet()
            : parsed;
      });
    }
    if (marks.length > maxSessions) {
      final keep = marks.entries.skip(marks.length - maxSessions);
      return {for (final entry in keep) entry.key: entry.value};
    }
    return marks;
  }

  static Object? setting(Map<String, Set<String>> marks) {
    final out = <String, List<String>>{
      for (final entry in marks.entries)
        if (entry.value.isNotEmpty) entry.key: entry.value.toList(),
    };
    return out.isEmpty ? null : out;
  }

  static int _mixInt(int hash, int value) {
    var h = hash ^ value;
    h *= _fnvPrime;
    return h;
  }

  static int _mixString(int hash, String value) {
    var h = _mixInt(hash, value.length);
    for (final unit in value.codeUnits) {
      h = _mixInt(h, unit);
    }
    return _mixInt(h, 0xff);
  }

  static int _hashImageBytes(Uint8List bytes) {
    var h = _mixInt(_fnvOffset, bytes.length);
    for (var i = 0; i < bytes.length; i++) {
      h = _mixInt(h, bytes[i]);
    }
    return h;
  }

  static int _imageHash(ImageAttachment image) {
    if (_imageHashes[image] case final cached?) return cached;
    var h = _mixString(_fnvOffset, image.mediaType);
    h = _mixInt(h, _hashImageBytes(image.bytes));
    _imageHashes[image] = h;
    return h;
  }

  /// A collision-resistant content fingerprint for [message], covering only
  /// fields that stay stable across live send, CLI echo, and session replay:
  /// trimmed text, sender session, and image media types and bytes.
  static int fingerprintOf(UserMessageItem message) {
    var hash = _mixString(_fnvOffset, message.text.trim());
    hash = _mixString(hash, message.fromSession ?? '');
    hash = _mixInt(hash, message.images.length);
    for (final image in message.images) {
      hash = _mixInt(hash, _imageHash(image));
    }
    return hash;
  }

  static String? _stableId(String? itemId) {
    final trimmed = itemId?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  }

  /// A stable key for [message] within its conversation.
  ///
  /// Prefers a stable transcript/CLI [itemId] (`id:<itemId>`) so marks survive
  /// `HistoryPrepended` pagination, tail-only restarts, CLI echo replacement,
  /// and repeated identical messages. Falls back to the volatile-free content
  /// fingerprint plus [occurrence] when no stable [itemId] is available (for
  /// synthetic or legacy history items).
  static String keyOf(
    UserMessageItem message, {
    String? itemId,
    int occurrence = 0,
  }) {
    if (_stableId(itemId) case final id?) return 'id:$id';
    final hex = fingerprintOf(message).toUnsigned(64).toRadixString(16);
    return occurrence == 0 ? hex : '$hex#$occurrence';
  }

  /// How many earlier [UserMessageItem]s before [index] share [message]'s
  /// stable content fingerprint (used only when no stable `itemId` exists).
  static int occurrenceAt(
    int index,
    UserMessageItem message,
    ChatItem Function(int i) itemAt,
  ) {
    final trimmed = message.text.trim();
    final fp = fingerprintOf(message);
    var seen = 0;
    for (var i = 0; i < index; i++) {
      final item = itemAt(i);
      if (item is UserMessageItem &&
          item.images.length == message.images.length &&
          item.fromSession == message.fromSession &&
          item.text.trim() == trimmed &&
          fingerprintOf(item) == fp) {
        seen++;
      }
    }
    return seen;
  }

  /// The mark keys for every [UserMessageItem] at or after [startIndex] up to
  /// [length], preferring [itemIdAt] when non-empty and falling back to the
  /// same occurrence numbering as [occurrenceAt].
  static Set<String> keysFrom(
    int startIndex,
    int length,
    ChatItem Function(int i) itemAt, {
    String? Function(int i)? itemIdAt,
  }) {
    if (startIndex < 0 || startIndex >= length) return const {};
    final seen = <int, int>{};
    final dropped = <String>{};
    for (var i = 0; i < length; i++) {
      final item = itemAt(i);
      if (item is! UserMessageItem) continue;
      final fp = fingerprintOf(item);
      final occurrence = seen[fp] ?? 0;
      seen[fp] = occurrence + 1;
      if (i >= startIndex) {
        dropped.add(
          keyOf(item, itemId: itemIdAt?.call(i), occurrence: occurrence),
        );
      }
    }
    return dropped;
  }

  static bool isMarked(
    String? sessionId,
    UserMessageItem message, {
    String? itemId,
    int occurrence = 0,
  }) {
    if (sessionId == null) return false;
    return current.value[sessionId]?.contains(
          keyOf(message, itemId: itemId, occurrence: occurrence),
        ) ??
        false;
  }

  static Map<String, Set<String>> _copyCurrent() => {
    for (final entry in current.value.entries) entry.key: {...entry.value},
  };

  static void _commit(Map<String, Set<String>> next) {
    current.value = next;
    unawaited(
      SettingsFiles.instance.settings
          .update(settingKey, setting(next))
          .catchError((Object error) {
            debugPrint('$settingKey not kept: $error');
          }),
    );
  }

  /// Marks [message], or unmarks it if it was marked.
  static void toggle(
    String sessionId,
    UserMessageItem message, {
    String? itemId,
    int occurrence = 0,
  }) {
    final key = keyOf(message, itemId: itemId, occurrence: occurrence);
    final next = _copyCurrent();
    final keys = next.remove(sessionId) ?? <String>{};
    if (!keys.remove(key)) {
      if (keys.length >= maxMarksPerSession) {
        keys.remove(keys.first);
      }
      keys.add(key);
    }
    if (keys.isNotEmpty) {
      while (next.length >= maxSessions) {
        next.remove(next.keys.first);
      }
      next[sessionId] = keys;
    }
    _commit(next);
  }

  /// Drops all marks for [sessionId] (e.g. when the session is deleted).
  static void removeSession(String sessionId) {
    if (!current.value.containsKey(sessionId)) return;
    final next = _copyCurrent()..remove(sessionId);
    _commit(next);
  }

  /// Drops [keys] from [sessionId] (e.g. after rewinding past those turns).
  static void removeKeys(String sessionId, Iterable<String> keys) {
    final existing = current.value[sessionId];
    if (existing == null || existing.isEmpty) return;
    final remove = keys is Set<String> ? keys : keys.toSet();
    if (remove.isEmpty) return;
    final kept = {
      for (final key in existing)
        if (!remove.contains(key)) key,
    };
    if (kept.length == existing.length) return;
    final next = _copyCurrent();
    if (kept.isEmpty) {
      next.remove(sessionId);
    } else {
      next[sessionId] = kept;
    }
    _commit(next);
  }
}
