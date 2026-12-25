import 'dart:async';
import 'dart:convert';

import 'package:bao_remote/client.dart';
import 'package:baocode/remote/remote_session_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeSessionClient extends RemoteClient {
  _FakeSessionClient() : super(_makePeer());

  static RpcPeer _makePeer() {
    final incoming = StreamController<String>.broadcast();
    return RpcPeer(incoming.stream, (_) {});
  }

  Future<({String file, String text})?> Function(String cwd, String sessionId)?
  onReadRaw;
  Future<bool> Function(
    String cwd,
    String sessionId,
    List<String> lines, {
    bool replace,
  })?
  onAppend;

  @override
  Future<({String file, String text})?> claudeReadRaw(
    String cwd,
    String sessionId,
  ) async => onReadRaw?.call(cwd, sessionId);

  @override
  Future<bool> claudeAppend(
    String cwd,
    String sessionId,
    List<String> lines, {
    bool replace = false,
  }) async =>
      onAppend?.call(cwd, sessionId, lines, replace: replace) ?? true;
}

void main() {
  test('hydrates chain and extras without writing to local disk or re-appending', () async {
    final client = _FakeSessionClient();
    final appended = <List<String>>[];
    client.onReadRaw = (cwd, id) async {
      expect(cwd, '/srv/app');
      expect(id, 'sess-1');
      return (
        file: '/home/dev/.claude/projects/-srv-app/sess-1.jsonl',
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
    expect(
      store.remoteFile,
      '/home/dev/.claude/projects/-srv-app/sess-1.jsonl',
    );
    expect(store.cwd, '/srv/app');
    expect(store.chain.map((e) => e['uuid']).toList(), ['u1', 'a1']);
    expect(store.leaf, 'a1');
    expect(store.extras, hasLength(1));
    expect(store.extras.single['remoteSessionId'], 'cx-42');
    expect(appended, isEmpty);
  });

  test('serializes concurrent appends in order and flush waits for completion', () async {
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
    expect(maxInFlight, 1);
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
  });

  test('falls back to empty store on claudeReadRaw error', () async {
    final client = _FakeSessionClient();
    client.onReadRaw = (_, _) async =>
        throw const RemoteException('boom', code: RpcError.internalError);

    final store = await RemoteSessionStore.open(
      client: client,
      remoteCwd: '/srv/app',
      sessionId: 'sess-err',
    );
    expect(store.chain, isEmpty);
    expect(store.unsupported, isFalse);
  });

  test('stops retrying appends after methodNotFound (false or RpcError)', () async {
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
    store.append({'type': 'user', 'uuid': 'u1', 'message': {'content': 'a'}});
    await store.flush();
    expect(calls, 1);
    expect(store.unsupported, isTrue);

    store.append({'type': 'user', 'uuid': 'u2', 'message': {'content': 'b'}});
    store.note({'type': 'custom-title', 'customTitle': 'ignored'});
    await store.flush();
    expect(calls, 1);
    expect(store.chain, hasLength(2));
  });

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
    store.append({'type': 'user', 'uuid': 'u1', 'message': {'content': 'a'}});
    await store.flush();
    expect(calls, 0);
  });

  test('swallows transient append error and continues persisting later lines', () async {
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
    store.append({'type': 'user', 'uuid': 'u1', 'message': {'content': 'first'}});
    await store.flush();
    expect(store.unsupported, isFalse);

    store.append({'type': 'user', 'uuid': 'u2', 'message': {'content': 'second'}});
    await store.flush();
    expect(persisted, hasLength(1));
    expect((jsonDecode(persisted.single) as Map)['uuid'], 'u2');
  });
}
