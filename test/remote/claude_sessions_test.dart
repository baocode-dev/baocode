import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/local.dart';
import 'package:baocode/kernel/claude_code/claude_storage_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('claude-sessions-test-');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  File writeSession(String name, List<Map<String, Object?>> lines) {
    final file = File(p.join(temp.path, 'projects', '-p', '$name.jsonl'))
      ..createSync(recursive: true)
      ..writeAsStringSync(lines.map(jsonEncode).join('\n'));
    return file;
  }

  Map<String, Object?> user(
    String uuid,
    String? parent,
    String text, {
    bool sidechain = false,
  }) => {
    'type': 'user',
    'uuid': uuid,
    'parentUuid': parent,
    if (sidechain) 'isSidechain': true,
    'cwd': '/p',
    'message': {'role': 'user', 'content': text},
  };

  Map<String, Object?> assistant(
    String uuid,
    String? parent,
    String text, {
    bool sidechain = false,
  }) => {
    'type': 'assistant',
    'uuid': uuid,
    'parentUuid': parent,
    if (sidechain) 'isSidechain': true,
    'message': {'role': 'assistant', 'content': text},
  };

  Map<String, Object?> compactBoundary(String uuid, String? logicalParent) => {
    'type': 'system',
    'subtype': 'compact_boundary',
    'uuid': uuid,
    'parentUuid': null,
    'logicalParentUuid': logicalParent,
    'content': 'Conversation compacted',
  };

  test('lists user sessions but not Magpie bridge sessions in the same project', () async {
    ClaudeEnvironment.use({'XDG_CONFIG_HOME': temp.path});
    addTearDown(() => ClaudeEnvironment.use(null));
    final sessions = ClaudeSessions(
      configDir: temp.path,
      cacheFile: p.join(temp.path, 'cache.json'),
    );
    // Magpie bridgesid.New, with key bytes 00..1f and the same first ten bytes.
    const bridge = '12345678-1234-4000-8000-c909d168fbd1';
    const personal = '12345678-1234-4000-8000-c909d168fbd0';
    for (final id in [bridge, personal]) {
      writeSession(id, [
        {...user('u', null, 'hello'), 'cwd': temp.path},
      ]);
    }
    Future<List<String>> ids() async => [
      for (final project in await sessions.projects())
        for (final s in project.sessions) s.id,
    ];
    expect(await ids(), unorderedEquals([bridge, personal]));
    final key = File(p.join(temp.path, 'magpie', 'claude-bridge-session-key'))
      ..createSync(recursive: true);
    key.writeAsStringSync(
      '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f\n',
    );
    expect(await ids(), [personal]); // Also applies to cached summaries.
    expect(
      File(p.join(temp.path, 'projects', '-p', '$bridge.jsonl')).existsSync(),
      isTrue,
    );
    key.writeAsStringSync('not a key');
    expect(await ids(), unorderedEquals([bridge, personal]));
  });

  test('falls back to the nearest earlier kept main-chain line when '
      'logicalParentUuid or parentUuid is missing from the file', () async {
    final file = writeSession('broken-compaction', [
      user('u1', null, 'Turn 1'),
      assistant('a1', 'u1', 'Answer 1'),
      // Rewound branch that must stay excluded when walking back from a2.
      user('old-u', 'a1', 'Abandoned'),
      assistant('old-a', 'old-u', 'Abandoned answer'),
      user('u2', 'a1', 'Turn 2'),
      assistant('a2', 'u2', 'Answer 2'),
      // Non-kept and sidechain records right before the broken boundary.
      {'type': 'attachment', 'uuid': 'att1', 'parentUuid': 'a2'},
      {'type': 'progress', 'uuid': 'prog1'},
      assistant('side1', 'a2', 'Subagent reply', sidechain: true),
      compactBoundary('cb1', 'missing-parent-1'),
      user('s1', 'cb1', 'Summary 1'),
      assistant('a3', 's1', 'Answer 3'),
      {'type': 'custom-title', 'customTitle': 'Long session'},
      compactBoundary('cb2', 'missing-parent-2'),
      user('s2', 'cb2', 'Summary 2'),
      assistant('a4', 's2', 'Answer 4'),
      // Dangling regular parentUuid as well.
      user('u5', 'missing-parent-3', 'Turn 5'),
      assistant('a5', 'u5', 'Answer 5'),
    ]);

    const expected = [
      'u1',
      'a1',
      'u2',
      'a2',
      'cb1',
      's1',
      'a3',
      'cb2',
      's2',
      'a4',
      'u5',
      'a5',
    ];

    final full = await ClaudeSessions.read(file.path);
    expect([for (final e in full) e['uuid']], expected);

    final page = await ClaudeSessions.readPage(file.path, turns: 100);
    expect([for (final e in page.entries) e['uuid']], expected);
    expect(page.earlier, isNull);

    // Paging backwards across the broken boundaries still reaches the start.
    final lastPage = await ClaudeSessions.readPage(file.path, turns: 2);
    expect(lastPage.earlier, isNotNull);
    final collected = <Object?>[for (final e in lastPage.entries) e['uuid']];
    var cursor = lastPage.earlier;
    while (cursor != null) {
      final earlier = await ClaudeSessions.readPage(
        file.path,
        turns: 2,
        before: cursor,
      );
      collected.insertAll(0, [for (final e in earlier.entries) e['uuid']]);
      cursor = earlier.earlier;
    }
    expect(collected, expected);

    // Forking also preserves the full recovered branch.
    final sessions = ClaudeSessions(
      cacheFile: p.join(temp.path, 'cache.json'),
      configDir: temp.path,
    );
    final forkedPath = await sessions.fork(
      'broken-compaction',
      'forked-session',
    );
    final forked = await ClaudeSessions.read(forkedPath);
    expect([for (final e in forked) e['uuid']], expected);

    final cutPath = await sessions.fork(
      'broken-compaction',
      'forked-before-boundary',
      before: 'cb2',
    );
    final cut = await ClaudeSessions.read(cutPath);
    expect(
      [for (final e in cut) e['uuid']],
      ['u1', 'a1', 'u2', 'a2', 'cb1', 's1', 'a3'],
    );
  });

  test("a fork tells where Antigravity's session stood after the turns kept, "
      'for that to be forked too', () async {
    Map<String, Object?> agy(String synced, String? step) => {
      'type': 'antigravity-session',
      'agySessionId': 'agy-1',
      'syncedUuid': synced,
      'step': ?step,
      'sessionId': 'with-agy',
    };
    writeSession('with-agy', [
      user('u1', null, 'Turn 1'),
      assistant('a1', 'u1', 'Answer 1'),
      agy('a1', 'step-1'),
      user('u2', 'a1', 'Turn 2'),
      assistant('a2', 'u2', 'Answer 2'),
      // Of an Antigravity that did not tell.
      agy('a2', null),
      user('u3', 'a2', 'Turn 3'),
      assistant('a3', 'u3', 'Answer 3'),
      agy('a3', 'step-7'),
    ]);
    final sessions = ClaudeSessions(
      cacheFile: p.join(temp.path, 'cache.json'),
      configDir: temp.path,
    );
    List<Object?> markers(String path) => [
      for (final line in File(path).readAsLinesSync())
        if (jsonDecode(line) case final Map<String, Object?> entry
            when '${entry['type']}'.startsWith('antigravity'))
          entry,
    ];
    final fork = await sessions.fork('with-agy', 'fork', before: 'u3');
    // Not as its own session: both conversations would go on in it.
    expect(markers(fork), [
      {...agy('a1', 'step-1'), 'type': 'antigravity-fork', 'sessionId': 'fork'},
    ]);
    // Nor is it lost when that one is forked before a word is said in it.
    final again = await sessions.fork('fork', 'again');
    expect(markers(again), [
      {
        ...agy('a1', 'step-1'),
        'type': 'antigravity-fork',
        'sessionId': 'again',
      },
    ]);
  });

  test('stops at an explicit null parentUuid instead of crossing into an '
      'earlier branch', () async {
    final file = writeSession('second-root', [
      user('u1', null, 'Old root'),
      assistant('a1', 'u1', 'Old answer'),
      user('u2', null, 'New root'),
      assistant('a2', 'u2', 'New answer'),
    ]);

    final full = await ClaudeSessions.read(file.path);
    expect([for (final e in full) e['uuid']], ['u2', 'a2']);

    final page = await ClaudeSessions.readPage(file.path, turns: 10);
    expect([for (final e in page.entries) e['uuid']], ['u2', 'a2']);
  });

  test('lists sessions started with agent-message, angle-bracket text, '
      'custom titles, or argument-less commands with replies', () async {
    final cwd = Directory(p.join(temp.path, 'workspace'))..createSync();
    final cachePath = p.join(temp.path, 'cache.json');

    Map<String, Object?> userAt(
      String uuid,
      Object content, {
      String? parent,
    }) => {
      'type': 'user',
      'uuid': uuid,
      'parentUuid': parent,
      'cwd': cwd.path,
      'timestamp': '2026-11-27T08:00:00.000Z',
      'message': {'role': 'user', 'content': content},
    };
    Map<String, Object?> assistantAt(
      String uuid,
      String text, {
      String? parent,
      String model = 'claude-sonnet-4-6',
    }) => {
      'type': 'assistant',
      'uuid': uuid,
      'parentUuid': parent,
      'cwd': cwd.path,
      'timestamp': '2026-11-27T08:01:00.000Z',
      'message': {
        'role': 'assistant',
        'model': model,
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
    };

    // 1. Handed from another conversation with <agent-message> + reminder.
    final handedFile = writeSession('handed', [
      userAt('u1', [
        {
          'type': 'text',
          'text':
              '<system-reminder>This message comes from another conversation.'
              '</system-reminder>',
        },
        {
          'type': 'text',
          'text':
              '<agent-message from="Coordinator" session="s0">\n'
              'Audit the cache layer\nDetails follow\n'
              '</agent-message>',
        },
      ]),
      assistantAt('a1', 'Starting audit.', parent: 'u1'),
      userAt(
        'u2',
        '<agent-message from="Coordinator">Follow up</agent-message>',
        parent: 'a1',
      ),
      assistantAt('a2', 'Done.', parent: 'u2'),
    ]);

    // 2. Plain user text starting with angle brackets (not a CLI wrapper).
    writeSession('xml-text', [userAt('u1', '<task>Check the build</task>')]);

    // 3. Command caveat / argument-less command with a manual custom-title.
    writeSession('named-caveat', [
      userAt('u1', '<local-command-caveat>Caveat</local-command-caveat>'),
      userAt(
        'u2',
        '<command-message>review</command-message>\n'
            '<command-name>/review</command-name>\n'
            '<command-args></command-args>',
      ),
      {'type': 'custom-title', 'customTitle': 'My renamed session'},
    ]);

    // 4. Argument-less slash command with a real assistant reply, no title.
    final cmdFile = writeSession('cmd-replied', [
      userAt(
        'u1',
        '<command-message>review</command-message>\n'
            '<command-name>/review</command-name>\n'
            '<command-args></command-args>',
      ),
    ]);

    // 5. Isolated local command with only a synthetic reply: still omitted.
    writeSession('local-only', [
      userAt(
        'u1',
        '<command-name>/context</command-name>\n<command-args></command-args>',
      ),
      assistantAt('a1', 'Context usage', model: '<synthetic>'),
    ]);

    // Pre-populate a stale v5 cache where handed had prompt: null to verify
    // the version bump forces a rescan.
    final stat = handedFile.statSync();
    File(cachePath).writeAsStringSync(
      jsonEncode({
        'version': 5,
        'root': p.join(temp.path, 'projects'),
        'files': {
          handedFile.path: {
            'size': stat.size,
            'modified': stat.modified.microsecondsSinceEpoch,
            'scanned': stat.size,
            'mark': '',
            'cwd': cwd.path,
            'prompt': null,
            'named': null,
            'generated': null,
            'said': null,
          },
        },
      }),
    );

    final sessions = ClaudeSessions(cacheFile: cachePath, configDir: temp.path);

    Future<Map<String, String>> titles() async {
      final projects = await sessions.projects();
      return {for (final s in projects.single.sessions) s.id: s.title};
    }

    // Before cmd-replied receives an assistant reply, it is not listed yet.
    expect(await titles(), {
      'handed': 'Audit the cache layer',
      'xml-text': '<task>Check the build</task>',
      'named-caveat': 'My renamed session',
    });

    // Once an assistant reply is appended, incremental readOn surfaces it.
    cmdFile.writeAsStringSync(
      '\n${jsonEncode(assistantAt('a1', 'Looks good.'))}',
      mode: FileMode.append,
    );
    expect(await titles(), {
      'handed': 'Audit the cache layer',
      'xml-text': '<task>Check the build</task>',
      'named-caveat': 'My renamed session',
      'cmd-replied': '/review',
    });

    // <agent-message> turns count as turn boundaries when paging.
    final lastTurn = await ClaudeSessions.readPage(handedFile.path, turns: 1);
    expect([for (final e in lastTurn.entries) e['uuid']], ['u2', 'a2']);
    expect(lastTurn.earlier, 'u2');
  });

  test('matches symlink and physical project paths and deduplicates sessions', () async {
    final base = Directory(temp.resolveSymbolicLinksSync());
    final physical = Directory(p.join(base.path, 'volume3', 'homes', 'lc'))
      ..createSync(recursive: true);
    final linkA = Link(p.join(base.path, 'var', 'services', 'homes', 'lc'))
      ..parent.createSync(recursive: true)
      ..createSync(physical.path);
    final linkB = Link(p.join(base.path, 'alt-home'))
      ..createSync(physical.path);

    void writeAt(
      String folder,
      String id,
      String cwd,
      String text,
      String timestamp,
    ) {
      File(p.join(temp.path, 'projects', folder, '$id.jsonl'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '${jsonEncode({
            'type': 'user',
            'uuid': 'u-$id',
            'sessionId': id,
            'cwd': cwd,
            'timestamp': timestamp,
            'message': {'role': 'user', 'content': text},
          })}\n',
        );
    }

    writeAt(
      '-volume3-homes-lc',
      'from-physical',
      physical.path,
      'Old physical session',
      '2026-11-01T10:00:00.000Z',
    );
    writeAt(
      '-volume3-homes-lc',
      'shared-id',
      physical.path,
      'Stale copy',
      '2026-11-02T10:00:00.000Z',
    );
    writeAt(
      '-var-services-homes-lc',
      'shared-id',
      linkA.path,
      'Newer copy',
      '2026-11-03T10:00:00.000Z',
    );
    writeAt(
      '-var-services-homes-lc',
      'from-symlink',
      linkA.path,
      'Symlink session',
      '2026-11-04T10:00:00.000Z',
    );

    final sessions = ClaudeSessions(
      cacheFile: p.join(temp.path, 'cache.json'),
      configDir: temp.path,
    );
    final projects = await sessions.projects();
    final byPath = {for (final proj in projects) proj.path: proj};

    // Physical path omits realPath; symlink path populates it and round-trips.
    expect(byPath[physical.path]?.realPath, isNull);
    expect(byPath[physical.path]?.toJson().containsKey('realPath'), isFalse);
    expect(byPath[linkA.path]?.realPath, physical.path);
    final roundTripped = ClaudeProjectSummary.fromJson(
      byPath[linkA.path]!.toJson(),
    );
    expect(roundTripped.realPath, physical.path);

    final storage = ClaudeStorage(
      configDir: temp.path,
      cacheFile: p.join(temp.path, 'cache.json'),
    );
    for (final opened in [linkA.path, physical.path, linkB.path]) {
      final listed = await storage.sessionsIn(opened);
      expect(
        [for (final s in listed) s.id],
        ['from-symlink', 'shared-id', 'from-physical'],
      );
      expect(listed[1].title, 'Newer copy');
      expect(listed.every((s) => s.cwd == opened), isTrue);
    }
  });

  test(
    'delete skips unreadable claude-* temp directories from other users',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'baocode-delete-perm-',
      );
      final foreignUser = Directory(p.join(root.path, 'tmp', 'claude-0'))
        ..createSync(recursive: true);
      addTearDown(() async {
        if (!Platform.isWindows) {
          Process.runSync('chmod', ['700', foreignUser.path]);
        }
        if (root.existsSync()) await root.delete(recursive: true);
      });

      final config = p.join(root.path, 'config');
      final temp = p.join(root.path, 'tmp');
      const id = '11111111-2222-4333-8444-555555555555';
      final sessionFile = File(p.join(config, 'projects', '-proj', '$id.jsonl'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{"type":"user"}\n');
      final ownTaskDir = Directory(
        p.join(temp, 'claude-1000', '-proj', id, 'tasks'),
      )..createSync(recursive: true);
      File(p.join(foreignUser.path, 'secret')).createSync();
      Process.runSync('chmod', ['000', foreignUser.path]);

      final sessions = ClaudeSessions(
        cacheFile: p.join(root.path, 'cache.json'),
        configDir: config,
        tempDir: temp,
      );
      await sessions.delete(id);

      expect(sessionFile.existsSync(), isFalse);
      expect(ownTaskDir.existsSync(), isFalse);
    },
    skip: Platform.isWindows ? 'POSIX directory permissions only' : false,
  );
}
