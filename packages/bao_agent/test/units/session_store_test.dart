import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/src/engine/session_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('SessionStore.resume recovers chain across missing parent pointers', () {
    final temp = Directory.systemTemp.createTempSync('session-store-test-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final file = File(p.join(temp.path, 's.jsonl'))
      ..writeAsStringSync(
        [
          {
            'type': 'user',
            'uuid': 'u1',
            'parentUuid': null,
            'message': {'role': 'user', 'content': 'Turn 1'},
          },
          {
            'type': 'assistant',
            'uuid': 'a1',
            'parentUuid': 'u1',
            'message': {'role': 'assistant', 'content': 'Answer 1'},
          },
          {
            'type': 'assistant',
            'uuid': 'side1',
            'parentUuid': 'a1',
            'isSidechain': true,
            'message': {'role': 'assistant', 'content': 'Subagent'},
          },
          {
            'type': 'system',
            'subtype': 'compact_boundary',
            'uuid': 'cb1',
            'parentUuid': null,
            'logicalParentUuid': 'missing-uuid',
          },
          {
            'type': 'user',
            'uuid': 's1',
            'parentUuid': 'cb1',
            'isCompactSummary': true,
            'message': {'role': 'user', 'content': 'Summary'},
          },
          {
            'type': 'assistant',
            'uuid': 'a2',
            'parentUuid': 's1',
            'message': {'role': 'assistant', 'content': 'Answer 2'},
          },
        ].map(jsonEncode).join('\n'),
      );

    final store = SessionStore.resume(
      sessionId: 's',
      cwd: '/p',
      file: file.path,
      persist: false,
    );
    expect(
      [for (final e in store.chain) e['uuid']],
      ['u1', 'a1', 'cb1', 's1', 'a2'],
    );
  });

  test('SessionStore.resumeAsync matches SessionStore.resume', () async {
    final temp = Directory.systemTemp.createTempSync('session-store-async-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final file = File(p.join(temp.path, 's.jsonl'))
      ..writeAsStringSync(
        [
          {'type': 'custom-title', 'customTitle': 'Async Title'},
          {
            'type': 'user',
            'uuid': 'u1',
            'parentUuid': null,
            'message': {'role': 'user', 'content': 'Hello'},
          },
          {
            'type': 'assistant',
            'uuid': 'a1',
            'parentUuid': 'u1',
            'message': {'role': 'assistant', 'content': 'World'},
          },
        ].map(jsonEncode).join('\n'),
      );

    final syncStore = SessionStore.resume(
      sessionId: 's',
      cwd: '/p',
      file: file.path,
      persist: false,
    );
    final asyncStore = await SessionStore.resumeAsync(
      sessionId: 's',
      cwd: '/p',
      file: file.path,
      persist: false,
    );
    expect(
      [for (final e in asyncStore.chain) e['uuid']],
      [for (final e in syncStore.chain) e['uuid']],
    );
    expect(asyncStore.title, 'Async Title');
    expect(asyncStore.leaf, syncStore.leaf);
    expect(asyncStore['u1']?['uuid'], 'u1');
  });

  test('SessionStore.fromLines, loadLines, onLine, and writeLine override', () {
    final recorded = <String>[];
    final lines = [
      jsonEncode({'type': 'custom-title', 'customTitle': 'Remote'}),
      jsonEncode({
        'type': 'user',
        'uuid': 'u1',
        'parentUuid': null,
        'message': {'role': 'user', 'content': 'Hi'},
      }),
    ];
    final store = SessionStore.fromLines(
      sessionId: 'r1',
      cwd: '/remote',
      lines: lines,
      onLine: recorded.add,
    );
    expect(recorded, isEmpty);
    expect(store.title, 'Remote');
    expect(store.leaf, 'u1');

    store.append({
      'type': 'assistant',
      'uuid': 'a1',
      'message': {'role': 'assistant', 'content': 'Hello'},
    });
    store.note({'type': 'kernel-session', 'kernelId': 'pi', 'remoteSessionId': 'x'});
    expect(recorded, hasLength(2));
    expect(recorded[0].endsWith('\n'), isFalse);
    expect((jsonDecode(recorded[0]) as Map)['parentUuid'], 'u1');
    expect((jsonDecode(recorded[1]) as Map)['sessionId'], 'r1');

    final sub = _RecordingStore(sessionId: 'r2', cwd: '/remote');
    sub.loadLines(lines);
    expect(sub.written, isEmpty);
    expect(sub.leaf, 'u1');
    sub.note({'type': 'custom-title', 'customTitle': 'Sub'});
    expect(sub.written, hasLength(1));
  });
}

class _RecordingStore extends SessionStore {
  _RecordingStore({required super.sessionId, required super.cwd});
  final List<String> written = [];

  @override
  void writeLine(String line) => written.add(line);
}
