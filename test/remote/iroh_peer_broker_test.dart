@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_link/blob.dart';
import 'package:bao_link/mesh.dart';
import 'package:bao_link/v3.dart';
// `bao_proto` is a workspace package transitively referenced through `bao_link`.
// ignore: depend_on_referenced_packages
import 'package:bao_proto/bao_proto.dart' as pb;
import 'package:bao_remote/server.dart';
import 'package:baocode/remote/iroh_peer_backend.dart';
import 'package:baocode/remote/project_host.dart';
import 'package:baocode/remote/remote_host_broker.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// In-process real [RemoteServer] + [ServerMux] handle used by
/// [RemoteHostBroker] tests so every RPC, PTY, Proc, TCP tunnel, and Blob
/// operation executes against the genuine pure-Dart server stack.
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
  Future<RemoteRpcChannel> openRpcChannel() async {
    return RemoteRpcChannel(
      incoming: _serverToClient.stream,
      write: (data) async {
        if (!_clientToServer.isClosed) _clientToServer.add(data);
      },
      close: () async {},
    );
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await server.shutdown();
    if (!_clientToServer.isClosed) await _clientToServer.close();
    if (!_serverToClient.isClosed) await _serverToClient.close();
  }
}

/// Encodes a protobuf varint field 4 (`hop_count`) manually to verify host B
/// rejects legacy multi-hop smuggling even though field 4 is reserved.
Uint8List _encodeSshJumpWithLegacyHopCount({
  required String alias,
  required String host,
  required int port,
  required int hopCount,
}) {
  final base = pb.SshJumpRequest(
    targetAlias: alias,
    targetHost: host,
    targetPort: port,
  ).writeToBuffer();
  final builder = BytesBuilder(copy: false)
    ..add(base)
    ..addByte((4 << 3) | 0) // field 4, wire type varint
    ..addByte(hopCount & 0x7F);
  return builder.takeBytes();
}

String _sha256Hex(List<int> bytes) => '${crypto.sha256.convert(bytes)}';

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
}

