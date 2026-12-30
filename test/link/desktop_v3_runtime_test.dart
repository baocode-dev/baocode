@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_link/bao_link_io.dart';
import 'package:bao_link/blob.dart' hide bytesToHex, hexToBytes;
import 'package:bao_link/mesh.dart';
import 'package:bao_link/sync.dart' hide bytesToHex;
import 'package:bao_link/v3.dart';
import 'package:bao_proto/bao_proto.dart' as pb;
import 'package:bao_remote/client.dart' show RemoteProtocol, RemoteTarget;
import 'package:bao_remote/server.dart' show RemoteServer, RpcPeer;
import 'package:bao_screen/bao_screen.dart';
import 'package:baocode/bots/bot_folders.dart';
import 'package:baocode/bots/bots.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/ide/file_service.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/link/desktop_v3_runtime.dart';
import 'package:baocode/link/link_host.dart';
import 'package:baocode/link/link_platform.dart';
import 'package:baocode/link/link_platform_io.dart';
import 'package:baocode/link/remote_active_banner.dart';
import 'package:baocode/link/screen_host_service.dart';
import 'package:baocode/link/v3_workspace_service.dart';
import 'package:baocode/link/workspace_bridge.dart';
import 'package:baocode/notifications/background_host_controller.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/remote/iroh_peer_backend.dart';
import 'package:baocode/remote/remote_host_broker.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:baocode/update/version.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart'
    show Card, IconButton, Icons, Scaffold, SnackBar, Tooltip;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'fake_link_platform.dart';

List<String> _loopback(LinkNodeInfo info) => ['127.0.0.1:${info.port}'];

Uint8List _encodeJson(Map<String, Object?> map) =>
    Uint8List.fromList(utf8.encode(jsonEncode(map)));

Map<String, Object?> _decodeJson(Uint8List bytes) =>
    jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;

Uint8List _opId(int byte) => Uint8List.fromList(List<int>.filled(16, byte));

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

final class _InProcessServerHandle implements RemoteBrokerSessionHandle {
  _InProcessServerHandle._({
    required this.sessionId,
    required this.serverVersion,
    required this.server,
    required this.dataDir,
    required this._clientToServer,
    required this._serverToClient,
  });

  static Future<_InProcessServerHandle> start({
    required String sessionId,
    required String serverVersion,
    required String dataDir,
  }) async {
    await Directory(dataDir).create(recursive: true);
    final toServerBytes = StreamController<Uint8List>.broadcast();
    final toClientBytes = StreamController<Uint8List>.broadcast();
    final toServerLines = StreamController<String>();

    var buf = '';
    final lineSub = utf8.decoder
        .bind(toServerBytes.stream)
        .listen(
          (chunk) {
            buf += chunk;
            while (true) {
              final nl = buf.indexOf('\n');
              if (nl < 0) break;
              final line = buf.substring(0, nl).trimRight();
              buf = buf.substring(nl + 1);
              if (line.isNotEmpty && !toServerLines.isClosed) {
                toServerLines.add(line);
              }
            }
          },
          onDone: () {
            if (!toServerLines.isClosed) unawaited(toServerLines.close());
          },
        );

    final server = RemoteServer(
      RpcPeer(toServerLines.stream, (line) {
        if (!toClientBytes.isClosed) {
          toClientBytes.add(Uint8List.fromList(utf8.encode('$line\n')));
        }
      }),
      dataDir: dataDir,
      version: serverVersion,
      sessionId: sessionId,
      muxPort: 0,
    );
    await server.muxReady;
    unawaited(server.peer.done.then((_) => lineSub.cancel()));

    return _InProcessServerHandle._(
      sessionId: sessionId,
      serverVersion: serverVersion,
      server: server,
      dataDir: dataDir,
      clientToServer: toServerBytes,
      serverToClient: toClientBytes,
    );
  }

  @override
  final String sessionId;
  @override
  final String serverVersion;
  @override
  int get rpcProtocolVersion => RemoteProtocol.version;
  @override
  String get platform => currentHostServerPlatform();
  @override
  String get homeDir => Platform.environment['HOME'] ?? dataDir;
  @override
  String get osVersion => Platform.operatingSystemVersion;
  @override
  bool get rawMuxActive => server.muxPort != null && server.muxToken != null;
  @override
  int? get muxPort => server.muxPort;
  @override
  String? get muxToken => server.muxToken;

  final RemoteServer server;
  final String dataDir;
  final StreamController<Uint8List> _clientToServer;
  final StreamController<Uint8List> _serverToClient;
  bool _closed = false;

