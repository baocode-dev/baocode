import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:bao_remote/local.dart' show ClaudeEnvironment;
import 'package:bao_remote/server.dart';
import 'package:baocode/remote/remote_session_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeSessionClient extends RemoteClient {
  _FakeSessionClient() : super(_makePeer());

  static RpcPeer _makePeer() {
    final incoming = StreamController<String>.broadcast();
    return RpcPeer(incoming.stream, (_) {});
  }

  Future<({String file, String text, bool truncated})?> Function(
    String cwd,
    String sessionId, {
    int? maxBytes,
  })?
  onReadRaw;
  Future<bool> Function(
    String cwd,
    String sessionId,
    List<String> lines, {
    bool replace,
  })?
  onAppend;

  int? lastReadMaxBytes;
  final List<bool> appendReplaces = [];

  @override
  Future<({String file, String text, bool truncated})?> claudeReadRaw(
    String cwd,
    String sessionId, {
    int? maxBytes,
  }) async {
    lastReadMaxBytes = maxBytes;
    return onReadRaw?.call(cwd, sessionId, maxBytes: maxBytes);
  }

  @override
  Future<bool> claudeAppend(
    String cwd,
    String sessionId,
    List<String> lines, {
    bool replace = false,
  }) async {
    appendReplaces.add(replace);
    return onAppend?.call(cwd, sessionId, lines, replace: replace) ?? true;
  }
}

