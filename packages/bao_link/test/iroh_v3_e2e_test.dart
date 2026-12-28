import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:bao_iroh/bao_iroh.dart';
import 'package:bao_link/bao_link_io.dart';
import 'package:bao_link/blob.dart';
import 'package:bao_link/mesh.dart';
import 'package:bao_link/sync.dart';
import 'package:bao_link/v3.dart';
import 'package:bao_proto/bao_proto.dart'
    show
        ActiveChunkCursor,
        DeviceSummary,
        ErrorCode,
        FrameEnvelope,
        Int64,
        QuicPriority,
        StreamKind,
        SyncHello,
        SyncHelloAck,
        SyncHelloStatus,
        computeSasInput,
        frameFlagIdempotent,
        protocolV3Version;
import 'package:flutter_test/flutter_test.dart';
import 'package:pinenacl/digests.dart' show Hash;

/// Extracts loopback addresses (`127.0.0.1:<port>`) from [info].
List<String> _loopback(LinkNodeInfo info) => ['127.0.0.1:${info.port}'];

/// Lightweight rootless userspace UDP impairment proxy supporting fixed RTT,
/// independent packet loss, and a token-bucket bandwidth cap (bytes/sec).
class _ImpairedUdpProxy {
  _ImpairedUdpProxy._(this._front, this._back, this._targetPort);

  final RawDatagramSocket _front;
  final RawDatagramSocket _back;
  final int _targetPort;
  final _rng = Random(2026);
  final _timers = <Timer>[];
  int? _clientPort;
  int droppedPackets = 0;
  int forwardedPackets = 0;
  int forwardedBytes = 0;
  bool _closed = false;

  int get port => _front.port;

  static Future<_ImpairedUdpProxy> start(
    int targetPort, {
    Duration rtt = Duration.zero,
    double lossRate = 0.0,
    int? bandwidthBytesPerSec,
  }) async {
    final host = InternetAddress.loopbackIPv4;
    final front = await RawDatagramSocket.bind(host, 0);
    final back = await RawDatagramSocket.bind(host, 0);
    final proxy = _ImpairedUdpProxy._(front, back, targetPort);
    final halfRttUs = rtt.inMicroseconds ~/ 2;
    final watch = Stopwatch()..start();
    var nextFreeFrontUs = 0;
    var nextFreeBackUs = 0;

    void forward(
      RawDatagramSocket sock,
      Uint8List data,
      int dstPort,
      bool isToBackend,
    ) {
      if (proxy._closed) return;
      if (lossRate > 0 && proxy._rng.nextDouble() < lossRate) {
        proxy.droppedPackets++;
        return;
      }
      var delayUs = halfRttUs;
      if (bandwidthBytesPerSec != null && bandwidthBytesPerSec > 0) {
        final nowUs = watch.elapsedMicroseconds;
        final txUs = (data.length * 1000000) ~/ bandwidthBytesPerSec;
        final currentFree = isToBackend ? nextFreeBackUs : nextFreeFrontUs;
        final startUs = max(nowUs, currentFree);
        final finishUs = startUs + txUs;
        if (isToBackend) {
          nextFreeBackUs = finishUs;
        } else {
          nextFreeFrontUs = finishUs;
        }
        delayUs = (finishUs - nowUs) + halfRttUs;
      }
      if (delayUs <= 0) {
        if (!proxy._closed) {
          sock.send(data, host, dstPort);
          proxy.forwardedPackets++;
          proxy.forwardedBytes += data.length;
        }
      } else {
        final timer = Timer(Duration(microseconds: delayUs), () {
          if (!proxy._closed) {
            sock.send(data, host, dstPort);
            proxy.forwardedPackets++;
            proxy.forwardedBytes += data.length;
          }
        });
        proxy._timers.add(timer);
      }
    }

    front.listen((_) {
      for (Datagram? pkt; (pkt = front.receive()) != null;) {
        proxy._clientPort = pkt!.port;
        forward(back, Uint8List.fromList(pkt.data), proxy._targetPort, true);
      }
    });
    back.listen((_) {
      for (Datagram? pkt; (pkt = back.receive()) != null;) {
        final dst = proxy._clientPort;
        if (dst != null) {
          forward(front, Uint8List.fromList(pkt!.data), dst, false);
        }
      }
    });
    return proxy;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
    _front.close();
    _back.close();
  }
}

/// Adapts a [V3RawStream] to [BlobByteChannel] for running [BlobTransferSession]
/// over multiplexed `STREAM_KIND_BLOB` streams.
final class _V3RawBlobChannel implements BlobByteChannel {
  _V3RawBlobChannel(this._stream)
    : _iter = StreamIterator<Uint8List>(_stream.bytes);

  final V3RawStream _stream;
  final StreamIterator<Uint8List> _iter;
  Uint8List? _leftover;
  int _leftoverOffset = 0;

  @override
  Future<void> write(List<int> data) =>
      _stream.write(data is Uint8List ? data : Uint8List.fromList(data));

  @override
  Future<Uint8List?> read({int maxBytes = 65536}) async {
    final pending = _leftover;
    if (pending != null) {
      final remaining = pending.length - _leftoverOffset;
      final take = min(remaining, maxBytes);
      final slice = Uint8List.sublistView(
        pending,
        _leftoverOffset,
        _leftoverOffset + take,
      );
      _leftoverOffset += take;
      if (_leftoverOffset >= pending.length) {
        _leftover = null;
        _leftoverOffset = 0;
      }
      return Uint8List.fromList(slice);
    }
    if (!await _iter.moveNext()) return null;
    final chunk = _iter.current;
    if (chunk.length <= maxBytes) return chunk;
    _leftover = chunk;
    _leftoverOffset = maxBytes;
    return Uint8List.sublistView(chunk, 0, maxBytes);
  }

  @override
  Future<void> finish() => _stream.finish();

  @override
  void reset() {
    unawaited(_iter.cancel());
    _stream.reset();
  }
}

/// Encodes a deterministic structured session-item JSON payload suitable for
/// comparing Zstd+`dict_v1` compression efficiency over real `IrohStreamV3`.
Uint8List _structuredSessionPayload(int itemCount) {
  final items = [
    for (var i = 0; i < itemCount; i++)
      {
        'event': 'item_delta',
        'sessionId': 'sess_000012',
        'itemId': 'msg_${i.toString().padLeft(6, '0')}',
        'deltaSeq': i + 1,
        'timestampMs': 1766900001000 + i * 25,
        'status': 'running',
        'toolCall': {
          'name': 'read_file',
          'path': 'packages/bao_link/lib/src/v3/iroh_v3_transport.dart',
          'lineStart': i * 10 + 1,
          'lineEnd': i * 10 + 40,
        },
        'appendUtf8':
            'Updated handler in packages/bao_link/lib/src/v3/iroh_v3_transport.dart '
            'to preserve FIFO ordering and validate the 6-byte frame header.',
      },
  ];
  return Uint8List.fromList(utf8.encode(jsonEncode({'items': items})));
}

