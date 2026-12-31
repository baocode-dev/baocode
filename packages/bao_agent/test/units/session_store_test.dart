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
    store.note({
      'type': 'kernel-session',
      'kernelId': 'pi',
      'remoteSessionId': 'x',
    });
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

  test('SessionStore.fromLines(truncated: true) stops at missing parent without stitching abandoned branch and preserves truncatedParentUuid', () {
    // Both fork point `a1` and old branch head `u2` were truncated off before
    // the tail; the tail contains the tail of the abandoned branch (`a2->u3->a3`)
    // followed by the active rewound branch (`u2_new(parent=a1)->a2_new`).
    // There is NO sibling in the tail sharing `parentUuid == 'a1'`.
    final lines = [
      jsonEncode({
        'type': 'assistant',
        'uuid': 'a2',
        'parentUuid': 'u2',
        'message': {'role': 'assistant', 'content': 'abandoned reply 2'},
      }),
      jsonEncode({
        'type': 'user',
        'uuid': 'u3',
        'parentUuid': 'a2',
        'message': {'role': 'user', 'content': 'abandoned turn 3'},
      }),
      jsonEncode({
        'type': 'assistant',
        'uuid': 'a3',
        'parentUuid': 'u3',
        'message': {'role': 'assistant', 'content': 'abandoned reply 3'},
      }),
      jsonEncode({
        'type': 'user',
        'uuid': 'u2_new',
        'parentUuid': 'a1',
        'message': {'role': 'user', 'content': 'active rewound turn'},
      }),
      jsonEncode({
        'type': 'assistant',
        'uuid': 'a2_new',
        'parentUuid': 'u2_new',
        'message': {'role': 'assistant', 'content': 'active reply'},
      }),
    ];

    final store = SessionStore.fromLines(
      sessionId: 'trunc-branch',
      cwd: '/p',
      lines: lines,
      truncated: true,
    );
    expect(store.truncated, isTrue);
    expect([for (final e in store.chain) e['uuid']], ['u2_new', 'a2_new']);
    expect(store.truncatedParentUuid, 'a1');
    expect(store.leaf, 'a2_new');

    // Rewinding to the earliest surviving entry keeps `a1` as leaf so the next
    // append links to the pre-tail ancestor instead of `parentUuid: null`.
    expect(store.rewindTo('u2_new'), isTrue);
    expect(store.chain, isEmpty);
    expect(store.leaf, 'a1');
    final next = store.append({
      'type': 'user',
      'uuid': 'u2_retry',
      'message': {'role': 'user', 'content': 'retry'},
    });
    expect(next['parentUuid'], 'a1');
    expect(store.leaf, 'u2_retry');
  });

  test('SessionStore.mergeMissingFrom merges chain, UUID index, and deduplicated extras', () {
    final base = SessionStore(sessionId: 's-merge', cwd: '/p');
    base.append({
      'type': 'user',
      'uuid': 'u1',
      'message': {'role': 'user', 'content': 'first'},
    });
    base.note({'type': 'custom-title', 'customTitle': 'Title A'});

    final other = SessionStore(sessionId: 's-merge', cwd: '/p');
    other.append({
      'type': 'user',
      'uuid': 'u1',
      'message': {'role': 'user', 'content': 'first'},
    });
    other.append({
      'type': 'assistant',
      'uuid': 'a1',
      'message': {'role': 'assistant', 'content': 'second'},
    });
    other.note({'type': 'custom-title', 'customTitle': 'Title A'});
    other.note({
      'type': 'kernel-session',
      'kernelId': 'antigravity',
      'remoteSessionId': 'agy-1',
    });

    base.mergeMissingFrom(
      other,
      extraNotes: const [
        {'type': 'ai-title', 'aiTitle': 'Auto', 'sessionId': 's-merge'},
      ],
    );

    expect([for (final e in base.chain) e['uuid']], ['u1', 'a1']);
    expect(base.contains('a1'), isTrue);
    expect(base['a1']?['uuid'], 'a1');
    expect(base.extras.map((e) => e['type']).toList(), [
      'custom-title',
      'ai-title',
      'kernel-session',
    ]);
  });
}

class _RecordingStore extends SessionStore {
  _RecordingStore({required super.sessionId, required super.cwd});
  final List<String> written = [];

  @override
  void writeLine(String line) => written.add(line);
}
