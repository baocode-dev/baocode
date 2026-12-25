import 'dart:io';

import 'package:baocode/chat/chat_message_marks.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/transcript.dart';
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

  test('a message key depends on stable content, not volatile metadata', () {
    final at = DateTime.utc(2026, 12, 24);
    final a = UserMessageItem(text: 'one', sentAt: at);
    final b = UserMessageItem(text: 'two', sentAt: at);
    final later = UserMessageItem(
      text: '  one\n',
      sentAt: at.add(const Duration(seconds: 5)),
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
    expect(ChatMessageMarks.keyOf(a), ChatMessageMarks.keyOf(later));
    expect(ChatMessageMarks.keyOf(a), ChatMessageMarks.keyOf(fromAgent));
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
    final renamed = UserMessageItem(
      text: '',
      images: [
        ImageAttachment(
          bytes: Uint8List.fromList([1, 2, 3, 4]),
          mediaType: 'image/png',
          name: 'shot.png',
          number: 3,
        ),
      ],
    );
    final webp = UserMessageItem(
      text: '',
      images: [
        ImageAttachment(
          bytes: Uint8List.fromList([1, 2, 3, 4]),
          mediaType: 'image/webp',
        ),
      ],
    );
    expect(
      ChatMessageMarks.keyOf(first),
      isNot(ChatMessageMarks.keyOf(second)),
    );
    expect(ChatMessageMarks.keyOf(first), ChatMessageMarks.keyOf(renamed));
    expect(ChatMessageMarks.keyOf(first), isNot(ChatMessageMarks.keyOf(webp)));
  });

  test('marks survive live/queued send -> CLI echo -> restart replay and '
      'rewind cleanup', () {
    final imageBytes = Uint8List.fromList([10, 20, 30, 40, 50]);
    final tLive = DateTime.utc(2026, 12, 25, 10, 0, 0);
    final tEcho = DateTime.utc(2026, 12, 25, 10, 0, 3, 123456);
    final tReplay = DateTime.utc(2026, 12, 25, 10, 0, 4, 654321);

    // 1. Live / queued message with local sentAt, untrimmed text, named &
    // numbered image, and raw agent id.
    final liveItems = <ChatItem>[
      UserMessageItem(
        text: '  check this screenshot \n',
        sentAt: tLive,
        queued: true,
        images: [
          ImageAttachment(
            bytes: imageBytes,
            mediaType: 'image/png',
            name: 'bug.png',
            number: 1,
          ),
        ],
      ),
      const AssistantTextItem('looking'),
      UserMessageItem(
        text: ' follow up ',
        sentAt: tLive.add(const Duration(seconds: 1)),
        fromAgent: 'agent-123',
        fromSession: 'peer-1',
      ),
    ];
    ChatMessageMarks.toggle(
      's1',
      liveItems[0] as UserMessageItem,
      occurrence: ChatMessageMarks.occurrenceAt(
        0,
        liveItems[0] as UserMessageItem,
        (i) => liveItems[i],
      ),
    );
    ChatMessageMarks.toggle(
      's1',
      liveItems[2] as UserMessageItem,
      occurrence: ChatMessageMarks.occurrenceAt(
        2,
        liveItems[2] as UserMessageItem,
        (i) => liveItems[i],
      ),
    );
    // Simulate settings.json round-trip.
    final saved = ChatMessageMarks.setting(ChatMessageMarks.current.value);
    ChatMessageMarks.current.value = ChatMessageMarks.parse(saved);

    // 2. CLI echo replaces items with CLI timestamp, trimmed text, stripped
    // image name/number, and resolved agent description.
    final echoItems = <ChatItem>[
      UserMessageItem(
        text: 'check this screenshot',
        sentAt: tEcho,
        images: [
          ImageAttachment(
            bytes: Uint8List.fromList(imageBytes),
            mediaType: 'image/png',
          ),
        ],
      ),
      const AssistantTextItem('looking'),
      UserMessageItem(
        text: 'follow up',
        sentAt: tEcho.add(const Duration(seconds: 2)),
        fromAgent: 'Worker description',
        fromSession: 'peer-1',
      ),
    ];
    for (final idx in [0, 2]) {
      final msg = echoItems[idx] as UserMessageItem;
      expect(
        ChatMessageMarks.isMarked(
          's1',
          msg,
          occurrence: ChatMessageMarks.occurrenceAt(
            idx,
            msg,
            (i) => echoItems[i],
          ),
        ),
        isTrue,
        reason: 'echo item $idx should stay marked',
      );
    }

    // 3. Restart replay rebuilds items with a fresh timestamp and occurrence
    // order, including a repeated identical message.
    final replayItems = <ChatItem>[
      UserMessageItem(
        text: 'check this screenshot',
        sentAt: tReplay,
        images: [
          ImageAttachment(
            bytes: Uint8List.fromList(imageBytes),
            mediaType: 'image/png',
          ),
        ],
      ),
      const AssistantTextItem('looking'),
      UserMessageItem(
        text: 'follow up',
        sentAt: tReplay.add(const Duration(seconds: 5)),
        fromAgent: 'Worker description',
        fromSession: 'peer-1',
      ),
      const AssistantTextItem('done'),
      UserMessageItem(
        text: 'check this screenshot',
        sentAt: tReplay.add(const Duration(seconds: 9)),
        images: [
          ImageAttachment(
            bytes: Uint8List.fromList(imageBytes),
            mediaType: 'image/png',
          ),
        ],
      ),
    ];
    expect(
      ChatMessageMarks.isMarked(
        's1',
        replayItems[0] as UserMessageItem,
        occurrence: ChatMessageMarks.occurrenceAt(
          0,
          replayItems[0] as UserMessageItem,
          (i) => replayItems[i],
        ),
      ),
      isTrue,
    );
    expect(
      ChatMessageMarks.isMarked(
        's1',
        replayItems[2] as UserMessageItem,
        occurrence: ChatMessageMarks.occurrenceAt(
          2,
          replayItems[2] as UserMessageItem,
          (i) => replayItems[i],
        ),
      ),
      isTrue,
    );
    expect(
      ChatMessageMarks.isMarked(
        's1',
        replayItems[4] as UserMessageItem,
        occurrence: ChatMessageMarks.occurrenceAt(
          4,
          replayItems[4] as UserMessageItem,
          (i) => replayItems[i],
        ),
      ),
      isFalse,
    );

    // 4. Rewind from index 2 removes the follow-up mark cleanly while keeping
    // the first mark intact.
    final dropped = ChatMessageMarks.keysFrom(
      2,
      replayItems.length,
      (i) => replayItems[i],
    );
    ChatMessageMarks.removeKeys('s1', dropped);
    expect(
      ChatMessageMarks.isMarked('s1', replayItems[0] as UserMessageItem),
      isTrue,
    );
    expect(
      ChatMessageMarks.isMarked('s1', replayItems[2] as UserMessageItem),
      isFalse,
    );
    expect(ChatMessageMarks.current.value['s1'], hasLength(1));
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

  test('stable itemId keeps marks accurate across HistoryPrepended with '
      'duplicate text', () {
    final transcript = Transcript();
    // Initial tail page contains two identical "继续" prompts.
    transcript
      ..apply(const ItemUpserted(1, 'uuid-11', UserMessageItem(text: '继续')))
      ..apply(const ItemUpserted(2, 'a-11', AssistantTextItem('reply 11')))
      ..apply(const ItemUpserted(3, 'uuid-12', UserMessageItem(text: '继续')))
      ..apply(const ItemUpserted(4, 'a-12', AssistantTextItem('reply 12')));

    // User marks the second message on the tail page (uuid-12).
    ChatMessageMarks.toggle(
      's1',
      transcript.itemAt(2) as UserMessageItem,
      itemId: transcript.idAt(2),
    );
    expect(ChatMessageMarks.current.value['s1'], {'id:uuid-12'});

    // Scroll up: HistoryPrepended inserts earlier identical "继续" prompts.
    transcript.apply(
      const HistoryPrepended(5, [
        ('uuid-1', UserMessageItem(text: '继续')),
        ('a-1', AssistantTextItem('reply 1')),
        ('uuid-2', UserMessageItem(text: '继续')),
        ('a-2', AssistantTextItem('reply 2')),
      ]),
    );

    // Every earlier "继续" stays unmarked; only uuid-12 (now shifted to index 6)
    // stays marked.
    for (var i = 0; i < transcript.length; i++) {
      final item = transcript.itemAt(i);
      if (item is! UserMessageItem) continue;
      final id = transcript.idAt(i);
      expect(
        ChatMessageMarks.isMarked('s1', item, itemId: id),
        id == 'uuid-12',
        reason: 'item at index $i (id=$id)',
      );
    }

    // Rewind from uuid-12 clears its mark cleanly.
    final dropped = ChatMessageMarks.keysFrom(
      6,
      transcript.length,
      transcript.itemAt,
      itemIdAt: transcript.idAt,
    );
    expect(dropped, {'id:uuid-12'});
    ChatMessageMarks.removeKeys('s1', dropped);
    expect(ChatMessageMarks.current.value, isEmpty);
  });

  test('stable itemId keeps marks accurate when restarting onto tail page '
      'only', () {
    // Full session had uuid-1..uuid-12 with repeated "继续"; user marked
    // uuid-12 while viewing the full history.
    final full = Transcript();
    var seq = 0;
    for (var turn = 1; turn <= 12; turn++) {
      full
        ..apply(
          ItemUpserted(++seq, 'uuid-$turn', const UserMessageItem(text: '继续')),
        )
        ..apply(
          ItemUpserted(++seq, 'a-$turn', AssistantTextItem('reply $turn')),
        );
    }
    ChatMessageMarks.toggle(
      's1',
      full.itemAt(22) as UserMessageItem,
      itemId: full.idAt(22),
    );
    final saved = ChatMessageMarks.setting(ChatMessageMarks.current.value);

    // Restart: only the last 10 turns (uuid-3..uuid-12) are loaded, and marks
    // are restored from settings.json.
    ChatMessageMarks.current.value = ChatMessageMarks.parse(saved);
    final tail = Transcript();
    seq = 0;
    for (var turn = 3; turn <= 12; turn++) {
      tail
        ..apply(
          ItemUpserted(++seq, 'uuid-$turn', const UserMessageItem(text: '继续')),
        )
        ..apply(
          ItemUpserted(++seq, 'a-$turn', AssistantTextItem('reply $turn')),
        );
    }

    for (var i = 0; i < tail.length; i++) {
      final item = tail.itemAt(i);
      if (item is! UserMessageItem) continue;
      final id = tail.idAt(i);
      expect(
        ChatMessageMarks.isMarked('s1', item, itemId: id),
        id == 'uuid-12',
        reason: 'tail item at index $i (id=$id)',
      );
    }
  });
}