  @override
  Future<RemoteRpcChannel> openRpcChannel() async => RemoteRpcChannel(
    incoming: _serverToClient.stream,
    write: (data) async {
      if (!_clientToServer.isClosed) _clientToServer.add(data);
    },
    close: () async {},
  );

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await server.shutdown();
    if (!_clientToServer.isClosed) await _clientToServer.close();
    if (!_serverToClient.isClosed) await _serverToClient.close();
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('baocode_desktop_v3_e2e_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<
    ({
      LinkIdentity serverId,
      LinkIdentity clientId,
      IrohLinkNode serverLink,
      IrohLinkNode clientLink,
      DesktopV3Runtime runtime,
      MeshNode clientMesh,
      Workspace workspace,
      RemoteHosts remoteHosts,
      List<String> sendCalls,
      List<String> wakeEvents,
      List<_InProcessServerHandle> launchedHandles,
    })
  >
  startDualIrohPair({
    bool grantWorkspace = true,
    bool grantRemoteHost = true,
    bool grantTunnel = true,
    Duration goingOfflineTimeout = const Duration(milliseconds: 300),
    Future<void> Function()? onWakeExtra,
    RosterLog? serverRoster,
  }) async {
    final serverId = LinkIdentity.generate();
    final clientId = LinkIdentity.generate();
    final serverLink = await IrohLinkNode.bindDual(
      identity: serverId,
      relays: const [],
      portmap: false,
      enable0Rtt: true,
    );
    final clientLink = await IrohLinkNode.bindDual(
      identity: clientId,
      relays: const [],
      portmap: false,
      enable0Rtt: true,
    );

    final workspace = Workspace(projects: const [Project('demo', '/demo')]);
    final remoteHosts = RemoteHosts();
    final sendCalls = <String>[];
    final wakeEvents = <String>[];
    final launchedHandles = <_InProcessServerHandle>[];

    final dummyBinary = File(p.join(tempDir.path, 'baocode-server-dummy'));
    await dummyBinary.writeAsString('#!/bin/sh\nexit 0\n');
    final platform = currentHostServerPlatform();
    final dummySha = await computeFileSha256Hex(dummyBinary);

    final policyDisk = MeshPolicyDiskStore(
      p.join(tempDir.path, 'state', 'mesh_policy.json'),
    );
    final serverCache = ServerBinaryCacheResolver(
      cacheDir: Directory(p.join(tempDir.path, 'server_cache')),
      localBinaryCandidates: {'1.0.0/$platform': dummyBinary.path},
    );

    final fakePlatform = FakeLinkPlatform();
    final linkHost = LinkHost(workspace: workspace, platform: fakePlatform);
    await linkHost.load();
    await linkHost.setEnabled(true);

    late final DesktopV3Runtime runtime;
    runtime = DesktopV3Runtime(
      workspace: workspace,
      linkHost: linkHost,
      policyDiskStore: policyDisk,
      remoteHosts: remoteHosts,
      serverCacheResolver: serverCache,
      blobRootDir: Directory(p.join(tempDir.path, 'cas_blobs')),
      serverCacheDir: Directory(p.join(tempDir.path, 'server_cache')),
      goingOfflineTimeout: goingOfflineTimeout,
      deviceName: 'Host B Desktop',
      os: 'test-os',
      peerServerBinaryProvider: (version, targetPlatform) async =>
          LocalServerBinaryArtifact(
            version: version,
            platform: targetPlatform,
            sha256Hex: dummySha,
            totalSize: await dummyBinary.length(),
            openFromOffset: (offset) => dummyBinary.openRead(offset),
          ),
      onSendMessage: (peerId, sessionId, params) async {
        sendCalls.add('$peerId:$sessionId:${params['text']}');
        return 'msg-${sendCalls.length}';
      },
      remoteSessionLauncher:
          ({
            required peerId,
            required sessionId,
            required serverVersion,
            required binaryPath,
            required resume,
            required preferRawMux,
            required projectRoot,
          }) async {
            final handle = await _InProcessServerHandle.start(
              sessionId: sessionId,
              serverVersion: serverVersion,
              dataDir: p.join(tempDir.path, 'srv_$sessionId'),
            );
            launchedHandles.add(handle);
            return handle;
          },
      relayDirectory: RelayDirectoryClient(
        verifier: RelayDirectoryVerifier(publicKeys: const {}),
        cacheStore: InMemoryRelayDirectoryCacheStore(),
        fallbackRelays: const [],
      ),
    );
    await runtime.initialize();
    runtime.attachLinkNode(
      serverId,
      serverLink,
      roster: serverRoster,
      ownsLinkNode: false,
    );

    // Grant requested capabilities for peer A.
    if (grantWorkspace) {
      runtime.policyStore
        ..grant(
          clientId.id,
          CapabilityGrant(
            scope: MeshScope.sessionRead,
            duration: CapabilityGrantDuration.permanent,
          ),
        )
        ..grant(
          clientId.id,
          CapabilityGrant(
            scope: MeshScope.sessionInteract,
            duration: CapabilityGrantDuration.permanent,
          ),
        );
    }
    if (grantRemoteHost) {
      runtime.policyStore.grant(
        clientId.id,
        CapabilityGrant(
          scope: MeshScope.remoteHost,
          duration: CapabilityGrantDuration.permanent,
        ),
      );
    }
    if (grantTunnel) {
      runtime.policyStore.grant(
        clientId.id,
        CapabilityGrant(
          scope: MeshScope.remoteTunnelConnect,
          allowlist: const ['127.0.0.1'],
          duration: CapabilityGrantDuration.permanent,
        ),
      );
    }
    await runtime.flushPolicy();

    final clientMesh = MeshNode(
      identity: clientId,
      linkNode: clientLink,
      deviceName: 'Peer A Desktop',
      os: 'test-os',
    );

    if (onWakeExtra != null) {
      runtime.backgroundHost.addListener(() {
        if (runtime.backgroundHost.runState == HostRunState.onlineInteractive) {
          wakeEvents.add('interactive');
        }
      });
    }

    addTearDown(() async {
      await runtime.shutdown();
      await clientMesh.close();
      await serverLink.close();
      await clientLink.close();
      linkHost.dispose();
      await remoteHosts.closeAll();
      workspace.dispose();
      for (final handle in launchedHandles) {
        await handle.close();
      }
    });

    return (
      serverId: serverId,
      clientId: clientId,
      serverLink: serverLink,
      clientLink: clientLink,
      runtime: runtime,
      clientMesh: clientMesh,
      workspace: workspace,
      remoteHosts: remoteHosts,
      sendCalls: sendCalls,
      wakeEvents: wakeEvents,
      launchedHandles: launchedHandles,
    );
  }

  test('single DesktopV3Runtime concurrently hosts V3WorkspaceService and RemoteHostBroker over dual IrohEndpoints', () async {
    final fx = await startDualIrohPair();

    // Seed a session, a CAS blob, and an #1785 Orchestrator board event.
    const sessionId = 'sess-e2e-1';
    const boardKey = 'board-e2e-1';
    fx.runtime.workspaceService.registerSession(sessionId);
    fx.runtime.workspaceService.registerBoard(boardKey);

    final mediaBytes = Uint8List.fromList(
      List<int>.generate(8192, (i) => (i * 17) & 0xFF),
    );
    final blobCommit = await fx.runtime.blobStore.putLocal(
      mediaBytes,
      mime: 'application/octet-stream',
      pool: BlobPool.chatMedia,
    );
    final blobSha = blobCommit.sha256;
    fx.runtime.blobAuthorizer.registerSessionBlob(sessionId, blobSha);

    final board = fx.runtime.syncHub.boardStream(boardKey);
    board.appendEvent(
      type: OrchestratorEventType.post,
      payload: const {'from': 'coordinator', 'text': 'hello board'},
    );

    // Connect peer A -> host B over real dual-ALPN IrohEndpoint.
    final serverInfo = await fx.serverLink.info();
    final clientSession = await fx.clientMesh.connectPeer(
      LinkAddress(fx.serverId.id, addrs: _loopback(serverInfo)),
    );
    expect(clientSession, isNotNull);
    expect(clientSession!.connection.negotiatedAlpn, linkV3Alpn);

    // Verify V3WorkspaceService SyncHello + #520 idempotency + #1785 board.
    final helloResult = await clientSession.v3Peer.sendSyncHello(
      pb.SyncHello(
        protoVersion: pb.protocolV3Version,
        catalogEpoch: pb.Int64(0),
        catalogSeq: pb.Int64(0),
        subscriptions: [
          pb.ActiveChunkCursor(
            streamId: sessionId,
            scope: pb.SyncStreamScope.SYNC_STREAM_SCOPE_SESSION,
          ),
          pb.ActiveChunkCursor(
            streamId: boardKey,
            scope: pb.SyncStreamScope.SYNC_STREAM_SCOPE_BOARD,
          ),
        ],
      ),
    );
    expect(helloResult.ack.status, pb.SyncHelloStatus.SYNC_HELLO_STATUS_OK);
    expect(
      helloResult.ack.grantedCapabilities,
      containsAll([MeshScope.sessionRead, MeshScope.sessionInteract]),
    );

    // Verify idempotent session.send (#520).
    final op = _opId(0x42);
    final send1 = _decodeJson(
      (await clientSession.v3Peer.callRpc(
        'session.send',
        _encodeJson({'sessionId': sessionId, 'text': 'ping once'}),
        clientOpId: op,
      )).payload,
    );
    final send2 = _decodeJson(
      (await clientSession.v3Peer.callRpc(
        'session.send',
        _encodeJson({'sessionId': sessionId, 'text': 'ping once'}),
        clientOpId: op,
      )).payload,
    );
    expect(send1['accepted'], isTrue);
    expect(send2['deduplicated'], isTrue);
    expect(fx.sendCalls, hasLength(1));

    // Verify #1785 Orchestrator board subscription RPC.
    final boardReply = _decodeJson(
      (await clientSession.v3Peer.callRpc(
        'orchestrator.subscribe',
        _encodeJson({'boardKey': boardKey, 'tailSeq': 0}),
      )).payload,
    );
    expect(boardReply['events'], isNotEmpty);

    // Verify STREAM_KIND_BLOB download via shared CasBlobStore.
    final blobIncoming = await clientSession.v3Peer.openBlobStream(raw: true);
    final blobChannel = V3RawBlobByteChannel.outbound(
      (blobIncoming as V3IncomingRawStream).stream,
    );
    final gotBlob = await const BlobTransferSession().getBytes(
      blobChannel,
      sha256: blobSha,
    );
    blobChannel.dispose();
    expect(gotBlob, equals(mediaBytes));

    // Simultaneously use RemoteHostBroker + IrohPeerConnector via RemoteHosts
    // from peer A targeting host B's single IrohEndpoint!
    final peerHost = RemoteTarget.peerHost(fx.serverId.id);
    final clientRemoteHosts = RemoteHosts();
    addTearDown(clientRemoteHosts.closeAll);
    final clientConnector = IrohPeerConnector(
      peerFactory: (peerId, {onProgress}) async {
        expect(peerId, fx.serverId.id);
        return clientSession.v3Peer;
      },
      serverVersion: '1.0.0',
    );
    clientRemoteHosts.registerConnector(clientConnector);
    expect(clientRemoteHosts.connectorFor(peerHost), same(clientConnector));
    // Confirm host B also registered its own IrohPeerConnector on RemoteHosts.
    expect(
      fx.remoteHosts.connectorFor(peerHost),
      same(fx.runtime.peerConnector),
    );

    final backend = await clientConnector.connectPeer(
      peerHost,
      sessionId: 'tun-e2e-1',
    );
    addTearDown(backend.close);
    final remoteClient = backend.client;
    final probeDir = Directory(p.join(tempDir.path, 'workspace_probe'));
    await probeDir.create(recursive: true);
    final probeFile = p.join(probeDir.path, 'hello.txt');
    await File(probeFile).writeAsString('initial\n');

    // Run file read/write/read, PTY command, and TCP echo tunnel concurrently.
    final echoServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(echoServer.close);
    echoServer.listen((sock) {
      sock.listen(sock.add, onDone: sock.close);
    });

    final fileFuture = () async {
      expect(await remoteClient.read(probeDir.path, probeFile), 'initial\n');
      await remoteClient.write(probeDir.path, probeFile, 'hello from peer A');
      return remoteClient.read(probeDir.path, probeFile);
    }();

    final tunnelFuture = () async {
      final tun = await backend.openRawTunnel(
        pb.RawTunnelOpen(
          tunnel: pb.RawTunnelHeader(
            sessionId: backend.sessionId,
            mode: pb.RawTunnelHeader_Mode.MODE_CONNECT,
            targetHost: '127.0.0.1',
            targetPort: echoServer.port,
          ),
        ),
      );
      await tun.stream.write(Uint8List.fromList(utf8.encode('tunnel-echo-ok')));
      await tun.stream.finish();
      final reply = await tun.bytes.first.timeout(const Duration(seconds: 5));
      tun.stream.reset();
      return utf8.decode(reply);
    }();

    final ptyFuture = () async {
      final pty = await remoteClient.startPty(
        cwd: probeDir.path,
        shell: const ['/bin/sh'],
        columns: 80,
        rows: 24,
        shellIntegration: false,
      );
      final out = StringBuffer();
      final done = Completer<void>();
      final sub = pty.output.listen((bytes) {
        out.write(utf8.decode(bytes, allowMalformed: true));
        if (out.toString().contains('PTY_E2E_OK') && !done.isCompleted) {
          done.complete();
        }
      });
      pty.write(utf8.encode('echo PTY_E2E_OK\n'));
      await done.future.timeout(const Duration(seconds: 5));
      pty.write(utf8.encode('exit 0\n'));
      await pty.exitCode.timeout(const Duration(seconds: 5));
      await sub.cancel();
      return out.toString();
    }();

    final results = await Future.wait([fileFuture, tunnelFuture, ptyFuture]);
    expect(results[0], 'hello from peer A');
    expect(results[1], 'tunnel-echo-ok');
    expect(results[2], contains('PTY_E2E_OK'));

    // Verify non-native legacy workspace RPC forwarding (P1).
    final pingReply = _decodeJson(
      (await clientSession.v3Peer.callRpc('ping', _encodeJson({}))).payload,
    );
    expect(pingReply['ok'], isTrue);
    final stateReply = _decodeJson(
      (await clientSession.v3Peer.callRpc('state', _encodeJson({}))).payload,
    );
    expect(stateReply['projects'], isA<List<Object?>>());

    // Verify V3WorkspaceService RPC remains responsive alongside RemoteHostBroker.
    final statReply = _decodeJson(
      (await clientSession.v3Peer.callRpc(
        'blob.stat',
        _encodeJson({
          'sha256List': [blobSha],
        }),
      )).payload,
    );
    expect(statReply['have'], contains(blobSha));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test(
    'dual-ALPN DesktopV3Runtime seamlessly accepts legacy baocode/link/2 peers',
    () async {
      final serverId = LinkIdentity.generate();
      final legacyPhoneId = LinkIdentity.generate();
      final serverLink = await IrohLinkNode.bindDual(
        identity: serverId,
        relays: const [],
        portmap: false,
      );
      final legacyClient = await IrohLinkNode.bind(
        identity: legacyPhoneId,
        relays: const [],
        accept: false,
        portmap: false,
      );
      final workspace = Workspace(projects: const [Project('demo', '/demo')]);
      final linkHost = LinkHost(
        workspace: workspace,
        platform: FakeLinkPlatform(),
      );
      await linkHost.load();
      await linkHost.setEnabled(true);

      final legacyReceived = Completer<String>();
      final runtime = DesktopV3Runtime(
        workspace: workspace,
        linkHost: linkHost,
        blobRootDir: Directory(p.join(tempDir.path, 'legacy_cas')),
        serverCacheDir: Directory(p.join(tempDir.path, 'legacy_srv')),
      );
      await runtime.initialize();
      runtime.attachLinkNode(
        serverId,
        serverLink,
        onLegacyPeer: (legacy) {
          if (!legacyReceived.isCompleted) {
            legacyReceived.complete(legacy.negotiatedAlpn);
          }
          linkHost.acceptLegacyConnection(legacy.connection);
        },
      );

      addTearDown(() async {
        await runtime.shutdown();
        await legacyClient.close();
        await serverLink.close();
        linkHost.dispose();
        workspace.dispose();
      });

      final serverInfo = await serverLink.info();
      final conn = await legacyClient.connect(
        LinkAddress(serverId.id, addrs: _loopback(serverInfo)),
      );
      final acceptedAlpn = await legacyReceived.future.timeout(
        const Duration(seconds: 5),
      );
      expect(acceptedAlpn, linkAlpn);

      final peer = await LinkPeer.connect(conn);
      addTearDown(peer.close);
      expect(
        () => peer.call(LinkMethods.hello, const {
          'name': 'Legacy Phone',
          'system': 'iOS 18',
        }),
        throwsA(isA<LinkRemoteException>()),
      );
    },
    timeout: const Timeout(Duration(seconds: 20)),
  );

  test('BackgroundHostController willSleep sends GoingOfflineNotice within 300ms and didWake refreshes network', () async {
    final serverRoster = RosterLog();
    final fx = await startDualIrohPair(
      goingOfflineTimeout: const Duration(milliseconds: 300),
      serverRoster: serverRoster,
    );
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final groupId = 'grp-${fx.serverId.id.substring(0, 8)}';
    final genesis = RosterEvent.sign(
      identity: fx.serverId,
      body: RosterEventBody(
        groupId: groupId,
        seq: 1,
        actorId: fx.serverId.id,
        tsMs: nowMs,
        opType: RosterOpType.groupCreate,
        groupCreate: GroupCreateOp(
          groupName: 'Desktop Test Mesh',
          creator: DeviceRecord(
            deviceId: fx.serverId.id,
            role: DeviceRole.desktop,
            governance: GovernanceRole.admin,
            name: 'Host B',
          ),
        ),
      ),
    );
    expect(serverRoster.applyEvent(genesis).status, RosterApplyStatus.applied);
    final memberAdd = RosterEvent.sign(
      identity: fx.serverId,
      body: RosterEventBody(
        groupId: groupId,
        seq: 2,
        actorId: fx.serverId.id,
        prevEventIds: [genesis.eventId],
        tsMs: nowMs + 1,
        opType: RosterOpType.memberAdd,
        memberAdd: MemberAddOp(
          member: DeviceRecord(
            deviceId: fx.clientId.id,
            role: DeviceRole.desktop,
            governance: GovernanceRole.member,
            name: 'Peer A',
          ),
        ),
      ),
    );
    expect(
      serverRoster.applyEvent(memberAdd).status,
      RosterApplyStatus.applied,
    );
    expect(
      fx.clientMesh.roster.applyEvent(genesis).status,
      RosterApplyStatus.applied,
    );
    expect(
      fx.clientMesh.roster.applyEvent(memberAdd).status,
      RosterApplyStatus.applied,
    );

    final offlineReceived = Completer<MeshPresenceUpdatedEvent>();
    final eventSub = fx.clientMesh.events.listen((event) {
      if (event is MeshPresenceUpdatedEvent &&
          event.offlineReason == OfflineReason.sleep &&
          !offlineReceived.isCompleted) {
        offlineReceived.complete(event);
      }
    });
    addTearDown(eventSub.cancel);

    final serverInfo = await fx.serverLink.info();
    await fx.clientMesh.connectPeer(
      LinkAddress(fx.serverId.id, addrs: _loopback(serverInfo)),
    );

    final sw = Stopwatch()..start();
    await fx.runtime.backgroundHost.notifySystemWillSleep();
    sw.stop();

    expect(sw.elapsedMilliseconds, lessThanOrEqualTo(450));
    expect(fx.runtime.backgroundHost.runState, HostRunState.sleeping);

    final notice = await offlineReceived.future.timeout(
      const Duration(seconds: 2),
    );
    expect(notice.deviceId, fx.serverId.id);
    expect(notice.runState, DeviceRunState.sleeping);

    final beforeWake = fx.runtime.forceNetworkChangeCount;
    await fx.runtime.backgroundHost.notifySystemDidWake();
    expect(fx.runtime.backgroundHost.runState, HostRunState.onlineInteractive);
    expect(fx.runtime.forceNetworkChangeCount, beforeWake + 1);
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('MeshPolicyStore.revoke synchronously kills V3WorkspaceService, RemoteHostBroker, tunnels, and MeshNode connection', () async {
    final fx = await startDualIrohPair();

    final serverInfo = await fx.serverLink.info();
    final clientSession = await fx.clientMesh.connectPeer(
      LinkAddress(fx.serverId.id, addrs: _loopback(serverInfo)),
    );
    expect(clientSession, isNotNull);

    const sessionId = 'sess-revoke-1';
    fx.runtime.workspaceService.registerSession(sessionId);
    await clientSession!.v3Peer.sendSyncHello(
      pb.SyncHello(
        protoVersion: pb.protocolV3Version,
        subscriptions: [
          pb.ActiveChunkCursor(
            streamId: sessionId,
            scope: pb.SyncStreamScope.SYNC_STREAM_SCOPE_SESSION,
          ),
        ],
      ),
    );

    // Establish a live remote broker session and TCP tunnel for peer A.
    final echoServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(echoServer.close);
    echoServer.listen((sock) {
      sock.listen(sock.add, onDone: sock.close);
    });

    final peerHost = RemoteTarget.peerHost(fx.serverId.id);
    final clientConnector = IrohPeerConnector(
      peerFactory: (peerId, {onProgress}) async {
        expect(peerId, fx.serverId.id);
        return clientSession.v3Peer;
      },
      serverVersion: '1.0.0',
    );
    final backend = await clientConnector.connectPeer(
      peerHost,
      sessionId: 'revoke-tun-1',
    );
    final tun = await backend.openRawTunnel(
      pb.RawTunnelOpen(
        tunnel: pb.RawTunnelHeader(
          sessionId: backend.sessionId,
          mode: pb.RawTunnelHeader_Mode.MODE_CONNECT,
          targetHost: '127.0.0.1',
          targetPort: echoServer.port,
        ),
      ),
    );

    expect(fx.runtime.workspaceService.attachedPeerCount, 1);
    expect(fx.runtime.meshNode!.peerIds, contains(fx.clientId.id));
    expect(fx.runtime.activeTracker.snapshot, isNotEmpty);

    // Single centralized revocation!
    fx.runtime.policyStore.revoke(fx.clientId.id, reason: 'test_revoke');

    await _waitUntil(
      () =>
          fx.runtime.workspaceService.attachedPeerCount == 0 &&
          !fx.runtime.meshNode!.peerIds.contains(fx.clientId.id) &&
          fx.runtime.activeTracker.snapshot.isEmpty,
    );
    await _waitUntil(() => clientSession.isClosed);

    expect(fx.runtime.policyStore.policyFor(fx.clientId.id)?.revoked, isTrue);
    expect(fx.runtime.workspaceService.attachedPeerCount, 0);
    expect(fx.runtime.meshNode!.peerIds, isEmpty);
    expect(fx.runtime.activeTracker.snapshot, isEmpty);
    tun.stream.reset();
    await backend.close();
  }, timeout: const Timeout(Duration(seconds: 25)));

  test('MeshPolicyDiskStore enforces 0600 permissions, excludes ephemeral grants, and refuses symlinks', () async {
    final policyPath = p.join(tempDir.path, 'policy', 'mesh_policy.json');
    final disk = MeshPolicyDiskStore(policyPath);
    final store = MeshPolicyStore();
    final peerId = LinkIdentity.generate().id;

    store
      ..grant(
        peerId,
        CapabilityGrant(
          scope: MeshScope.sessionRead,
          duration: CapabilityGrantDuration.permanent,
        ),
      )
      ..grant(
        peerId,
        CapabilityGrant(
          scope: MeshScope.remoteHost,
          duration: CapabilityGrantDuration.session,
        ),
      );

    await disk.save(store);
    final stat = await File(policyPath).stat();
    expect(stat.mode & 0x1FF, 0x180, reason: 'expected strict 0600 mode');

    final loaded = await disk.load();
    final policy = loaded.policyFor(peerId);
    expect(policy, isNotNull);
    expect(policy!.grants.containsKey(MeshScope.sessionRead), isTrue);
    expect(policy.grants.containsKey(MeshScope.remoteHost), isFalse);

    // Symlink refusal on both load and save.
    final realFile = File(p.join(tempDir.path, 'real.json'));
    await realFile.writeAsString(store.encodeJson(permanentOnly: true));
    final linkPath = p.join(tempDir.path, 'policy_link.json');
    await Link(linkPath).create(realFile.path);
    final linkDisk = MeshPolicyDiskStore(linkPath);

    final loadedFromLink = await linkDisk.load();
    expect(loadedFromLink.policyFor(peerId), isNull);
    await expectLater(
      () => linkDisk.save(store),
      throwsA(isA<FileSystemException>()),
    );
  });

  testWidgets(
    'RemoteActiveSessionBanner shows for writing/runningAgent, hides when inactive, and uses no stock Material controls',
    (tester) async {
      final tracker = RemoteActiveSessionTracker();
      addTearDown(tracker.dispose);

      String? revokedPeer;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Overlay(
            initialEntries: [
              OverlayEntry(
                builder: (_) => Align(
                  alignment: Alignment.topCenter,
                  child: RemoteActiveSessionBanner(
                    tracker: tracker,
                    sessionId: 'sess-ui-1',
                    onRevokePeer: (id) => revokedPeer = id,
                  ),
                ),
              ),
            ],
          ),
        ),
      );

      // Initially hidden.
      expect(
        find.byKey(const ValueKey('remote-active-session-banner')),
        findsNothing,
      );

      // Spectating alone stays hidden.
      tracker.markActive(
        peerId: 'peer-1',
        sessionId: 'sess-ui-1',
        peerName: 'Laptop A',
        kind: RemoteActivityKind.spectating,
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('remote-active-session-banner')),
        findsNothing,
      );

      // Writing becomes visible.
      tracker.markActive(
        peerId: 'peer-1',
        sessionId: 'sess-ui-1',
        peerName: 'Laptop A',
        kind: RemoteActivityKind.writing,
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('remote-active-session-banner')),
        findsOneWidget,
      );
      expect(find.text('Laptop A is writing in this session'), findsOneWidget);

      // Confirm zero stock Material controls are rendered inside the banner.
      expect(find.byType(Scaffold), findsNothing);
      expect(find.byType(Card), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byType(Tooltip), findsNothing);
      expect(find.byType(IconButton), findsNothing);

      // Running agent updates text.
      tracker.markActive(
        peerId: 'peer-1',
        sessionId: 'sess-ui-1',
        peerName: 'Laptop A',
        kind: RemoteActivityKind.runningAgent,
      );
      expect(
        tracker.entriesForSession('sess-ui-1').single.kind,
        RemoteActivityKind.runningAgent,
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.text('Laptop A is running an agent in this session'),
        findsOneWidget,
      );

      // Clicking revoke invokes callback with exact peerId.
      await tester.tap(
        find.byKey(const ValueKey('remote-active-session-revoke')),
      );
      await tester.pump();
      expect(revokedPeer, 'peer-1');

      // Ending activity hides the banner.
      tracker.markInactive('peer-1', sessionId: 'sess-ui-1');
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('remote-active-session-banner')),
        findsNothing,
      );
    },
  );

  group('Blind review H1-H4 & P1 regressions', () {
    test('H1: non-remoteHost peer cannot upload remoteServer/0755 and dual-grant peer cannot upload 0755 to chatMedia', () async {
      final fx = await startDualIrohPair(
        grantWorkspace: true,
        grantRemoteHost: false,
        grantTunnel: false,
      );
      final serverInfo = await fx.serverLink.info();
      final session = await fx.clientMesh.connectPeer(
        LinkAddress(fx.serverId.id, addrs: _loopback(serverInfo)),
      );
      expect(session, isNotNull);

      final payload = Uint8List.fromList(utf8.encode('#!/bin/sh\necho hi\n'));
      final digest = sha256Hex(payload);

      // 1. Peer without remoteHost is rejected on BlobPool.remoteServer.
      final s1 = await session!.v3Peer.openBlobStream(raw: true);
      final ch1 = V3RawBlobByteChannel.outbound(
        (s1 as V3IncomingRawStream).stream,
      );
      try {
        await expectLater(
          const BlobTransferSession().put(
            ch1,
            sha256: digest,
            totalSize: payload.length,
            openFromOffset: (o) => Stream.value(payload.sublist(o)),
            pool: BlobPool.remoteServer,
            posixMode: blobModeExecutable,
          ),
          throwsA(isA<BlobException>()),
        );
      } finally {
        ch1.dispose();
      }

      // 2. Grant remoteHost (now dual-grant: sessionInteract + remoteHost).
      fx.runtime.policyStore.grant(
        fx.clientId.id,
        CapabilityGrant(
          scope: MeshScope.remoteHost,
          duration: CapabilityGrantDuration.permanent,
        ),
      );

      // Executable 0755 into chatMedia MUST still be rejected!
      final s2 = await session.v3Peer.openBlobStream(raw: true);
      final ch2 = V3RawBlobByteChannel.outbound(
        (s2 as V3IncomingRawStream).stream,
      );
      try {
        await expectLater(
          const BlobTransferSession().put(
            ch2,
            sha256: digest,
            totalSize: payload.length,
            openFromOffset: (o) => Stream.value(payload.sublist(o)),
            pool: BlobPool.chatMedia,
            posixMode: blobModeExecutable,
          ),
          throwsA(isA<BlobException>()),
        );
      } finally {
        ch2.dispose();
      }

      // Executable 0755 into remoteServer IS allowed for remoteHost peer.
      final s3 = await session.v3Peer.openBlobStream(raw: true);
      final ch3 = V3RawBlobByteChannel.outbound(
        (s3 as V3IncomingRawStream).stream,
      );
      try {
        final ack = await const BlobTransferSession().put(
          ch3,
          sha256: digest,
          totalSize: payload.length,
          openFromOffset: (o) => Stream.value(payload.sublist(o)),
          pool: BlobPool.remoteServer,
          posixMode: blobModeExecutable,
        );
        expect(ack.ok, isTrue);
      } finally {
        ch3.dispose();
      }
    }, timeout: const Timeout(Duration(seconds: 25)));

    test(
      'H1: unified blob stream accepts framed V3IncomingFramedStream',
      () async {
        final fx = await startDualIrohPair();
        const sessionId = 'sess-framed-blob';
        fx.runtime.workspaceService.registerSession(sessionId);
        final bytes = Uint8List.fromList(
          List<int>.generate(2048, (i) => i % 251),
        );
        final commit = await fx.runtime.blobStore.putLocal(
          bytes,
          mime: 'application/octet-stream',
          pool: BlobPool.chatMedia,
        );
        fx.runtime.blobAuthorizer.grantPeer(fx.clientId.id);
        fx.runtime.blobAuthorizer.registerSessionBlob(sessionId, commit.sha256);

        final serverInfo = await fx.serverLink.info();
        final session = await fx.clientMesh.connectPeer(
          LinkAddress(fx.serverId.id, addrs: _loopback(serverInfo)),
        );
        final incoming = await session!.v3Peer.openBlobStream(raw: false);
        final channel = V3FramedBlobByteChannel.outbound(
          (incoming as V3IncomingFramedStream).stream,
        );
        try {
          final got = await const BlobTransferSession().getBytes(
            channel,
            sha256: commit.sha256,
          );
          expect(got, equals(bytes));
        } finally {
          channel.dispose();
        }
      },
      timeout: const Timeout(Duration(seconds: 20)),
    );

    test('H2: revoked peer downgrading ALPN to baocode/link/2 is rejected and valid legacy v2 wraps LinkConnectionHoldOpen', () async {
      final serverId = LinkIdentity.generate();
      final revokedPhoneId = LinkIdentity.generate();
      final allowedPhoneId = LinkIdentity.generate();
      final serverLink = await IrohLinkNode.bindDual(
        identity: serverId,
        relays: const [],
        portmap: false,
        enable0Rtt: true,
      );
      final revokedClient = await IrohLinkNode.bind(
        identity: revokedPhoneId,
        relays: const [],
        accept: false,
        portmap: false,
      );
      final allowedClient = await IrohLinkNode.bind(
        identity: allowedPhoneId,
        relays: const [],
        accept: false,
        portmap: false,
      );
      final workspace = Workspace(projects: const [Project('demo', '/demo')]);
      final linkHost = LinkHost(
        workspace: workspace,
        platform: FakeLinkPlatform(),
      );
      await linkHost.load();
      await linkHost.setEnabled(true);

      var revokedSawLegacy = false;
      LinkConnection? wrappedLegacy;
      final runtime = DesktopV3Runtime(
        workspace: workspace,
        linkHost: linkHost,
        blobRootDir: Directory(p.join(tempDir.path, 'h2_cas')),
        serverCacheDir: Directory(p.join(tempDir.path, 'h2_srv')),
      );
      await runtime.initialize();
      runtime.policyStore.revoke(revokedPhoneId.id, reason: 'revoked');
      runtime.attachLinkNode(
        serverId,
        serverLink,
        onLegacyPeer: (legacy) {
          if (legacy.remote.toLowerCase() == revokedPhoneId.id) {
            revokedSawLegacy = true;
          }
          wrappedLegacy = IoLinkPlatform.wrapLegacyHoldOpen(legacy.connection);
          linkHost.acceptLegacyConnection(wrappedLegacy!);
        },
      );
      addTearDown(() async {
        await runtime.shutdown();
        await revokedClient.close();
        await allowedClient.close();
        await serverLink.close();
        linkHost.dispose();
        workspace.dispose();
      });

      final serverInfo = await serverLink.info();
      final revokedConn = await revokedClient.connect(
        LinkAddress(serverId.id, addrs: _loopback(serverInfo)),
      );
      await revokedConn.closed.timeout(const Duration(seconds: 5));
      expect(revokedSawLegacy, isFalse);

      final allowedConn = await allowedClient.connect(
        LinkAddress(serverId.id, addrs: _loopback(serverInfo)),
      );
      await _waitUntil(() => wrappedLegacy != null);
      expect(wrappedLegacy, isA<LinkConnectionHoldOpen>());
      (wrappedLegacy! as LinkConnectionHoldOpen).setHoldOpen(true);
      allowedConn.close();
    }, timeout: const Timeout(Duration(seconds: 20)));

    test('H3: dangling ancestor symlink is rejected before create() and startup policy load avoids write storm & expiring grants', () async {
      // 1. Dangling ancestor symlink must throw BEFORE creating subdirectories.
      final danglingTarget = p.join(tempDir.path, 'does_not_exist_target');
      final symlinkParent = p.join(tempDir.path, 'symlink_parent');
      await Link(symlinkParent).create(danglingTarget);
      final nestedPolicy = p.join(symlinkParent, 'nested', 'mesh_policy.json');
      final nestedRelay = p.join(symlinkParent, 'nested', 'relay_dir.json');

      await expectLater(
        () => MeshPolicyDiskStore(nestedPolicy).save(MeshPolicyStore()),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        () => RelayDirectoryDiskCache(nestedRelay).save(
          const RelayDirectoryState(
            lastGoodHomeRelay: 'https://relay.example.com',
          ),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(Directory(danglingTarget).existsSync(), isFalse);

      // 2. Startup policy load triggers 0 disk writes and drops non-permanent/expiring grants.
      final policyPath = p.join(tempDir.path, 'h3_state', 'mesh_policy.json');
      await Directory(p.dirname(policyPath)).create(recursive: true);
      final peerId = LinkIdentity.generate().id;
      final rawFile = File(policyPath);
      await rawFile.writeAsString(
        jsonEncode({
          'schema_version': 1,
          'policy_revision': 3,
          'peers': {
            peerId: {
              'peer_device_id': peerId,
              'policy_revision': 3,
              'grants': [
                {
                  'scope': MeshScope.sessionRead,
                  'enabled': true,
                  'duration': 'permanent',
                  'granted_at_ms': 1000,
                  'expires_at_ms': 0,
                },
                {
                  'scope': MeshScope.remoteHost,
                  'enabled': true,
                  'duration': 'permanent',
                  'granted_at_ms': 1000,
                  'expires_at_ms': 9999999999999,
                },
                {
                  'scope': MeshScope.sessionInteract,
                  'enabled': true,
                  'duration': 'session',
                  'granted_at_ms': 1000,
                },
              ],
            },
          },
        }),
      );
      final modifiedBefore = (await rawFile.stat()).modified;
      final countingDisk = _CountingPolicyDiskStore(policyPath);
      final workspace = Workspace(projects: const [Project('demo', '/demo')]);
      final runtime = DesktopV3Runtime(
        workspace: workspace,
        policyDiskStore: countingDisk,
        blobRootDir: Directory(p.join(tempDir.path, 'h3_cas')),
        serverCacheDir: Directory(p.join(tempDir.path, 'h3_srv')),
      );
      await runtime.initialize();
      await runtime.flushPolicy();

      expect(countingDisk.saveCalls, 0);
      expect((await rawFile.stat()).modified, modifiedBefore);
      final loaded = runtime.policyStore.policyFor(peerId);
      expect(loaded, isNotNull);
      expect(loaded!.grants.containsKey(MeshScope.sessionRead), isTrue);
      expect(loaded.grants.containsKey(MeshScope.remoteHost), isFalse);
      expect(loaded.grants.containsKey(MeshScope.sessionInteract), isFalse);

      await runtime.shutdown();
      workspace.dispose();
    });

    test('H4: peer disconnect cleans up RemoteHostBroker tunnels and #520 tracker without revoking peer', () async {
      final fx = await startDualIrohPair();
      final serverInfo = await fx.serverLink.info();
      final clientSession = await fx.clientMesh.connectPeer(
        LinkAddress(fx.serverId.id, addrs: _loopback(serverInfo)),
      );
      final echoServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(echoServer.close);
      echoServer.listen((sock) {
        sock.listen(sock.add, onDone: sock.close);
      });

      final peerHost = RemoteTarget.peerHost(fx.serverId.id);
      final connector = IrohPeerConnector(
        peerFactory: (_, {onProgress}) async => clientSession!.v3Peer,
        serverVersion: '1.0.0',
      );
      final backend = await connector.connectPeer(
        peerHost,
        sessionId: 'detach-tun-1',
      );
      final tun = await backend.openRawTunnel(
        pb.RawTunnelOpen(
          tunnel: pb.RawTunnelHeader(
            sessionId: backend.sessionId,
            mode: pb.RawTunnelHeader_Mode.MODE_CONNECT,
            targetHost: '127.0.0.1',
            targetPort: echoServer.port,
          ),
        ),
      );
      expect(fx.runtime.activeTracker.snapshot, isNotEmpty);

      // Simulate peer network drop / disconnect (NOT revoke).
      tun.stream.reset();
      await backend.close();
      await _waitUntil(() => fx.runtime.activeTracker.snapshot.isEmpty);
      expect(
        fx.runtime.policyStore.policyFor(fx.clientId.id)?.revoked,
        isFalse,
      );
      expect(fx.runtime.activeTracker.snapshot, isEmpty);
    }, timeout: const Timeout(Duration(seconds: 25)));

    test('H4: shutdown completes quickly without duplicate 5s GoingOfflineNotice and attachLinkNode guards disposed state', () async {
      final fx = await startDualIrohPair(
        goingOfflineTimeout: const Duration(milliseconds: 300),
      );
      final serverInfo = await fx.serverLink.info();
      await fx.clientMesh.connectPeer(
        LinkAddress(fx.serverId.id, addrs: _loopback(serverInfo)),
      );

      final sw = Stopwatch()..start();
      await fx.runtime.shutdown();
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(2000));
      expect(
        () => fx.runtime.attachLinkNode(fx.serverId, fx.serverLink),
        throwsStateError,
      );
    }, timeout: const Timeout(Duration(seconds: 15)));
  });

  group('Board #394 fallback RPC & revocation regressions', () {
    test('allowedSessions isolates legacy fallback RPCs fail-closed', () async {
      final workspace = Workspace(projects: const [Project('demo', '/demo')]);
      final syncHub = SyncHub();
      final blobStore = CasBlobStore(
        rootDir: Directory(p.join(tempDir.path, 'b394_allowed_cas')),
        authorizer: V3BlobScopeAuthorizer(),
      );
      await blobStore.init();
      addTearDown(() async {
        await blobStore.close();
        workspace.dispose();
      });

      final forwarded = <String>[];
      final service = V3WorkspaceService(
        workspace: workspace,
        syncHub: syncHub,
        blobStore: blobStore,
        fallbackRpcHandler: (peerId, method, params) async {
          forwarded.add('$method:${params['session'] ?? ''}');
          return {'ok': true};
        },
      );
      addTearDown(service.dispose);

      final peerId = LinkIdentity.generate().id;
      final policyStore = MeshPolicyStore()
        ..grant(
          peerId,
          CapabilityGrant(
            scope: MeshScope.sessionRead,
            duration: CapabilityGrantDuration.permanent,
          ),
        )
        ..grant(
          peerId,
          CapabilityGrant(
            scope: MeshScope.sessionInteract,
            duration: CapabilityGrantDuration.permanent,
          ),
        )
        ..grant(
          peerId,
          CapabilityGrant(
            scope: MeshScope.filesProject,
            duration: CapabilityGrantDuration.permanent,
          ),
        );
      final guard = AuthGuard(store: policyStore);
      final callbacks = service.callbacksForPeer(
        peerId,
        authGuard: guard,
        allowedSessions: const {'sess-allowed'},
      );

      V3RpcRequest makeReq(String method, Map<String, Object?> params) =>
          V3RpcRequest(
            requestId: 1,
            method: method,
            payload: _encodeJson(params),
            clientOpId: Uint8List(0),
            isEarlyData: false,
            traceId: 'trace-b394',
            cancelToken: V3CancelToken(),
            stream: _NoopV3FramedStream(),
            envelope: pb.FrameEnvelope(),
          );

      // ping is allowed for session-scoped peers.
      await callbacks.onRpc(makeReq(LinkMethods.ping, const {}));
      // Session-scoped methods on allowed session pass through.
      await callbacks.onRpc(
        makeReq(LinkMethods.open, const {'session': 'sess-allowed'}),
      );
      await callbacks.onRpc(
        makeReq(LinkMethods.send, const {'session': 'sess-allowed'}),
      );
      expect(forwarded, ['ping:', 'open:sess-allowed', 'send:sess-allowed']);

      // Disallowed session, missing session, bot/project smuggling, draft, files,
      // and global state fail closed.
      for (final req in [
        makeReq(LinkMethods.open, const {'session': 'sess-other'}),
        makeReq(LinkMethods.send, const {'session': 'sess-other'}),
        makeReq(LinkMethods.open, const {}),
        makeReq(LinkMethods.draft, const {'project': '/demo'}),
        makeReq(LinkMethods.send, const {
          'session': 'sess-allowed',
          'bot': 'bot-1',
        }),
        makeReq(LinkMethods.polishPrompt, const {
          'session': 'sess-allowed',
          'project': '/demo',
        }),
        makeReq(LinkMethods.read, const {'project': '/demo', 'path': 'a.txt'}),
        makeReq(LinkMethods.state, const {}),
      ]) {
        await expectLater(
          callbacks.onRpc(req),
          throwsA(
            isA<V3ProtocolException>().having(
              (e) => e.code,
              'code',
              pb.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
            ),
          ),
        );
      }
      expect(forwarded.length, 3);
    });

    test(
      'legacy file RPCs enforce files.project grant and allowlist',
      () async {
        final workspace = Workspace(
          projects: const [
            Project('demo', '/demo'),
            Project('secret', '/secret'),
          ],
        );
        final syncHub = SyncHub();
        final blobStore = CasBlobStore(
          rootDir: Directory(p.join(tempDir.path, 'b394_files_cas')),
          authorizer: V3BlobScopeAuthorizer(),
        );
        await blobStore.init();
        final bots = Bots(workspace: workspace, folders: MemoryBotFolders());
        await bots.start();
        final allowedBot = bots.save(
          name: 'Allowed',
          identity: '',
          abilities: const {},
        );
        addTearDown(() async {
          bots.dispose();
          await blobStore.close();
          workspace.dispose();
        });

        final forwarded = <String>[];
        final service = V3WorkspaceService(
          workspace: workspace,
          syncHub: syncHub,
          blobStore: blobStore,
          bots: bots,
          fallbackRpcHandler: (peerId, method, params) async {
            forwarded.add('$method:${params['project'] ?? ''}');
            return {'ok': true};
          },
        );
        addTearDown(service.dispose);

        final noFilesPeer = LinkIdentity.generate().id;
        final allowlistedPeer = LinkIdentity.generate().id;
        final policyStore = MeshPolicyStore()
          ..grant(
            noFilesPeer,
            CapabilityGrant(
              scope: MeshScope.sessionRead,
              duration: CapabilityGrantDuration.permanent,
            ),
          )
          ..grant(
            noFilesPeer,
            CapabilityGrant(
              scope: MeshScope.sessionInteract,
              duration: CapabilityGrantDuration.permanent,
            ),
          )
          ..grant(
            allowlistedPeer,
            CapabilityGrant(
              scope: MeshScope.filesProject,
              allowlist: ['/demo', allowedBot.folder],
              duration: CapabilityGrantDuration.permanent,
            ),
          );
        final guard = AuthGuard(store: policyStore);
        final noFilesCallbacks = service.callbacksForPeer(
          noFilesPeer,
          authGuard: guard,
        );
        final allowlistedCallbacks = service.callbacksForPeer(
          allowlistedPeer,
          authGuard: guard,
        );

        V3RpcRequest makeReq(String method, Map<String, Object?> params) =>
            V3RpcRequest(
              requestId: 1,
              method: method,
              payload: _encodeJson(params),
              clientOpId: Uint8List(0),
              isEarlyData: false,
              traceId: 'trace-files',
              cancelToken: V3CancelToken(),
              stream: _NoopV3FramedStream(),
              envelope: pb.FrameEnvelope(),
            );

        for (final method in const [
          LinkMethods.files,
          LinkMethods.folder,
          LinkMethods.read,
          LinkMethods.image,
          LinkMethods.download,
          LinkMethods.upload,
          LinkMethods.uploadPieces,
        ]) {
          expect(
            V3WorkspaceService.requiredScopeForLegacyMethod(method),
            MeshScope.filesProject,
          );
          await expectLater(
            noFilesCallbacks.onRpc(makeReq(method, const {'project': '/demo'})),
            throwsA(
              isA<V3ProtocolException>().having(
                (e) => e.code,
                'code',
                pb.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
              ),
            ),
          );
        }

        // Allowlisted peer is denied on /secret and missing project, admitted on /demo (and name 'demo').
        await expectLater(
          allowlistedCallbacks.onRpc(
            makeReq(LinkMethods.read, const {'project': '/secret'}),
          ),
          throwsA(
            isA<V3ProtocolException>().having(
              (e) => e.code,
              'code',
              pb.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
            ),
          ),
        );
        await expectLater(
          allowlistedCallbacks.onRpc(makeReq(LinkMethods.files, const {})),
          throwsA(
            isA<V3ProtocolException>().having(
              (e) => e.code,
              'code',
              pb.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
            ),
          ),
        );
        // `files` and `folder` ignore `params['bot']` in WorkspaceBridge, so
        // supplying an allowed bot alongside `/secret` must be rejected.
        for (final method in const [LinkMethods.files, LinkMethods.folder]) {
          await expectLater(
            allowlistedCallbacks.onRpc(
              makeReq(method, {'bot': allowedBot.id, 'project': '/secret'}),
            ),
            throwsA(
              isA<V3ProtocolException>().having(
                (e) => e.code,
                'code',
                pb.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
              ),
            ),
          );
        }
        await allowlistedCallbacks.onRpc(
          makeReq(LinkMethods.files, const {'project': '/demo'}),
        );
        await allowlistedCallbacks.onRpc(
          makeReq(LinkMethods.read, const {'project': 'demo'}),
        );
        await allowlistedCallbacks.onRpc(
          makeReq(LinkMethods.read, {'bot': allowedBot.id}),
        );
        expect(forwarded, ['files:/demo', 'read:demo', 'read:']);
      },
    );

    test(
      '0-RTT early data rejects legacy RPCs and LinkRemoteException maps 1:1',
      () async {
        final workspace = Workspace(projects: const [Project('demo', '/demo')]);
        final syncHub = SyncHub();
        final blobStore = CasBlobStore(
          rootDir: Directory(p.join(tempDir.path, 'b394_0rtt_cas')),
          authorizer: V3BlobScopeAuthorizer(),
        );
        await blobStore.init();
        addTearDown(() async {
          await blobStore.close();
          workspace.dispose();
        });

        final service = V3WorkspaceService(
          workspace: workspace,
          syncHub: syncHub,
          blobStore: blobStore,
          fallbackRpcHandler: (peerId, method, params) async {
            switch (method) {
              case 'sim.busy':
                throw LinkRemoteException(LinkErrors.busy, 'busy now');
              case 'sim.notFound':
                throw LinkRemoteException(LinkErrors.notFound, 'missing');
              case 'sim.unknown':
                throw LinkRemoteException(LinkErrors.unknown, 'nope');
              default:
                return {'ok': true};
            }
          },
        );
        addTearDown(service.dispose);

        final peerId = LinkIdentity.generate().id;
        final policyStore = MeshPolicyStore()
          ..grant(
            peerId,
            CapabilityGrant(
              scope: MeshScope.sessionRead,
              duration: CapabilityGrantDuration.permanent,
            ),
          )
          ..grant(
            peerId,
            CapabilityGrant(
              scope: MeshScope.sessionInteract,
              duration: CapabilityGrantDuration.permanent,
            ),
          )
          ..grant(
            peerId,
            CapabilityGrant(
              scope: MeshScope.filesProject,
              duration: CapabilityGrantDuration.permanent,
            ),
          );
        final callbacks = service.callbacksForPeer(
          peerId,
          authGuard: AuthGuard(store: policyStore),
        );

        V3RpcRequest makeReq(String method, {bool isEarlyData = false}) =>
            V3RpcRequest(
              requestId: 1,
              method: method,
              payload: _encodeJson(const {}),
              clientOpId: Uint8List(0),
              isEarlyData: isEarlyData,
              traceId: 'trace-0rtt',
              cancelToken: V3CancelToken(),
              stream: _NoopV3FramedStream(),
              envelope: pb.FrameEnvelope(),
            );

        for (final method in const [
          LinkMethods.ping,
          LinkMethods.state,
          LinkMethods.read,
        ]) {
          await expectLater(
            callbacks.onRpc(makeReq(method, isEarlyData: true)),
            throwsA(
              isA<V3ProtocolException>().having(
                (e) => e.code,
                'code',
                pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
              ),
            ),
          );
        }

        for (final entry in const {
          'sim.busy': pb.ErrorCode.ERROR_CODE_BUSY,
          'sim.notFound': pb.ErrorCode.ERROR_CODE_NOT_FOUND,
          'sim.unknown': pb.ErrorCode.ERROR_CODE_UNKNOWN_METHOD,
        }.entries) {
          await expectLater(
            callbacks.onRpc(makeReq(entry.key)),
            throwsA(
              isA<V3ProtocolException>().having(
                (e) => e.code,
                'code',
                entry.value,
              ),
            ),
          );
        }
      },
    );

    test('concurrent legacy RPCs for the same peer coalesce to a single WorkspaceBridge', () async {
      final fx = await startDualIrohPair();
      final serverInfo = await fx.serverLink.info();
      final session = await fx.clientMesh.connectPeer(
        LinkAddress(fx.serverId.id, addrs: _loopback(serverInfo)),
      );
      expect(session, isNotNull);

      final results = await Future.wait([
        session!.v3Peer.callRpc(
          LinkMethods.ping,
          _encodeJson(const {}),
          clientOpId: _opId(41),
        ),
        session.v3Peer.callRpc(
          LinkMethods.state,
          _encodeJson(const {}),
          clientOpId: _opId(42),
        ),
        session.v3Peer.callRpc(
          LinkMethods.ping,
          _encodeJson(const {}),
          clientOpId: _opId(43),
        ),
      ]);
      expect(results.length, 3);
      expect(fx.runtime.legacyBridgeCount, 1);
    }, timeout: const Timeout(Duration(seconds: 25)));

    test('revoking sessionInteract alone aborts an in-flight media upload without revoking peer', () async {
      final fx = await startDualIrohPair(
        grantWorkspace: true,
        grantRemoteHost: false,
        grantTunnel: false,
      );
      final serverInfo = await fx.serverLink.info();
      final session = await fx.clientMesh.connectPeer(
        LinkAddress(fx.serverId.id, addrs: _loopback(serverInfo)),
      );
      expect(session, isNotNull);

      final firstChunk = Uint8List.fromList(List<int>.filled(1024, 0x41));
      final secondChunk = Uint8List.fromList(List<int>.filled(1024, 0x42));
      final fullPayload = Uint8List(firstChunk.length + secondChunk.length)
        ..setRange(0, firstChunk.length, firstChunk)
        ..setRange(
          firstChunk.length,
          firstChunk.length + secondChunk.length,
          secondChunk,
        );
      final digest = sha256Hex(fullPayload);

      final incoming = await session!.v3Peer.openBlobStream(raw: true);
      final channel = V3RawBlobByteChannel.outbound(
        (incoming as V3IncomingRawStream).stream,
      );
      final chunkController = StreamController<List<int>>();
      final uploadFuture = const BlobTransferSession().put(
        channel,
        sha256: digest,
        totalSize: fullPayload.length,
        openFromOffset: (offset) {
          if (offset == 0) {
            chunkController.add(firstChunk);
          } else {
            chunkController.add(fullPayload.sublist(offset));
          }
          return chunkController.stream;
        },
        pool: BlobPool.chatMedia,
      );

      // Give the upload stream time to open and register its teardown hook.
      await Future<void>.delayed(const Duration(milliseconds: 120));

      // Revoke ONLY sessionInteract; peer itself remains unrevoked.
      fx.runtime.policyStore.revoke(
        fx.clientId.id,
        scope: MeshScope.sessionInteract,
        reason: 'revoke_write_only',
      );

      // Push the remaining payload and finish the client stream so put()
      // observes the server-side reset/abort instead of blocking locally.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (!chunkController.isClosed) {
        chunkController.add(secondChunk);
        await chunkController.close();
      }

      await expectLater(uploadFuture, throwsA(isA<Object>()));
      expect(
        fx.runtime.policyStore.policyFor(fx.clientId.id)?.revoked,
        isFalse,
      );
      expect(
        fx.runtime.policyStore
            .policyFor(fx.clientId.id)
            ?.grants
            .containsKey(MeshScope.sessionRead),
        isTrue,
      );
      channel.dispose();
    }, timeout: const Timeout(Duration(seconds: 25)));
  });

  group('Protocol v3 desktop P0 fixes', () {
    test('P0-1: bridges LinkHost.phones permissions, respects revocations, '
        'tracks screen toggles, metadata, and v3 online path', () async {
      final serverId = LinkIdentity.generate();
      final pairedPhoneId = LinkIdentity.generate();
      final revokedPhoneId = LinkIdentity.generate();

      final policyPath = p.join(tempDir.path, 'state', 'mesh_policy.json');
      final policyDisk = MeshPolicyDiskStore(policyPath);
      // Pre-seed an explicit revocation for revokedPhoneId on disk.
      final seedStore = MeshPolicyStore()
        ..revoke(revokedPhoneId.id, reason: 'user_revoked_previously');
      await policyDisk.save(seedStore);

      final fakePlatform = FakeLinkPlatform()
        ..kept = {
          'version': 2,
          'identity': serverId.toJson(),
          'enabled': true,
          'allowScreenView': false,
          'allowScreenControl': false,
          'phones': [
            PairedPhone(
              key: pairedPhoneId.publicKey,
              name: 'My Phone',
              system: 'iOS 26.1',
              pairedAt: DateTime.utc(2026, 12, 1),
            ).toJson(),
            PairedPhone(
              key: revokedPhoneId.publicKey,
              name: 'Revoked Phone',
              system: 'iOS 26.0',
              pairedAt: DateTime.utc(2026, 11, 1),
            ).toJson(),
          ],
        };

      final workspace = Workspace(projects: const [Project('demo', '/demo')]);
      final linkHost = LinkHost(
        workspace: workspace,
        platform: fakePlatform,
        wakeCheckInterval: Duration.zero,
      );
      final runtime = DesktopV3Runtime(
        workspace: workspace,
        linkHost: linkHost,
        policyDiskStore: policyDisk,
        blobRootDir: Directory(p.join(tempDir.path, 'p01_blobs')),
        serverCacheDir: Directory(p.join(tempDir.path, 'p01_cache')),
        relayDirectory: RelayDirectoryClient(
          verifier: RelayDirectoryVerifier(publicKeys: const {}),
          cacheStore: InMemoryRelayDirectoryCacheStore(),
          fallbackRelays: const [],
        ),
      );
      linkHost.meshSettings = runtime;

      final serverLink = await IrohLinkNode.bindDual(
        identity: serverId,
        relays: const [],
        portmap: false,
        enable0Rtt: true,
      );
      final phoneLink = await IrohLinkNode.bindDual(
        identity: pairedPhoneId,
        relays: const [],
        portmap: false,
        enable0Rtt: true,
      );
      final phoneMesh = MeshNode(
        identity: pairedPhoneId,
        linkNode: phoneLink,
        role: DeviceRole.mobile,
      );
      addTearDown(() async {
        await phoneMesh.close(sendOfflineNotice: false);
        await phoneLink.close();
        await runtime.shutdown();
        await serverLink.close();
        linkHost.dispose();
        workspace.dispose();
      });

      // Initialize runtime BEFORE linkHost.load() finishes to exercise the
      // production startup race order (`attachDesktopV3Runtime` -> `load()`).
      await runtime.initialize();
      await linkHost.load();

      // Paired phone automatically received base scopes without manual grants.
      final pairedPolicy = runtime.policyStore.policyFor(pairedPhoneId.id);
      expect(pairedPolicy, isNotNull);
      expect(pairedPolicy!.revoked, isFalse);
      expect(
        pairedPolicy.grants.keys,
        containsAll(const [
          MeshScope.sessionRead,
          MeshScope.sessionInteract,
          MeshScope.filesProject,
        ]),
      );
      expect(pairedPolicy.grants.containsKey(MeshScope.screenView), isFalse);
      expect(pairedPolicy.grants.containsKey(MeshScope.screenControl), isFalse);
      expect(pairedPolicy.grants.containsKey(MeshScope.remoteHost), isFalse);
      expect(runtime.authGuard.globalScreenViewEnabled, isFalse);
      expect(runtime.authGuard.globalScreenControlEnabled, isFalse);

      // Explicitly revoked phone MUST NOT be resurrected on load or updates.
      final revokedPolicy = runtime.policyStore.policyFor(revokedPhoneId.id);
      expect(revokedPolicy?.revoked, isTrue);
      expect(revokedPolicy?.grants, isEmpty);

      // Screen toggles dynamically grant/revoke screenView & screenControl.
      linkHost.setAllowScreenView(true);
      expect(runtime.authGuard.globalScreenViewEnabled, isTrue);
      expect(runtime.authGuard.globalScreenControlEnabled, isFalse);
      expect(
        runtime.policyStore
            .policyFor(pairedPhoneId.id)
            ?.grants
            .containsKey(MeshScope.screenView),
        isTrue,
      );
      expect(
        runtime.policyStore
            .policyFor(pairedPhoneId.id)
            ?.grants
            .containsKey(MeshScope.screenControl),
        isFalse,
      );
      expect(runtime.policyStore.policyFor(revokedPhoneId.id)?.revoked, isTrue);

      linkHost.setAllowScreenControl(true);
      expect(runtime.authGuard.globalScreenControlEnabled, isTrue);
      expect(
        runtime.policyStore
            .policyFor(pairedPhoneId.id)
            ?.grants
            .containsKey(MeshScope.screenControl),
        isTrue,
      );

      linkHost.setAllowScreenView(false);
      expect(runtime.authGuard.globalScreenViewEnabled, isFalse);
      expect(runtime.authGuard.globalScreenControlEnabled, isFalse);
      expect(
        runtime.policyStore
            .policyFor(pairedPhoneId.id)
            ?.grants
            .containsKey(MeshScope.screenView),
        isFalse,
      );
      expect(
        runtime.policyStore
            .policyFor(pairedPhoneId.id)
            ?.grants
            .containsKey(MeshScope.screenControl),
        isFalse,
      );

      // Real desktop metadata flows from LinkHost + appVersionString.
      expect(runtime.effectiveDeviceName, 'Test Mac');
      expect(runtime.effectiveOs, 'macOS 26.1');
      expect(runtime.effectiveAppVersion, appVersionString);

      final mesh = runtime.attachLinkNode(
        serverId,
        serverLink,
        ownsLinkNode: false,
      );
      expect(mesh.deviceName, 'Test Mac');
      expect(mesh.os, 'macOS 26.1');
      expect(mesh.appVersion, appVersionString);

      // Connect paired phone over real v3 -> SyncHello succeeds immediately
      // and LinkHost reports v3 online status + LAN path.
      final serverInfo = await serverLink.info();
      final session = await phoneMesh.connectPeer(
        LinkAddress(serverId.id, addrs: _loopback(serverInfo)),
      );
      expect(session, isNotNull);

      final helloRes = await session!.v3Peer.sendSyncHello(
        pb.SyncHello(protoVersion: pb.protocolV3Version),
      );
      expect(helloRes.ack.status, pb.SyncHelloStatus.SYNC_HELLO_STATUS_OK);

      await _waitUntil(() => linkHost.isConnected(pairedPhoneId.id));
      await _waitUntil(
        () => linkHost.pathOf(pairedPhoneId.id)?.kind == LinkPathKind.lan,
      );

      // State RPC returns real desktop DeviceInfo.
      final stateResp = await session.v3Peer.callRpc(
        LinkMethods.state,
        _encodeJson(const {}),
      );
      final stateJson = _decodeJson(stateResp.payload);
      expect(
        (stateJson['device'] as Map<String, Object?>?)?['name'],
        'Test Mac',
      );
      expect(
        (stateJson['device'] as Map<String, Object?>?)?['system'],
        'macOS 26.1',
      );

      // Unpairing on desktop revokes policy & disconnects v3 peer immediately.
      final phoneToUnpair = linkHost.phones.firstWhere(
        (ph) => ph.id == pairedPhoneId.id,
      );
      linkHost.unpair(phoneToUnpair);
      await _waitUntil(() => !linkHost.isConnected(pairedPhoneId.id));
      expect(runtime.policyStore.policyFor(pairedPhoneId.id)?.revoked, isTrue);

      // Re-pairing the same phone restores authorization.
      runtime.authorizePairedPhone(pairedPhoneId.id);
      final restored = runtime.policyStore.policyFor(pairedPhoneId.id);
      expect(restored?.revoked, isFalse);
      expect(
        restored?.grants.keys,
        containsAll(const [
          MeshScope.sessionRead,
          MeshScope.sessionInteract,
          MeshScope.filesProject,
        ]),
      );
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('P0-2: v3 remote screen uses STREAM_KIND_MEDIA with 17B header in either '
        'arrival order, enforces screenControl, and never touches RemoteHostBroker', () async {
      final serverId = LinkIdentity.generate();
      final phoneId = LinkIdentity.generate();
      final fakeScreenHost = _FakeV3BaoScreenHost();
      final screenHost = ScreenHostService(host: fakeScreenHost);
      final fakePlatform = FakeLinkPlatform()
        ..kept = {
          'version': 2,
          'identity': serverId.toJson(),
          'enabled': true,
          'allowScreenView': true,
          'allowScreenControl': true,
          'phones': [
            PairedPhone(
              key: phoneId.publicKey,
              name: 'Screen Phone',
              system: 'iOS 26.1',
              pairedAt: DateTime.utc(2026, 12, 1),
            ).toJson(),
          ],
        };

      final workspace = Workspace(projects: const [Project('demo', '/demo')]);
      final linkHost = LinkHost(
        workspace: workspace,
        platform: fakePlatform,
        screenHost: screenHost,
        wakeCheckInterval: Duration.zero,
      );
      final runtime = DesktopV3Runtime(
        workspace: workspace,
        linkHost: linkHost,
        screenHost: screenHost,
        blobRootDir: Directory(p.join(tempDir.path, 'p02_blobs')),
        serverCacheDir: Directory(p.join(tempDir.path, 'p02_cache')),
        relayDirectory: RelayDirectoryClient(
          verifier: RelayDirectoryVerifier(publicKeys: const {}),
          cacheStore: InMemoryRelayDirectoryCacheStore(),
          fallbackRelays: const [],
        ),
      );
      linkHost.meshSettings = runtime;

      final serverLink = await IrohLinkNode.bindDual(
        identity: serverId,
        relays: const [],
        portmap: false,
        enable0Rtt: true,
      );
      final phoneLink = await IrohLinkNode.bindDual(
        identity: phoneId,
        relays: const [],
        portmap: false,
        enable0Rtt: true,
      );
      final phoneMesh = MeshNode(
        identity: phoneId,
        linkNode: phoneLink,
        role: DeviceRole.mobile,
      );
      addTearDown(() async {
        await phoneMesh.close(sendOfflineNotice: false);
        await phoneLink.close();
        await runtime.shutdown();
        await serverLink.close();
        linkHost.dispose();
        screenHost.dispose();
        await fakeScreenHost.dispose();
        workspace.dispose();
      });

      await linkHost.load();
      await runtime.initialize();
      runtime.attachLinkNode(serverId, serverLink, ownsLinkNode: false);

      final serverInfo = await serverLink.info();
      final session = await phoneMesh.connectPeer(
        LinkAddress(serverId.id, addrs: _loopback(serverInfo)),
      );
      expect(session, isNotNull);

      Future<
        ({
          V3BufferedRawStream control,
          V3BufferedRawStream media,
          Map<String, Object?> handshake,
        })
      >
      openScreenPair({
        required int pairByte,
        required bool mediaFirst,
        String mode = 'control',
      }) async {
        final pairId = Uint8List.fromList(List<int>.filled(16, pairByte));
        late V3RawStream ctrlRaw;
        late V3RawStream mediaRaw;
        if (mediaFirst) {
          mediaRaw = ((await session!.v3Peer.openMediaStream(
            priority: pb.QuicPriority.QUIC_PRIORITY_LOW,
            raw: true,
          )) as V3IncomingRawStream).stream;
          await mediaRaw.write(
            V3ScreenMediaHeader.encode(
              role: V3ScreenMediaHeader.roleMedia,
              pairId: pairId,
            ),
          );
          // Allow first half-open stream to register before companion arrives.
          await Future<void>.delayed(const Duration(milliseconds: 60));
          ctrlRaw = ((await session.v3Peer.openMediaStream(
            priority: pb.QuicPriority.QUIC_PRIORITY_HIGH,
            raw: true,
          )) as V3IncomingRawStream).stream;
          await ctrlRaw.write(
            V3ScreenMediaHeader.encode(
              role: V3ScreenMediaHeader.roleControl,
              pairId: pairId,
            ),
          );
        } else {
          ctrlRaw = ((await session!.v3Peer.openMediaStream(
            priority: pb.QuicPriority.QUIC_PRIORITY_HIGH,
            raw: true,
          )) as V3IncomingRawStream).stream;
          await ctrlRaw.write(
            V3ScreenMediaHeader.encode(
              role: V3ScreenMediaHeader.roleControl,
              pairId: pairId,
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 60));
          mediaRaw = ((await session.v3Peer.openMediaStream(
            priority: pb.QuicPriority.QUIC_PRIORITY_LOW,
            raw: true,
          )) as V3IncomingRawStream).stream;
          await mediaRaw.write(
            V3ScreenMediaHeader.encode(
              role: V3ScreenMediaHeader.roleMedia,
              pairId: pairId,
            ),
          );
        }
        final ctrlBuf = V3BufferedRawStream(ctrlRaw);
        final mediaBuf = V3BufferedRawStream(mediaRaw);
        await ctrlBuf.write(_encodeJson({'mode': mode, 'display': 'active'}));
        final replyBytes = await ctrlBuf.readNextChunk(
          timeout: const Duration(seconds: 5),
        );
        expect(replyBytes, isNotNull);
        return (
          control: ctrlBuf,
          media: mediaBuf,
          handshake: _decodeJson(replyBytes!),
        );
      }

      // Case 1: Media (0x02) arrives BEFORE Control (0x01) — out-of-order pairing.
      final outOfOrder = await openScreenPair(pairByte: 0x11, mediaFirst: true);
      expect(outOfOrder.handshake['ok'], isTrue);
      expect(outOfOrder.handshake['codec'], 'h264');
      expect(outOfOrder.handshake['canControl'], isTrue);
      expect(runtime.pendingMediaPairCount, 0);
      // RemoteHostBroker was never touched.
      expect(runtime.activeTracker.snapshot, isEmpty);

      // StatusJsonPacket arrives on control stream.
      final statusChunk = await outOfOrder.control.readNextChunk(
        timeout: const Duration(seconds: 5),
      );
      expect(statusChunk, isNotNull);
      final statusPacket = ScreenProtocol.decode(statusChunk!);
      expect(statusPacket, isA<StatusJsonPacket>());
      expect((statusPacket as StatusJsonPacket).status.canControl, isTrue);

      // VideoFramePacket arrives on media stream.
      fakeScreenHost.framesController.add(
        EncodedVideoFrame(
          flags: EncodedVideoFrame.flagIdr,
          width: 1920,
          height: 1080,
          tsMs: 42,
          nalBytes: Uint8List.fromList([0, 0, 0, 1, 0x65, 0xAA]),
        ),
      );
      final videoChunk = await outOfOrder.media.readNextChunk(
        timeout: const Duration(seconds: 5),
      );
      expect(videoChunk, isNotNull);
      final videoPacket = ScreenProtocol.decode(videoChunk!);
      expect(videoPacket, isA<VideoFramePacket>());
      expect((videoPacket as VideoFramePacket).seq, 1);

      // InputEventPacket & FrameAckPacket & StreamConfig(forceIdr) flow on control stream.
      await outOfOrder.control.write(
        const ShortcutEvent(shortcut: ScreenShortcut.copy).toWirePacket(),
      );
      await outOfOrder.control.write(
        ScreenProtocol.encode(
          const FrameAckPacket(lastDecodedSeq: 1, clientTsMs: 50),
        ),
      );
      await outOfOrder.control.write(
        ScreenProtocol.encode(
          const StreamConfigPacket(config: ScreenStreamConfig(forceIdr: true)),
        ),
      );
      await _waitUntil(() => fakeScreenHost.injectedInputs.isNotEmpty);
      expect(
        ScreenInputEvent.fromNativePayload(
          fakeScreenHost.injectedInputs.single,
        ),
        const ShortcutEvent(shortcut: ScreenShortcut.copy),
      );
      await _waitUntil(
        () => fakeScreenHost.updateCalls.any((c) => c['forceIdr'] == true),
      );

      outOfOrder.control.reset();
      outOfOrder.media.reset();
      await _waitUntil(() => !screenHost.isActive);

      // Case 2: Control (0x01) arrives first while allowScreenControl is OFF ->
      // viewing succeeds with canControl=false and input events are blocked.
      linkHost.setAllowScreenControl(false);
      fakeScreenHost.injectedInputs.clear();
      final viewOnly = await openScreenPair(pairByte: 0x22, mediaFirst: false);
      expect(viewOnly.handshake['ok'], isTrue);
      expect(viewOnly.handshake['canControl'], isFalse);

      await viewOnly.control.write(
        const ShortcutEvent(shortcut: ScreenShortcut.paste).toWirePacket(),
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(fakeScreenHost.injectedInputs, isEmpty);

      viewOnly.control.reset();
      viewOnly.media.reset();
      await _waitUntil(() => !screenHost.isActive);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test(
      'P0-2 guards: rejects unauthorized peer, invalid role, duplicate role, '
      'enforces per-peer half-open cap, timeout cleanup, and revoke teardown',
      () async {
        final peerId = LinkIdentity.generate().id;
        final deniedPeerId = LinkIdentity.generate().id;
        final fakeScreenHost = _FakeV3BaoScreenHost();
        final screenHost = ScreenHostService(host: fakeScreenHost)
          ..setAllowView(true);
        final workspace = Workspace(projects: const [Project('demo', '/demo')]);
        final runtime = DesktopV3Runtime(
          workspace: workspace,
          screenHost: screenHost,
          mediaPairTimeout: const Duration(milliseconds: 150),
          maxPendingMediaPairsPerPeer: 2,
          blobRootDir: Directory(p.join(tempDir.path, 'p02g_blobs')),
          serverCacheDir: Directory(p.join(tempDir.path, 'p02g_cache')),
          relayDirectory: RelayDirectoryClient(
            verifier: RelayDirectoryVerifier(publicKeys: const {}),
            cacheStore: InMemoryRelayDirectoryCacheStore(),
            fallbackRelays: const [],
          ),
        );
        addTearDown(() async {
          await runtime.shutdown();
          screenHost.dispose();
          await fakeScreenHost.dispose();
          workspace.dispose();
        });
        await runtime.initialize();
        runtime.policyStore.grant(
          peerId,
          CapabilityGrant(
            scope: MeshScope.screenView,
            duration: CapabilityGrantDuration.permanent,
          ),
        );

        MemoryV3RawStream sendHalf(String targetPeer, Uint8List header) {
          final (clientRaw, serverRaw) = MemoryV3RawStream.pair();
          runtime.handleMediaStreamForTest(
            targetPeer,
            V3IncomingRawStream(
              prefixByte: pb.StreamKind.STREAM_KIND_MEDIA.value,
              stream: serverRaw,
            ),
          );
          if (!clientRaw.isClosed) {
            unawaited(clientRaw.write(header).catchError((_) {}));
          }
          return clientRaw;
        }

        // 1. Unauthorized peer (no screenView grant) is reset immediately.
        final deniedRaw = sendHalf(
          deniedPeerId,
          V3ScreenMediaHeader.encode(
            role: V3ScreenMediaHeader.roleControl,
            pairId: Uint8List(16),
          ),
        );
        await _waitUntil(() => deniedRaw.isClosed);
        expect(runtime.pendingMediaPairCount, 0);

        // 2. Invalid role byte (0x03) is reset immediately.
        final badRoleRaw = sendHalf(
          peerId,
          Uint8List.fromList([0x03, ...List<int>.filled(16, 1)]),
        );
        await _waitUntil(() => badRoleRaw.isClosed);
        expect(runtime.pendingMediaPairCount, 0);

        // 3. Duplicate role (0x01 twice with same pairId) resets the duplicate.
        final pairA = Uint8List.fromList(List<int>.filled(16, 0xAA));
        final firstCtrl = sendHalf(
          peerId,
          V3ScreenMediaHeader.encode(
            role: V3ScreenMediaHeader.roleControl,
            pairId: pairA,
          ),
        );
        await _waitUntil(() => runtime.pendingMediaPairCount == 1);
        final dupCtrl = sendHalf(
          peerId,
          V3ScreenMediaHeader.encode(
            role: V3ScreenMediaHeader.roleControl,
            pairId: pairA,
          ),
        );
        await _waitUntil(() => dupCtrl.isClosed);
        expect(runtime.pendingMediaPairCount, 1);

        // 4. Per-peer cap (maxPendingMediaPairsPerPeer = 2): 2nd pair accepted,
        // 3rd pair rejected immediately.
        final pairB = Uint8List.fromList(List<int>.filled(16, 0xBB));
        final secondHalf = sendHalf(
          peerId,
          V3ScreenMediaHeader.encode(
            role: V3ScreenMediaHeader.roleMedia,
            pairId: pairB,
          ),
        );
        await _waitUntil(() => runtime.pendingMediaPairCount == 2);
        final pairC = Uint8List.fromList(List<int>.filled(16, 0xCC));
        final cappedHalf = sendHalf(
          peerId,
          V3ScreenMediaHeader.encode(
            role: V3ScreenMediaHeader.roleControl,
            pairId: pairC,
          ),
        );
        await _waitUntil(() => cappedHalf.isClosed);
        expect(runtime.pendingMediaPairCount, 2);

        // 5. Half-open timeout automatically resets and cleans up pending slots.
        await _waitUntil(
          () => runtime.pendingMediaPairCount == 0,
          timeout: const Duration(seconds: 2),
        );
        expect(firstCtrl.isClosed, isTrue);
        expect(secondHalf.isClosed, isTrue);

        // 6. Revoking peer clears pending half-open streams immediately.
        final pairD = Uint8List.fromList(List<int>.filled(16, 0xDD));
        final beforeRevoke = sendHalf(
          peerId,
          V3ScreenMediaHeader.encode(
            role: V3ScreenMediaHeader.roleControl,
            pairId: pairD,
          ),
        );
        await _waitUntil(() => runtime.pendingMediaPairCount == 1);
        await runtime.revokePeer(peerId);
        expect(runtime.pendingMediaPairCount, 0);
        expect(beforeRevoke.isClosed, isTrue);
      },
    );

    test('P0-3 & P0-4: pushes legacy.event on STREAM_KIND_PUSH, handles push/unpair, '
        'materializes download LinkPieces, accepts bytesBase64 uploadPieces, and '
        'preserves images/mentions/files on open/send', () async {
      final serverId = LinkIdentity.generate();
      final phoneId = LinkIdentity.generate();

      final projectDir = Directory(p.join(tempDir.path, 'proj'));
      await projectDir.create(recursive: true);
      final sampleFile = File(p.join(projectDir.path, 'notes.bin'));
      final sampleBytes = Uint8List.fromList(
        List<int>.generate(4096, (i) => (i * 31) & 0xFF),
      );
      await sampleFile.writeAsBytes(sampleBytes);

      final prevDataDir = DataDirectory.current;
      final testDataDir = DataDirectory(p.join(tempDir.path, 'data'));
      DataDirectory.current = testDataDir;
      addTearDown(() => DataDirectory.current = prevDataDir);

      final fakePlatform = FakeLinkPlatform()
        ..kept = {
          'version': 2,
          'identity': serverId.toJson(),
          'enabled': true,
          'phones': [
            PairedPhone(
              key: phoneId.publicKey,
              name: 'Work Phone',
              system: 'iOS 26.1',
              pairedAt: DateTime.utc(2026, 12, 1),
            ).toJson(),
          ],
        };

      final project = Project('proj', projectDir.path);
      final recordedTurns = <KernelTurn>[];
      late final KernelDescriptor recordingDescriptor;
      recordingDescriptor = KernelDescriptor(
        id: 'recording-v3',
        label: 'Recording V3',
        icon: Icons.smart_toy_outlined,
        description: '',
        create: (_) => _RecordingV3Kernel(recordingDescriptor, recordedTurns),
      );
      final workspace = Workspace(
        projects: [project],
        kernels: [recordingDescriptor],
      );
      final thread = workspace.startAgent(project);
      final sessionId = WorkspaceBridge.idOf(thread);
      final linkHost = LinkHost(
        workspace: workspace,
        platform: fakePlatform,
        filesOf: (proj) => (files: IdeFileService(proj.root), paths: p.context),
        wakeCheckInterval: Duration.zero,
      );
      final runtime = DesktopV3Runtime(
        workspace: workspace,
        linkHost: linkHost,
        blobRootDir: Directory(p.join(tempDir.path, 'p03_blobs')),
        serverCacheDir: Directory(p.join(tempDir.path, 'p03_cache')),
        relayDirectory: RelayDirectoryClient(
          verifier: RelayDirectoryVerifier(publicKeys: const {}),
          cacheStore: InMemoryRelayDirectoryCacheStore(),
          fallbackRelays: const [],
        ),
      );
      linkHost.meshSettings = runtime;

      final serverLink = await IrohLinkNode.bindDual(
        identity: serverId,
        relays: const [],
        portmap: false,
        enable0Rtt: true,
      );
      final phoneLink = await IrohLinkNode.bindDual(
        identity: phoneId,
        relays: const [],
        portmap: false,
        enable0Rtt: true,
      );
      final legacyPushes = <V3PushMessage>[];
      final phoneMesh = MeshNode(
        identity: phoneId,
        linkNode: phoneLink,
        role: DeviceRole.mobile,
        onPush: (msg) {
          if (msg.subscriptionId == V3PushSubscriptions.legacyEvent) {
            legacyPushes.add(msg);
          }
        },
      );
      addTearDown(() async {
        await phoneMesh.close(sendOfflineNotice: false);
        await phoneLink.close();
        await runtime.shutdown();
        await serverLink.close();
        linkHost.dispose();
        workspace.dispose();
      });

      await linkHost.load();
      await runtime.initialize();
      runtime.attachLinkNode(serverId, serverLink, ownsLinkNode: false);

      final serverInfo = await serverLink.info();
      final session = await phoneMesh.connectPeer(
        LinkAddress(serverId.id, addrs: _loopback(serverInfo)),
      );
      expect(session, isNotNull);

      // 1. Open session via legacy fallback returns full LinkSessionUpdate
      // (choices, items, etc.) and registers streaming follow.
      final openResp = await session!.v3Peer.callRpc(
        LinkMethods.open,
        _encodeJson({'session': sessionId, 'window': 50}),
      );
      final openJson = _decodeJson(openResp.payload);
      expect(openJson['session'], sessionId);
      expect(openJson['items'], isA<List>());

      // 2. Send via legacy LinkMethods.send with images + mentions + files
      // preserves all fields and pushes streaming `session` update on
      // STREAM_KIND_PUSH (`subscriptionId=6`, `method='legacy.event'`).
      final png1x1 = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2dIAAAAASUVORK5CYII=',
      );
      final sendResp = await session.v3Peer.callRpc(
        LinkMethods.send,
        _encodeJson({
          'session': sessionId,
          'text': 'Check @notes.bin please',
          'mentions': ['notes.bin'],
          'files': ['extra.txt'],
          'images': [
            {
              'data': base64Encode(png1x1),
              'type': 'image/png',
              'name': 'p.png',
            },
          ],
        }),
      );
      final sendJson = _decodeJson(sendResp.payload);
      expect(sendJson['session'], sessionId);

      final userMsg = [
        for (var i = 0; i < thread.session.itemCount; i++)
          if (thread.session.itemAt(i) case final UserMessageItem msg) msg,
      ].last;
      expect(userMsg.images, hasLength(1));
      expect(recordedTurns, hasLength(1));
      expect(
        recordedTurns.single.mentions,
        containsAll(const ['notes.bin', 'extra.txt']),
      );
      expect(recordedTurns.single.images, hasLength(1));

      // Legacy bridge pushes `session` event via V3PushSubscriptions.legacyEvent.
      await _waitUntil(
        () => legacyPushes.any((m) {
          final body = _decodeJson(m.payload);
          return m.method == 'legacy.event' &&
              m.subscriptionId == V3PushSubscriptions.legacyEvent &&
              body['event'] == LinkEvents.session;
        }),
      );

      // Workspace mutation also pushes `state` event via legacy.event.
      workspace.rename(thread, 'Renamed Over V3');
      await _waitUntil(
        () => legacyPushes.any((m) {
          final body = _decodeJson(m.payload);
          return m.method == 'legacy.event' &&
              body['event'] == LinkEvents.state;
        }),
      );

      // 3. Native `session.send` delegates through legacy bridge when
      // onSendMessage is unset, preserving mentions/files & returning OpReceipt.
      final v3SendResp = await session.v3Peer.callRpc(
        'session.send',
        _encodeJson({
          'sessionId': sessionId,
          'text': 'Second turn',
          'files': ['second.txt'],
        }),
        clientOpId: _opId(0x77),
      );
      final receiptJson = _decodeJson(v3SendResp.payload);
      expect(receiptJson['accepted'], isTrue);
      expect(receiptJson['createdSessionId'], sessionId);
      expect(recordedTurns, hasLength(2));
      expect(recordedTurns.last.mentions, contains('second.txt'));

      // 4. Download with `pieces: true` materializes LinkPieces into base64
      // JSON without throwing JsonUnsupportedObjectError.
      final downloadResp = await session.v3Peer.callRpc(
        LinkMethods.download,
        _encodeJson({
          'project': project.path,
          'path': 'notes.bin',
          'pieces': true,
        }),
      );
      final downloadJson = _decodeJson(downloadResp.payload);
      expect(downloadJson['size'], sampleBytes.length);
      expect(
        base64Decode(downloadJson['data']! as String),
        equals(sampleBytes),
      );

      // Oversized LinkPieces cancels cleanly without buffering.
      var cancelledOversized = false;
      final hugeController = StreamController<Uint8List>(
        onCancel: () {
          cancelledOversized = true;
        },
      );
      final oversizedResult =
          await V3WorkspaceService.materializeLinkPiecesForV3(
            LinkPieces(LinkLimits.download + 1024, hugeController.stream),
          );
      expect(oversizedResult['tooLarge'], isTrue);
      expect(oversizedResult['size'], LinkLimits.download + 1024);
      expect(cancelledOversized, isTrue);

      // 5. uploadPieces accepts inline `bytesBase64` + `size` over v3.
      final uploadBytes = Uint8List.fromList(utf8.encode('uploaded over v3!'));
      final uploadResp = await session.v3Peer.callRpc(
        LinkMethods.uploadPieces,
        _encodeJson({
          'project': project.path,
          'name': 'report.txt',
          'size': uploadBytes.length,
          'bytesBase64': base64Encode(uploadBytes),
        }),
      );
      final uploadJson = _decodeJson(uploadResp.payload);
      final uploadedPath = uploadJson['path']! as String;
      expect(uploadedPath, endsWith('report.txt'));
      expect(await File(uploadedPath).readAsBytes(), equals(uploadBytes));

      // 6. LinkMethods.push registers APNs push config on LinkHost (no `unknown`).
      final apnsToken = 'a' * 64;
      await session.v3Peer.callRpc(
        LinkMethods.push,
        _encodeJson({
          'token': apnsToken,
          'sandbox': true,
          'done': 'Done on {device}',
        }),
      );
      expect(linkHost.phones.single.push?.token, apnsToken);
      expect(linkHost.phones.single.push?.sandbox, isTrue);

      // 7. LinkMethods.unpair replies cleanly, removes phone, and revokes peer.
      await session.v3Peer.callRpc(LinkMethods.unpair, _encodeJson(const {}));
      expect(linkHost.phones, isEmpty);
      await _waitUntil(
        () => runtime.policyStore.policyFor(phoneId.id)?.revoked == true,
      );
      await _waitUntil(() => !linkHost.isConnected(phoneId.id));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('review fix #1: shutdown() within 200ms of remote unpair persists '
        'revocation tombstone across restart', () async {
      final serverId = LinkIdentity.generate();
      final phoneId = LinkIdentity.generate();
      final policyPath = p.join(
        tempDir.path,
        'state',
        'unpair_shutdown_policy.json',
      );
      final policyDisk = MeshPolicyDiskStore(policyPath);
      final seedMobileJson = {
        'version': 2,
        'identity': serverId.toJson(),
        'enabled': true,
        'phones': [
          PairedPhone(
            key: phoneId.publicKey,
            name: 'Unpair Race Phone',
            system: 'iOS 26.1',
            pairedAt: DateTime.utc(2026, 12, 1),
          ).toJson(),
        ],
      };

      final fakePlatform1 = FakeLinkPlatform()
        ..kept = Map<String, Object?>.of(seedMobileJson);
      final workspace1 = Workspace(projects: const [Project('demo', '/demo')]);
      final linkHost1 = LinkHost(
        workspace: workspace1,
        platform: fakePlatform1,
        wakeCheckInterval: Duration.zero,
      );
      final runtime1 = DesktopV3Runtime(
        workspace: workspace1,
        linkHost: linkHost1,
        policyDiskStore: policyDisk,
        blobRootDir: Directory(p.join(tempDir.path, 'rev1_blobs')),
        serverCacheDir: Directory(p.join(tempDir.path, 'rev1_cache')),
        relayDirectory: RelayDirectoryClient(
          verifier: RelayDirectoryVerifier(publicKeys: const {}),
          cacheStore: InMemoryRelayDirectoryCacheStore(),
          fallbackRelays: const [],
        ),
      );
      linkHost1.meshSettings = runtime1;

      final serverLink1 = await IrohLinkNode.bindDual(
        identity: serverId,
        relays: const [],
        portmap: false,
        enable0Rtt: true,
      );
      final phoneLink = await IrohLinkNode.bindDual(
        identity: phoneId,
        relays: const [],
        portmap: false,
        enable0Rtt: true,
      );
      final phoneMesh = MeshNode(
        identity: phoneId,
        linkNode: phoneLink,
        role: DeviceRole.mobile,
      );
      addTearDown(() async {
        await phoneMesh.close(sendOfflineNotice: false);
        await phoneLink.close();
        await runtime1.shutdown();
        await serverLink1.close();
        linkHost1.dispose();
        workspace1.dispose();
      });

      await linkHost1.load();
      await runtime1.initialize();
      runtime1.attachLinkNode(serverId, serverLink1, ownsLinkNode: false);

      final serverInfo1 = await serverLink1.info();
      final session1 = await phoneMesh.connectPeer(
        LinkAddress(serverId.id, addrs: _loopback(serverInfo1)),
      );
      expect(session1, isNotNull);

      // Phone invokes unpair, then desktop immediately shuts down BEFORE the
      // 200ms drain timer can fire.
      await session1!.v3Peer.callRpc(LinkMethods.unpair, _encodeJson(const {}));
      await runtime1.shutdown();
      await serverLink1.close();

      // Simulate restart with a brand-new runtime reading the same
      // mesh_policy.json (even if a stale mobile.json still listed the phone).
      final fakePlatform2 = FakeLinkPlatform()
        ..kept = Map<String, Object?>.of(seedMobileJson);
      final workspace2 = Workspace(projects: const [Project('demo', '/demo')]);
      final linkHost2 = LinkHost(
        workspace: workspace2,
        platform: fakePlatform2,
        wakeCheckInterval: Duration.zero,
      );
      final runtime2 = DesktopV3Runtime(
        workspace: workspace2,
        linkHost: linkHost2,
        policyDiskStore: MeshPolicyDiskStore(policyPath),
        blobRootDir: Directory(p.join(tempDir.path, 'rev2_blobs')),
        serverCacheDir: Directory(p.join(tempDir.path, 'rev2_cache')),
        relayDirectory: RelayDirectoryClient(
          verifier: RelayDirectoryVerifier(publicKeys: const {}),
          cacheStore: InMemoryRelayDirectoryCacheStore(),
          fallbackRelays: const [],
        ),
      );
      linkHost2.meshSettings = runtime2;
      addTearDown(() async {
        await runtime2.shutdown();
        linkHost2.dispose();
        workspace2.dispose();
      });

      await runtime2.initialize();
      await linkHost2.load();

      final reloadedPolicy = runtime2.policyStore.policyFor(phoneId.id);
      expect(reloadedPolicy?.revoked, isTrue);
      expect(reloadedPolicy?.grants, isEmpty);
    }, timeout: const Timeout(Duration(seconds: 25)));

    test('review fix #3: per-peer unready media quota caps awaiting-17B-header '
        'and paired-awaiting-handshake streams', () async {
      final peerId = LinkIdentity.generate().id;
      final fakeScreenHost = _FakeV3BaoScreenHost();
      final screenHost = ScreenHostService(host: fakeScreenHost)
        ..setAllowView(true);
      final workspace = Workspace(projects: const [Project('demo', '/demo')]);
      final runtime = DesktopV3Runtime(
        workspace: workspace,
        screenHost: screenHost,
        mediaPairTimeout: const Duration(milliseconds: 220),
        maxPendingMediaPairsPerPeer: 2,
        blobRootDir: Directory(p.join(tempDir.path, 'p02_unready_blobs')),
        serverCacheDir: Directory(p.join(tempDir.path, 'p02_unready_cache')),
        relayDirectory: RelayDirectoryClient(
          verifier: RelayDirectoryVerifier(publicKeys: const {}),
          cacheStore: InMemoryRelayDirectoryCacheStore(),
          fallbackRelays: const [],
        ),
      );
      addTearDown(() async {
        await runtime.shutdown();
        screenHost.dispose();
        await fakeScreenHost.dispose();
        workspace.dispose();
      });
      await runtime.initialize();
      runtime.policyStore.grant(
        peerId,
        CapabilityGrant(
          scope: MeshScope.screenView,
          duration: CapabilityGrantDuration.permanent,
        ),
      );

      MemoryV3RawStream openSilentMediaStream() {
        final (clientRaw, serverRaw) = MemoryV3RawStream.pair();
        runtime.handleMediaStreamForTest(
          peerId,
          V3IncomingRawStream(
            prefixByte: pb.StreamKind.STREAM_KIND_MEDIA.value,
            stream: serverRaw,
          ),
        );
        return clientRaw;
      }

      // Phase A: 2 silent streams waiting for 17-byte header consume the
      // per-peer cap; the 3rd silent stream is immediately rejected & reset.
      final silent1 = openSilentMediaStream();
      final silent2 = openSilentMediaStream();
      await _waitUntil(() => runtime.unreadyMediaSlotCount == 2);
      expect(silent1.isClosed, isFalse);
      expect(silent2.isClosed, isFalse);

      final silent3 = openSilentMediaStream();
      await _waitUntil(() => silent3.isClosed);
      expect(runtime.unreadyMediaSlotCount, 2);

      // Once mediaPairTimeout elapses, silent1 & silent2 are cleaned up.
      await _waitUntil(
        () => runtime.unreadyMediaSlotCount == 0,
        timeout: const Duration(seconds: 2),
      );
      expect(silent1.isClosed, isTrue);
      expect(silent2.isClosed, isTrue);

      // Phase C: 2 paired control+media streams staying silent on handshake
      // JSON consume the per-peer cap; a 3rd stream is immediately rejected.
      Future<(MemoryV3RawStream, MemoryV3RawStream)> openSilentPair(
        int pairByte,
      ) async {
        final pairId = Uint8List.fromList(List<int>.filled(16, pairByte));
        final ctrl = openSilentMediaStream();
        await ctrl.write(
          V3ScreenMediaHeader.encode(
            role: V3ScreenMediaHeader.roleControl,
            pairId: pairId,
          ),
        );
        await _waitUntil(() => runtime.pendingMediaPairCount == 1);
        final media = openSilentMediaStream();
        await media.write(
          V3ScreenMediaHeader.encode(
            role: V3ScreenMediaHeader.roleMedia,
            pairId: pairId,
          ),
        );
        await _waitUntil(() => runtime.pendingMediaPairCount == 0);
        return (ctrl, media);
      }

      final (ctrl1, media1) = await openSilentPair(0x51);
      expect(runtime.unreadyMediaSlotCount, 1);
      final (ctrl2, media2) = await openSilentPair(0x52);
      expect(runtime.unreadyMediaSlotCount, 2);
      expect(ctrl1.isClosed, isFalse);
      expect(media1.isClosed, isFalse);
      expect(ctrl2.isClosed, isFalse);
      expect(media2.isClosed, isFalse);

      // 3rd stream while 2 pairs are awaiting handshake is rejected immediately.
      final overflowStream = openSilentMediaStream();
      await _waitUntil(() => overflowStream.isClosed);
      expect(runtime.unreadyMediaSlotCount, 2);

      // Revoking peer immediately tears down all handshaking pairs & clears slots.
      await runtime.revokePeer(peerId);
      expect(runtime.unreadyMediaSlotCount, 0);
      expect(ctrl1.isClosed, isTrue);
      expect(media1.isClosed, isTrue);
      expect(ctrl2.isClosed, isTrue);
      expect(media2.isClosed, isTrue);
    });
  });
}

class _FakeV3BaoScreenHost extends BaoScreenHost {
  _FakeV3BaoScreenHost() : super.base();

  final StreamController<EncodedVideoFrame> framesController =
      StreamController<EncodedVideoFrame>.broadcast();
  final StreamController<bool> localInputYieldController =
      StreamController<bool>.broadcast();
  final StreamController<ScreenPermissions> permissionsController =
      StreamController<ScreenPermissions>.broadcast();
  final List<Uint8List> injectedInputs = [];
  final List<Map<String, Object?>> updateCalls = [];

  @override
  Stream<EncodedVideoFrame> get frames => framesController.stream;

  @override
  Stream<bool> get localInputYielding => localInputYieldController.stream;

  @override
  Stream<ScreenPermissions> get permissionsChanged =>
      permissionsController.stream;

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
      id: 0,
      name: 'Main Display',
      width: 1920,
      height: 1080,
      scale: 2.0,
      primary: true,
      active: true,
    ),
  ];

  @override
  Future<ScreenCaptureResult> startCapture({
    required int displayId,
    required int maxWidth,
    required int maxHeight,
    required int fps,
    required int bitrateKbps,
  }) async => const ScreenCaptureResult(ok: true, width: 1920, height: 1080);

  @override
  Future<bool> updateCapture({
    int? displayId,
    int? maxWidth,
    int? maxHeight,
    int? fps,
    int? bitrateKbps,
    bool? forceIdr,
  }) async {
    updateCalls.add({
      'displayId': displayId,
      'maxWidth': maxWidth,
      'maxHeight': maxHeight,
      'fps': fps,
      'bitrateKbps': bitrateKbps,
      'forceIdr': forceIdr ?? false,
    });
    return true;
  }

  @override
  Future<void> stopCapture() async {}

  @override
  Future<bool> injectInput(Uint8List payload) async {
    injectedInputs.add(Uint8List.fromList(payload));
    return true;
  }

  @override
  Future<String?> readClipboard() async => '';

  @override
  Future<bool> writeClipboard(String text) async => true;

  @override
  Future<void> dispose() async {
    await framesController.close();
    await localInputYieldController.close();
    await permissionsController.close();
  }
}

class _RecordingV3Kernel implements AgentKernel, AcceptsImages {
  _RecordingV3Kernel(this.descriptor, this.turns);

  @override
  final KernelDescriptor descriptor;

  final List<KernelTurn> turns;
  final StreamController<KernelEvent> _events =
      StreamController<KernelEvent>.broadcast();

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => null;

  int _seq = 1;

  @override
  void send(KernelTurn turn) {
    turns.add(turn);
    _events
      ..add(TurnStarted(_seq++, turn.id))
      ..add(
        ItemUpserted(
          _seq++,
          'user-${turn.id}',
          UserMessageItem(text: turn.text, images: turn.images),
        ),
      )
      ..add(
        ItemUpserted(
          _seq++,
          'asst-${turn.id}',
          const AssistantTextItem('reply over v3'),
        ),
      )
      ..add(TurnEnded(_seq++, turn.id));
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release({bool force = false}) {}

  @override
  void dispose() {
    unawaited(_events.close());
  }

  @override
  Future<void> get stopped => Future.value();
}

final class _NoopV3FramedStream implements V3FramedStream {
  @override
  bool get isEarlyData => false;

  @override
  bool get isClosed => false;

  @override
  void setPriority(int priority) {}

  @override
  Future<void> sendFrame(int flags, int dictId, Uint8List bytes) async {}

  @override
  Stream<V3Frame> get frames => const Stream<V3Frame>.empty();

  @override
  Future<void> finish() async {}

  @override
  void reset() {}
}

final class _CountingPolicyDiskStore extends MeshPolicyDiskStore {
  _CountingPolicyDiskStore(super.path);

  int saveCalls = 0;

  @override
  Future<void> save(MeshPolicyStore store) {
    saveCalls++;
    return super.save(store);
  }
}