String _makeUnsignedBcr1Token({
  required String endpointId,
  required int iat,
  required int exp,
  String kid = 'auth-2026-01',
  String tier = 'pro',
  String jti = 'jti-test-001',
  List<String> regions = const ['ap-east'],
}) {
  final payload = encodeKey(
    utf8.encode(
      jsonEncode({
        'v': 1,
        'kid': kid,
        'endpoint_id': endpointId,
        'tier': tier,
        'iat': iat,
        'exp': exp,
        'jti': jti,
        'regions': regions,
      }),
    ),
  );
  final fakeSig = encodeKey(Uint8List(64));
  return 'bcr1.$payload.$fakeSig';
}

Future<void> _waitFor(
  bool Function() predicate, {
  String reason = 'condition',
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not met within $timeout: $reason');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  test('dual-ALPN negotiates baocode/v3 with Zstd+dict_v1 and falls back cleanly to legacy v2', () async {
    final serverId = LinkIdentity.generate();
    final clientId = LinkIdentity.generate();
    final v2ServerId = LinkIdentity.generate();

    final serverNode = await IrohLinkNode.bindDual(
      identity: serverId,
      relays: const [],
      portmap: false,
    );
    final clientNode = await IrohLinkNode.bindDual(
      identity: clientId,
      relays: const [],
      portmap: false,
    );
    final v2ServerNode = await IrohLinkNode.bind(
      identity: v2ServerId,
      relays: const [],
      accept: true,
      portmap: false,
    );
    addTearDown(serverNode.close);
    addTearDown(clientNode.close);
    addTearDown(v2ServerNode.close);

    // 1. Dual-ALPN v3 <-> v3 with Zstd+dict_v1 compression verification.
    final statsBefore = await Iroh.frameStats();
    final serverConnFut = serverNode.incomingNegotiated.first;
    final negotiated = await clientNode.connectNegotiated(
      LinkAddress(serverNode.id, addrs: _loopback(await serverNode.info())),
    );
    expect(negotiated, isA<NegotiatedV3Connection>());
    final cConn = (negotiated as NegotiatedV3Connection).connection;
    expect(cConn.negotiatedAlpn, linkV3Alpn);

    final sNeg = await serverConnFut;
    expect(sNeg, isA<NegotiatedV3Connection>());
    final sConn = (sNeg as NegotiatedV3Connection).connection;

    final sPeer = V3Peer(connection: sConn, onRpc: (req) async => req.payload);
    final cPeer = V3Peer(connection: cConn);
    addTearDown(sPeer.close);
    addTearDown(cPeer.close);

    // Micro PING/PONG.
    final rtt = await cPeer.ping();
    expect(rtt, greaterThanOrEqualTo(Duration.zero));
    expect(cPeer.srttMs, isNotNull);

    // Small (<256 B), medium (256 B..16 KiB -> dict_v1), and large (>16 KiB -> zstd).
    final small = Uint8List.fromList(utf8.encode('{"ping":"ok"}'));
    final medium = _structuredSessionPayload(2);
    final large = _structuredSessionPayload(80);
    expect(medium.length, inInclusiveRange(256, 16 * 1024));
    expect(large.length, greaterThan(16 * 1024));

    final rSmall = await cPeer.callRpc('echo', small);
    final rMedium = await cPeer.callRpc('echo', medium);
    final rLarge = await cPeer.callRpc('echo', large);
    expect(rSmall.payload, small);
    expect(rMedium.payload, medium);
    expect(rLarge.payload, large);

    final statsAfter = await Iroh.frameStats();
    final deltaFrames = statsAfter.v3EncodeFrames - statsBefore.v3EncodeFrames;
    final deltaDictFrames =
        statsAfter.v3EncodeDictFrames - statsBefore.v3EncodeDictFrames;
    final deltaRawBytes =
        statsAfter.v3EncodeRawBytes - statsBefore.v3EncodeRawBytes;
    final deltaWireBytes =
        statsAfter.v3EncodeWireBytes - statsBefore.v3EncodeWireBytes;
    expect(deltaFrames, greaterThan(0));
    expect(deltaDictFrames, greaterThan(0));
    expect(deltaWireBytes, lessThan(deltaRawBytes));

    // 2. Dual-ALPN client transparently downgrades to legacy v2 server.
    final v2AcceptFut = v2ServerNode.incoming.first.then(
      (conn) => LinkPeer.accept(
        conn,
        onRequest: (method, params) async => {'alpn': linkAlpn},
      ),
    );
    final downgraded = await clientNode.connectNegotiated(
      LinkAddress(v2ServerNode.id, addrs: _loopback(await v2ServerNode.info())),
    );
    expect(downgraded, isA<NegotiatedV2Connection>());
    expect(downgraded.negotiatedAlpn, linkAlpn);
    expect(
      clientNode.alpnNegotiator.stateFor(v2ServerNode.id).name,
      'ALPN_DOWNGRADE_STATE_FALLBACK_V2',
    );
    final v2Peer = await LinkPeer.connect(
      (downgraded as NegotiatedV2Connection).connection,
    );
    expect(await v2Peer.call(LinkMethods.hello), {'alpn': linkAlpn});
    final v2ServerPeer = await v2AcceptFut;
    v2Peer.close();
    v2ServerPeer.close();
  });

  test('real 0-RTT early data gate allows read-only SyncHello/RPC and rejects writes and pairing', () async {
    final serverId = LinkIdentity.generate();
    final clientId = LinkIdentity.generate();

    final serverNode = await IrohLinkNode.bindDual(
      identity: serverId,
      relays: const [],
      enable0Rtt: true,
      portmap: false,
    );
    addTearDown(serverNode.close);

    final serverPort = (await serverNode.info()).port!;
    final proxy = await _ImpairedUdpProxy.start(
      serverPort,
      rtt: const Duration(milliseconds: 200),
    );
    addTearDown(proxy.close);

    final clientNode = await IrohLinkNode.bindDual(
      identity: clientId,
      relays: const [],
      enable0Rtt: true,
      allowedDirectAddrs: ['127.0.0.1:${proxy.port}'],
      portmap: false,
    );
    addTearDown(clientNode.close);

    final serverAddr = LinkAddress(
      serverNode.id,
      addrs: ['127.0.0.1:${proxy.port}'],
    );
    final incomingIt = StreamIterator(serverNode.incomingNegotiated);
    addTearDown(incomingIt.cancel);

    // Connection 1: prime TLS session ticket over 200ms RTT.
    final c1 = await clientNode.connectV3(serverAddr);
    final s1Fut = () async {
      await incomingIt.moveNext();
      final s1Conn = (incomingIt.current as NegotiatedV3Connection).connection;
      final s1Peer = V3Peer(connection: s1Conn);
      final conf = await s1Conn.handshakeConfirmedFuture;
      return (s1Conn, s1Peer, conf);
    }();
    final c1Peer = V3Peer(connection: c1);
    await c1Peer.ping();
    final (s1Conn, s1Peer, s1Conf) = await s1Fut;
    expect(s1Conf.zeroRttAccepted, isFalse);
    // Allow NewSessionTicket delivery before closing connection 1.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    await c1Peer.close();
    await s1Peer.close();
    await s1Conn.closed;

    // Connection 2: connect0RttV3 sends control prefix frame in 0-RTT flight.
    bool? observedStreamEarly;
    final s2Fut = () async {
      await incomingIt.moveNext();
      final s2Conn = (incomingIt.current as NegotiatedV3Connection).connection;
      final s2Peer = V3Peer(
        connection: s2Conn,
        onSyncHello: (hello, ctx) {
          observedStreamEarly = ctx.isEarlyData;
          return SyncHelloAck(
            status: ctx.decision.status,
            protoVersion: protocolV3Version,
            earlyDataAccepted: ctx.decision.earlyDataAccepted,
          );
        },
        onRpc: (req) async =>
            Uint8List.fromList(utf8.encode('ok:${req.method}')),
      );
      final conf = await s2Conn.handshakeConfirmedFuture;
      return (s2Conn, s2Peer, conf);
    }();

    final (c2Conn, initialStream) = await clientNode.connect0RttV3(
      serverAddr,
      initialKind: StreamKind.STREAM_KIND_CONTROL,
    );
    expect(c2Conn.zeroRttAttempted, isTrue);
    expect(initialStream, isNotNull);

    // Directly send read-only SyncHello on the 0-RTT control stream.
    final frameIt = StreamIterator(initialStream!.frames);
    addTearDown(frameIt.cancel);
    final helloBytes = SyncHello(
      protoVersion: protocolV3Version,
      device: DeviceSummary(deviceId: clientId.publicKey),
      subscriptions: [ActiveChunkCursor(streamId: 'sess-1', readOnly: true)],
    ).writeToBuffer();
    final helloEnv = FrameEnvelope(
      requestId: Int64(1),
      method: 'sync.hello',
      payloadBytes: helloBytes,
    ).writeToBuffer();
    await initialStream.sendFrame(0, 0, helloEnv);

    expect(await frameIt.moveNext(), isTrue);
    final ackEnv = FrameEnvelope.fromBuffer(frameIt.current.body);
    final ack = SyncHelloAck.fromBuffer(ackEnv.payloadBytes);
    expect(ack.status, SyncHelloStatus.SYNC_HELLO_STATUS_OK);
    expect(ack.earlyDataAccepted, isTrue);
    expect(observedStreamEarly, isTrue);

    // Pairing fields on the same 0-RTT stream MUST be rejected even with
    // advisory idempotent=true.
    final pairingHello = SyncHello(
      protoVersion: protocolV3Version,
      pairingRequest: true,
      pairingNonce: Uint8List(16),
    ).writeToBuffer();
    await initialStream.sendFrame(
      frameFlagIdempotent,
      0,
      FrameEnvelope(
        requestId: Int64(2),
        method: 'sync.hello',
        idempotent: true,
        payloadBytes: pairingHello,
      ).writeToBuffer(),
    );
    expect(await frameIt.moveNext(), isTrue);
    final rejectEnv = FrameEnvelope.fromBuffer(frameIt.current.body);
    final rejectAck = SyncHelloAck.fromBuffer(rejectEnv.payloadBytes);
    expect(rejectAck.status, SyncHelloStatus.SYNC_HELLO_STATUS_RETRY_1RTT);
    expect(rejectAck.earlyDataAccepted, isFalse);

    // Verify V3HandshakeGuard also enforces read-only RPC allowlist when
    // stream.isEarlyData == true.
    const guard = V3HandshakeGuard();
    expect(guard.allowEarlyDataRpc('blob.stat'), isTrue);
    expect(
      guard.allowEarlyDataRpc(
        'session.send',
        envelope: FrameEnvelope(idempotent: true),
      ),
      isFalse,
    );
    expect(guard.allowEarlyDataRpc('session.sync', readOnly: false), isFalse);
    expect(guard.allowEarlyDataRpc('session.sync', readOnly: true), isTrue);

    final (s2Conn, s2Peer, s2Conf) = await s2Fut;
    expect(s2Conf.zeroRttAccepted, isTrue);
    await initialStream.finish();
    c2Conn.close();
    await s2Peer.close();
    await s2Conn.closed;
  });

  test('full stack e2e: MeshNode glare/roster/presence/auth + SyncHub + CasBlobStore + RelayDirectoryClient', () async {
    // 1. Canonical SAS consistency across safetyCodeV3, computeSasCodeV3, and bao_proto.
    final idA = LinkIdentity.generate();
    final idB = LinkIdentity.generate();
    final nonceA = randomBytes(16);
    final nonceB = randomBytes(16);
    final sasParts = safetyCodeV3(idA.publicKey, idB.publicKey, nonceA, nonceB);
    final sasJoined = computeSasCodeV3(
      publicKeyA: idA.publicKey,
      publicKeyB: idB.publicKey,
      nonceA: nonceA,
      nonceB: nonceB,
    );
    final rawDigest = Hash.sha256(
      computeSasInput(
        pubKeyA: idA.publicKey,
        pubKeyB: idB.publicKey,
        nonceA: nonceA,
        nonceB: nonceB,
      ),
    );
    final expectedSas =
        '${(((rawDigest[0] << 16) | (rawDigest[1] << 8) | rawDigest[2]) % 1000).toString().padLeft(3, '0')}-'
        '${(((rawDigest[3] << 16) | (rawDigest[4] << 8) | rawDigest[5]) % 1000).toString().padLeft(3, '0')}';
    expect(sasParts.join('-'), sasJoined);
    expect(sasJoined, expectedSas);

    // 2. RelayDirectoryClient verification, deny_unknown_fields, anti-rollback,
    // masque_udp_url, bcr1 redaction, and bounded zero-probe cold start.
    final dirKey1 = LinkIdentity.generate();
    final dirKey2 = LinkIdentity.generate();
    var nowSec = 1766900100;
    var activeProbes = 0;
    var maxObservedProbes = 0;
    final probeCounts = <String, int>{};

    final manifestV2 = SignedRelayDirectory.sign(
      RelayDirectoryPayload(
        version: 2,
        issuedAt: nowSec - 10,
        expiresAt: nowSec + 3600,
        keyId: 'k1',
        relays: [
          RelayEntry(
            id: 'hk1',
            url: 'https://relay-hk1.example.com',
            region: 'ap-east',
            status: RelayNodeStatus.active,
            weight: 100,
            quicPort: 7842,
            masquePort: 443,
            masqueUdpUrl: 'https://masque-hk1.example.com:443',
            capabilities: const ['wss', 'qad', 'masque_udp'],
          ),
          RelayEntry(
            id: 'sg1',
            url: 'https://relay-sg1.example.com',
            region: 'ap-southeast',
            status: RelayNodeStatus.active,
            weight: 100,
          ),
          RelayEntry(
            id: 'jp1',
            url: 'https://relay-jp1.example.com',
            region: 'ap-northeast',
            status: RelayNodeStatus.active,
            weight: 80,
          ),
          RelayEntry(
            id: 'eu1',
            url: 'https://relay-eu1.example.com',
            region: 'eu-central',
            status: RelayNodeStatus.active,
            weight: 50,
          ),
          RelayEntry(
            id: 'old1',
            url: 'https://relay-old.example.com',
            region: 'us-west',
            status: RelayNodeStatus.retired,
            weight: 0,
          ),
        ],
      ),
      dirKey1,
    );

    final cacheStore = InMemoryRelayDirectoryCacheStore(
      const RelayDirectoryState(
        lastGoodHomeRelay: 'https://relay-hk1.example.com',
        highestVersion: 1,
      ),
    );
    var fetchCount = 0;
    var tokenFetchCount = 0;
    final secretToken = _makeUnsignedBcr1Token(
      endpointId: idA.id,
      iat: nowSec,
      exp: nowSec + 300,
    );

    final dirClient = RelayDirectoryClient(
      verifier: RelayDirectoryVerifier(
        publicKeys: {'k1': dirKey1.publicKey, 'k2': dirKey2.publicKey},
      ),
      directoryUrl: Uri.parse('https://dir.example.com/v1/relays'),
      cacheStore: cacheStore,
      ttl: const Duration(minutes: 5),
      maxConcurrentProbes: 3,
      clock: () =>
          DateTime.fromMillisecondsSinceEpoch(nowSec * 1000, isUtc: true),
      fetcher: (_) async {
        fetchCount++;
        return manifestV2.toJsonString();
      },
      probe: (url) async {
        activeProbes++;
        if (activeProbes > maxObservedProbes) {
          maxObservedProbes = activeProbes;
        }
        probeCounts[url] = (probeCounts[url] ?? 0) + 1;
        await Future<void>.delayed(const Duration(milliseconds: 25));
        activeProbes--;
        return switch (url) {
          'https://relay-hk1.example.com' => const Duration(milliseconds: 80),
          'https://relay-sg1.example.com' => const Duration(milliseconds: 18),
          'https://relay-jp1.example.com' => const Duration(milliseconds: 45),
          'https://relay-eu1.example.com' => const Duration(milliseconds: 160),
          _ => null,
        };
      },
      tokenProvider: (url, region) async {
        tokenFetchCount++;
        return secretToken;
      },
    );

    // Zero-probe cold start returns persisted last_good_home_relay immediately.
    final coldStartRelay = await dirClient.selectBestRelay(
      probeInBackground: false,
    );
    expect(coldStartRelay, 'https://relay-hk1.example.com');
    expect(probeCounts, isEmpty);

    // Refresh verifies signature & caches under TTL.
    await dirClient.refresh();
    await dirClient.refresh();
    expect(fetchCount, 1);
    expect(
      dirClient.masqueUdpEndpoints['hk1'].toString(),
      'https://masque-hk1.example.com',
    );
    expect(
      dirClient.activeRelayUrls,
      isNot(contains('https://relay-old.example.com')),
    );

    // Strict deny_unknown_fields and anti-rollback checks.
    final badMap = manifestV2.toJson()..['unexpected'] = 123;
    expect(
      () => SignedRelayDirectory.parseStrict(jsonEncode(badMap)),
      throwsA(isA<RelayDirectoryException>()),
    );
    final rollbackDir = SignedRelayDirectory.sign(
      RelayDirectoryPayload(
        version: 1,
        issuedAt: nowSec,
        expiresAt: nowSec + 3600,
        keyId: 'k2',
        relays: manifestV2.payload.relays,
      ),
      dirKey2,
    );
    expect(
      () => dirClient.verifier.verify(rollbackDir, nowSeconds: nowSec),
      throwsA(
        predicate<RelayDirectoryException>(
          (e) => e.kind == RelayDirectoryErrorKind.rollback,
        ),
      ),
    );
    final expiredDir = SignedRelayDirectory.sign(
      RelayDirectoryPayload(
        version: 3,
        issuedAt: nowSec - 500,
        expiresAt: nowSec - 120,
        keyId: 'k2',
        relays: manifestV2.payload.relays,
      ),
      dirKey2,
    );
    expect(
      () => dirClient.verifier.verify(expiredDir, nowSeconds: nowSec),
      throwsA(
        predicate<RelayDirectoryException>(
          (e) => e.kind == RelayDirectoryErrorKind.expired,
        ),
      ),
    );

    // Bounded parallel /ping probing switches to lowest RTT (sg1: 18ms).
    final best = await dirClient.probeAndSelectBest();
    expect(best, 'https://relay-sg1.example.com');
    expect(maxObservedProbes, lessThanOrEqualTo(3));
    expect(cacheStore.current?.lastGoodHomeRelay, best);

    // bcr1 token caching & redacted logging.
    final tok1 = await dirClient.getAuthToken(best!);
    final tok2 = await dirClient.getAuthToken(best);
    expect(tokenFetchCount, 1);
    expect(tok1?.bearerValue, secretToken);
    expect(tok2?.toString(), isNot(contains(secretToken)));
    expect(tok2?.toString(), contains('<redacted>'));

    // 3. Setup SyncHub + CasBlobStore on node A.
    final syncHub = SyncHub(nowMs: () => nowSec * 1000);
    syncHub.catalog.upsertSession(
      CatalogSessionSummary(
        id: 'sess-alpha',
        projectId: 'proj-1',
        title: 'Initial v3 Session',
        status: CatalogSessionStatus.running,
        updatedAtMs: nowSec * 1000,
      ),
    );

    final blobTempDir = await Directory.systemTemp.createTemp('bao-v3-blob-');
    addTearDown(() => blobTempDir.delete(recursive: true));
    final authorizer = ScopedMapBlobAuthorizer();
    final blobStore = CasBlobStore(
      rootDir: blobTempDir,
      authorizer: authorizer,
    );
    await blobStore.init();
    final blobData = Uint8List.fromList(
      List<int>.generate(96 * 1024, (i) => (i * 37 + 11) & 0xFF),
    );
    final blobCommit = await blobStore.putLocal(
      blobData,
      mime: 'application/octet-stream',
    );
    authorizer.grant(idB.id, blobCommit.sha256);
    final blobServer = BlobTransferSession(store: blobStore);

    // 4. Bind two symmetric MeshNodes over real dual-ALPN IrohLinkNodes.
    final nodeARoster = RosterLog();
    final nodeBRoster = RosterLog();
    final groupId = 'grp-${idA.id.substring(0, 8)}';
    final genesisEvent = RosterEvent.sign(
      identity: idA,
      body: RosterEventBody(
        groupId: groupId,
        seq: 1,
        actorId: idA.id,
        tsMs: nowSec * 1000,
        opType: RosterOpType.groupCreate,
        groupCreate: GroupCreateOp(
          groupName: 'BaoCode Test Mesh',
          creator: DeviceRecord(
            deviceId: idA.id,
            role: DeviceRole.desktop,
            governance: GovernanceRole.admin,
            name: 'MacBook-A',
          ),
        ),
      ),
    );
    expect(
      nodeARoster.applyEvent(genesisEvent).status,
      RosterApplyStatus.applied,
    );

    final nodeA = await MeshNode.bind(
      identity: idA,
      role: DeviceRole.desktop,
      deviceName: 'MacBook-A',
      roster: nodeARoster,
      relayDirectory: dirClient,
      portmap: false,
      nowMs: () => nowSec * 1000,
      scopeResolver: (req) =>
          req.method == 'secret.read' ? (MeshScope.secretsSync, null) : null,
      onCapabilityRequest: (req) async => MeshCapabilityApproval(
        approved: req.scope == MeshScope.secretsSync,
        duration: CapabilityGrantDuration.session,
      ),
      onRpc: (req) async {
        if (req.method == 'secret.read') {
          return Uint8List.fromList(utf8.encode('top-secret-ok'));
        }
        if (req.method == 'catalog.sync') {
          final args =
              jsonDecode(utf8.decode(req.payload)) as Map<String, Object?>;
          final result = syncHub.catalog.syncSince(
            clientEpoch: (args['epoch'] as num?)?.toInt() ?? 0,
            clientSeq: (args['seq'] as num?)?.toInt() ?? 0,
          );
          final ops = switch (result) {
            final CatalogDeltaResult d => [
              for (final op in d.delta.ops) op.kind.name,
            ],
            final CatalogSlidingWindowResult w => [
              for (final s in w.window.sessions) s.id,
            ],
          };
          return Uint8List.fromList(
            utf8.encode(
              jsonEncode({
                'epoch': syncHub.catalog.epoch,
                'seq': syncHub.catalog.catalogSeq,
                'items': ops,
              }),
            ),
          );
        }
        throw V3ProtocolException(
          ErrorCode.ERROR_CODE_UNKNOWN_METHOD,
          'unknown ${req.method}',
        );
      },
      onBlobStream: (incoming) {
        if (incoming is V3IncomingRawStream) {
          unawaited(
            blobServer.serve(
              _V3RawBlobChannel(incoming.stream),
              peerId: idB.id,
            ),
          );
        } else {
          incoming.reset();
        }
      },
    );
    final nodeB = await MeshNode.bind(
      identity: idB,
      role: DeviceRole.desktop,
      deviceName: 'Workstation-B',
      roster: nodeBRoster,
      portmap: false,
      nowMs: () => nowSec * 1000,
    );
    addTearDown(nodeA.close);
    addTearDown(nodeB.close);

    final addrA = LinkAddress(
      nodeA.deviceId,
      addrs: _loopback(await nodeA.linkNode.info()),
    );
    final addrB = LinkAddress(
      nodeB.deviceId,
      addrs: _loopback(await nodeB.linkNode.info()),
    );

    // 5. Concurrent dual-dial glare resolution: both dial simultaneously.
    await Future.wait([
      nodeA.connectPeer(addrB, syncRosterOnConnect: false),
      nodeB.connectPeer(addrA, syncRosterOnConnect: false),
    ]);
    await _waitFor(
      () => nodeA.peerOf(idB.id) != null && nodeB.peerOf(idA.id) != null,
      reason:
          'glare winner connected on both sides (A=${nodeA.peerOf(idB.id)?.direction}, B=${nodeB.peerOf(idA.id)?.direction})',
    );
    expect(nodeA.peers.length, 1);
    expect(nodeB.peers.length, 1);
    final lowerIsA = idA.id.compareTo(idB.id) < 0;
    final expectedWinnerDir = lowerIsA
        ? MeshPeerDirection.outbound
        : MeshPeerDirection.inbound;
    expect(nodeA.peerOf(idB.id)!.direction, expectedWinnerDir);
    expect(
      nodeA.glareClosedCount + nodeB.glareClosedCount,
      greaterThanOrEqualTo(1),
    );

    // 6. RosterLog DAG sync & member addition gossip convergence.
    await nodeB.syncRosterWithPeer(idA.id);
    expect(nodeBRoster.groupId, groupId);
    await nodeA.approveAndAddMember(
      member: DeviceRecord(
        deviceId: idB.id,
        role: DeviceRole.desktop,
        name: 'Workstation-B',
      ),
      ticketId: 'tkt-001',
      sasCode: sasJoined,
      seq: 2,
    );
    await _waitFor(
      () => nodeBRoster.isActiveMember(idB.id),
      reason: 'nodeBRoster member_add gossip',
    );
    expect(nodeBRoster.headEventIds, nodeARoster.headEventIds);

    // 7. PresenceBeacon + anti-replay GoingOfflineNotice.
    await nodeB.broadcastPresence(DeviceRunState.onlineInteractive);
    await _waitFor(
      () =>
          nodeA.presenceTracker.statusOf(idB.id)?.runState ==
          DeviceRunState.onlineInteractive,
      reason: 'nodeA received PresenceBeacon onlineInteractive',
    );
    final offlineNotice = await nodeB.broadcastGoingOffline(
      reason: OfflineReason.sleep,
    );
    await _waitFor(
      () =>
          nodeA.presenceTracker.statusOf(idB.id)?.runState ==
          DeviceRunState.sleeping,
      reason: 'nodeA received GoingOfflineNotice sleeping',
    );
    // Replaying the exact same signed notice nonce MUST be rejected.
    final replayResult = nodeA.presenceTracker.handleGoingOffline(
      offlineNotice,
      nowMs: nowSec * 1000,
    );
    expect(replayResult.accepted, isFalse);
    expect(replayResult.reason, 'replayed_offline_nonce');

    // 8. AuthGuard denial + cap.request escalation + retry success.
    final bToA = nodeB.peerOf(idA.id)!.v3Peer;
    await expectLater(
      () => bToA.callRpc('secret.read', Uint8List(0)),
      throwsA(
        predicate<V3ProtocolException>(
          (e) =>
              e.code == ErrorCode.ERROR_CODE_PERMISSION_REQUIRED &&
              e.requiredCapability == MeshScope.secretsSync,
        ),
      ),
    );
    final approved = await nodeB.requestCapability(
      idA.id,
      MeshScope.secretsSync,
      reason: 'e2e test',
    );
    expect(approved['approved'], isTrue);
    final secretRes = await bToA.callRpc('secret.read', Uint8List(0));
    expect(utf8.decode(secretRes.payload), 'top-secret-ok');

    // 9. SyncHub catalog delta over real IrohV3Connection + V3Peer.
    final catRes1 = await bToA.callRpc(
      'catalog.sync',
      Uint8List.fromList(utf8.encode(jsonEncode({'epoch': 0, 'seq': 0}))),
    );
    final catJson1 =
        jsonDecode(utf8.decode(catRes1.payload)) as Map<String, Object?>;
    expect(catJson1['items'], contains('sess-alpha'));
    final cursorSeq = catJson1['seq'] as int;
    final cursorEpoch = catJson1['epoch'] as int;
    syncHub.catalog.upsertSession(
      CatalogSessionSummary(
        id: 'sess-beta',
        projectId: 'proj-1',
        title: 'Delta Session',
        status: CatalogSessionStatus.idle,
        updatedAtMs: nowSec * 1000 + 50,
      ),
    );
    final catRes2 = await bToA.callRpc(
      'catalog.sync',
      Uint8List.fromList(
        utf8.encode(jsonEncode({'epoch': cursorEpoch, 'seq': cursorSeq})),
      ),
    );
    final catJson2 =
        jsonDecode(utf8.decode(catRes2.payload)) as Map<String, Object?>;
    expect(catJson2['items'], isNotEmpty);

    // 10. CasBlobStore + BlobTransferSession over real STREAM_KIND_BLOB.
    const blobClient = BlobTransferSession();
    final rawBlobStream = await bToA.openBlobStream(raw: true);
    final downloaded = await blobClient.getBytes(
      _V3RawBlobChannel((rawBlobStream as V3IncomingRawStream).stream),
      sha256: blobCommit.sha256,
    );
    expect(downloaded, blobData);

    // Unauthorized peer cannot see blob existence.
    final stranger = LinkIdentity.generate();
    final strangerStat = await blobStore.stat(stranger.id, [blobCommit.sha256]);
    expect(strangerStat.missing, contains(blobCommit.sha256));
  });

  test('weak-network NetBench (200ms RTT, 2% loss, 1 Mbps): no HOL blocking and Zstd+dict_v1 compression ratio', () async {
    final serverId = LinkIdentity.generate();
    final clientId = LinkIdentity.generate();
    final serverNode = await IrohLinkNode.bindDual(
      identity: serverId,
      relays: const [],
      portmap: false,
    );
    addTearDown(serverNode.close);

    final serverPort = (await serverNode.info()).port!;
    // 200ms RTT, 2% loss, 1 Mbps (125,000 bytes/sec).
    final proxy = await _ImpairedUdpProxy.start(
      serverPort,
      rtt: const Duration(milliseconds: 200),
      lossRate: 0.02,
      bandwidthBytesPerSec: 125000,
    );
    addTearDown(proxy.close);

    final clientNode = await IrohLinkNode.bindDual(
      identity: clientId,
      relays: const [],
      allowedDirectAddrs: ['127.0.0.1:${proxy.port}'],
      portmap: false,
    );
    addTearDown(clientNode.close);

    final bulkPayload = Uint8List.fromList(
      List<int>.generate(256 * 1024, (i) => (i * 131 + 17) & 0xFF),
    );
    final blobDoneCompleter = Completer<int>();

    final serverAcceptFut = serverNode.incomingNegotiated.first;
    final cConn = await clientNode.connectV3(
      LinkAddress(serverNode.id, addrs: ['127.0.0.1:${proxy.port}']),
    );
    final sConn = (await serverAcceptFut as NegotiatedV3Connection).connection;

    final sPeer = V3Peer(
      connection: sConn,
      onRpc: (req) async => req.payload,
      onBlobStream: (incoming) async {
        var received = 0;
        if (incoming is V3IncomingRawStream) {
          await for (final chunk in incoming.stream.bytes) {
            received += chunk.length;
          }
        }
        if (!blobDoneCompleter.isCompleted) {
          blobDoneCompleter.complete(received);
        }
      },
    );
    final cPeer = V3Peer(connection: cConn);
    addTearDown(sPeer.close);
    addTearDown(cPeer.close);

    // Warm connection & measure baseline Micro PING RTT.
    final baselinePing = await cPeer.ping();

    // Start large 256 KiB bulk transfer on LOW (-50) STREAM_KIND_BLOB.
    final blobWatch = Stopwatch()..start();
    var blobFinished = false;
    final blobSendFut = () async {
      final stream = await cPeer.openBlobStream(
        priority: QuicPriority.QUIC_PRIORITY_LOW,
        raw: true,
      );
      final raw = (stream as V3IncomingRawStream).stream;
      const chunkSize = 16 * 1024;
      for (var offset = 0; offset < bulkPayload.length; offset += chunkSize) {
        final end = min(offset + chunkSize, bulkPayload.length);
        await raw.write(Uint8List.sublistView(bulkPayload, offset, end));
      }
      await raw.finish();
      final got = await blobDoneCompleter.future;
      blobFinished = true;
      blobWatch.stop();
      return got;
    }();

    // Immediately issue small Micro PING + HIGH priority RPC while bulk blob
    // is still in flight over the 1 Mbps / 200ms RTT / 2% loss link.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final pingWatch = Stopwatch()..start();
    final concurrentPing = await cPeer.ping();
    pingWatch.stop();
    final pingBeatBlob = !blobFinished;

    final rpcWatch = Stopwatch()..start();
    final rpcReply = await cPeer.callRpc(
      'echo',
      Uint8List.fromList(utf8.encode('{"urgent":true}')),
      priority: QuicPriority.QUIC_PRIORITY_HIGH,
    );
    rpcWatch.stop();
    final rpcBeatBlob = !blobFinished;

    expect(utf8.decode(rpcReply.payload), '{"urgent":true}');
    expect(await blobSendFut, bulkPayload.length);
    expect(pingBeatBlob, isTrue);
    expect(rpcBeatBlob, isTrue);
    expect(proxy.forwardedPackets, greaterThan(0));

    // Measure real Zstd+dict_v1 wire compression ratio on structured payloads.
    final beforeStats = await Iroh.frameStats();
    final jsonSample = _structuredSessionPayload(24);
    final echoRes = await cPeer.callRpc('echo', jsonSample);
    expect(echoRes.payload, jsonSample);
    final afterStats = await Iroh.frameStats();
    final rawBytes = afterStats.v3EncodeRawBytes - beforeStats.v3EncodeRawBytes;
    final wireBytes =
        afterStats.v3EncodeWireBytes - beforeStats.v3EncodeWireBytes;
    final savingsRatio = rawBytes == 0 ? 0.0 : 1.0 - (wireBytes / rawBytes);
    expect(rawBytes, greaterThan(0));
    expect(wireBytes, lessThan(rawBytes));
    expect(savingsRatio, greaterThan(0.50));

    // Emit concise NetBench metrics for report visibility.
    // ignore: avoid_print
    print(
      'NETBENCH: baseline_ping=${baselinePing.inMilliseconds}ms '
      'concurrent_ping=${concurrentPing.inMilliseconds}ms '
      'concurrent_rpc=${rpcWatch.elapsedMilliseconds}ms '
      'blob_256k=${blobWatch.elapsedMilliseconds}ms '
      'ping_beat_blob=$pingBeatBlob rpc_beat_blob=$rpcBeatBlob '
      'dropped_pkts=${proxy.droppedPackets} forwarded_pkts=${proxy.forwardedPackets} '
      'zstd_raw=${rawBytes}B zstd_wire=${wireBytes}B '
      'savings=${(savingsRatio * 100).toStringAsFixed(1)}%',
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('relay directory strictly rejects bad signatures, non-URL_SAFE_NO_PAD, null defaults, corrupted cache, and honors close()', () async {
    final key1 = LinkIdentity.generate();
    final key2 = LinkIdentity.generate();
    final nowSec = 1766900500;
    final verifier = RelayDirectoryVerifier(publicKeys: {'k1': key1.publicKey});
    final validDir = SignedRelayDirectory.sign(
      RelayDirectoryPayload(
        version: 10,
        issuedAt: nowSec - 10,
        expiresAt: nowSec + 3600,
        keyId: 'k1',
        relays: [
          RelayEntry(
            id: 'r1',
            url: 'https://relay-1.example.com',
            region: 'ap-east',
            status: RelayNodeStatus.active,
            weight: 100,
            capabilities: const ['wss'],
          ),
          RelayEntry(
            id: 'r2',
            url: 'https://relay-2.example.com',
            region: 'ap-southeast',
            status: RelayNodeStatus.active,
            weight: 100,
          ),
        ],
      ),
      key1,
    );

    // 1. Tampered signature throws RelayDirectoryException(badSignature), not raw pinenacl error.
    final tampered = SignedRelayDirectory(
      payload: validDir.payload,
      signature:
          '${validDir.signature.substring(0, 80)}'
          '${validDir.signature[80] == 'A' ? 'B' : 'A'}'
          '${validDir.signature.substring(81)}',
    );
    expect(
      () => verifier.verify(tampered, nowSeconds: nowSec),
      throwsA(
        predicate<RelayDirectoryException>(
          (e) => e.kind == RelayDirectoryErrorKind.badSignature,
        ),
      ),
    );

    // 2. Wrong signing key throws badSignature.
    final wrongKey = SignedRelayDirectory.sign(validDir.payload, key2);
    expect(
      () => verifier.verify(wrongKey, nowSeconds: nowSec),
      throwsA(
        predicate<RelayDirectoryException>(
          (e) => e.kind == RelayDirectoryErrorKind.badSignature,
        ),
      ),
    );

    // 3. Padded or standard base64 signatures (+, /, =) are rejected.
    for (final badSig in ['${validDir.signature}=', 'abc+def', 'abc/def']) {
      expect(
        () => verifier.verify(
          SignedRelayDirectory(payload: validDir.payload, signature: badSig),
          nowSeconds: nowSec,
        ),
        throwsA(
          predicate<RelayDirectoryException>(
            (e) => e.kind == RelayDirectoryErrorKind.badSignature,
          ),
        ),
      );
    }

    // 4. Explicit null for key_id or capabilities is rejected by strict parser.
    final nullKeyId = validDir.toJson()..['key_id'] = null;
    expect(
      () => SignedRelayDirectory.parseStrict(jsonEncode(nullKeyId)),
      throwsA(isA<RelayDirectoryException>()),
    );
    final nullCaps = validDir.toJson();
    ((nullCaps['relays']! as List).first
            as Map<String, Object?>)['capabilities'] =
        null;
    expect(
      () => SignedRelayDirectory.parseStrict(jsonEncode(nullCaps)),
      throwsA(isA<RelayDirectoryException>()),
    );

    // 5. Corrupted persisted cache falls back gracefully instead of crashing.
    final throwingStore = _ThrowingCacheStore();
    final fallbackClient = RelayDirectoryClient(
      verifier: RelayDirectoryVerifier(publicKeys: {'k1': key1.publicKey}),
      fallbackRelays: const ['https://fallback.example.com'],
      cacheStore: throwingStore,
    );
    expect(
      await fallbackClient.loadInitialHomeRelay(),
      'https://fallback.example.com',
    );
    expect(
      () => RelayDirectoryState.fromJson(const {'highest_version': 'oops'}),
      throwsFormatException,
    );

    // 6. Directory refresh retiring bestUrl during in-flight probe prevents persisting stale relay.
    final retiringDir = SignedRelayDirectory.sign(
      RelayDirectoryPayload(
        version: 11,
        issuedAt: nowSec,
        expiresAt: nowSec + 3600,
        keyId: 'k1',
        relays: [
          RelayEntry(
            id: 'r1',
            url: 'https://relay-1.example.com',
            region: 'ap-east',
            status: RelayNodeStatus.retired,
            weight: 0,
          ),
          RelayEntry(
            id: 'r2',
            url: 'https://relay-2.example.com',
            region: 'ap-southeast',
            status: RelayNodeStatus.active,
            weight: 100,
          ),
        ],
      ),
      key1,
    );
    final raceStore = InMemoryRelayDirectoryCacheStore();
    var currentManifest = validDir.toJsonString();
    late final RelayDirectoryClient raceClient;
    raceClient = RelayDirectoryClient(
      verifier: RelayDirectoryVerifier(publicKeys: {'k1': key1.publicKey}),
      directoryUrl: Uri.parse('https://dir.example.com/v1/relays'),
      cacheStore: raceStore,
      clock: () =>
          DateTime.fromMillisecondsSinceEpoch(nowSec * 1000, isUtc: true),
      fetcher: (_) async => currentManifest,
      probe: (url) async {
        if (url == 'https://relay-1.example.com') {
          currentManifest = retiringDir.toJsonString();
          await raceClient.refresh(force: true);
          return const Duration(milliseconds: 5);
        }
        return const Duration(milliseconds: 50);
      },
    );
    await raceClient.refresh(force: true);
    final chosen = await raceClient.probeAndSelectBest();
    expect(chosen, 'https://relay-2.example.com');
    expect(raceStore.current?.lastGoodHomeRelay, 'https://relay-2.example.com');

    // 7. close() clears in-memory state and suppresses further probes & persistence.
    raceClient.close();
    expect(raceClient.isClosed, isTrue);
    expect(raceClient.currentDirectory, isNull);
    expect(await raceClient.probeAndSelectBest(), isNull);
    expect(await raceClient.refresh(force: true), isNull);
  });

  test('MeshNode enforces Revoke-Wins, rejects cap.request from revoked peers, and clears session grants on disconnect', () async {
    final idA = LinkIdentity.generate();
    final idB = LinkIdentity.generate();
    final nowMs = 1766900500 * 1000;
    var capPromptCalls = 0;

    final rosterA = RosterLog();
    final rosterB = RosterLog();
    final groupId = 'grp-revoke-${idA.id.substring(0, 6)}';
    final genesis = RosterEvent.sign(
      identity: idA,
      body: RosterEventBody(
        groupId: groupId,
        seq: 1,
        actorId: idA.id,
        tsMs: nowMs,
        opType: RosterOpType.groupCreate,
        groupCreate: GroupCreateOp(
          groupName: 'Revoke Test',
          creator: DeviceRecord(
            deviceId: idA.id,
            role: DeviceRole.desktop,
            governance: GovernanceRole.admin,
            name: 'A',
          ),
        ),
      ),
    );
    rosterA.applyEvent(genesis);

    final nodeA = await MeshNode.bind(
      identity: idA,
      roster: rosterA,
      portmap: false,
      nowMs: () => nowMs,
      onCapabilityRequest: (_) async {
        capPromptCalls++;
        return const MeshCapabilityApproval(
          approved: true,
          duration: CapabilityGrantDuration.session,
        );
      },
    );
    final nodeB = await MeshNode.bind(
      identity: idB,
      roster: rosterB,
      portmap: false,
      nowMs: () => nowMs,
    );
    addTearDown(nodeA.close);
    addTearDown(nodeB.close);

    final addrA = LinkAddress(
      nodeA.deviceId,
      addrs: _loopback(await nodeA.linkNode.info()),
    );
    await nodeB.connectPeer(addrA);
    await _waitFor(() => nodeA.peerOf(idB.id) != null);
    await nodeA.approveAndAddMember(
      member: DeviceRecord(
        deviceId: idB.id,
        role: DeviceRole.desktop,
        name: 'B',
      ),
      ticketId: 'tkt-r1',
      sasCode: '123-456',
      seq: 2,
    );

    // Grant session-scoped capability and verify it clears on disconnect.
    final granted = await nodeB.requestCapability(
      idA.id,
      MeshScope.filesProject,
    );
    expect(granted['approved'], isTrue);
    expect(
      nodeA.policyStore.policyFor(idB.id)?.grants[MeshScope.filesProject],
      isNotNull,
    );
    await nodeB.peerOf(idA.id)!.close();
    await _waitFor(
      () =>
          nodeA.policyStore.policyFor(idB.id)?.grants[MeshScope.filesProject] ==
          null,
      reason: 'session grant cleared on disconnect',
    );

    // Reconnect and verify merging member_revoke kicks active session immediately.
    await nodeB.connectPeer(addrA);
    await _waitFor(() => nodeA.peerOf(idB.id) != null);
    final revokeEvent = RosterEvent.sign(
      identity: idA,
      body: RosterEventBody(
        groupId: groupId,
        seq: 3,
        prevEventIds: rosterA.headEventIds,
        actorId: idA.id,
        tsMs: nowMs + 10,
        opType: RosterOpType.memberRevoke,
        memberRevoke: MemberRevokeOp(
          targetDeviceId: idB.id,
          reason: 'compromised',
        ),
      ),
    );
    await nodeA.gossipRosterEvent(revokeEvent);
    await _waitFor(
      () => nodeA.peerOf(idB.id) == null,
      reason: 'revoked peer disconnected immediately',
    );
    expect(nodeA.policyStore.policyFor(idB.id)?.revoked, isTrue);

    // Revoked peer cannot reconnect or invoke cap.request to resurrect itself.
    final promptsBefore = capPromptCalls;
    final addrB = LinkAddress(
      nodeB.deviceId,
      addrs: _loopback(await nodeB.linkNode.info()),
    );
    await expectLater(
      () => nodeA.connectPeer(addrB),
      throwsA(
        predicate<V3ProtocolException>(
          (e) => e.code == ErrorCode.ERROR_CODE_REVOKED,
        ),
      ),
    );
    final rawB = await nodeB.linkNode.connectV3(addrA);
    final closedReason = await rawB.closed;
    expect(closedReason, isNotEmpty);
    expect(nodeA.peerOf(idB.id), isNull);
    expect(capPromptCalls, promptsBefore);
  });

  test('IrohV3Connection slices >1 MiB raw writes and connectNegotiated honors single timeout budget', () async {
    final serverId = LinkIdentity.generate();
    final clientId = LinkIdentity.generate();
    final serverNode = await IrohLinkNode.bindDual(
      identity: serverId,
      relays: const [],
      portmap: false,
    );
    final clientNode = await IrohLinkNode.bindDual(
      identity: clientId,
      relays: const [],
      portmap: false,
    );
    addTearDown(serverNode.close);
    addTearDown(clientNode.close);

    final serverConnFut = serverNode.incomingNegotiated.first;
    final cConn = await clientNode.connectV3(
      LinkAddress(serverNode.id, addrs: _loopback(await serverNode.info())),
    );
    final sConn = (await serverConnFut as NegotiatedV3Connection).connection;
    addTearDown(cConn.close);
    addTearDown(sConn.close);

    // 2.5 MiB raw write is sliced into <=1 MiB RAW_PAYLOAD frames and reassembled verbatim.
    final bigPayload = Uint8List.fromList(
      List<int>.generate((2 * 1024 * 1024) + 512 * 1024, (i) => i & 0xFF),
    );
    final recvDone = Completer<Uint8List>();
    sConn.incomingStreams.listen((incoming) async {
      final raw = (incoming as V3IncomingRawStream).stream;
      final builder = BytesBuilder(copy: false);
      await for (final chunk in raw.bytes) {
        builder.add(chunk);
      }
      await raw.finish();
      if (!recvDone.isCompleted) {
        recvDone.complete(builder.takeBytes());
      }
    });

    final txRaw = await cConn.openRaw(
      StreamKind.STREAM_KIND_BLOB,
      QuicPriority.QUIC_PRIORITY_LOW,
    );
    await txRaw.write(bigPayload);
    await txRaw.finish();
    expect(await recvDone.future, bigPayload);

    // connectNegotiated shares one timeout budget across offered ALPNs (no 2x/3x blowup).
    final blackhole = await RawDatagramSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(blackhole.close);
    final ghostId = LinkIdentity.generate();
    final watch = Stopwatch()..start();
    await expectLater(
      () => clientNode.connectNegotiated(
        LinkAddress(ghostId.id, addrs: ['127.0.0.1:${blackhole.port}']),
        timeout: const Duration(milliseconds: 400),
      ),
      throwsA(isA<Object>()),
    );
    watch.stop();
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 1200)));
  });
}

final class _ThrowingCacheStore implements RelayDirectoryCacheStore {
  @override
  Future<RelayDirectoryState?> load() async =>
      throw const FormatException('corrupted disk cache');

  @override
  Future<void> save(RelayDirectoryState state) async {}
}
