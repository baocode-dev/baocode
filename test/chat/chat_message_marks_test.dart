import 'dart:io';

import 'package:baocode/chat/chat_message_marks.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/settings/user_settings.dart';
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

  test('a message key changes with its text or its time', () {
    final at = DateTime.utc(2026, 12, 24);
    final a = UserMessageItem(text: 'one', sentAt: at);
    final b = UserMessageItem(text: 'two', sentAt: at);
    final c = UserMessageItem(
      text: 'one',
      sentAt: at.add(const Duration(seconds: 1)),
    );
    expect(ChatMessageMarks.keyOf(a), isNot(ChatMessageMarks.keyOf(b)));
    expect(ChatMessageMarks.keyOf(a), isNot(ChatMessageMarks.keyOf(c)));
    expect(
      ChatMessageMarks.keyOf(a),
      ChatMessageMarks.keyOf(UserMessageItem(text: 'one', sentAt: at)),
    );
  });
}
