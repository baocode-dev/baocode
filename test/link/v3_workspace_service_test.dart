import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_link/bao_link.dart';
import 'package:bao_link/blob.dart' hide bytesToHex, hexToBytes;
import 'package:bao_link/mesh.dart';
import 'package:bao_link/sync.dart' hide bytesToHex;
import 'package:bao_link/v3.dart';
// ignore: depend_on_referenced_packages
import 'package:bao_proto/bao_proto.dart' as proto;
import 'package:bao_screen/bao_screen.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/link/chat_codec.dart';
import 'package:baocode/link/screen_host_service.dart';
import 'package:baocode/link/v3_workspace_service.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _decodeJson(Uint8List bytes) =>
    jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;

Uint8List _encodeJson(Map<String, Object?> map) =>
    Uint8List.fromList(utf8.encode(jsonEncode(map)));

Uint8List _opId(int byte) => Uint8List.fromList(List<int>.filled(16, byte));

Future<Map<String, Object?>> _rpcJson(
  V3Peer client,
  String method,
  Map<String, Object?> params, {
  Uint8List? clientOpId,
}) async {
  final res = await client.callRpc(
    method,
    _encodeJson(params),
    clientOpId: clientOpId,
  );
  return _decodeJson(res.payload);
}

void main() {
  late Directory tempDir;
  late Workspace workspace;
  late V3BlobScopeAuthorizer blobAuthorizer;
  late CasBlobStore blobStore;
  late SyncHub syncHub;
  late MeshPolicyStore policyStore;
  late AuthGuard authGuard;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('baocode_v3_ws_');
    late final KernelDescriptor dummyDescriptor;
    dummyDescriptor = KernelDescriptor(
      id: 'dummy',
      label: 'Dummy',
      icon: Icons.smart_toy_outlined,
      description: '',
      create: (_) => _DummyKernel(dummyDescriptor),
    );
    workspace = Workspace(
      projects: const [Project('demo', '/demo')],
      kernels: [dummyDescriptor],
    );
    blobAuthorizer = V3BlobScopeAuthorizer();
    blobStore = CasBlobStore(
      rootDir: Directory('${tempDir.path}/cas'),
      authorizer: blobAuthorizer,
      poolQuotas: const {
        BlobPool.avatarsIcons: 10 * 1024 * 1024,
        BlobPool.chatMedia: 20 * 1024 * 1024,
      },
    );
    await blobStore.init();
    syncHub = SyncHub();
    policyStore = MeshPolicyStore();
    authGuard = AuthGuard(store: policyStore);
  });

  tearDown(() async {
    await blobStore.close();
    workspace.dispose();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  String devId(String ch) => ch * 64;

  void grantPeerScopes(String peerId, {bool interact = true}) {
    policyStore.grant(peerId, CapabilityGrant(scope: MeshScope.sessionRead));
    if (interact) {
      policyStore.grant(
        peerId,
        CapabilityGrant(scope: MeshScope.sessionInteract),
      );
    }
  }

  test('ChatCodecV3 offloads images, >4KiB outputs, >80-line diffs, deep '
      'subagents, and avatars to CAS with >=70% reduction', () async {
    final pngBytes = Uint8List.fromList(
      List<int>.generate(96 * 1024, (i) => i % 251),
    );
    final bigOutput = List<String>.generate(
      200,
      (i) => 'output line $i: ${'x' * 80}',
    ).join('\n');
    final bigDiff = CodeDiffItem(
      fileName: 'big.dart',
      directory: 'lib',
      added: 150,
      removed: 50,
      lines: [
        for (var i = 0; i < 200; i++)
          DiffLine(
            i.isEven ? DiffLineType.added : DiffLineType.removed,
            i + 1,
            'final value_$i = "some realistic source line payload $i";',
          ),
      ],
    );
    final userImage = UserMessageItem(
      text: 'look at this screenshot',
      images: [
        ImageAttachment(
          bytes: pngBytes,
          mediaType: 'image/png',
          name: 'shot.png',
        ),
      ],
    );
    final bigTool = ToolCallItem(
      kind: ToolKind.command,
      target: 'flutter test',
      tool: 'bash',
      output: bigOutput,
    );
    final bigTerminal = TerminalItem(command: 'cargo build', output: bigOutput);
    final deepAgent = AgentItem(
      description: 'outer',
      children: [
        AgentItem(
          description: 'inner',
          children: [AssistantTextItem('nested result ' * 100), bigTool],
        ),
      ],
    );
    final avatarRef = await ChatCodecV3.storeAvatarOrIcon(
      blobStore,
      pngBytes,
      mime: 'image/png',
      width: 256,
      height: 256,
      filename: 'bot.png',
    );
    expect(avatarRef.pool, BlobPool.avatarsIcons);
    expect(jsonEncode(avatarRef.toJson()).length, lessThan(220));

    final items = <ChatItem>[
      userImage,
      bigTool,
      bigTerminal,
      bigDiff,
      deepAgent,
    ];
    var v2Bytes = 0;
    var v3Bytes = 0;
    final refs = <BlobRef>[];

    for (final item in items) {
      final v2Encoded = ChatCodec.encode(item);
      final v3Encoded = await ChatCodecV3.encodeItem(
        item,
        blobStore: blobStore,
        onBlob: refs.add,
      );
      v2Bytes += utf8.encode(jsonEncode(v2Encoded)).length;
      v3Bytes += utf8.encode(jsonEncode(v3Encoded)).length;
    }

    // Verify legacy v2 path still emits base64 inline data unchanged.
    expect(
      (ChatCodec.encode(userImage)['images'] as List).first,
      contains('data'),
    );
    // Verify v3 strips inline base64 and produces compact BlobRefs.
    final v3User = await ChatCodecV3.encodeItem(
      userImage,
      blobStore: blobStore,
    );
    final v3ImgEntry = (v3User['images'] as List).first as Map<String, Object?>;
    expect(v3ImgEntry.containsKey('data'), isFalse);
    final imgRef = ChatCodecV3.parseBlobRef(v3ImgEntry['ref']);
    expect(imgRef, isNotNull);
    expect(imgRef!.pool, BlobPool.chatMedia);
    expect(jsonEncode(imgRef.toJson()).length, lessThan(200));

    // Verify >80 line diff stores diffBlob with 20 preview lines.
    final v3Diff = await ChatCodecV3.encodeItem(bigDiff, blobStore: blobStore);
    expect(v3Diff['diffBlob'], isA<Map<String, Object?>>());
    expect(v3Diff['lineCount'], 200);
    expect(
      (v3Diff['lines'] as List).length,
      BlobSummaryExtractor.diffPreviewLines,
    );
    expect(v3Diff['truncated'], isTrue);

    // Verify deep subagent children spilled to childrenBlob.
    final v3Agent = await ChatCodecV3.encodeItem(
      deepAgent,
      blobStore: blobStore,
    );
    final inner = (v3Agent['children'] as List).first as Map<String, Object?>;
    expect(inner.containsKey('children'), isFalse);
    expect(inner['childrenBlob'], isA<Map<String, Object?>>());
    expect(inner['childCount'], 2);

    // Verify traffic reduction is well above 70%.
    final reduction = 1.0 - (v3Bytes / v2Bytes);
    expect(reduction, greaterThanOrEqualTo(0.70));
    expect(refs, isNotEmpty);
  });

  test('SyncHello single-packet cold start reuses ETags and immutable chunks '
      'with BlobRef offloading', () async {
    final service = V3WorkspaceService(
      workspace: workspace,
      syncHub: syncHub,
      blobStore: blobStore,
      blobAuthorizer: blobAuthorizer,
    );
    addTearDown(service.dispose);

    // Seed static catalog ETags + payloads.
    service.updateStaticResource(
      StaticResourceKind.choices,
      'etag-models-v1',
      payload: {'models': List.generate(20, (i) => 'model-$i')},
    );
    service.updateStaticResource(
      StaticResourceKind.botPersonas,
      'etag-bots-v1',
      payload: {
        'personas': ['assistant'],
      },
    );

    // Seed session with a finalized chunk and an active tail containing heavy
    // media/tool output.
    final engine = syncHub.sessionEngine('s1', chunkSize: 2);
    await service.projectSessionItem(
      sessionId: 's1',
      itemId: 'i1',
      turnId: 't1',
      item: const UserMessageItem(text: 'turn 1 question'),
    );
    await service.projectSessionItem(
      sessionId: 's1',
      itemId: 'i2',
      turnId: 't1',
      item: const AssistantTextItem('turn 1 answer'),
    );
    // Turn 1 (2 items == chunkSize) is auto-sealed into an immutable chunk.
    expect(engine.sealedChunks, isNotEmpty);
    final cachedHash = engine.sealedChunks.first.meta.chunkHash;

    final pngBytes = Uint8List.fromList(List<int>.filled(64 * 1024, 7));
    await service.projectSessionItem(
      sessionId: 's1',
      itemId: 'i3',
      turnId: 't2',
      item: UserMessageItem(
        text: 'big image',
        images: [
          ImageAttachment(
            bytes: pngBytes,
            mediaType: 'image/png',
            name: 'a.png',
          ),
        ],
      ),
      mutableTail: true,
    );

    final peer1 = devId('1');
    grantPeerScopes(peer1);
    final (clientConn, serverConn) = MemoryV3Connection.pair(
      a: peer1,
      b: 'host',
      negotiatedAlpn: proto.alpnV3,
    );
    service.createPeer(peer1, serverConn, authGuard: authGuard);

    final pushes = <Map<String, Object?>>[];
    final client = V3Peer(
      connection: clientConn,
      onPush: (msg) => pushes.add(_decodeJson(msg.payload)),
    );
    addTearDown(client.close);

    final result = await client.sendSyncHello(
      proto.SyncHello(
        protoVersion: proto.protocolV3Version,
        catalogEpoch: proto.Int64(syncHub.catalog.epoch),
        catalogSeq: proto.Int64(syncHub.catalog.catalogSeq),
        etags: proto.EtagCursor(
          modelsEtag: 'etag-models-v1',
          botsPersonaEtag: 'etag-bots-v1',
        ),
        subscriptions: [
          proto.ActiveChunkCursor(
            scope: proto.SyncStreamScope.SYNC_STREAM_SCOPE_SESSION,
            streamId: 's1',
            epoch: proto.Int64(engine.epoch),
            tailSeq: proto.Int64(2),
            knownChunkHashes: [cachedHash],
            readOnly: true,
          ),
        ],
      ),
    );
    await pumpEventQueue();

    expect(result.ack.status, proto.SyncHelloStatus.SYNC_HELLO_STATUS_OK);
    expect(result.ack.currentEtags.modelsEtag, 'etag-models-v1');

    // Matching ETags + up-to-date catalogSeq => no catalog payload resent.
    expect(
      pushes.where(
        (p) =>
            p['kind'] == 'catalog_delta' ||
            p['kind'] == 'catalog_sliding_window',
      ),
      isEmpty,
    );

    // Session push reuses cached chunk with 0 missingChunks and offloads image.
    final sessionPush = pushes.firstWhere((p) => p['kind'] == 'session_sync');
    expect((sessionPush['keptChunkHashes'] as List), [bytesToHex(cachedHash)]);
    expect((sessionPush['missingChunks'] as List), isEmpty);
    final tailItems = sessionPush['tailItems'] as List;
    expect(tailItems, hasLength(1));
    final tailEncoded =
        ((tailItems.first as Map<String, Object?>)['metadata']
                as Map<String, Object?>)['v3']
            as Map<String, Object?>;
    final imageRef =
        ((tailEncoded['images'] as List).first as Map<String, Object?>)['ref'];
    expect(imageRef, isA<Map<String, Object?>>());
    expect(
      ((tailEncoded['images'] as List).first as Map<String, Object?>)
          .containsKey('data'),
      isFalse,
    );

    // Verify static.get returns notModified on matching ETag and payload on miss.
    final hit = await _rpcJson(client, 'static.get', {
      'kind': 'models',
      'etag': 'etag-models-v1',
    });
    expect(hit['notModified'], isTrue);
    expect(hit.containsKey('payload'), isFalse);

    final miss = await _rpcJson(client, 'static.get', {
      'kind': 'models',
      'etag': 'stale',
    });
    expect(miss['notModified'], isFalse);
    expect((miss['payload'] as Map)['models'], hasLength(20));
  });

  test('0-RTT allows read-only SyncHello and session.sync(readOnly: true) '
      'while rejecting session.send writes', () async {
    final sendCount = <String>[];
    final service = V3WorkspaceService(
      workspace: workspace,
      syncHub: syncHub,
      blobStore: blobStore,
      blobAuthorizer: blobAuthorizer,
      onSendMessage: (peerId, sessionId, params) async {
        sendCount.add(sessionId);
        return 'turn-1';
      },
    );
    addTearDown(service.dispose);

    final peer0 = devId('0');
    grantPeerScopes(peer0);
    await service.projectSessionItem(
      sessionId: 's0',
      itemId: 'i1',
      turnId: 't1',
      item: const UserMessageItem(text: 'hello 0-rtt'),
    );

    final (clientConn, serverConn) = MemoryV3Connection.pair(
      a: peer0,
      b: 'host',
      negotiatedAlpn: proto.alpnV3,
      isEarlyData: true,
      handshakeConfirmed: false,
    );
    service.createPeer(peer0, serverConn, authGuard: authGuard);

    final client = V3Peer(connection: clientConn);
    addTearDown(client.close);

    final helloRes = await client.sendSyncHello(
      proto.SyncHello(
        protoVersion: proto.protocolV3Version,
        subscriptions: [
          proto.ActiveChunkCursor(
            scope: proto.SyncStreamScope.SYNC_STREAM_SCOPE_SESSION,
            streamId: 's0',
            readOnly: true,
          ),
        ],
      ),
      idempotent: true,
    );
    expect(helloRes.ack.status, proto.SyncHelloStatus.SYNC_HELLO_STATUS_OK);
    expect(helloRes.ack.earlyDataAccepted, isTrue);

    // Protobuf SessionSyncRequest(readOnly: true) succeeds during 0-RTT.
    final syncReply = await client.callRpc(
      'session.sync',
      proto.SessionSyncRequest(sessionId: 's0', readOnly: true).writeToBuffer(),
      idempotent: true,
    );
    final syncJson = _decodeJson(syncReply.payload);
    expect(syncJson['sessionId'], 's0');
    expect((syncJson['tailItems'] as List), hasLength(1));

    // Mutating session.send is strictly rejected during 0-RTT even when the
    // client sets idempotent: true.
    await expectLater(
      () => client.callRpc(
        'session.send',
        _encodeJson({'sessionId': 's0', 'text': 'should fail'}),
        clientOpId: _opId(1),
        idempotent: true,
      ),
      throwsA(
        isA<V3ProtocolException>().having(
          (e) => e.code,
          'code',
          proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
        ),
      ),
    );
    expect(sendCount, isEmpty);
  });

  test('multi-client O(1) fan-out, IdempotencyLedger deduplication, and #520 '
      'InteractionArbiter first-writer-wins', () async {
    var sendCalls = 0;
    var resolveCalls = 0;
    final service = V3WorkspaceService(
      workspace: workspace,
      syncHub: syncHub,
      blobStore: blobStore,
      blobAuthorizer: blobAuthorizer,
      onSendMessage: (peerId, sessionId, params) async {
        sendCalls++;
        return 'turn-$sendCalls';
      },
      onResolveInteraction: (peerId, sessionId, interactionId, params) async {
        resolveCalls++;
      },
    );
    addTearDown(service.dispose);

    final peerA = devId('a');
    final peerB = devId('b');
    grantPeerScopes(peerA);
    grantPeerScopes(peerB);

    final (connAClient, connAServer) = MemoryV3Connection.pair(
      a: peerA,
      b: 'host',
    );
    final (connBClient, connBServer) = MemoryV3Connection.pair(
      a: peerB,
      b: 'host',
    );
    service.createPeer(peerA, connAServer, authGuard: authGuard);
    service.createPeer(peerB, connBServer, authGuard: authGuard);

    final pushesA = <Map<String, Object?>>[];
    final pushesB = <Map<String, Object?>>[];
    final clientA = V3Peer(
      connection: connAClient,
      onPush: (m) => pushesA.add(_decodeJson(m.payload)),
    );
    final clientB = V3Peer(
      connection: connBClient,
      onPush: (m) => pushesB.add(_decodeJson(m.payload)),
    );
    addTearDown(() async {
      await clientA.close();
      await clientB.close();
    });

    // Subscribe both peers to the same session.
    await _rpcJson(clientA, 'session.sync', {'sessionId': 'shared'});
    await _rpcJson(clientB, 'session.sync', {'sessionId': 'shared'});

    final encodesBefore = syncHub.stats.encodeCalls;
    final deliveriesBefore = syncHub.stats.deliveryCalls;
    await service.projectSessionItem(
      sessionId: 'shared',
      itemId: 'msg-1',
      turnId: 't1',
      item: const AssistantTextItem('hello both'),
    );
    await pumpEventQueue();

    // O(1) encode-once, fanned out to 2 clients.
    expect(syncHub.stats.encodeCalls - encodesBefore, 1);
    expect(syncHub.stats.deliveryCalls - deliveriesBefore, 2);
    expect(pushesA.where((p) => p['kind'] == 'session_event'), hasLength(1));
    expect(pushesB.where((p) => p['kind'] == 'session_event'), hasLength(1));

    // IdempotencyLedger executes duplicate (peerId, clientOpId) only once.
    final opKey = _opId(0x42);
    final r1 = await _rpcJson(clientA, 'session.send', {
      'sessionId': 'shared',
      'text': 'hi',
    }, clientOpId: opKey);
    final r2 = await _rpcJson(clientA, 'session.send', {
      'sessionId': 'shared',
      'text': 'hi',
    }, clientOpId: opKey);
    expect(sendCalls, 1);
    expect(r1['deduplicated'], isFalse);
    expect(r2['deduplicated'], isTrue);
    expect(r2['createdItemId'], r1['createdItemId']);

    // #520 InteractionArbiter first-writer-wins cancels the other peer's card.
    syncHub.interactions.registerPending('int-1', sessionId: 'shared');
    final winA = await _rpcJson(clientA, 'interaction.respond', {
      'interactionId': 'int-1',
      'sessionId': 'shared',
      'chosenOptionId': 'allow_once',
      'approved': true,
    }, clientOpId: _opId(0x51));
    final loseB = await _rpcJson(clientB, 'interaction.respond', {
      'interactionId': 'int-1',
      'sessionId': 'shared',
      'chosenOptionId': 'deny',
      'approved': false,
    }, clientOpId: _opId(0x52));
    await pumpEventQueue();

    expect(winA['wonRace'], isTrue);
    expect(winA['alreadyResolved'], isFalse);
    expect(loseB['wonRace'], isFalse);
    expect(loseB['alreadyResolved'], isTrue);
    expect(loseB['resolvedByPeerId'], peerA);
    expect(loseB['chosenOptionId'], 'allow_once');
    expect(resolveCalls, 1);

    expect(
      pushesB.where((p) => p['kind'] == 'interaction_resolved'),
      hasLength(1),
    );
  });

  test('#1785 OrchestratorBoardStream streams live deltas and catches up after '
      'away pause/resume', () async {
    final service = V3WorkspaceService(
      workspace: workspace,
      syncHub: syncHub,
      blobStore: blobStore,
      blobAuthorizer: blobAuthorizer,
    );
    addTearDown(service.dispose);

    final peerBoard = devId('c');
    grantPeerScopes(peerBoard);
    final (clientConn, serverConn) = MemoryV3Connection.pair(
      a: peerBoard,
      b: 'host',
    );
    service.createPeer(peerBoard, serverConn, authGuard: authGuard);

    final pushes = <Map<String, Object?>>[];
    final client = V3Peer(
      connection: clientConn,
      onPush: (m) => pushes.add(_decodeJson(m.payload)),
    );
    addTearDown(client.close);

    final ev1 = service.publishBoardEvent(
      boardKey: 'board-1',
      type: OrchestratorEventType.title,
      payload: {'title': 'Wave 2'},
    );
    expect(ev1.seq, 1);

    final initial = await _rpcJson(client, 'orchestrator.subscribe', {
      'boardKey': 'board-1',
      'sinceSeq': 0,
    });
    expect((initial['events'] as List), hasLength(1));

    // Live incremental event delivered immediately.
    service.publishBoardEvent(
      boardKey: 'board-1',
      type: OrchestratorEventType.post,
      payload: {'text': 'worker started'},
    );
    await pumpEventQueue();
    expect(pushes.where((p) => p['kind'] == 'board_delta'), hasLength(1));

    // Enter away mode: events and presence do not push immediately.
    await _rpcJson(client, 'away', {'away': true});
    final deltasWhileActive = pushes
        .where((p) => p['kind'] == 'board_delta')
        .length;
    service.publishBoardPresence(
      const MemberPresence(
        boardKey: 'board-1',
        memberName: 'worker-a',
        status: OrchestratorLiveStatus.working,
        updatedAtMs: 1234,
      ),
    );
    service.publishBoardEvent(
      boardKey: 'board-1',
      type: OrchestratorEventType.post,
      payload: {'text': 'missed-1'},
    );
    service.publishBoardEvent(
      boardKey: 'board-1',
      type: OrchestratorEventType.post,
      payload: {'text': 'missed-2'},
    );
    await pumpEventQueue();
    expect(
      pushes.where((p) => p['kind'] == 'board_delta').length,
      deltasWhileActive,
    );
    expect(pushes.where((p) => p['kind'] == 'member_presence'), isEmpty);

    // Resume from away: catches up both missed events plus current presence.
    await _rpcJson(client, 'away', {'away': false});
    await pumpEventQueue();
    final catchUp = pushes.lastWhere((p) => p['kind'] == 'board_delta');
    final missedEvents = catchUp['events'] as List;
    expect(missedEvents, hasLength(2));
    expect((missedEvents.first as Map)['seq'], 3);
    expect((missedEvents.last as Map)['seq'], 4);
    expect((catchUp['presence'] as List), hasLength(1));
  });

  test('STREAM_KIND_BLOB serves authorized peer and hides existence from '
      'unauthorized peer', () async {
    final service = V3WorkspaceService(
      workspace: workspace,
      syncHub: syncHub,
      blobStore: blobStore,
      blobAuthorizer: blobAuthorizer,
    );
    addTearDown(service.dispose);

    final secretBytes = Uint8List.fromList(
      utf8.encode('secret session payload'),
    );
    final committed = await blobStore.putLocal(
      secretBytes,
      mime: 'text/plain',
      pool: BlobPool.chatMedia,
    );
    blobAuthorizer.registerSessionBlob('private-s', committed.sha256);

    final peerAllowed = devId('d');
    final peerDenied = devId('e');
    grantPeerScopes(peerAllowed);
    grantPeerScopes(peerDenied);

    final (okClientConn, okServerConn) = MemoryV3Connection.pair(
      a: peerAllowed,
      b: 'host',
    );
    final (denyClientConn, denyServerConn) = MemoryV3Connection.pair(
      a: peerDenied,
      b: 'host',
    );
    service.createPeer(
      peerAllowed,
      okServerConn,
      authGuard: authGuard,
      allowedSessions: {'private-s'},
    );
    service.createPeer(
      peerDenied,
      denyServerConn,
      authGuard: authGuard,
      allowedSessions: {'other-s'},
    );

    final okClient = V3Peer(connection: okClientConn);
    final denyClient = V3Peer(connection: denyClientConn);
    addTearDown(() async {
      await okClient.close();
      await denyClient.close();
    });

    const transfer = BlobTransferSession();

    // Authorized peer sees hash in stat and downloads verified bytes.
    final okStatStream =
        await okClient.openBlobStream(raw: true) as V3IncomingRawStream;
    final okStat = await transfer.stat(
      V3RawBlobByteChannel.outbound(okStatStream.stream),
      [committed.sha256],
    );
    expect(okStat.have, [committed.sha256]);
    expect(okStat.missing, isEmpty);

    final okGetStream =
        await okClient.openBlobStream(raw: true) as V3IncomingRawStream;
    final gotBytes = await transfer.getBytes(
      V3RawBlobByteChannel.outbound(okGetStream.stream),
      sha256: committed.sha256,
    );
    expect(gotBytes, secretBytes);

    // Unauthorized peer receives missing on stat and BlobNotFoundException on get.
    final denyStatStream =
        await denyClient.openBlobStream(raw: true) as V3IncomingRawStream;
    final denyStat = await transfer.stat(
      V3RawBlobByteChannel.outbound(denyStatStream.stream),
      [committed.sha256],
    );
    expect(denyStat.have, isEmpty);
    expect(denyStat.missing, [committed.sha256]);

    final denyGetStream =
        await denyClient.openBlobStream(raw: true) as V3IncomingRawStream;
    await expectLater(
      () => transfer.getBytes(
        V3RawBlobByteChannel.outbound(denyGetStream.stream),
        sha256: committed.sha256,
      ),
      throwsA(isA<BlobNotFoundException>()),
    );
  });

  test('ScreenHostService applies separated video (media -50) and input '
      '(interactive +50) stream priorities', () async {
    final host = _StubBaoScreenHost();
    final applied = <LinkChannel, int>{};
    final service = ScreenHostService(
      host: host,
      onApplyStreamPriority: (channel, priority) {
        applied[channel] = priority;
      },
    )..setAllowView(true);
    addTearDown(() async {
      service.dispose();
      await host.dispose();
    });

    final (clientConn, serverConn) = MemoryLinkConnection.pair(
      a: LinkIdentity.generate().id,
      b: LinkIdentity.generate().id,
    );
    final serverFuture = LinkPeer.accept(serverConn);
    final client = await LinkPeer.connect(clientConn);
    final server = await serverFuture;
    addTearDown(() async {
      await client.close();
      await server.close();
    });

    LinkChannel? serverInputChannel;
    server.onChannel = (method, params, channel) async {
      if (method == 'screen.input') {
        serverInputChannel = channel;
        return {'ok': true};
      }
      return service.handleChannel(
        server,
        'Phone',
        params,
        channel,
        inputChannel: serverInputChannel,
      );
    };

    final inputClient = await client.openChannel('screen.input', const {});
    final videoClient = await client.openChannel(LinkMethods.screenStream, {
      'mode': 'preview',
    });
    addTearDown(() async {
      await inputClient.close();
      await videoClient.close();
    });
    await pumpEventQueue();

    expect(
      applied.values,
      containsAll([
        ScreenStreamPriority.media,
        ScreenStreamPriority.interactive,
      ]),
    );
    expect(ScreenStreamPriority.media, -50);
    expect(ScreenStreamPriority.interactive, 50);

    // Verify static helper maps directly onto V3 priority setters.
    int? videoPrio;
    int? inputPrio;
    ScreenHostService.applyV3StreamPriorities(
      setVideoPriority: (p) => videoPrio = p,
      setInputPriority: (p) => inputPrio = p,
    );
    expect(
      videoPrio,
      proto.quicPriorityToTransport(proto.QuicPriority.QUIC_PRIORITY_LOW),
    );
    expect(
      inputPrio,
      proto.quicPriorityToTransport(proto.QuicPriority.QUIC_PRIORITY_HIGH),
    );
  });

  group('security & edge-case regressions', () {
    test('H1: interaction.respond blocks omitted/forged sessionId and filters '
        'resolution broadcasts by allowedSessions', () async {
      final resolved = <String>[];
      final service = V3WorkspaceService(
        workspace: workspace,
        syncHub: syncHub,
        blobStore: blobStore,
        blobAuthorizer: blobAuthorizer,
        onResolveInteraction: (peerId, sessionId, interactionId, params) async {
          resolved.add('$peerId:$sessionId:$interactionId');
        },
      );
      addTearDown(service.dispose);

      service.registerPendingInteraction('int-secret', 'secret-s');
      service.registerSession('allowed-s');

      final peerRestricted = devId('f');
      final peerAllowed = devId('9');
      grantPeerScopes(peerRestricted);
      grantPeerScopes(peerAllowed);

      final (restrictedClientConn, restrictedServerConn) =
          MemoryV3Connection.pair(a: peerRestricted, b: 'host');
      final (allowedClientConn, allowedServerConn) = MemoryV3Connection.pair(
        a: peerAllowed,
        b: 'host',
      );
      service.createPeer(
        peerRestricted,
        restrictedServerConn,
        authGuard: authGuard,
        allowedSessions: {'allowed-s'},
      );
      service.createPeer(
        peerAllowed,
        allowedServerConn,
        authGuard: authGuard,
        allowedSessions: {'secret-s'},
      );

      final restrictedPushes = <Map<String, Object?>>[];
      final allowedPushes = <Map<String, Object?>>[];
      final restrictedClient = V3Peer(
        connection: restrictedClientConn,
        onPush: (m) => restrictedPushes.add(_decodeJson(m.payload)),
      );
      final allowedClient = V3Peer(
        connection: allowedClientConn,
        onPush: (m) => allowedPushes.add(_decodeJson(m.payload)),
      );
      addTearDown(() async {
        await restrictedClient.close();
        await allowedClient.close();
      });

      // Omitted sessionId must fail closed.
      await expectLater(
        () => _rpcJson(restrictedClient, 'interaction.respond', {
          'interactionId': 'int-secret',
          'chosenOptionId': 'allow',
        }),
        throwsA(
          isA<V3ProtocolException>().having(
            (e) => e.code,
            'code',
            proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
          ),
        ),
      );

      // Forged allowed sessionId must fail closed.
      await expectLater(
        () => _rpcJson(restrictedClient, 'interaction.respond', {
          'interactionId': 'int-secret',
          'sessionId': 'allowed-s',
          'chosenOptionId': 'allow',
        }),
        throwsA(
          isA<V3ProtocolException>().having(
            (e) => e.code,
            'code',
            proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
          ),
        ),
      );
      expect(resolved, isEmpty);

      // Authorized peer succeeds and restricted peer receives NO broadcast.
      final win = await _rpcJson(allowedClient, 'interaction.respond', {
        'interactionId': 'int-secret',
        'chosenOptionId': 'allow',
        'freeformText': 'sensitive note',
      });
      await pumpEventQueue();
      expect(win['wonRace'], isTrue);
      expect(resolved, ['$peerAllowed:secret-s:int-secret']);
      expect(
        restrictedPushes.where((p) => p['kind'] == 'interaction_resolved'),
        isEmpty,
      );
      expect(
        allowedPushes.where((p) => p['kind'] == 'interaction_resolved'),
        hasLength(1),
      );
    });

    test('H2: authorizer mismatch throws and STREAM_KIND_BLOB rejects 0-RTT & '
        'read-only blob.put', () async {
      expect(
        () => V3WorkspaceService(
          workspace: workspace,
          syncHub: syncHub,
          blobStore: blobStore,
          blobAuthorizer: V3BlobScopeAuthorizer(),
        ),
        throwsArgumentError,
      );

      final service = V3WorkspaceService(
        workspace: workspace,
        syncHub: syncHub,
        blobStore: blobStore,
        blobAuthorizer: blobAuthorizer,
      );
      addTearDown(service.dispose);

      final payload = Uint8List.fromList(utf8.encode('blocked upload'));
      final digest = sha256Hex(payload);
      const transfer = BlobTransferSession();

      // Read-only peer (sessionRead only, no sessionInteract).
      final readOnlyPeer = devId('2');
      grantPeerScopes(readOnlyPeer, interact: false);
      final (roClientConn, roServerConn) = MemoryV3Connection.pair(
        a: readOnlyPeer,
        b: 'host',
      );
      service.createPeer(readOnlyPeer, roServerConn, authGuard: authGuard);
      final roClient = V3Peer(connection: roClientConn);
      addTearDown(roClient.close);

      final roPutStream =
          await roClient.openBlobStream(raw: true) as V3IncomingRawStream;
      await expectLater(
        () => transfer.put(
          V3RawBlobByteChannel.outbound(roPutStream.stream),
          sha256: digest,
          totalSize: payload.length,
          openFromOffset: (_) => Stream.value(payload),
          pool: BlobPool.chatMedia,
        ),
        throwsA(isA<BlobException>()),
      );
      expect(blobStore.lookupMeta(digest), isNull);

      // 0-RTT early-data peer even WITH sessionInteract cannot blob.put.
      final earlyPeer = devId('3');
      grantPeerScopes(earlyPeer, interact: true);
      final (earlyClientConn, earlyServerConn) = MemoryV3Connection.pair(
        a: earlyPeer,
        b: 'host',
        isEarlyData: true,
        handshakeConfirmed: false,
      );
      service.createPeer(earlyPeer, earlyServerConn, authGuard: authGuard);
      final earlyClient = V3Peer(connection: earlyClientConn);
      addTearDown(earlyClient.close);

      final earlyPutStream =
          await earlyClient.openBlobStream(raw: true) as V3IncomingRawStream;
      await expectLater(
        () => transfer.put(
          V3RawBlobByteChannel.outbound(earlyPutStream.stream),
          sha256: digest,
          totalSize: payload.length,
          openFromOffset: (_) => Stream.value(payload),
          pool: BlobPool.chatMedia,
        ),
        throwsA(isA<BlobException>()),
      );
      expect(blobStore.lookupMeta(digest), isNull);
    });

    test(
      'H3 & M4: catalog.sync 0-RTT alias, unknown readOnly IDs, and malformed '
      'parameters map to INVALID_ARGUMENT / NOT_FOUND',
      () async {
        final service = V3WorkspaceService(
          workspace: workspace,
          syncHub: syncHub,
          blobStore: blobStore,
          blobAuthorizer: blobAuthorizer,
        );
        addTearDown(service.dispose);

        final peerId = devId('4');
        grantPeerScopes(peerId);
        final (earlyClientConn, earlyServerConn) = MemoryV3Connection.pair(
          a: peerId,
          b: 'host',
          isEarlyData: true,
          handshakeConfirmed: false,
        );
        service.createPeer(peerId, earlyServerConn, authGuard: authGuard);
        final client = V3Peer(connection: earlyClientConn);
        addTearDown(client.close);

        // catalog.sync works over 0-RTT (matches V3HandshakeGuard allowlist).
        final catRes = await _rpcJson(client, 'catalog.sync', {
          'clientEpoch': 0,
          'clientSeq': 0,
        });
        expect(catRes['kind'], 'catalog_sliding_window');

        // Unknown session under readOnly / 0-RTT (protobuf SessionSyncRequest)
        // returns NOT_FOUND without allocating a session engine.
        await expectLater(
          () => client.callRpc(
            'session.sync',
            proto.SessionSyncRequest(
              sessionId: 'never-created',
              readOnly: true,
            ).writeToBuffer(),
          ),
          throwsA(
            isA<V3ProtocolException>().having(
              (e) => e.code,
              'code',
              proto.ErrorCode.ERROR_CODE_NOT_FOUND,
            ),
          ),
        );

        // Switch to 1-RTT connection for parameter validation checks.
        final peer1Rtt = devId('5');
        grantPeerScopes(peer1Rtt);
        final (cConn, sConn) = MemoryV3Connection.pair(a: peer1Rtt, b: 'host');
        service.createPeer(peer1Rtt, sConn, authGuard: authGuard);
        final c1 = V3Peer(connection: cConn);
        addTearDown(c1.close);

        for (final badParams in [
          {'windowSize': 0},
          {'windowSize': -5},
          {'startIndex': -1},
        ]) {
          await expectLater(
            () => _rpcJson(c1, 'sync.catalog', badParams),
            throwsA(
              isA<V3ProtocolException>().having(
                (e) => e.code,
                'code',
                proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
              ),
            ),
          );
        }

        await expectLater(
          () => _rpcJson(c1, 'orchestrator.subscribe', {
            'boardKey': 'b-1',
            'limit': 0,
          }),
          throwsA(
            isA<V3ProtocolException>().having(
              (e) => e.code,
              'code',
              proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
            ),
          ),
        );

        // Malformed JSON and invalid hex chunk hash map to INVALID_ARGUMENT.
        await expectLater(
          () => c1.callRpc(
            'sync.catalog',
            Uint8List.fromList(utf8.encode('{bad json')),
          ),
          throwsA(
            isA<V3ProtocolException>().having(
              (e) => e.code,
              'code',
              proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
            ),
          ),
        );
        await expectLater(
          () => _rpcJson(c1, 'session.sync', {
            'sessionId': 's-hex',
            'knownChunkHashes': ['z' * 64],
          }),
          throwsA(
            isA<V3ProtocolException>().having(
              (e) => e.code,
              'code',
              proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
            ),
          ),
        );
      },
    );

    test(
      'H4: V3FramedBlobByteChannel preserves non-prefix 0x04 chunks and guards '
      'frame size / maxBytes',
      () async {
        final (aRaw, bRaw) = MemoryV3FramedStream.pair();
        final outCh = V3FramedBlobByteChannel.outbound(aRaw);
        final inCh = V3FramedBlobByteChannel.inbound(bRaw, prefixByte: 0x04);
        addTearDown(() {
          outCh.dispose();
          inCh.dispose();
        });

        // First non-empty write does NOT start with 0x04 -> clears flag.
        final firstFrame = BlobTransferCodec.encodeRawChunkFrame([1, 2, 3]);
        final secondFrame = Uint8List.fromList([
          0x04,
          0x00,
          0x00,
          0x00,
          0x01,
          0x00,
        ]);
        await outCh.write(firstFrame);
        await expectLater(
          () => outCh.write(secondFrame),
          throwsA(isA<BlobProtocolException>()),
        );

        // Oversized frame body length fails with BlobProtocolException.
        final oversized = Uint8List.fromList([
          0x7F,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
        ]);
        final (a2, b2) = MemoryV3FramedStream.pair();
        final out2 = V3FramedBlobByteChannel.outbound(a2);
        addTearDown(() {
          out2.dispose();
          b2.reset();
        });
        await expectLater(
          () => out2.write(oversized),
          throwsA(isA<BlobProtocolException>()),
        );

        // Verify V3RawBlobByteChannel preserves 0x04 on non-first writes.
        final (rA, rB) = MemoryV3RawStream.pair();
        final rawOut = V3RawBlobByteChannel.outbound(rA);
        final rawIn = V3RawBlobByteChannel.inbound(rB, prefixByte: 0x04);
        addTearDown(() {
          rawOut.dispose();
          rawIn.dispose();
        });
        await rawOut.write([0x11, 0x22]);
        await rawOut.write([0x04, 0x99]);
        await rawOut.finish();
        expect(await rawIn.read(), [0x04]); // inbound prepended prefix
        expect(await rawIn.read(), [0x11, 0x22]);
        expect(await rawIn.read(), [0x04, 0x99]);

        // read(maxBytes <= 0) throws ArgumentError.
        expect(() => inCh.read(maxBytes: 0), throwsArgumentError);
      },
    );

    test('H5: peer revocation closes underlying V3Peer and resets active blob '
        'stream', () async {
      final service = V3WorkspaceService(
        workspace: workspace,
        syncHub: syncHub,
        blobStore: blobStore,
        blobAuthorizer: blobAuthorizer,
      );
      addTearDown(service.dispose);

      final peerId = devId('7');
      grantPeerScopes(peerId);
      final (clientConn, serverConn) = MemoryV3Connection.pair(
        a: peerId,
        b: 'host',
      );
      final serverPeer = service.createPeer(
        peerId,
        serverConn,
        authGuard: authGuard,
      );
      final client = V3Peer(connection: clientConn);
      addTearDown(client.close);

      // Open a blob stream and hold it open (send only prefix, no finish).
      final openBlob =
          await client.openBlobStream(raw: true) as V3IncomingRawStream;
      await pumpEventQueue();

      // Revoke peer -> server closes V3Peer, detaches, and resets blob stream.
      policyStore.revoke(peerId, reason: 'manual_revoke');
      await pumpEventQueue();

      expect(service.attachedPeerCount, 0);
      expect(serverPeer.isClosed, isTrue);
      expect(openBlob.stream.isClosed, isTrue);

      // Composite non-peerRevoked revocation (screen.view + session.read via
      // endSession) must trigger BOTH handlers without short-circuiting.
      final compositePeerId = devId('8');
      policyStore.grant(
        compositePeerId,
        CapabilityGrant(
          scope: MeshScope.screenView,
          duration: CapabilityGrantDuration.session,
        ),
      );
      policyStore.grant(
        compositePeerId,
        CapabilityGrant(
          scope: MeshScope.sessionRead,
          duration: CapabilityGrantDuration.session,
        ),
      );
      final (c2, s2) = MemoryV3Connection.pair(a: compositePeerId, b: 'host');
      final sp2 = service.createPeer(compositePeerId, s2, authGuard: authGuard);
      final cl2 = V3Peer(connection: c2);
      addTearDown(cl2.close);
      policyStore.endSession(compositePeerId);
      await pumpEventQueue();
      expect(service.attachedPeerCount, 0);
      expect(sp2.isClosed, isTrue);
    });

    test('M1 & M5: ChatCodecV3.parseBlobRef tolerates malformed input and '
        'ScreenHostService closes inputChannel on early failure', () async {
      expect(
        ChatCodecV3.parseBlobRef({
          'sha256': 'a' * 64,
          'size': 10,
          'mime': 'image/png',
          'thumb': '!!!not-base64!!!',
        }),
        isNull,
      );
      expect(
        ChatCodecV3.parseBlobRef({
          'sha256': 'a' * 64,
          'size': 'wrong-type',
          'mime': 'image/png',
        }),
        isNull,
      );
      expect(
        ChatCodecV3.parseBlobRef({
          'sha256': 'a' * 64,
          'size': -5,
          'mime': 'image/png',
        }),
        isNull,
      );
      final validUntyped = <dynamic, dynamic>{
        'sha256': 'b' * 64,
        'size': 42,
        'mime': 'text/plain',
      };
      expect(ChatCodecV3.parseBlobRef(validUntyped)?.size, 42);

      // ScreenHostService closes caller-supplied inputChannel on early error.
      final host = _StubBaoScreenHost();
      final screenService = ScreenHostService(host: host)..setAllowView(false);
      addTearDown(() async {
        screenService.dispose();
        await host.dispose();
      });
      final (cConn, sConn) = MemoryLinkConnection.pair(
        a: LinkIdentity.generate().id,
        b: LinkIdentity.generate().id,
      );
      final sFuture = LinkPeer.accept(sConn);
      final client = await LinkPeer.connect(cConn);
      final server = await sFuture;
      addTearDown(() async {
        await client.close();
        await server.close();
      });
      LinkChannel? serverVideo;
      LinkChannel? serverInput;
      server.onChannel = (method, params, channel) async {
        if (method == 'in') {
          serverInput = channel;
        } else {
          serverVideo = channel;
        }
        return {'ok': true};
      };
      final inClient = await client.openChannel('in', const {});
      final vidClient = await client.openChannel('vid', const {});
      addTearDown(() async {
        await inClient.close();
        await vidClient.close();
      });
      await pumpEventQueue();

      await expectLater(
        () => screenService.handleChannel(
          server,
          'Phone',
          const {},
          serverVideo!,
          inputChannel: serverInput,
        ),
        throwsA(isA<LinkRemoteException>()),
      );
      await pumpEventQueue();
      expect(serverInput!.isClosed, isTrue);
    });
  });
}

class _DummyKernel implements AgentKernel {
  _DummyKernel(this.descriptor);

  @override
  final KernelDescriptor descriptor;

  final StreamController<KernelEvent> _events =
      StreamController<KernelEvent>.broadcast();

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => null;

  @override
  void send(KernelTurn turn) {}

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release() {}

  @override
  void dispose() {
    unawaited(_events.close());
  }

  @override
  Future<void> get stopped => Future.value();
}

class _StubBaoScreenHost implements BaoScreenHost {
  final _frames = StreamController<EncodedVideoFrame>.broadcast();
  final _perms = StreamController<ScreenPermissions>.broadcast();
  final _localInput = StreamController<bool>.broadcast();

  @override
  Stream<EncodedVideoFrame> get frames => _frames.stream;

  @override
  Stream<ScreenPermissions> get permissionsChanged => _perms.stream;

  @override
  Stream<bool> get localInputYielding => _localInput.stream;

  @override
  Future<ScreenPermissions> checkPermissions() async =>
      const ScreenPermissions(screen: true, input: true, platform: 'macos');

  @override
  Future<ScreenPermissions> requestPermissions({
    bool screen = true,
    bool input = false,
  }) => checkPermissions();

  @override
  Future<bool> openPermissionSettings(ScreenPermissionKind kind) async => true;

  @override
  Future<List<ScreenDisplay>> listDisplays() async => const [
    ScreenDisplay(
      id: 1,
      name: 'Main Display',
      width: 1920,
      height: 1080,
      primary: true,
      active: true,
    ),
  ];

  @override
  Future<List<ScreenDisplayMode>> listDisplayModes(int displayId) async =>
      const [];

  @override
  Future<bool> setDisplayResolution({
    required int displayId,
    required int width,
    required int height,
  }) async => true;

  @override
  Future<VirtualDisplayStatus> getVirtualDisplayStatus() async =>
      VirtualDisplayStatus.unsupported;

  @override
  Future<VirtualDisplayActionResult> installVirtualDisplay({
    required String driverDir,
  }) async => VirtualDisplayActionResult.unsupported;

  @override
  Future<VirtualDisplayActionResult> uninstallVirtualDisplay() async =>
      VirtualDisplayActionResult.unsupported;

  @override
  Future<VirtualDisplayActionResult> setVirtualDisplayEnabled(
    bool enabled,
  ) async => VirtualDisplayActionResult.unsupported;

  @override
  Future<ScreenCaptureResult> startCapture({
    required int displayId,
    required int maxWidth,
    required int maxHeight,
    required int fps,
    required int bitrateKbps,
  }) async => const ScreenCaptureResult(ok: true, width: 1280, height: 720);

  @override
  Future<bool> updateCapture({
    int? displayId,
    int? maxWidth,
    int? maxHeight,
    int? fps,
    int? bitrateKbps,
    bool? forceIdr,
  }) async => true;

  @override
  Future<void> stopCapture() async {}

  @override
  Future<bool> injectInput(Uint8List payload) async => true;

  @override
  Future<bool> injectInputEvent(ScreenInputEvent event) async => true;

  @override
  Future<String?> readClipboard() async => '';

  @override
  Future<bool> writeClipboard(String text) async => true;

  @override
  Future<void> dispose() async {
    await _frames.close();
    await _perms.close();
    await _localInput.close();
  }
}