void main() {
  final peerA = 'a' * 64;
  final peerB = 'b' * 64;
  final otherPeer = 'c' * 64;
  final platform = currentHostServerPlatform();

  late Directory temp;
  late Directory cacheDir;
  late Directory casDir;
  late Directory serverDataDir;
  late Directory projectDir;
  late MeshPolicyStore policyStore;
  late AuthGuard authGuard;
  late CasBlobStore casStore;
  late RemoteActiveSessionTracker tracker;
  late List<_InProcessServerHandle> launchedHandles;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('baocode-iroh-broker-test-');
    cacheDir = Directory(p.join(temp.path, 'cache'))..createSync();
    casDir = Directory(p.join(temp.path, 'cas'))..createSync();
    serverDataDir = Directory(p.join(temp.path, 'server-data'))..createSync();
    projectDir = Directory(p.join(temp.path, 'project'))..createSync();

    policyStore = MeshPolicyStore();
    authGuard = AuthGuard(store: policyStore);
    casStore = CasBlobStore(
      rootDir: casDir,
      authorizer: const AllowAllBlobAuthorizer(),
      poolQuotas: const {BlobPool.remoteServer: null},
    );
    await casStore.init();
    tracker = RemoteActiveSessionTracker();
    launchedHandles = [];
  });

  tearDown(() async {
    for (final handle in [...launchedHandles]) {
      await handle.close();
    }
    tracker.dispose();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  ({
    RemoteHostBroker broker,
    IrohPeerConnector connector,
    List<V3Peer> peersToClose,
  })
  createSetup({
    Map<String, String> localBinaryCandidates = const {},
    BrokerApprovalHandler? onApprovalRequired,
    BrokerDnsResolver? dnsResolver,
    BrokerTunnelDialer? tunnelDialer,
    SshJumpEndpointResolver? sshJumpResolver,
    LocalServerBinaryProvider? serverBinaryProvider,
    String serverVersion = '2.0.19',
  }) {
    final peersToClose = <V3Peer>[];
    final resolver = ServerBinaryCacheResolver(
      cacheDir: cacheDir,
      casStore: casStore,
      localBinaryCandidates: localBinaryCandidates,
    );
    final broker = RemoteHostBroker(
      authGuard: authGuard,
      cacheResolver: resolver,
      casStore: casStore,
      activeTracker: tracker,
      onApprovalRequired: onApprovalRequired,
      dnsResolver: dnsResolver ?? InternetAddress.lookup,
      tunnelDialer: tunnelDialer,
      sshJumpResolver: sshJumpResolver,
      sessionLauncher:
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
              dataDir: serverDataDir.path,
            );
            launchedHandles.add(handle);
            return handle;
          },
    );

    final connector = IrohPeerConnector(
      serverVersion: serverVersion,
      targetPlatform: platform,
      serverBinaryProvider: serverBinaryProvider,
      projectRoot: projectDir.path,
      peerFactory: (peerId, {onProgress}) async {
        final (connA, connB) = MemoryV3Connection.pair(a: peerA, b: peerB);
        final v3B = broker.attachConnection(connB, peerId: peerA);
        final v3A = V3Peer(connection: connA);
        peersToClose
          ..add(v3A)
          ..add(v3B);
        return v3A;
      },
    );

    return (broker: broker, connector: connector, peersToClose: peersToClose);
  }

  group('3-tier baocode-server cache shortcut', () {
    test('CACHE_HIT connects in 1-RTT when verified binary exists', () async {
      policyStore.grant(peerA, CapabilityGrant(scope: MeshScope.remoteHost));
      final bytes = utf8.encode('#!/bin/sh\necho fake-server\n');
      final sha = _sha256Hex(bytes);
      final cachedFile = File(
        p.join(
          cacheDir.path,
          '2.0.19',
          ServerBinaryCacheResolver.binaryFileName(platform),
        ),
      );
      cachedFile.parent.createSync(recursive: true);
      cachedFile.writeAsBytesSync(bytes);

      final env = createSetup(
        serverBinaryProvider: (version, plat) async =>
            LocalServerBinaryArtifact.fromFile(
              version: version,
              platform: plat,
              file: cachedFile,
              sha256Hex: sha,
            ),
      );
      addTearDown(() async {
        await env.broker.dispose();
        for (final p in List.of(env.peersToClose)) {
          await p.close();
        }
      });

      final backend = await env.connector.connectPeer('peer:$peerB');
      expect(backend.cacheTier, pb.ServerCacheTier.SERVER_CACHE_TIER_CACHE_HIT);
      expect(backend.brokerHello.rawMuxActive, isTrue);
      expect(backend.hello.version, '2.0.19');
      await backend.close();
    });

    test('LOCAL_HARDLINK reuses host local build with 0755 mode', () async {
      policyStore.grant(peerA, CapabilityGrant(scope: MeshScope.remoteHost));
      final localFile = File(p.join(temp.path, 'local-baocode-server'));
      final bytes = utf8.encode('local-build-payload-v2');
      localFile.writeAsBytesSync(bytes);
      final sha = _sha256Hex(bytes);

      final env = createSetup(
        localBinaryCandidates: {platform: localFile.path},
        serverBinaryProvider: (version, plat) async =>
            LocalServerBinaryArtifact.fromFile(
              version: version,
              platform: plat,
              file: localFile,
              sha256Hex: sha,
            ),
      );
      addTearDown(() async {
        await env.broker.dispose();
        for (final p in List.of(env.peersToClose)) {
          await p.close();
        }
      });

      final backend = await env.connector.connectPeer('peer:$peerB');
      expect(
        backend.cacheTier,
        pb.ServerCacheTier.SERVER_CACHE_TIER_LOCAL_HARDLINK,
      );
      final installed = File(
        p.join(
          cacheDir.path,
          '2.0.19',
          ServerBinaryCacheResolver.binaryFileName(platform),
        ),
      );
      expect(installed.existsSync(), isTrue);
      expect(installed.readAsBytesSync(), bytes);
      final mode = installed.statSync().mode & 0x1FF;
      expect(mode, 0x1ED);
      await backend.close();
    });

    test('UPLOAD_REQUIRED pushes binary over STREAM_KIND_BLOB with SHA-256 and 0755', () async {
      policyStore.grant(peerA, CapabilityGrant(scope: MeshScope.remoteHost));
      final payload = Uint8List.fromList(
        List<int>.generate(150 * 1024, (i) => (i * 31) & 0xFF),
      );
      final srcFile = File(p.join(temp.path, 'upload-baocode-server'));
      srcFile.writeAsBytesSync(payload);
      final sha = _sha256Hex(payload);

      final env = createSetup(
        serverBinaryProvider: (version, plat) async =>
            LocalServerBinaryArtifact.fromFile(
              version: version,
              platform: plat,
              file: srcFile,
              sha256Hex: sha,
            ),
      );
      addTearDown(() async {
        await env.broker.dispose();
        for (final p in List.of(env.peersToClose)) {
          await p.close();
        }
      });

      final backend = await env.connector.connectPeer('peer:$peerB');
      expect(backend.cacheTier, pb.ServerCacheTier.SERVER_CACHE_TIER_CACHE_HIT);
      final casMeta = casStore.lookupMeta(sha);
      expect(casMeta, isNotNull);
      expect(casMeta!.pool, BlobPool.remoteServer);
      expect(casMeta.posixMode, blobModeExecutable);

      final installed = File(
        p.join(
          cacheDir.path,
          '2.0.19',
          ServerBinaryCacheResolver.binaryFileName(platform),
        ),
      );
      expect(installed.existsSync(), isTrue);
      expect(_sha256Hex(installed.readAsBytesSync()), sha);
      expect(installed.statSync().mode & 0x1FF, 0x1ED);
      await backend.close();
    });

    test(
      'rejects unsafe server_version path traversal and corrupt upload',
      () async {
        policyStore.grant(peerA, CapabilityGrant(scope: MeshScope.remoteHost));
        final env = createSetup();
        addTearDown(() async {
          await env.broker.dispose();
        });

        await expectLater(
          env.broker.handleOpenSession(
            peerA,
            pb.RemoteOpenSessionRequest(
              serverVersion: '../escape',
              platform: platform,
              sessionId: 'sess-0001',
            ),
          ),
          throwsA(isA<V3ProtocolException>()),
        );

        // Corrupt binary upload must fail SHA-256 verification.
        final (connA, connB) = MemoryV3Connection.pair(a: peerA, b: peerB);
        final v3B = env.broker.attachConnection(connB, peerId: peerA);
        final v3A = V3Peer(connection: connA);
        addTearDown(() async {
          await v3A.close();
          await v3B.close();
        });

        final wrongBytes = Uint8List.fromList(utf8.encode('tampered-bytes'));
        final fakeExpectedSha = _sha256Hex(utf8.encode('expected-good-bytes'));
        final incoming = await v3A.openBlobStream(raw: true);
        final channel = V3RawBlobByteChannel(
          (incoming as V3IncomingRawStream).stream,
          stripOutgoingStreamKind: true,
        );
        final ack = await const BlobTransferSession().put(
          channel,
          sha256: fakeExpectedSha,
          totalSize: wrongBytes.length,
          openFromOffset: (offset) => Stream.value(wrongBytes.sublist(offset)),
          pool: BlobPool.remoteServer,
          posixMode: blobModeExecutable,
        );
        expect(ack.ok, isFalse);
        expect(ack.fallbackFullUpload, isTrue);

        // Unauthorized peer cannot upload into remoteServer pool.
        final (uConnA, uConnB) = MemoryV3Connection.pair(
          a: otherPeer,
          b: peerB,
        );
        final uV3B = env.broker.attachConnection(uConnB, peerId: otherPeer);
        final uV3A = V3Peer(connection: uConnA);
        addTearDown(() async {
          await uV3A.close();
          await uV3B.close();
        });
        final uIncoming = await uV3A.openBlobStream(raw: true);
        final uChannel = V3RawBlobByteChannel(
          (uIncoming as V3IncomingRawStream).stream,
          stripOutgoingStreamKind: true,
        );
        await expectLater(
          const BlobTransferSession().put(
            uChannel,
            sha256: _sha256Hex(wrongBytes),
            totalSize: wrongBytes.length,
            openFromOffset: (offset) =>
                Stream.value(wrongBytes.sublist(offset)),
            pool: BlobPool.remoteServer,
            posixMode: blobModeExecutable,
          ),
          throwsA(isA<BlobException>()),
        );
      },
    );
  });

  group('Real RemoteServer + ServerMux over IrohPeerBackend', () {
    late File serverBin;
    late String serverSha;

    setUp(() {
      serverBin = File(
        p.join(
          cacheDir.path,
          '2.0.19',
          ServerBinaryCacheResolver.binaryFileName(platform),
        ),
      );
      serverBin.parent.createSync(recursive: true);
      final bytes = utf8.encode('#!/bin/sh\nexit 0\n');
      serverBin.writeAsBytesSync(bytes);
      serverSha = _sha256Hex(bytes);
    });

    test('files list/read/write, PTY, Proc, and Blob mux round-trip', () async {
      policyStore.grant(peerA, CapabilityGrant(scope: MeshScope.remoteHost));
      final env = createSetup(
        serverBinaryProvider: (version, plat) async =>
            LocalServerBinaryArtifact.fromFile(
              version: version,
              platform: plat,
              file: serverBin,
              sha256Hex: serverSha,
            ),
      );
      addTearDown(() async {
        await env.broker.dispose();
        for (final p in List.of(env.peersToClose)) {
          await p.close();
        }
      });

      final backend = await env.connector.connectPeer('peer:$peerB');
      addTearDown(backend.close);
      final client = backend.client;
      final root = projectDir.resolveSymbolicLinksSync();

      // 1. Files list / read / write.
      final targetFile = p.join(root, 'hello.txt');
      File(targetFile).writeAsStringSync('initial\n');
      final listed = await client.list(root, root);
      expect(listed.map((e) => e.name), contains('hello.txt'));
      expect(await client.read(root, targetFile), 'initial\n');
      await client.write(root, targetFile, 'hello peer v3\n');
      expect(await client.read(root, targetFile), 'hello peer v3\n');

      // 2. PTY interactive stream (raw binary over STREAM_KIND_RAW_TUNNEL).
      final pty = await client.startPty(
        cwd: root,
        shell: const ['/bin/sh'],
        columns: 80,
        rows: 24,
        shellIntegration: false,
      );
      final ptyOutput = StringBuffer();
      final ptySawToken = Completer<void>();
      final ptyOutputDone = Completer<void>();
      pty.output.listen(
        (chunk) {
          ptyOutput.write(utf8.decode(chunk, allowMalformed: true));
          if (!ptySawToken.isCompleted &&
              ptyOutput.toString().contains('PTY_OK_TOKEN')) {
            ptySawToken.complete();
          }
        },
        onDone: () {
          if (!ptyOutputDone.isCompleted) ptyOutputDone.complete();
        },
        onError: (Object _) {
          if (!ptyOutputDone.isCompleted) ptyOutputDone.complete();
        },
      );
      pty.write(utf8.encode('echo PTY_OK_TOKEN\n'));
      await ptySawToken.future.timeout(const Duration(seconds: 5));
      pty.write(utf8.encode('exit 0\n'));
      final ptyCode = await pty.exitCode.timeout(const Duration(seconds: 5));
      await ptyOutputDone.future.timeout(const Duration(seconds: 5));
      expect(ptyCode, 0);
      expect(ptyOutput.toString(), contains('PTY_OK_TOKEN'));

      // 3. Proc process stream (raw binary stdout + stderr + stdin + exit).
      final proc = await client.start(
        '/bin/sh',
        const ['-c', r'read line; echo "OUT:$line"; echo "ERR:$line" >&2'],
        cwd: root,
        login: false,
      );
      final stdoutBuf = StringBuffer();
      final stderrBuf = StringBuffer();
      final outDone = Completer<void>();
      final errDone = Completer<void>();
      proc.stdout.listen(
        (chunk) => stdoutBuf.write(utf8.decode(chunk, allowMalformed: true)),
        onDone: () {
          if (!outDone.isCompleted) outDone.complete();
        },
        onError: (Object _) {
          if (!outDone.isCompleted) outDone.complete();
        },
      );
      proc.stderr.listen(
        (chunk) => stderrBuf.write(utf8.decode(chunk, allowMalformed: true)),
        onDone: () {
          if (!errDone.isCompleted) errDone.complete();
        },
        onError: (Object _) {
          if (!errDone.isCompleted) errDone.complete();
        },
      );
      proc.write(utf8.encode('PING_PROC\n'));
      await proc.closeStdin();
      final procCode = await proc.exitCode.timeout(const Duration(seconds: 5));
      await outDone.future.timeout(const Duration(seconds: 5));
      await errDone.future.timeout(const Duration(seconds: 5));
      expect(procCode, 0);
      expect(stdoutBuf.toString(), contains('OUT:PING_PROC'));
      expect(stderrBuf.toString(), contains('ERR:PING_PROC'));

      // 4. Raw blob mux write + read with SHA-256 verification.
      final blobPath = p.join(root, 'binary.dat');
      final blobData = Uint8List.fromList(
        List<int>.generate(128 * 1024, (i) => (i * 17 + 3) & 0xFF),
      );
      final expectedBlobSha = _sha256Hex(blobData);
      final writtenSha = await client.writeBlob(
        root,
        blobPath,
        Stream.value(blobData),
        length: blobData.length,
        expectedSha256: expectedBlobSha,
      );
      expect(writtenSha, expectedBlobSha);
      final readResult = await client.readBlob(blobPath);
      final readBytes = await readResult.readAll();
      expect(readBytes, blobData);
    });

    test('TCP tunnel blocks SSRF/IMDS, validates DNS once, and supports half-close', () async {
      policyStore.grant(peerA, CapabilityGrant(scope: MeshScope.remoteHost));
      policyStore.grant(
        peerA,
        CapabilityGrant(scope: MeshScope.remoteTunnelConnect),
      );

      final dialedIps = <String>[];
      var dnsCalls = 0;
      final halfCloseServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(halfCloseServer.close);

      halfCloseServer.listen((socket) async {
        final received = BytesBuilder(copy: false);
        await for (final chunk in socket) {
          received.add(chunk);
        }
        // After receiving client FIN (half-close), reply and then close.
        socket.add(utf8.encode('ECHO:${utf8.decode(received.takeBytes())}'));
        await socket.flush();
        await socket.close();
      });

      final env = createSetup(
        serverBinaryProvider: (version, plat) async =>
            LocalServerBinaryArtifact.fromFile(
              version: version,
              platform: plat,
              file: serverBin,
              sha256Hex: serverSha,
            ),
        dnsResolver: (host) async {
          dnsCalls++;
          if (host == 'metadata.internal') {
            return [InternetAddress('169.254.169.254')];
          }
          if (host == 'local.alias') {
            return [InternetAddress('127.0.0.1')];
          }
          return InternetAddress.lookup(host);
        },
        tunnelDialer: (canonicalIp, port) {
          dialedIps.add(canonicalIp);
          return Socket.connect(InternetAddress(canonicalIp), port);
        },
      );
      addTearDown(() async {
        await env.broker.dispose();
        for (final p in List.of(env.peersToClose)) {
          await p.close();
        }
      });

      final backend = await env.connector.connectPeer('peer:$peerB');
      addTearDown(backend.close);

      // Non-allowlisted private IP must be denied.
      await expectLater(
        backend.openRawTunnel(
          pb.RawTunnelOpen(
            tunnel: pb.RawTunnelHeader(
              sessionId: backend.sessionId,
              mode: pb.RawTunnelHeader_Mode.MODE_CONNECT,
              targetHost: '10.0.0.5',
              targetPort: 8080,
            ),
          ),
        ),
        throwsA(isA<IrohPeerConnectException>()),
      );

      // Cloud IMDS literal must be denied.
      await expectLater(
        backend.openRawTunnel(
          pb.RawTunnelOpen(
            tunnel: pb.RawTunnelHeader(
              sessionId: backend.sessionId,
              mode: pb.RawTunnelHeader_Mode.MODE_CONNECT,
              targetHost: '169.254.169.254',
              targetPort: 80,
            ),
          ),
        ),
        throwsA(isA<IrohPeerConnectException>()),
      );

      // Hostname resolving to IMDS must be denied without dialing.
      await expectLater(
        backend.openRawTunnel(
          pb.RawTunnelOpen(
            tunnel: pb.RawTunnelHeader(
              sessionId: backend.sessionId,
              mode: pb.RawTunnelHeader_Mode.MODE_CONNECT,
              targetHost: 'metadata.internal',
              targetPort: 80,
            ),
          ),
        ),
        throwsA(isA<IrohPeerConnectException>()),
      );
      expect(dialedIps, isEmpty);

      // Authorized loopback hostname resolves ONCE, dials canonical IP, and
      // preserves full TCP half-close semantics.
      final callsBefore = dnsCalls;
      final tun = await backend.openRawTunnel(
        pb.RawTunnelOpen(
          tunnel: pb.RawTunnelHeader(
            sessionId: backend.sessionId,
            mode: pb.RawTunnelHeader_Mode.MODE_CONNECT,
            targetHost: 'local.alias',
            targetPort: halfCloseServer.port,
          ),
        ),
      );
      expect(dnsCalls - callsBefore, 1);
      expect(dialedIps, ['127.0.0.1']);
      expect(tun.boundAddr, '127.0.0.1:${halfCloseServer.port}');

      await tun.stream.write(Uint8List.fromList(utf8.encode('HALF_CLOSE')));
      await tun.stream.finish();
      final replyBuilder = BytesBuilder(copy: false);
      await for (final chunk in tun.bytes) {
        replyBuilder.add(chunk);
      }
      expect(utf8.decode(replyBuilder.takeBytes()), 'ECHO:HALF_CLOSE');
    });

    test('RemoteHosts routes peer:<id> via IrohPeerConnector', () async {
      policyStore.grant(peerA, CapabilityGrant(scope: MeshScope.remoteHost));
      final env = createSetup(
        serverBinaryProvider: (version, plat) async =>
            LocalServerBinaryArtifact.fromFile(
              version: version,
              platform: plat,
              file: serverBin,
              sha256Hex: serverSha,
            ),
      );
      final prevHosts = SshHosts.instance;
      final hosts = RemoteHosts()..registerConnector(env.connector);
      SshHosts.instance = hosts;
      addTearDown(() async {
        await hosts.closeAll();
        SshHosts.instance = prevHosts;
        await env.broker.dispose();
        for (final p in List.of(env.peersToClose)) {
          await p.close();
        }
      });

      final projectHost = ProjectHost.of(
        'peer://$peerB/${projectDir.resolveSymbolicLinksSync()}',
      );
      expect(projectHost, isA<RemoteHost>());
      final remoteHost = projectHost as RemoteHost;
      final client = await remoteHost.ready;
      expect(remoteHost.state, RemoteHostState.connected);
      expect(client.hello?.version, '2.0.19');
    });
  });

  group('Single-hop remote.sshJump enforcement', () {
    late File serverBin;
    late String serverSha;

    setUp(() {
      serverBin = File(
        p.join(
          cacheDir.path,
          '2.0.19',
          ServerBinaryCacheResolver.binaryFileName(platform),
        ),
      );
      serverBin.parent.createSync(recursive: true);
      final bytes = utf8.encode('#!/bin/sh\nexit 0\n');
      serverBin.writeAsBytesSync(bytes);
      serverSha = _sha256Hex(bytes);
    });

    test('rejects hop_count >= 1, peer chaining, bad aliases, and allows single-hop after approval', () async {
      policyStore.grant(peerA, CapabilityGrant(scope: MeshScope.remoteHost));
      final mockSsh = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(mockSsh.close);
      mockSsh.listen((socket) {
        socket.listen(socket.add, onDone: () => unawaited(socket.close()));
      });

      final approvalRequests = <BrokerApprovalRequest>[];
      final env = createSetup(
        serverBinaryProvider: (version, plat) async =>
            LocalServerBinaryArtifact.fromFile(
              version: version,
              platform: plat,
              file: serverBin,
              sha256Hex: serverSha,
            ),
        sshJumpResolver: (alias, reqHost, reqPort) async {
          if (alias == 'legacy-bastion') {
            return (host: '127.0.0.1', port: mockSsh.port);
          }
          return null;
        },
        onApprovalRequired: (req) async {
          approvalRequests.add(req);
          if (req.scope == MeshScope.remoteSshJump) {
            return const BrokerApprovalDecision(
              approved: true,
              duration: CapabilityGrantDuration.session,
              allowlist: ['legacy-bastion'],
              maxHops: 1,
            );
          }
          return BrokerApprovalDecision.denied;
        },
      );
      addTearDown(() async {
        await env.broker.dispose();
        for (final p in List.of(env.peersToClose)) {
          await p.close();
        }
      });

      final backend = await env.connector.connectPeer('peer:$peerB');
      addTearDown(backend.close);

      // 1. Legacy hop_count >= 1 smuggled in reserved field 4 is blocked.
      final hopReply = await backend.v3Peer.callRpc(
        RemoteBrokerMethods.sshJump,
        _encodeSshJumpWithLegacyHopCount(
          alias: 'legacy-bastion',
          host: '127.0.0.1',
          port: mockSsh.port,
          hopCount: 1,
        ),
      );
      final hopRes = pb.SshJumpResponse.fromBuffer(hopReply.payload);
      expect(hopRes.ok, isFalse);
      expect(hopRes.error.code, pb.ErrorCode.ERROR_CODE_HOP_LIMIT_EXCEEDED);

      // 2. Chaining to another BaoCode peer is blocked.
      final chainRes = await backend.requestSshJump(
        pb.SshJumpRequest(
          targetAlias: otherPeer,
          targetHost: '127.0.0.1',
          targetPort: 22,
        ),
      );
      expect(chainRes.ok, isFalse);
      expect(chainRes.error.code, pb.ErrorCode.ERROR_CODE_HOP_LIMIT_EXCEEDED);

      // 3. Invalid aliases (leading dash, comma, whitespace) are blocked.
      for (final badAlias in ['-oProxyCommand=id', 'a,b', 'host bad']) {
        final res = await backend.requestSshJump(
          pb.SshJumpRequest(
            targetAlias: badAlias,
            targetHost: '127.0.0.1',
            targetPort: mockSsh.port,
          ),
        );
        expect(res.ok, isFalse, reason: 'Expected $badAlias to be rejected');
      }
      expect(approvalRequests, isEmpty);

      // 4. First valid alias triggers onApprovalRequired with max_hops = 1.
      final okRes = await backend.requestSshJump(
        pb.SshJumpRequest(targetAlias: 'legacy-bastion'),
      );
      expect(okRes.ok, isTrue);
      expect(okRes.tunnelId, isNotEmpty);
      expect(approvalRequests, hasLength(1));
      expect(approvalRequests.first.scope, MeshScope.remoteSshJump);

      // 5. Opening the approved tunnel streams raw bytes 1:1.
      final jump = await backend.openSshJumpStream(okRes.tunnelId);
      await jump.stream.write(
        Uint8List.fromList(utf8.encode('SSH-2.0-Test\r\n')),
      );
      final echo = await jump.bytes.first;
      expect(utf8.decode(echo), 'SSH-2.0-Test\r\n');
      await jump.stream.finish();

      // 6. Tunnel token is single-use.
      await expectLater(
        backend.openSshJumpStream(okRes.tunnelId),
        throwsA(isA<IrohPeerConnectException>()),
      );
    });
  });

  group('revokePeer & RemoteActiveSessionTracker (#520)', () {
    late File serverBin;
    late String serverSha;

    setUp(() {
      serverBin = File(
        p.join(
          cacheDir.path,
          '2.0.19',
          ServerBinaryCacheResolver.binaryFileName(platform),
        ),
      );
      serverBin.parent.createSync(recursive: true);
      final bytes = utf8.encode('#!/bin/sh\nexit 0\n');
      serverBin.writeAsBytesSync(bytes);
      serverSha = _sha256Hex(bytes);
    });

    test('tracks spectating -> writing -> runningAgent and revokePeer tears down all streams immediately', () async {
      policyStore.grant(peerA, CapabilityGrant(scope: MeshScope.remoteHost));
      policyStore.grant(
        peerA,
        CapabilityGrant(scope: MeshScope.remoteTunnelConnect),
      );

      final echoServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(echoServer.close);
      final serverSocketClosed = Completer<void>();
      echoServer.listen((socket) {
        socket.listen(
          socket.add,
          onDone: () {
            if (!serverSocketClosed.isCompleted) {
              serverSocketClosed.complete();
            }
            unawaited(socket.close());
          },
          onError: (Object _) {
            if (!serverSocketClosed.isCompleted) {
              serverSocketClosed.complete();
            }
          },
        );
      });

      final events = <List<RemoteActiveSessionEntry>>[];
      final sub = tracker.changes.listen(events.add);
      addTearDown(sub.cancel);

      final env = createSetup(
        serverBinaryProvider: (version, plat) async =>
            LocalServerBinaryArtifact.fromFile(
              version: version,
              platform: plat,
              file: serverBin,
              sha256Hex: serverSha,
            ),
      );
      addTearDown(() async {
        await env.broker.dispose();
        for (final p in List.of(env.peersToClose)) {
          await p.close();
        }
      });

      final backend = await env.connector.connectPeer('peer:$peerB');
      final root = projectDir.resolveSymbolicLinksSync();
      expect(tracker.entriesForSession(backend.sessionId), isNotEmpty);
      expect(
        tracker.entriesForSession(backend.sessionId).single.kind,
        RemoteActivityKind.spectating,
      );
      expect(tracker.hasActiveWriter(backend.sessionId), isFalse);

      // Trigger a write RPC -> tracker flips to writing.
      final notePath = p.join(root, 'note.txt');
      File(notePath).writeAsStringSync('initial');
      expect(await backend.client.read(root, notePath), 'initial');
      await backend.client.write(root, notePath, 'active');
      await _waitUntil(() => tracker.hasActiveWriter(backend.sessionId));
      expect(
        tracker.entriesForSession(backend.sessionId).single.kind,
        RemoteActivityKind.writing,
      );

      // Open a PTY and a live TCP tunnel -> tracker flips to runningAgent.
      final pty = await backend.client.startPty(
        cwd: root,
        shell: const ['/bin/sh'],
        columns: 80,
        rows: 24,
        shellIntegration: false,
      );
      await _waitUntil(
        () =>
            tracker.entriesForSession(backend.sessionId).singleOrNull?.kind ==
            RemoteActivityKind.runningAgent,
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

      // Revoke peerA -> all live streams, sockets, and sessions die immediately.
      await env.broker.revokePeer(peerA, reason: 'manual_revoke');

      await serverSocketClosed.future.timeout(const Duration(seconds: 5));
      expect(tun.stream.isClosed, isTrue);
      expect(backend.v3Peer.isClosed, isTrue);
      expect(tracker.snapshot, isEmpty);
      expect(events.last, isEmpty);
      await pty.exitCode.timeout(const Duration(seconds: 5));

      // Subsequent attempts from revoked peer are permanently rejected.
      await expectLater(
        env.broker.handleOpenSession(
          peerA,
          pb.RemoteOpenSessionRequest(
            serverVersion: '2.0.19',
            platform: platform,
            sessionId: 'after-revoke',
          ),
        ),
        throwsA(
          isA<V3ProtocolException>().having(
            (e) => e.code,
            'code',
            pb.ErrorCode.ERROR_CODE_REVOKED,
          ),
        ),
      );
      await backend.close();
    });

    test('readMuxCredentialsFile enforces strict 0600 permissions', () async {
      final muxFile = File(p.join(temp.path, 'session.mux'));
      muxFile.writeAsStringSync('12345 secret-token');
      await Process.run('chmod', ['644', muxFile.path]);
      await expectLater(
        readMuxCredentialsFile(muxFile.path),
        throwsA(isA<FileSystemException>()),
      );

      await Process.run('chmod', ['600', muxFile.path]);
      final creds = await readMuxCredentialsFile(muxFile.path);
      expect(creds.port, 12345);
      expect(creds.token, 'secret-token');
    });
  });

  group('Security and lifecycle regressions (#345)', () {
    late File serverBin;
    late String serverSha;

    setUp(() {
      serverBin = File(
        p.join(
          cacheDir.path,
          '2.0.19',
          ServerBinaryCacheResolver.binaryFileName(platform),
        ),
      );
      serverBin.parent.createSync(recursive: true);
      final bytes = utf8.encode('#!/bin/sh\nexit 0\n');
      serverBin.writeAsBytesSync(bytes);
      serverSha = _sha256Hex(bytes);
    });

    test(
      'timed grant expires immediately once broker clock passes expiresAtMs',
      () async {
        var nowMs = 100000;
        policyStore.grant(
          peerA,
          CapabilityGrant(
            scope: MeshScope.remoteHost,
            grantedAtMs: nowMs,
            expiresAtMs: nowMs + 60000,
          ),
        );

        final resolver = ServerBinaryCacheResolver(
          cacheDir: cacheDir,
          casStore: casStore,
        );
        final broker = RemoteHostBroker(
          authGuard: authGuard,
          cacheResolver: resolver,
          casStore: casStore,
          clockMs: () => nowMs,
          sessionLauncher:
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
                  dataDir: serverDataDir.path,
                );
                launchedHandles.add(handle);
                return handle;
              },
        );
        addTearDown(broker.dispose);

        // Valid before expiration.
        final ok = await broker.handleOpenSession(
          peerA,
          pb.RemoteOpenSessionRequest(
            serverVersion: '2.0.19',
            platform: platform,
            sessionId: 'timed-ok',
          ),
        );
        expect(ok.ready, isTrue);

        // Advance clock past expiration -> immediately rejected.
        nowMs += 60000;
        await expectLater(
          broker.handleOpenSession(
            peerA,
            pb.RemoteOpenSessionRequest(
              serverVersion: '2.0.19',
              platform: platform,
              sessionId: 'timed-expired',
            ),
          ),
          throwsA(
            isA<V3ProtocolException>().having(
              (e) => e.code,
              'code',
              pb.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
            ),
          ),
        );
      },
    );

    test('sshJump without resolver blocks SSRF/IMDS/private IPs, rejects length-delimited hop_count, protects tickets from probing, and caps pending queue', () async {
      policyStore.grant(peerA, CapabilityGrant(scope: MeshScope.remoteHost));
      policyStore.grant(
        peerA,
        CapabilityGrant(
          scope: MeshScope.remoteSshJump,
          allowlist: const ['bastion'],
          maxHops: 1,
        ),
      );
      policyStore.grant(
        otherPeer,
        CapabilityGrant(
          scope: MeshScope.remoteSshJump,
          allowlist: const ['bastion'],
          maxHops: 1,
        ),
      );

      final mockSsh = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(mockSsh.close);
      mockSsh.listen((socket) {
        socket.listen(socket.add, onDone: () => unawaited(socket.close()));
      });

      final env = createSetup(
        serverBinaryProvider: (version, plat) async =>
            LocalServerBinaryArtifact.fromFile(
              version: version,
              platform: plat,
              file: serverBin,
              sha256Hex: serverSha,
            ),
      );
      addTearDown(() async {
        await env.broker.dispose();
        for (final p in List.of(env.peersToClose)) {
          await p.close();
        }
      });

      final backend = await env.connector.connectPeer('peer:$peerB');
      addTearDown(backend.close);

      // Length-delimited field 4 smuggling must be rejected.
      final base = pb.SshJumpRequest(
        targetAlias: 'bastion',
        targetHost: '127.0.0.1',
        targetPort: mockSsh.port,
      ).writeToBuffer();
      final smuggled =
          (BytesBuilder(copy: false)
                ..add(base)
                ..addByte((4 << 3) | 2) // field 4, wire type length-delimited
                ..addByte(1)
                ..addByte(0x01))
              .takeBytes();
      final ldReply = await backend.v3Peer.callRpc(
        RemoteBrokerMethods.sshJump,
        smuggled,
      );
      final ldRes = pb.SshJumpResponse.fromBuffer(ldReply.payload);
      expect(ldRes.ok, isFalse);
      expect(ldRes.error.code, pb.ErrorCode.ERROR_CODE_HOP_LIMIT_EXCEEDED);

      // Without sshJumpResolver, IMDS / unspecified / private IPs and
      // ungranted loopback targets are all blocked.
      for (final badHost in [
        '169.254.169.254',
        '0.0.0.0',
        '10.0.0.5',
        '127.0.0.1',
      ]) {
        final res = await backend.requestSshJump(
          pb.SshJumpRequest(
            targetAlias: 'bastion',
            targetHost: badHost,
            targetPort: mockSsh.port,
          ),
        );
        expect(res.ok, isFalse, reason: 'Expected $badHost to be denied');
      }

      // Grant loopback tunnel connect -> valid single-hop ticket is issued.
      policyStore.grant(
        peerA,
        CapabilityGrant(scope: MeshScope.remoteTunnelConnect),
      );
      final issued = await backend.requestSshJump(
        pb.SshJumpRequest(
          targetAlias: 'bastion',
          targetHost: '127.0.0.1',
          targetPort: mockSsh.port,
        ),
      );
      expect(issued.ok, isTrue);

      // Non-owner peer probing the ticket must fail WITHOUT consuming it.
      final (oConnA, oConnB) = MemoryV3Connection.pair(a: otherPeer, b: peerB);
      final oV3B = env.broker.attachConnection(oConnB, peerId: otherPeer);
      final oV3A = V3Peer(connection: oConnA);
      addTearDown(() async {
        await oV3A.close();
        await oV3B.close();
      });
      final oIncoming = await oV3A.openRawTunnelStream(raw: true);
      final oRaw = (oIncoming as V3IncomingRawStream).stream;
      final oReader = V3RawStreamReader(oRaw);
      await oRaw.write(
        encodeRawTunnelExtHeader(RawTunnelExtKind.sshJump, {
          'tunnelId': issued.tunnelId,
        }),
      );
      final oAck = pb.RawTunnelAck.fromBuffer(
        await oReader.readLengthPrefixedFrame(),
      );
      await oReader.cancel();
      expect(oAck.ok, isFalse);

      // Legitimate owner can still redeem the intact ticket.
      final jump = await backend.openSshJumpStream(issued.tunnelId);
      await jump.stream.write(Uint8List.fromList(utf8.encode('OK')));
      expect(utf8.decode(await jump.bytes.first), 'OK');
      await jump.stream.finish();

      // Pending ticket queue is bounded by maxPendingSshJumps.
      for (var i = 0; i < RemoteHostBroker.maxPendingSshJumps; i++) {
        final r = await backend.requestSshJump(
          pb.SshJumpRequest(
            targetAlias: 'bastion',
            targetHost: '127.0.0.1',
            targetPort: mockSsh.port,
          ),
        );
        expect(r.ok, isTrue);
      }
      final overflow = await backend.requestSshJump(
        pb.SshJumpRequest(
          targetAlias: 'bastion',
          targetHost: '127.0.0.1',
          targetPort: mockSsh.port,
        ),
      );
      expect(overflow.ok, isFalse);
      expect(overflow.error.code, pb.ErrorCode.ERROR_CODE_RATE_LIMITED);
    });

    test('blob mux tunnel rejects protocol line injection, negative ranges, and control chars in path', () async {
      policyStore.grant(peerA, CapabilityGrant(scope: MeshScope.remoteHost));
      final env = createSetup(
        serverBinaryProvider: (version, plat) async =>
            LocalServerBinaryArtifact.fromFile(
              version: version,
              platform: plat,
              file: serverBin,
              sha256Hex: serverSha,
            ),
      );
      addTearDown(() async {
        await env.broker.dispose();
        for (final p in List.of(env.peersToClose)) {
          await p.close();
        }
      });

      final backend = await env.connector.connectPeer('peer:$peerB');
      addTearDown(backend.close);

      Future<pb.RawTunnelAck> sendBlobMeta(Map<String, Object?> meta) async {
        final incoming = await backend.v3Peer.openRawTunnelStream(raw: true);
        final raw = (incoming as V3IncomingRawStream).stream;
        final reader = V3RawStreamReader(raw);
        await raw.write(encodeRawTunnelExtHeader(RawTunnelExtKind.blob, meta));
        final ack = pb.RawTunnelAck.fromBuffer(
          await reader.readLengthPrefixedFrame(),
        );
        await reader.cancel();
        raw.reset();
        return ack;
      }

      final badPayloads = [
        {
          'sessionId': backend.sessionId,
          'op': 'write',
          'path': '/tmp/safe.bin',
          'offset': 0,
          'length': 1,
          'expectedSha256': '${'a' * 64}\nINJECTED',
        },
        {
          'sessionId': backend.sessionId,
          'op': 'write',
          'path': '/tmp/safe.bin',
          'offset': 0,
          'length': 1,
          'expectedSha256': 'A' * 64,
        },
        {
          'sessionId': backend.sessionId,
          'op': 'write',
          'path': '/tmp/safe.bin',
          'offset': -1,
          'length': 1,
          'expectedSha256': '-',
        },
        {
          'sessionId': backend.sessionId,
          'op': 'write',
          'path': '/tmp/safe.bin',
          'offset': 0,
          'length': -5,
          'expectedSha256': '-',
        },
        {
          'sessionId': backend.sessionId,
          'op': 'read',
          'path': '/tmp/bad\npath',
          'offset': 0,
          'length': -1,
        },
      ];

      for (final meta in badPayloads) {
        final ack = await sendBlobMeta(meta);
        expect(ack.ok, isFalse, reason: 'Expected rejection for $meta');
        expect(ack.error.code, pb.ErrorCode.ERROR_CODE_INVALID_ARGUMENT);
      }
    });

    test('single-scope revocation with uppercase peerId kills active TCP and SSH jump tunnels while keeping session alive', () async {
      policyStore.grant(peerA, CapabilityGrant(scope: MeshScope.remoteHost));
      policyStore.grant(
        peerA,
        CapabilityGrant(scope: MeshScope.remoteTunnelConnect),
      );
      policyStore.grant(
        peerA,
        CapabilityGrant(
          scope: MeshScope.remoteSshJump,
          allowlist: const ['bastion'],
          maxHops: 1,
        ),
      );

      final echoServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(echoServer.close);
      final tcpClosed = Completer<void>();
      final jumpClosed = Completer<void>();
      var acceptCount = 0;
      echoServer.listen((socket) {
        final current = ++acceptCount;
        final target = current == 1 ? tcpClosed : jumpClosed;
        socket.listen(
          socket.add,
          onDone: () {
            if (!target.isCompleted) target.complete();
            unawaited(socket.close());
          },
          onError: (Object _) {
            if (!target.isCompleted) target.complete();
          },
        );
      });

      final env = createSetup(
        serverBinaryProvider: (version, plat) async =>
            LocalServerBinaryArtifact.fromFile(
              version: version,
              platform: plat,
              file: serverBin,
              sha256Hex: serverSha,
            ),
        sshJumpResolver: (alias, reqHost, reqPort) async => alias == 'bastion'
            ? (host: '127.0.0.1', port: echoServer.port)
            : null,
      );
      addTearDown(() async {
        await env.broker.dispose();
        for (final p in List.of(env.peersToClose)) {
          await p.close();
        }
      });

      final backend = await env.connector.connectPeer('peer:$peerB');
      addTearDown(backend.close);

      final tcpTun = await backend.openRawTunnel(
        pb.RawTunnelOpen(
          tunnel: pb.RawTunnelHeader(
            sessionId: backend.sessionId,
            mode: pb.RawTunnelHeader_Mode.MODE_CONNECT,
            targetHost: '127.0.0.1',
            targetPort: echoServer.port,
          ),
        ),
      );
      final jumpRes = await backend.requestSshJump(
        pb.SshJumpRequest(targetAlias: 'bastion'),
      );
      expect(jumpRes.ok, isTrue);
      final jumpTun = await backend.openSshJumpStream(jumpRes.tunnelId);

      // Revoke only remote.tunnel.connect using uppercase peerId.
      policyStore.revoke(
        peerA.toUpperCase(),
        scope: MeshScope.remoteTunnelConnect,
      );
      await tcpClosed.future.timeout(const Duration(seconds: 5));
      expect(tcpTun.stream.isClosed, isTrue);
      // Session and SSH jump stay alive.
      expect(backend.v3Peer.isClosed, isFalse);
      expect(jumpTun.stream.isClosed, isFalse);

      // Revoke only remote.ssh_jump using uppercase peerId.
      policyStore.revoke(peerA.toUpperCase(), scope: MeshScope.remoteSshJump);
      await jumpClosed.future.timeout(const Duration(seconds: 5));
      expect(jumpTun.stream.isClosed, isTrue);
      // Base session remains usable.
      final root = projectDir.resolveSymbolicLinksSync();
      expect(await backend.client.list(root, root), isEmpty);
    });

    test('readMuxCredentialsFile rejects symlinks and LOCAL_HARDLINK never mutates 0644 source mode', () async {
      final realMux = File(p.join(temp.path, 'real.mux'))
        ..writeAsStringSync('12345 secret');
      await Process.run('chmod', ['600', realMux.path]);
      final linkPath = p.join(temp.path, 'link.mux');
      Link(linkPath).createSync(realMux.path);
      await expectLater(
        readMuxCredentialsFile(linkPath),
        throwsA(isA<FileSystemException>()),
      );

      final src = File(p.join(temp.path, 'src-0644-bin'))
        ..writeAsBytesSync(utf8.encode('bin-0644'));
      await Process.run('chmod', ['644', src.path]);
      final isolatedCache = Directory(p.join(temp.path, 'isolated-cache'))
        ..createSync();
      final resolver = ServerBinaryCacheResolver(
        cacheDir: isolatedCache,
        localBinaryCandidates: {platform: src.path},
      );
      final res = await resolver.resolve(
        peerId: peerA,
        version: '2.0.19',
        platform: platform,
      );
      expect(res.tier, pb.ServerCacheTier.SERVER_CACHE_TIER_LOCAL_HARDLINK);
      expect(File(res.binaryPath!).statSync().mode & 0x1FF, 0x1ED);
      // Original 0644 source file must remain 0644.
      expect(src.statSync().mode & 0x1FF, 0x1A4);
    });

    test('connectPeer cleans up v3Peer on cross-platform mismatch and split JSON-RPC lines trigger #520 tracker', () async {
      policyStore.grant(peerA, CapabilityGrant(scope: MeshScope.remoteHost));

      // 1. Cross-platform artifact mismatch closes v3Peer cleanly.
      V3Peer? openedClientPeer;
      final mismatchCache = Directory(p.join(temp.path, 'mismatch-cache'))
        ..createSync();
      final mismatchBroker = RemoteHostBroker(
        authGuard: authGuard,
        cacheResolver: ServerBinaryCacheResolver(
          cacheDir: mismatchCache,
          casStore: casStore,
        ),
        casStore: casStore,
        sessionLauncher: ({
          required peerId,
          required sessionId,
          required serverVersion,
          required binaryPath,
          required resume,
          required preferRawMux,
          required projectRoot,
        }) async => throw StateError('should not launch'),
      );
      addTearDown(mismatchBroker.dispose);

      final wrongFile = File(p.join(temp.path, 'wrong-plat'))
        ..writeAsBytesSync(utf8.encode('wrong'));
      final wrongPlatform = platform == 'linux-x64'
          ? 'darwin-arm64'
          : 'linux-x64';
      final mismatchConnector = IrohPeerConnector(
        serverVersion: '2.0.19',
        targetPlatform: wrongPlatform,
        serverBinaryProvider: (version, plat) async =>
            LocalServerBinaryArtifact.fromFile(
              version: version,
              platform: wrongPlatform,
              file: wrongFile,
              sha256Hex: _sha256Hex(utf8.encode('wrong')),
            ),
        peerFactory: (peerId, {onProgress}) async {
          final (connA, connB) = MemoryV3Connection.pair(a: peerA, b: peerB);
          mismatchBroker.attachConnection(connB, peerId: peerA);
          final v3A = V3Peer(connection: connA);
          openedClientPeer = v3A;
          return v3A;
        },
      );
      await expectLater(
        mismatchConnector.connectPeer('peer:$peerB'),
        throwsA(
          isA<IrohPeerConnectException>().having(
            (e) => e.code,
            'code',
            pb.ErrorCode.ERROR_CODE_SERVER_VERSION_MISMATCH,
          ),
        ),
      );
      expect(openedClientPeer?.isClosed, isTrue);

      // 2. Old superseded connection closing does not tear down new session,
      //    and split JSON-RPC method frames still flip #520 tracker.
      final env = createSetup(
        serverBinaryProvider: (version, plat) async =>
            LocalServerBinaryArtifact.fromFile(
              version: version,
              platform: plat,
              file: serverBin,
              sha256Hex: serverSha,
            ),
      );
      addTearDown(() async {
        await env.broker.dispose();
        for (final p in List.of(env.peersToClose)) {
          await p.close();
        }
      });

      final (oldA, oldB) = MemoryV3Connection.pair(a: peerA, b: peerB);
      env.broker.attachConnection(oldB, peerId: peerA);
      final backend = await env.connector.connectPeer('peer:$peerB');
      addTearDown(backend.close);

      // Close old superseded connection -> new session stays intact.
      oldA.close();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(backend.v3Peer.isClosed, isFalse);
      expect(tracker.entriesForSession(backend.sessionId), isNotEmpty);

      // Send a JSON-RPC fs/write line split across two chunks mid-method.
      final rpcIn = await backend.v3Peer.openRawTunnelStream(raw: true);
      final rpcRaw = (rpcIn as V3IncomingRawStream).stream;
      final rpcReader = V3RawStreamReader(rpcRaw);
      await rpcRaw.write(
        encodeRawTunnelExtHeader(RawTunnelExtKind.rpc, {
          'sessionId': backend.sessionId,
        }),
      );
      final ack = pb.RawTunnelAck.fromBuffer(
        await rpcReader.readLengthPrefixedFrame(),
      );
      expect(ack.ok, isTrue);
      await rpcRaw.write(
        Uint8List.fromList(utf8.encode('{"jsonrpc":"2.0","id":99,"meth')),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await rpcRaw.write(
        Uint8List.fromList(
          utf8.encode('od":"fs/write","params":{"path":"/none"}}\n'),
        ),
      );
      await _waitUntil(() => tracker.hasActiveWriter(backend.sessionId));
      expect(
        tracker.entriesForSession(backend.sessionId).single.kind,
        RemoteActivityKind.writing,
      );
      await rpcReader.cancel();
      rpcRaw.reset();
    });
  });
}
