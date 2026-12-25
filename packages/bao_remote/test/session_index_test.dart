import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_remote/local.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late String indexDir;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('session_index_test');
    indexDir = p.join(temp.path, 'idx');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  Map<String, Object?> userLine(String uuid, String? parent, String text) => {
    'type': 'user',
    'uuid': uuid,
    'parentUuid': parent,
    'timestamp': '2026-11-28T10:00:00.000Z',
    'message': {'role': 'user', 'content': text},
  };

  Map<String, Object?> assistantLine(
    String uuid,
    String parent,
    String text, {
    String? messageId,
  }) => {
    'type': 'assistant',
    'uuid': uuid,
    'parentUuid': parent,
    'timestamp': '2026-11-28T10:00:05.000Z',
    'message': {
      'id': messageId ?? 'm_$uuid',
      'role': 'assistant',
      'content': [
        {'type': 'text', 'text': text},
      ],
    },
  };

  Map<String, Object?> toolUseLine(
    String uuid,
    String parent,
    String toolId, {
    String? messageId,
  }) => {
    'type': 'assistant',
    'uuid': uuid,
    'parentUuid': parent,
    'timestamp': '2026-11-28T10:00:02.000Z',
    'message': {
      'id': messageId ?? 'm_$uuid',
      'role': 'assistant',
      'content': [
        {
          'type': 'tool_use',
          'id': toolId,
          'name': 'Bash',
          'input': {'command': 'echo hi'},
        },
      ],
    },
  };

  Map<String, Object?> toolResultLine(
    String uuid,
    String parent,
    String toolId,
    String output,
  ) => {
    'type': 'user',
    'uuid': uuid,
    'parentUuid': parent,
    'timestamp': '2026-11-28T10:00:03.000Z',
    'message': {
      'role': 'user',
      'content': [
        {'type': 'tool_result', 'tool_use_id': toolId, 'content': output},
      ],
    },
  };

  File writeSession(String name, List<Map<String, Object?>> entries) {
    final file = File(p.join(temp.path, '$name.jsonl'))
      ..writeAsStringSync('${entries.map(jsonEncode).join('\n')}\n');
    return file;
  }

  group('SessionIndex persistence and incremental updates', () {
    test('persists gzipped index, incrementally appends, and detects rewrite', () {
      final file = writeSession('inc', [
        userLine('u1', null, 'First question about nebula'),
        assistantLine('a1', 'u1', 'First answer about nebula'),
      ]);
      final store = SessionIndexStore(cacheDir: indexDir);

      final first = store.openSync(file.path);
      expect(first.starts, hasLength(2));
      expect(first.searchableText(), contains('nebula'));

      // Reload from disk without touching .jsonl (unchanged stat).
      final reloaded = store.loadDisk(file.path);
      expect(reloaded, isNotNull);
      final (unchanged, didScan) = SessionIndex.readOn(file, reloaded);
      expect(didScan, isFalse);
      expect(unchanged.starts, hasLength(2));

      // Append a new turn -> incremental tail scan from previous `scanned`.
      final prevScanned = unchanged.scanned;
      file.writeAsStringSync(
        '${jsonEncode(userLine('u2', 'a1', 'Second question about quasar'))}\n'
        '${jsonEncode(assistantLine('a2', 'u2', 'Second answer about quasar'))}\n',
        mode: FileMode.append,
      );
      final updated = store.openSync(file.path);
      expect(updated.scanned, greaterThan(prevScanned));
      expect(updated.starts, hasLength(4));
      expect(updated.searchableText(), contains('nebula'));
      expect(updated.searchableText(), contains('quasar'));

      // Rewrite file in-place with different content -> mark mismatch forces rebuild.
      file.writeAsStringSync(
        '${jsonEncode(userLine('u9', null, 'Rewritten pulsar'))}\n',
      );
      final rebuilt = store.openSync(file.path);
      expect(rebuilt.starts, hasLength(1));
      expect(rebuilt.searchableText(), contains('pulsar'));
      expect(rebuilt.searchableText(), isNot(contains('nebula')));
    });

    test(
      'excludes dead rewound branches from branch() and searchableText()',
      () {
        final file = writeSession('branch', [
          userLine('u1', null, 'Root prompt'),
          assistantLine('a1', 'u1', 'Root answer'),
          // Dead branch:
          userLine('u2_dead', 'a1', 'Dead branch secret'),
          assistantLine('a2_dead', 'u2_dead', 'Dead branch reply'),
          // Live branch forked from a1:
          userLine('u2_live', 'a1', 'Live branch prompt'),
          assistantLine('a2_live', 'u2_live', 'Live branch reply'),
        ]);
        final store = SessionIndexStore(cacheDir: indexDir);
        final idx = store.openSync(file.path);
        final branchIds = [for (final r in idx.branch()) idx.ids[r]];
        expect(branchIds, ['u1', 'a1', 'u2_live', 'a2_live']);
        final text = idx.searchableText();
        expect(text, contains('Live branch prompt'));
        expect(text, isNot(contains('Dead branch secret')));
      },
    );
  });

  group('ClaudeSessions.readPage whole-turn alignment & until', () {
    test('keeps a turn whole when over bytes but under maxSingleTurnBytes, '
        'and cuts cleanly at previous turn boundary when seen > 0', () async {
      final pad = 'x' * 600;
      final file = writeSession('whole_turn', [
        userLine('u1', null, 'Turn 1'),
        toolUseLine('tu1', 'u1', 't1'),
        toolResultLine('tr1', 'tu1', 't1', pad),
        assistantLine('a1', 'tr1', 'Answer 1'),
        userLine('u2', 'a1', 'Turn 2'),
        toolUseLine('tu2', 'u2', 't2'),
        toolResultLine('tr2', 'tu2', 't2', pad),
        assistantLine('a2', 'tr2', 'Answer 2'),
        userLine('u3', 'a2', 'Turn 3'),
        toolUseLine('tu3', 'u3', 't3'),
        toolResultLine('tr3', 'tu3', 't3', pad),
        assistantLine('a3', 'tr3', 'Answer 3'),
      ]);

      // bytes = 500 is smaller than a single turn (~1 KB), but maxSingleTurnBytes
      // is 10 KB -> Turn 3 must still arrive 100% WHOLE (starting at u3)!
      final page1 = await ClaudeSessions.readPage(
        file.path,
        turns: 10,
        bytes: 500,
        maxSingleTurnBytes: 10000,
        indexDir: indexDir,
      );
      expect(
        [for (final e in page1.entries) e['uuid']],
        ['u3', 'tu3', 'tr3', 'a3'],
      );
      expect(page1.earlier, 'u3');

      // Loading earlier gets Turn 2 whole (starting at u2), never splitting Turn 1.
      final page2 = await ClaudeSessions.readPage(
        file.path,
        turns: 10,
        before: page1.earlier,
        bytes: 500,
        maxSingleTurnBytes: 10000,
        indexDir: indexDir,
      );
      expect(
        [for (final e in page2.entries) e['uuid']],
        ['u2', 'tu2', 'tr2', 'a2'],
      );
      expect(page2.earlier, 'u2');

      // bytes large enough for 1.5 turns stops cleanly at Turn 2 boundary, never
      // cutting Turn 1 in half.
      final pageMulti = await ClaudeSessions.readPage(
        file.path,
        turns: 10,
        bytes: 1600,
        maxSingleTurnBytes: 10000,
        indexDir: indexDir,
      );
      final firstId = pageMulti.entries.first['uuid'];
      expect(firstId, anyOf('u2', 'u3'));
    });

    test(
      'safety-cuts an astronomical single turn exceeding maxSingleTurnBytes',
      () async {
        final huge = 'z' * 800;
        final file = writeSession('astro', [
          userLine('u1', null, 'Huge turn'),
          assistantLine('a1', 'u1', huge, messageId: 'm1'),
          assistantLine('a2', 'a1', huge, messageId: 'm2'),
          assistantLine('a3', 'a2', huge, messageId: 'm3'),
        ]);

        final page = await ClaudeSessions.readPage(
          file.path,
          turns: 10,
          bytes: 500,
          maxSingleTurnBytes: 1200,
          indexDir: indexDir,
        );
        expect(page.earlier, isNotNull);
        expect(page.entries.first['uuid'], isNot('u1'));
      },
    );

    test('until loads directly back to target prompt and searchEarlier finds unloaded turns', () async {
      final entries = <Map<String, Object?>>[];
      String? parent;
      for (var n = 1; n <= 15; n++) {
        final u = 'u$n';
        final a = 'a$n';
        final marker = n == 3 || n == 7 ? ' SPECIAL_TOKEN' : '';
        entries.add(userLine(u, parent, 'Prompt $n$marker'));
        entries.add(assistantLine(a, u, 'Reply $n$marker'));
        parent = a;
      }
      final file = writeSession('search_until', entries);

      // Load only the last 3 turns (13..15).
      final first = await ClaudeSessions.readPage(
        file.path,
        turns: 3,
        indexDir: indexDir,
      );
      expect(first.earlier, 'u13');

      // Search unloaded earlier turns via persisted index.
      final hits = await ClaudeSessions.searchEarlier(
        file.path,
        'special_token',
        caseSensitive: false,
        before: first.earlier,
        indexDir: indexDir,
      );
      expect(hits.map((h) => (h.promptUuid, h.occurrences)).toList(), [
        ('u3', 2),
        ('u7', 2),
      ]);

      // Jump directly to u3 in a single readPage(..., until: 'u3').
      final jumped = await ClaudeSessions.readPage(
        file.path,
        turns: 3,
        before: first.earlier,
        until: 'u3',
        indexDir: indexDir,
      );
      expect(jumped.entries.first['uuid'], 'u3');
      expect(jumped.entries.last['uuid'], 'a12');
      expect(jumped.earlier, 'u3');
    });
  });

  group('Performance on large sessions', () {
    test(
      'cached index readPage and searchEarlier stay fast on a multi-MB session',
      () async {
        final entries = <Map<String, Object?>>[];
        String? parent;
        // 120 turns with ~40 KB tool output each (~5 MB total).
        final bigToolOutput = 'line of tool output 0123456789\n' * 1200;
        for (var n = 1; n <= 120; n++) {
          final u = 'u$n';
          final tu = 'tu$n';
          final tr = 'tr$n';
          final a = 'a$n';
          entries.add(
            userLine(u, parent, n == 5 ? 'Find the golden needle' : 'Task $n'),
          );
          entries.add(toolUseLine(tu, u, 'call_$n'));
          entries.add(toolResultLine(tr, tu, 'call_$n', bigToolOutput));
          entries.add(assistantLine(a, tr, 'Completed task $n.'));
          parent = a;
        }
        final file = writeSession('perf_5mb', entries);
        expect(file.lengthSync(), greaterThan(4 * 1024 * 1024));

        // Warm up persisted index once.
        final page = await ClaudeSessions.readPage(
          file.path,
          turns: 10,
          indexDir: indexDir,
        );
        expect(page.earlier, isNotNull);

        // Measure cached searchEarlier & incremental append.
        final sw = Stopwatch()..start();
        final hits = await ClaudeSessions.searchEarlier(
          file.path,
          'golden needle',
          caseSensitive: false,
          before: page.earlier,
          indexDir: indexDir,
        );
        sw.stop();
        expect(hits.single.promptUuid, 'u5');
        expect(hits.single.occurrences, 1);
        // Even in debug/test VM, searching the cached index must be fast.
        expect(sw.elapsedMilliseconds, lessThan(500));

        // Disk index should be tiny compared to the 5 MB .jsonl (tool outputs stripped).
        final store = SessionIndexStore(cacheDir: indexDir);
        final idxFile = File(store.indexFilePath(file.path)!);
        expect(idxFile.existsSync(), isTrue);
        expect(idxFile.lengthSync(), lessThan(100 * 1024));
      },
    );
  });

  group('Plugin session sync markers in SessionIndex and readPage', () {
    test('indexes latest active markers per plugin, surfaces them on first page '
        'only, and clears them on null remoteSessionId', () async {
      final entries = <Map<String, Object?>>[
        userLine('u1', null, 'Turn 1'),
        assistantLine('a1', 'u1', 'Reply 1'),
        // Legacy antigravity marker on turn 1 (well before the latest page).
        {'type': 'antigravity-session', 'agySessionId': 'agy-old'},
        userLine('u2', 'a1', 'Turn 2'),
        assistantLine('a2', 'u2', 'Reply 2'),
        // Newer antigravity marker + another plugin marker.
        {
          'type': 'kernel-session',
          'kernelId': 'antigravity',
          'remoteSessionId': 'agy-latest',
          'syncedUuid': 'a2',
        },
        {
          'type': 'kernel-session',
          'kernelId': 'codex',
          'remoteSessionId': 'codex-1',
          'syncedUuid': 'a2',
        },
      ];
      var parent = 'a2';
      for (var n = 3; n <= 14; n++) {
        entries.add(userLine('u$n', parent, 'Turn $n'));
        entries.add(assistantLine('a$n', 'u$n', 'Reply $n'));
        parent = 'a$n';
      }
      final file = writeSession('sync_markers', entries);

      // Initial page (last 3 turns) includes the latest marker per plugin even
      // though the markers were written on turn 2.
      final first = await ClaudeSessions.readPage(
        file.path,
        turns: 3,
        indexDir: indexDir,
      );
      expect(first.earlier, 'u12');
      final markers = [
        for (final e in first.entries)
          if (e['type'] == 'antigravity-session' ||
              e['type'] == 'kernel-session')
            e,
      ];
      expect(markers, hasLength(2));
      expect(markers[0]['kernelId'], 'antigravity');
      expect(markers[0]['remoteSessionId'], 'agy-latest');
      expect(markers[1]['kernelId'], 'codex');
      expect(markers[1]['remoteSessionId'], 'codex-1');

      // Earlier pages do not duplicate sync markers.
      final earlier = await ClaudeSessions.readPage(
        file.path,
        turns: 3,
        before: first.earlier,
        indexDir: indexDir,
      );
      expect(
        earlier.entries.where(
          (e) =>
              e['type'] == 'antigravity-session' ||
              e['type'] == 'kernel-session',
        ),
        isEmpty,
      );

      // Persisted index round-trips syncMarkers across reload.
      final store = SessionIndexStore(cacheDir: indexDir);
      final reloaded = store.loadDisk(file.path);
      expect(reloaded, isNotNull);
      expect(
        reloaded!.syncMarkers.keys,
        unorderedEquals(['antigravity', 'codex']),
      );

      // Appending a cleared marker (`remoteSessionId: null`) removes that
      // plugin's active marker while keeping other plugins intact.
      file.writeAsStringSync(
        '${jsonEncode({'type': 'kernel-session', 'kernelId': 'antigravity', 'remoteSessionId': null, 'syncedUuid': null})}\n',
        mode: FileMode.append,
      );
      final afterClear = await ClaudeSessions.readPage(
        file.path,
        turns: 3,
        indexDir: indexDir,
      );
      final remaining = [
        for (final e in afterClear.entries)
          if (e['type'] == 'antigravity-session' ||
              e['type'] == 'kernel-session')
            e,
      ];
      expect(remaining, hasLength(1));
      expect(remaining.single['kernelId'], 'codex');
    });
  });

  group('Binary v3 split sidecar, lazy texts, and embedded toolResultTokens', () {
    test(
      'writes uncompressed binary .idx + lazy .txt.gz, cleans legacy .idx.gz, '
      'and recovers from corrupt .idx or missing .txt.gz',
      () {
        final file = writeSession('split_v3', [
          userLine('u1', null, 'Question with 中文 and ascii'),
          assistantLine('a1', 'u1', 'Reply one about supernova'),
          // Rewound branch + external orphan parent to cover all parent tags.
          userLine('u2_alt', 'u1', 'Alternative branch'),
          userLine('u2', 'a1', 'Follow up about magnetar'),
          {
            'type': 'assistant',
            'uuid': 'a2',
            'parentUuid': 'u2',
            'message': {
              'id': 'm_a2',
              'role': 'assistant',
              'content': [
                {'type': 'text', 'text': 'Reply two'},
              ],
            },
          },
          {
            'type': 'user',
            'uuid': 'u_orphan',
            'parentUuid': 'nonexistent-parent-id',
            'isSidechain': true,
            'message': {'role': 'user', 'content': 'Sidechain note'},
          },
        ]);
        final store = SessionIndexStore(cacheDir: indexDir);

        // Seed a legacy v2 `.idx.gz` file to verify opportunistic cleanup.
        final idxPath = store.indexFilePath(file.path)!;
        final txtPath = store.textsFilePath(file.path)!;
        final legacyFile = File(
          '${idxPath.substring(0, idxPath.length - 4)}.idx.gz',
        )..parent.createSync(recursive: true);
        legacyFile.writeAsBytesSync([0x1f, 0x8b, 0x00]);

        final built = store.openSync(file.path);
        expect(File(idxPath).existsSync(), isTrue);
        expect(File(txtPath).existsSync(), isTrue);
        expect(legacyFile.existsSync(), isFalse);

        // Raw `.idx` begins with uncompressed binary magic 'BSI3'.
        final idxBytes = File(idxPath).readAsBytesSync();
        expect(String.fromCharCodes(idxBytes.sublist(0, 4)), 'BSI3');

        // Paging load (`includeTexts: false`) succeeds even if `.txt.gz` is absent.
        File(txtPath).deleteSync();
        final light = store.loadDisk(file.path, includeTexts: false);
        expect(light, isNotNull);
        expect(light!.textsLoaded, isFalse);
        expect(light.texts, isEmpty);
        expect(light.starts, built.starts);
        expect(light.ends, built.ends);
        expect(light.kinds, built.kinds);
        expect(light.ids, built.ids);
        expect(light.parents, built.parents);

        // `includeTexts: true` returns null when `.txt.gz` is missing, triggering
        // clean rebuild on `openSync`.
        expect(store.loadDisk(file.path, includeTexts: true), isNull);
        final rebuilt = store.openSync(file.path, includeTexts: true);
        expect(rebuilt.textsLoaded, isTrue);
        expect(File(txtPath).existsSync(), isTrue);
        expect(rebuilt.searchableText(), contains('supernova'));
        expect(rebuilt.searchableText(), contains('magnetar'));

        // Corrupt `.idx` bytes -> `decodeBinary` returns null, `openSync` rebuilds.
        expect(SessionIndex.decodeBinary(Uint8List.fromList([1, 2, 3])), isNull);
        File(idxPath).writeAsBytesSync(idxBytes.sublist(0, 20));
        expect(store.loadDisk(file.path, includeTexts: false), isNull);
        final recovered = store.openSync(file.path, includeTexts: false);
        expect(recovered.starts, built.starts);
        expect(recovered.textsLoaded, isFalse);
      },
    );

    test(
      'incremental append with includeTexts: false preserves prior .txt.gz '
      'entries for subsequent searchEarlier',
      () async {
        final file = writeSession('inc_lazy_texts', [
          userLine('u1', null, 'Initial prompt about alpha_star'),
          assistantLine('a1', 'u1', 'Initial answer'),
          userLine('u2', 'a1', 'Second prompt'),
          assistantLine('a2', 'u2', 'Second answer'),
        ]);

        // Cold page load creates `.idx` and `.txt.gz`, returning text-less index.
        final p1 = await ClaudeSessions.readPage(
          file.path,
          turns: 1,
          indexDir: indexDir,
        );
        expect(p1.earlier, 'u2');

        // Append turn 3 and read page 1 (`includeTexts: false`) -> must merge
        // prior `.txt.gz` so turn 1's `alpha_star` is NOT lost!
        file.writeAsStringSync(
          '${jsonEncode(userLine('u3', 'a2', 'Third prompt about beta_comet'))}\n'
          '${jsonEncode(assistantLine('a3', 'u3', 'Third answer'))}\n',
          mode: FileMode.append,
        );
        final p2 = await ClaudeSessions.readPage(
          file.path,
          turns: 1,
          indexDir: indexDir,
        );
        expect(p2.earlier, 'u3');

        final hits = await ClaudeSessions.searchEarlier(
          file.path,
          'alpha_star',
          caseSensitive: false,
          before: p2.earlier,
          indexDir: indexDir,
        );
        expect(hits.map((h) => h.promptUuid).toList(), ['u1']);

        // Also test recovery if `.txt.gz` was deleted right before an append.
        final store = SessionIndexStore(cacheDir: indexDir);
        File(store.textsFilePath(file.path)!).deleteSync();
        file.writeAsStringSync(
          '${jsonEncode(userLine('u4', 'a3', 'Fourth prompt'))}\n'
          '${jsonEncode(assistantLine('a4', 'u4', 'Fourth answer'))}\n',
          mode: FileMode.append,
        );
        final p3 = await ClaudeSessions.readPage(
          file.path,
          turns: 1,
          indexDir: indexDir,
        );
        final hitsAfterMissing = await ClaudeSessions.searchEarlier(
          file.path,
          'alpha_star|beta_comet',
          caseSensitive: false,
          before: p3.earlier,
          indexDir: indexDir,
        );
        expect(hitsAfterMissing.map((h) => h.promptUuid).toList(), [
          'u1',
          'u3',
        ]);
      },
    );

    test(
      'computes active-branch post-compaction toolResultTokens and attaches '
      'them on page 1 only',
      () async {
        final file = writeSession('tool_tally', [
          userLine('u1', null, 'Before compaction'),
          toolUseLine('tu1', 'u1', 't_old'),
          toolResultLine('tr1', 'tu1', 't_old', 'x' * 4000),
          assistantLine('a1', 'tr1', 'Done before compact'),
          {
            'type': 'system',
            'subtype': 'compact_boundary',
            'uuid': 'cb1',
            'parentUuid': 'a1',
          },
          userLine('u2', 'cb1', 'After compaction'),
          // Dead rewound branch after compaction: must be excluded!
          toolUseLine('tu_dead', 'u2', 't_dead'),
          toolResultLine('tr_dead', 'tu_dead', 't_dead', 'z' * 8000),
          // Live branch after compaction:
          {
            'type': 'assistant',
            'uuid': 'tu2',
            'parentUuid': 'u2',
            'message': {
              'id': 'm_tu2',
              'role': 'assistant',
              'content': [
                {
                  'type': 'tool_use',
                  'id': 't_read',
                  'name': 'Read',
                  'input': {'file_path': '/a.dart'},
                },
                {
                  'type': 'server_tool_use',
                  'id': 't_img',
                  'name': 'Screenshot',
                  'input': const {},
                },
              ],
            },
          },
          {
            'type': 'user',
            'uuid': 'tr2',
            'parentUuid': 'tu2',
            'message': {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': 't_read',
                  'content': 'a' * 400, // 100 tokens
                },
                {
                  'type': 'tool_result',
                  'tool_use_id': 't_img',
                  'content': [
                    {
                      'type': 'image',
                      'source': {
                        'type': 'base64',
                        'media_type': 'image/png',
                        'data': 'A' * 100000,
                      },
                    },
                  ], // 1500 media tokens
                },
              ],
            },
          },
          // Subagent tool result: must be ignored!
          {
            'type': 'user',
            'uuid': 'tr_sub',
            'parentUuid': 'tr2',
            'parent_tool_use_id': 'agent-1',
            'message': {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': 't_read',
                  'content': 'q' * 99999,
                },
              ],
            },
          },
          assistantLine('a2', 'tr_sub', 'Final answer'),
          userLine('u3', 'a2', 'Last turn'),
          toolUseLine('tu3', 'u3', 't_bash'),
          toolResultLine('tr3', 'tu3', 't_bash', 'b' * 80), // 20 tokens
          assistantLine('a3', 'tr3', 'All set'),
        ]);

        // Page 1 has only turn 3 (u3..a3), yet toolResultTokens includes turn 2
        // (post-compaction) and excludes turn 1 (pre-compaction) & dead branch.
        final page1 = await ClaudeSessions.readPage(
          file.path,
          turns: 1,
          indexDir: indexDir,
        );
        expect(page1.earlier, 'u3');
        expect(page1.toolResultTokens, {
          'Read': 100,
          'Screenshot': 1500,
          'Bash': 20,
        });

        // RPC JSON round-trip preserves toolResultTokens and stays null-safe.
        final rt = ClaudeHistoryPage.fromJson(page1.toJson());
        expect(rt.toolResultTokens, page1.toolResultTokens);
        final legacyJson = {'entries': page1.entries, 'earlier': page1.earlier};
        expect(ClaudeHistoryPage.fromJson(legacyJson).toolResultTokens, isNull);

        // Earlier page does not re-send toolResultTokens.
        final page2 = await ClaudeSessions.readPage(
          file.path,
          turns: 2,
          before: page1.earlier,
          indexDir: indexDir,
        );
        expect(page2.toolResultTokens, isNull);

        // Persisted binary `.idx` reload preserves exact toolResultTokens.
        final reloaded = SessionIndexStore(
          cacheDir: indexDir,
        ).loadDisk(file.path, includeTexts: false);
        expect(reloaded, isNotNull);
        expect(reloaded!.toolResultTokens(), {
          'Read': 100,
          'Screenshot': 1500,
          'Bash': 20,
        });
      },
    );
  });
}
