import 'dart:io';

import 'package:baocode/chat/chat_message_marks.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;
  late DataDirectory previousDir;
  late SettingsFiles previousFiles;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('chat_message_marks_test');
    previousDir = DataDirectory.current;
    previousFiles = SettingsFiles.instance;
    DataDirectory.current = DataDirectory(temp.path);
    SettingsFiles.instance = SettingsFiles(DataDirectory.current);
    ChatMessageMarks.current.value = const {};
  });

  tearDown(() {
    DataDirectory.current = previousDir;
    SettingsFiles.instance = previousFiles;
    ChatMessageMarks.current.value = const {};
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('a message is marked and unmarked within its own session', () {
    final message = UserMessageItem(
      text: 'why does the column overflow?',
      sentAt: DateTime.utc(2026, 12, 24),
    );
    ChatMessageMarks.current.value = {
      's1': {ChatMessageMarks.keyOf(message)},
    };
    expect(ChatMessageMarks.isMarked('s1', message), isTrue);
    expect(ChatMessageMarks.isMarked('s2', message), isFalse);

    ChatMessageMarks.toggle('s1', message);
    expect(ChatMessageMarks.isMarked('s1', message), isFalse);

    ChatMessageMarks.toggle('s1', message);
    expect(ChatMessageMarks.isMarked('s1', message), isTrue);
  });

  test('marks round-trip through settings.json as written', () {
    final message = UserMessageItem(
      text: 'the marked message',
      sentAt: DateTime.utc(2026, 12, 24),
    );
    ChatMessageMarks.toggle('s1', message);
    final kept = ChatMessageMarks.setting(ChatMessageMarks.current.value);
    expect(ChatMessageMarks.parse(kept), ChatMessageMarks.current.value);
  });

  test('empty marks serialize to null so settings.json drops the key', () {
    expect(ChatMessageMarks.setting(const {}), isNull);
    expect(ChatMessageMarks.setting({'s1': <String>{}}), isNull);
  });

  test('follow skips structurally identical updates', () {
    final changes = ChangeNotifier();
    addTearDown(changes.dispose);
    Object? raw = {
      's1': ['k1', 'k2'],
    };
    ChatMessageMarks.follow(changes, () => raw);
    var notifications = 0;
    void onChange() => notifications++;
    ChatMessageMarks.current.addListener(onChange);
    addTearDown(() => ChatMessageMarks.current.removeListener(onChange));

    // Fresh map/list instances with the exact same keys in a different order.
    raw = {
      's1': ['k2', 'k1'],
    };
    changes.notifyListeners();
    expect(notifications, 0);

    // An actual mark change notifies.
    raw = {
      's1': ['k1', 'k2', 'k3'],
    };
    changes.notifyListeners();
    expect(notifications, 1);

    // Removing a session notifies.
    raw = null;
    changes.notifyListeners();
    expect(notifications, 2);
    expect(ChatMessageMarks.current.value, isEmpty);
  });

  test('a message key changes with its text, time, images, or sender', () {
    final at = DateTime.utc(2026, 12, 24);
    final a = UserMessageItem(text: 'one', sentAt: at);
    final b = UserMessageItem(text: 'two', sentAt: at);
    final c = UserMessageItem(
      text: 'one',
      sentAt: at.add(const Duration(seconds: 1)),
    );
    final fromAgent = UserMessageItem(
      text: 'one',
      sentAt: at,
      fromAgent: 'worker',
    );
    final fromSession = UserMessageItem(
      text: 'one',
      sentAt: at,
      fromSession: 'other',
    );
    expect(ChatMessageMarks.keyOf(a), isNot(ChatMessageMarks.keyOf(b)));
    expect(ChatMessageMarks.keyOf(a), isNot(ChatMessageMarks.keyOf(c)));
    expect(ChatMessageMarks.keyOf(a), isNot(ChatMessageMarks.keyOf(fromAgent)));
    expect(
      ChatMessageMarks.keyOf(a),
      isNot(ChatMessageMarks.keyOf(fromSession)),
    );
    expect(
      ChatMessageMarks.keyOf(a),
      ChatMessageMarks.keyOf(UserMessageItem(text: 'one', sentAt: at)),
    );
  });

  test('image-only messages without timestamps get distinct keys', () {
    final first = UserMessageItem(
      text: '',
      images: [
        ImageAttachment(
          bytes: Uint8List.fromList([1, 2, 3, 4]),
          mediaType: 'image/png',
        ),
      ],
    );
    final second = UserMessageItem(
      text: '',
      images: [
        ImageAttachment(
          bytes: Uint8List.fromList([1, 2, 3, 5]),
          mediaType: 'image/png',
        ),
      ],
    );
    final named = UserMessageItem(
      text: '',
      images: [
        ImageAttachment(
          bytes: Uint8List.fromList([1, 2, 3, 4]),
          mediaType: 'image/png',
          name: 'shot.png',
        ),
      ],
    );
    expect(
      ChatMessageMarks.keyOf(first),
      isNot(ChatMessageMarks.keyOf(second)),
    );
    expect(ChatMessageMarks.keyOf(first), isNot(ChatMessageMarks.keyOf(named)));
  });

  test('large image attachments distinguish middle-byte differences', () {
    final bytesA = Uint8List(100000);
    final bytesB = Uint8List(100000);
    bytesB[50000] = 7;
    final a = UserMessageItem(
      text: '',
      images: [ImageAttachment(bytes: bytesA, mediaType: 'image/png')],
    );
    final b = UserMessageItem(
      text: '',
      images: [ImageAttachment(bytes: bytesB, mediaType: 'image/png')],
    );
    expect(ChatMessageMarks.keyOf(a), isNot(ChatMessageMarks.keyOf(b)));
  });

  test('repeated identical messages without timestamps use occurrence', () {
    final items = <ChatItem>[
      const UserMessageItem(text: 'continue'),
      const AssistantTextItem('first reply'),
      const UserMessageItem(text: 'continue'),
      const AssistantTextItem('second reply'),
      const UserMessageItem(text: 'continue'),
    ];
    final occ0 = ChatMessageMarks.occurrenceAt(
      0,
      items[0] as UserMessageItem,
      (i) => items[i],
    );
    final occ1 = ChatMessageMarks.occurrenceAt(
      2,
      items[2] as UserMessageItem,
      (i) => items[i],
    );
    final occ2 = ChatMessageMarks.occurrenceAt(
      4,
      items[4] as UserMessageItem,
      (i) => items[i],
    );
    expect([occ0, occ1, occ2], [0, 1, 2]);

    ChatMessageMarks.toggle(
      's1',
      items[2] as UserMessageItem,
      occurrence: occ1,
    );
    expect(
      ChatMessageMarks.isMarked(
        's1',
        items[0] as UserMessageItem,
        occurrence: occ0,
      ),
      isFalse,
    );
    expect(
      ChatMessageMarks.isMarked(
        's1',
        items[2] as UserMessageItem,
        occurrence: occ1,
      ),
      isTrue,
    );
    expect(
      ChatMessageMarks.isMarked(
        's1',
        items[4] as UserMessageItem,
        occurrence: occ2,
      ),
      isFalse,
    );
  });

  test('removeKeys cleans rewound turns and preserves earlier marks', () {
    final items = <ChatItem>[
      const UserMessageItem(text: 'continue'),
      const AssistantTextItem('reply 1'),
      const UserMessageItem(text: 'middle'),
      const AssistantTextItem('reply 2'),
      const UserMessageItem(text: 'continue'),
    ];
    ChatMessageMarks.toggle('s1', items[0] as UserMessageItem, occurrence: 0);
    ChatMessageMarks.toggle('s1', items[2] as UserMessageItem, occurrence: 0);
    ChatMessageMarks.toggle('s1', items[4] as UserMessageItem, occurrence: 1);

    final dropped = ChatMessageMarks.keysFrom(2, items.length, (i) => items[i]);
    ChatMessageMarks.removeKeys('s1', dropped);

    expect(
      ChatMessageMarks.isMarked('s1', items[0] as UserMessageItem),
      isTrue,
    );
    expect(
      ChatMessageMarks.isMarked('s1', items[2] as UserMessageItem),
      isFalse,
    );
    expect(
      ChatMessageMarks.isMarked(
        's1',
        items[4] as UserMessageItem,
        occurrence: 1,
      ),
      isFalse,
    );
  });

  test('removeSession drops marks and skips notifying when absent', () {
    var notifications = 0;
    void onChange() => notifications++;
    ChatMessageMarks.current.addListener(onChange);
    addTearDown(() => ChatMessageMarks.current.removeListener(onChange));

    ChatMessageMarks.removeSession('missing');
    expect(notifications, 0);

    final msg = UserMessageItem(text: 'hello', sentAt: DateTime.utc(2026));
    ChatMessageMarks.toggle('s1', msg);
    notifications = 0;

    ChatMessageMarks.removeSession('s1');
    expect(notifications, 1);
    expect(ChatMessageMarks.current.value, isEmpty);
  });

  test('parse drops invalid entries and caps sessions and marks', () {
    final parsed = ChatMessageMarks.parse({
      '': ['k1'],
      'empty': <Object?>[],
      'notList': 'k1',
      'mixed': ['k1', '', 42, null, 'k2'],
      for (var i = 0; i < ChatMessageMarks.maxSessions + 10; i++)
        's$i': [
          for (var j = 0; j < ChatMessageMarks.maxMarksPerSession + 5; j++)
            'm$j',
        ],
    });
    expect(parsed.length, ChatMessageMarks.maxSessions);
    expect(parsed.containsKey(''), isFalse);
    expect(parsed.containsKey('empty'), isFalse);
    expect(parsed.containsKey('notList'), isFalse);
    final last = parsed['s${ChatMessageMarks.maxSessions + 9}']!;
    expect(last.length, ChatMessageMarks.maxMarksPerSession);
    expect(last.contains('m0'), isFalse);
    expect(
      last.contains('m${ChatMessageMarks.maxMarksPerSession + 4}'),
      isTrue,
    );
  });

  test('toggle enforces per-session and total session limits', () {
    for (var i = 0; i < ChatMessageMarks.maxMarksPerSession + 3; i++) {
      ChatMessageMarks.toggle('s1', UserMessageItem(text: 'msg $i'));
    }
    expect(
      ChatMessageMarks.current.value['s1']!.length,
      ChatMessageMarks.maxMarksPerSession,
    );
    expect(
      ChatMessageMarks.isMarked('s1', const UserMessageItem(text: 'msg 0')),
      isFalse,
    );
    expect(
      ChatMessageMarks.isMarked(
        's1',
        const UserMessageItem(
          text: 'msg ${ChatMessageMarks.maxMarksPerSession + 2}',
        ),
      ),
      isTrue,
    );

    ChatMessageMarks.current.value = const {};
    for (var i = 0; i < ChatMessageMarks.maxSessions + 2; i++) {
      ChatMessageMarks.toggle('sess-$i', const UserMessageItem(text: 'm'));
    }
    expect(ChatMessageMarks.current.value.length, ChatMessageMarks.maxSessions);
    expect(ChatMessageMarks.current.value.containsKey('sess-0'), isFalse);
    expect(
      ChatMessageMarks.current.value.containsKey(
        'sess-${ChatMessageMarks.maxSessions + 1}',
      ),
      isTrue,
    );
  });
}