void main() {
  test(
    'hydrates chain and extras without writing to local disk or re-appending',
    () async {
      final client = _FakeSessionClient();
      final appended = <List<String>>[];
      client.onReadRaw = (cwd, id, {maxBytes}) async {
        expect(cwd, '/srv/app');
        expect(id, 'sess-1');
        expect(maxBytes, RemoteSessionStore.defaultMaxBytes);
        return (
          file: '/home/dev/.claude/projects/-srv-app/sess-1.jsonl',
          truncated: false,
          text: [
            jsonEncode({
              'type': 'user',
              'uuid': 'u1',
              'parentUuid': null,
              'cwd': '/srv/app',
              'message': {'role': 'user', 'content': 'Hello'},
            }),
            jsonEncode({
              'type': 'assistant',
              'uuid': 'a1',
              'parentUuid': 'u1',
              'cwd': '/srv/app',
              'message': {
                'role': 'assistant',
                'content': [
                  {'type': 'text', 'text': 'Hi!'},
                ],
              },
            }),
            jsonEncode({
              'type': 'kernel-session',
              'kernelId': 'codex',
              'remoteSessionId': 'cx-42',
            }),
          ].join('\n'),
        );
      };
      client.onAppend = (cwd, id, lines, {replace = false}) async {
        appended.add(List<String>.of(lines));
        return true;
      };

      final store = await RemoteSessionStore.open(
        client: client,
        remoteCwd: '/srv/app',
        sessionId: 'sess-1',
      );
      await store.flush();

      expect(store.file, isNull);
      expect(store.truncated, isFalse);
      expect(
        store.remoteFile,
        '/home/dev/.claude/projects/-srv-app/sess-1.jsonl',
      );
      expect(store.cwd, '/srv/app');
      expect(store.chain.map((e) => e['uuid']).toList(), ['u1', 'a1']);
      expect(store.leaf, 'a1');
      expect(store.contains('u1'), isTrue);
      expect(store['a1']?['uuid'], 'a1');
      expect(store.extras, hasLength(1));
      expect(store.extras.single['remoteSessionId'], 'cx-42');
      expect(appended, isEmpty);
    },
  );

  test(
    'serializes concurrent appends in order and flush waits for completion',
    () async {
      final client = _FakeSessionClient();
      final firstGate = Completer<void>();
      var inFlight = 0;
      var maxInFlight = 0;
      final receivedLines = <String>[];
      var callCount = 0;

      client.onAppend = (cwd, id, lines, {replace = false}) async {
        callCount++;
        inFlight++;
        if (inFlight > maxInFlight) maxInFlight = inFlight;
        if (callCount == 1) {
          await firstGate.future;
        }
        receivedLines.addAll(lines);
        inFlight--;
        return true;
      };

      final store = await RemoteSessionStore.open(
        client: client,
        remoteCwd: '/srv/app',
        sessionId: 'sess-2',
      );

      store.append({
        'type': 'user',
        'uuid': 'u1',
        'message': {'role': 'user', 'content': 'one'},
      });
      store.append({
        'type': 'assistant',
        'uuid': 'a1',
        'message': {'role': 'assistant', 'content': 'two'},
      });
      store.note({'type': 'custom-title', 'customTitle': 'My Title'});

      var flushed = false;
      final flushFuture = store.flush().then((_) => flushed = true);
      await Future<void>.delayed(Duration.zero);
      expect(flushed, isFalse);
      expect(inFlight, 1);

      firstGate.complete();
      await flushFuture;

      expect(flushed, isTrue);
      expect(callCount, 2);
      expect(maxInFlight, 1);
      expect(client.appendReplaces, everyElement(isFalse));
      expect(receivedLines, hasLength(3));
      final decoded = receivedLines
          .map((line) => (jsonDecode(line) as Map).cast<String, Object?>())
          .toList();
      expect(decoded[0]['uuid'], 'u1');
      expect(decoded[0]['cwd'], '/srv/app');
      expect(decoded[1]['uuid'], 'a1');
      expect(decoded[1]['parentUuid'], 'u1');
      expect(decoded[2]['type'], 'custom-title');
      expect(decoded[2]['customTitle'], 'My Title');
    },
  );

  test('falls back to empty store on claudeReadRaw error', () async {
    final client = _FakeSessionClient();
    client.onReadRaw = (_, _, {maxBytes}) async =>
        throw const RemoteException('boom', code: RpcError.internalError);

    final store = await RemoteSessionStore.open(
      client: client,
      remoteCwd: '/srv/app',
      sessionId: 'sess-err',
    );
    expect(store.chain, isEmpty);
    expect(store.unsupported, isFalse);
  });

  test(
    'stops retrying appends after methodNotFound (false or RpcError)',
    () async {
      final client = _FakeSessionClient();
      var calls = 0;
      client.onAppend = (_, _, _, {replace = false}) async {
        calls++;
        return false;
      };

      final store = await RemoteSessionStore.open(
        client: client,
        remoteCwd: '/srv/app',
        sessionId: 'sess-old',
      );
      store.append({
        'type': 'user',
        'uuid': 'u1',
        'message': {'content': 'a'},
      });
      await store.flush();
      expect(calls, 1);
      expect(store.unsupported, isTrue);

      store.append({
        'type': 'user',
        'uuid': 'u2',
        'message': {'content': 'b'},
      });
      store.note({'type': 'custom-title', 'customTitle': 'ignored'});
      await store.flush();
      expect(calls, 1);
      expect(store.chain, hasLength(2));
    },
  );

  test(
    'flush completes without spinning when the peer is already closed',
    () async {
      final client = _FakeSessionClient();
      var calls = 0;
      client.onAppend = (_, _, _, {replace = false}) async {
        calls++;
        return true;
      };
      client.peer.close();

      final store = await RemoteSessionStore.open(
        client: client,
        remoteCwd: '/srv/app',
        sessionId: 'sess-closed',
      );
      store.append({
        'type': 'user',
        'uuid': 'u1',
        'message': {'role': 'user', 'content': 'after close'},
      });
      await store.flush().timeout(const Duration(seconds: 2));
      expect(calls, 0);
    },
  );

  test(
    'flush settles cleanly when the peer closes mid-drain with queued lines',
    () async {
      final client = _FakeSessionClient();
      final firstGate = Completer<void>();
      var calls = 0;
      client.onAppend = (_, _, _, {replace = false}) async {
        calls++;
        await firstGate.future;
        throw const RemoteException('peer closed');
      };

      final store = await RemoteSessionStore.open(
        client: client,
        remoteCwd: '/srv/app',
        sessionId: 'sess-mid-close',
      );
      store.append({
        'type': 'user',
        'uuid': 'u1',
        'message': {'role': 'user', 'content': 'first'},
      });
      store.append({
        'type': 'assistant',
        'uuid': 'a1',
        'message': {'role': 'assistant', 'content': 'queued'},
      });

      final flushFuture = store.flush();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);

      client.peer.close();
      firstGate.complete();
      await flushFuture.timeout(const Duration(seconds: 2));
      expect(calls, 1);

      store.writeLine('{"type":"assistant"}');
      await store.flush().timeout(const Duration(seconds: 2));
      expect(calls, 1);
    },
  );

  test('does not persist when persist is false', () async {
    final client = _FakeSessionClient();
    var calls = 0;
    client.onAppend = (_, _, _, {replace = false}) async {
      calls++;
      return true;
    };

    final store = await RemoteSessionStore.open(
      client: client,
      remoteCwd: '/srv/app',
      sessionId: 'sess-ephemeral',
      persist: false,
    );
    store.append({
      'type': 'user',
      'uuid': 'u1',
      'message': {'content': 'a'},
    });
    await store.flush();
    expect(calls, 0);
  });

  test(
    'swallows transient append error and continues persisting later lines',
    () async {
      final client = _FakeSessionClient();
      var calls = 0;
      final persisted = <String>[];
      client.onAppend = (_, _, lines, {replace = false}) async {
        calls++;
        if (calls == 1) throw const RemoteException('temporary');
        persisted.addAll(lines);
        return true;
      };

      final store = await RemoteSessionStore.open(
        client: client,
        remoteCwd: '/srv/app',
        sessionId: 'sess-retry',
      );
      store.append({
        'type': 'user',
        'uuid': 'u1',
        'message': {'content': 'first'},
      });
      await store.flush();
      expect(store.unsupported, isFalse);

      store.append({
        'type': 'user',
        'uuid': 'u2',
        'message': {'content': 'second'},
      });
      await store.flush();
      expect(persisted, hasLength(1));
      expect((jsonDecode(persisted.single) as Map)['uuid'], 'u2');
    },
  );

  test('recovers active chain cleanly when truncated head entry has missing parentUuid', () async {
    final client = _FakeSessionClient();
    client.onReadRaw = (cwd, id, {maxBytes}) async => (
      file: '/srv/sess-trunc.jsonl',
      truncated: true,
      text: [
        // Earliest surviving entry points to truncated ancestor `a98`.
        jsonEncode({
          'type': 'user',
          'uuid': 'u99',
          'parentUuid': 'a98',
          'message': {'role': 'user', 'content': 'Turn 99'},
        }),
        jsonEncode({
          'type': 'assistant',
          'uuid': 'a99',
          'parentUuid': 'u99',
          'message': {'role': 'assistant', 'content': 'Reply 99'},
        }),
        jsonEncode({
          'type': 'user',
          'uuid': 'u100',
          'parentUuid': 'a99',
          'message': {'role': 'user', 'content': 'Turn 100'},
        }),
        jsonEncode({
          'type': 'assistant',
          'uuid': 'a100',
          'parentUuid': 'u100',
          'message': {'role': 'assistant', 'content': 'Reply 100'},
        }),
      ].join('\n'),
    );

    final store = await RemoteSessionStore.open(
      client: client,
      remoteCwd: '/srv/app',
      sessionId: 'sess-trunc',
    );

    expect(store.truncated, isTrue);
    expect(store.chain.map((e) => e['uuid']).toList(), [
      'u99',
      'a99',
      'u100',
      'a100',
    ]);
    expect(store.leaf, 'a100');

    // Rewinding all the way to the first loaded tail entry preserves the
    // truncated parentUuid (`a98`) as leaf so the next append stays linked to
    // the pre-tail ancestor instead of writing `parentUuid: null`.
    expect(store.rewindTo('u99'), isTrue);
    expect(store.chain, isEmpty);
    expect(store.leaf, 'a98');
    final appended = store.append({
      'type': 'user',
      'uuid': 'u99-retry',
      'message': {'role': 'user', 'content': 'Retry 99'},
    });
    expect(appended['parentUuid'], 'a98');
    expect(store.leaf, 'u99-retry');
    await store.flush();
    expect(client.appendReplaces, everyElement(isFalse));
  });

  test('does not stitch abandoned sibling branch when rewind fork point sits before truncated head', () async {
    final client = _FakeSessionClient();
    client.onReadRaw = (cwd, id, {maxBytes}) async => (
      file: '/srv/sess-branch.jsonl',
      truncated: true,
      text: [
        // Abandoned branch off truncated ancestor `a50`.
        jsonEncode({
          'type': 'user',
          'uuid': 'u51-old',
          'parentUuid': 'a50',
          'message': {'role': 'user', 'content': 'Old branch'},
        }),
        jsonEncode({
          'type': 'assistant',
          'uuid': 'a51-old',
          'parentUuid': 'u51-old',
          'message': {'role': 'assistant', 'content': 'Old answer'},
        }),
        // Active rewound branch off the same truncated ancestor `a50`.
        jsonEncode({
          'type': 'user',
          'uuid': 'u51-new',
          'parentUuid': 'a50',
          'message': {'role': 'user', 'content': 'New branch'},
        }),
        jsonEncode({
          'type': 'assistant',
          'uuid': 'a51-new',
          'parentUuid': 'u51-new',
          'message': {'role': 'assistant', 'content': 'New answer'},
        }),
      ].join('\n'),
    );

    final store = await RemoteSessionStore.open(
      client: client,
      remoteCwd: '/srv/app',
      sessionId: 'sess-branch',
    );

    expect(store.truncated, isTrue);
    expect(store.chain.map((e) => e['uuid']).toList(), ['u51-new', 'a51-new']);
    expect(store.leaf, 'a51-new');
    // Rewinding to u51-new still preserves `a50` as parent.
    expect(store.rewindTo('u51-new'), isTrue);
    expect(store.leaf, 'a50');
  });

  test('defensively slices oversized payload from legacy server off the UI isolate', () async {
    final client = _FakeSessionClient();
    final lines = <String>[];
    String? prev;
    for (var i = 0; i < 400; i++) {
      final uuid = 'm-$i';
      lines.add(
        jsonEncode({
          'type': i.isEven ? 'user' : 'assistant',
          'uuid': uuid,
          'parentUuid': prev,
          'message': {
            'role': i.isEven ? 'user' : 'assistant',
            'content': 'entry-$i-${'x' * 600}',
          },
        }),
      );
      prev = uuid;
    }
    final hugeText = '${lines.join('\n')}\n';
    expect(hugeText.length, greaterThan(200 * 1024));

    // Legacy server ignores `maxBytes` and returns the full transcript with
    // `truncated: false`.
    client.onReadRaw = (cwd, id, {maxBytes}) async =>
        (file: '/srv/legacy.jsonl', truncated: false, text: hugeText);

    final store = await RemoteSessionStore.open(
      client: client,
      remoteCwd: '/srv/app',
      sessionId: 'sess-legacy',
      maxBytes: 4096,
    );

    expect(store.truncated, isTrue);
    expect(store.chain.length, lessThan(20));
    expect(store.chain.isNotEmpty, isTrue);
    expect(store.leaf, 'm-399');
  });

  test('stops cleanly at truncated boundary without stitching abandoned branch when neither fork point nor old branch root is in tail', () async {
    final client = _FakeSessionClient();
    client.onReadRaw = (cwd, id, {maxBytes}) async => (
      file: '/srv/sess-cross-branch.jsonl',
      truncated: true,
      text: [
        // Abandoned branch tail (`a2->u3->a3`); both fork point `a1` and old
        // branch root `u2` were truncated off before the window.
        jsonEncode({
          'type': 'assistant',
          'uuid': 'a2',
          'parentUuid': 'u2',
          'message': {'role': 'assistant', 'content': 'abandoned a2'},
        }),
        jsonEncode({
          'type': 'user',
          'uuid': 'u3',
          'parentUuid': 'a2',
          'message': {'role': 'user', 'content': 'abandoned u3'},
        }),
        jsonEncode({
          'type': 'assistant',
          'uuid': 'a3',
          'parentUuid': 'u3',
          'message': {'role': 'assistant', 'content': 'abandoned a3'},
        }),
        // Active rewound branch rooted at truncated `a1` (no sibling with
        // `parentUuid == 'a1'` exists in the tail).
        jsonEncode({
          'type': 'user',
          'uuid': 'u2_new',
          'parentUuid': 'a1',
          'message': {'role': 'user', 'content': 'new turn'},
        }),
        jsonEncode({
          'type': 'assistant',
          'uuid': 'a2_new',
          'parentUuid': 'u2_new',
          'message': {'role': 'assistant', 'content': 'new reply'},
        }),
      ].join('\n'),
    );

    final store = await RemoteSessionStore.open(
      client: client,
      remoteCwd: '/srv/app',
      sessionId: 'sess-cross-branch',
    );

    expect(store.truncated, isTrue);
    expect(store.chain.map((e) => e['uuid']).toList(), ['u2_new', 'a2_new']);
    expect(store.truncatedParentUuid, 'a1');
    expect(store.leaf, 'a2_new');
    expect(store.rewindTo('u2_new'), isTrue);
    expect(store.leaf, 'a1');
  });

  test('legacy server fallback enforces UTF-8 byte budget for multi-byte CJK payloads', () async {
    final client = _FakeSessionClient();
    final lines = <String>[];
    String? prev;
    for (var i = 0; i < 12; i++) {
      final uuid = 'zh-$i';
      lines.add(
        jsonEncode({
          'type': i.isEven ? 'user' : 'assistant',
          'uuid': uuid,
          'parentUuid': prev,
          'message': {
            'role': i.isEven ? 'user' : 'assistant',
            'content': '中文测试消息编号$i${'汉' * 120}',
          },
        }),
      );
      prev = uuid;
    }
    final payload = '${lines.join('\n')}\n';
    // Choose `maxBytes` strictly larger than UTF-16 `payload.length` yet
    // strictly smaller than actual UTF-8 byte length (~2.5x larger for CJK).
    final utf16Len = payload.length;
    final utf8Len = utf8.encode(payload).length;
    final maxBytes = utf16Len + ((utf8Len - utf16Len) ~/ 2);
    expect(maxBytes, greaterThan(utf16Len));
    expect(maxBytes, lessThan(utf8Len));

    client.onReadRaw = (cwd, id, {maxBytes}) async =>
        (file: '/srv/legacy-cjk.jsonl', truncated: false, text: payload);

    final store = await RemoteSessionStore.open(
      client: client,
      remoteCwd: '/srv/app',
      sessionId: 'sess-legacy-cjk',
      maxBytes: maxBytes,
    );

    expect(store.truncated, isTrue);
    expect(store.chain.length, lessThan(lines.length));
    expect(store.chain.isNotEmpty, isTrue);
    expect(store.leaf, 'zh-11');
    for (final entry in store.chain) {
      expect(jsonEncode(entry), isNot(contains('\uFFFD')));
    }
  });

  test('end-to-end: tail-hydrated RemoteSessionStore appends without overwriting remote prefix history', () async {
    final dataDir = Directory.systemTemp.createTempSync('rss-data-');
    final workDir = Directory.systemTemp.createTempSync('rss-work-');
    final homeDir = Directory.systemTemp.createTempSync('rss-home-');
    ClaudeEnvironment.use({
      'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
      'HOME': homeDir.path,
      'SHELL': '/bin/sh',
    });
    final toServer = StreamController<String>();
    final toClient = StreamController<String>();
    final server = RemoteServer(
      RpcPeer(toServer.stream, toClient.add),
      dataDir: dataDir.path,
    );
    final client = RemoteClient(RpcPeer(toClient.stream, toServer.add));
    addTearDown(() async {
      await server.shutdown();
      client.peer.close();
      ClaudeEnvironment.use(null);
      for (final d in [dataDir, workDir, homeDir]) {
        if (d.existsSync()) d.deleteSync(recursive: true);
      }
    });

    // Seed remote transcript with 40 turns (~80 KB) so a 4 KiB tail window
    // truncates the first ~38 turns.
    final initialLines = <String>[];
    String? prev;
    for (var i = 0; i < 40; i++) {
      final uuid = 'turn-$i';
      initialLines.add(
        jsonEncode({
          'type': i.isEven ? 'user' : 'assistant',
          'uuid': uuid,
          'parentUuid': prev,
          'cwd': workDir.path,
          'message': {
            'role': i.isEven ? 'user' : 'assistant',
            'content': '历史记录-$i-${'P' * 1800}',
          },
        }),
      );
      prev = uuid;
    }
    expect(
      await client.claudeAppend(workDir.path, 'sess-e2e-big', initialLines),
      isTrue,
    );

    final store = await RemoteSessionStore.open(
      client: client,
      remoteCwd: workDir.path,
      sessionId: 'sess-e2e-big',
      maxBytes: 4096,
    );

    expect(store.truncated, isTrue);
    expect(store.chain.length, lessThan(initialLines.length));
    expect(store.chain.isNotEmpty, isTrue);
    expect(store.leaf, 'turn-39');

    // Append a new turn, add a note, and also test rewind-to-tail-head + append.
    final newTurn = store.append({
      'type': 'user',
      'uuid': 'turn-40',
      'message': {'role': 'user', 'content': 'New message after tail open'},
    });
    expect(newTurn['parentUuid'], 'turn-39');
    store.note({
      'type': 'kernel-session',
      'kernelId': 'antigravity',
      'remoteSessionId': 'agy-99',
      'syncedUuid': 'turn-40',
    });
    await store.flush();

    // Verify full remote file via unlimited read: 100% of the initial 40
    // prefix lines remain intact, followed by the newly appended lines!
    final fullAfter = (await client.claudeReadRaw(
      workDir.path,
      'sess-e2e-big',
    ))!;
    expect(fullAfter.truncated, isFalse);
    final allLines = const LineSplitter()
        .convert(fullAfter.text)
        .where((l) => l.trim().isNotEmpty)
        .toList();
    expect(allLines.length, initialLines.length + 2);
    for (var i = 0; i < initialLines.length; i++) {
      expect(allLines[i], initialLines[i], reason: 'prefix line $i intact');
    }
    final appendedTurn =
        jsonDecode(allLines[initialLines.length]) as Map<String, Object?>;
    expect(appendedTurn['uuid'], 'turn-40');
    expect(appendedTurn['parentUuid'], 'turn-39');
    final appendedNote =
        jsonDecode(allLines[initialLines.length + 1]) as Map<String, Object?>;
    expect(appendedNote['type'], 'kernel-session');
    expect(appendedNote['remoteSessionId'], 'agy-99');
  });
}
