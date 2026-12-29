import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bao_link/v3.dart';
import 'package:bao_proto/bao_proto.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _bytes(int length, [int seed = 1]) =>
    Uint8List.fromList(List<int>.generate(length, (i) => (i + seed) & 0xFF));

Uint8List _utf8(String s) => Uint8List.fromList(utf8.encode(s));

SyncHello _baseSyncHello() => SyncHello(
  protoVersion: protocolV3Version,
  capabilities: capabilityMask([
    CapabilityBit.CAPABILITY_BIT_PROTOBUF_V3,
    CapabilityBit.CAPABILITY_BIT_ZSTD_DICT_V1,
    CapabilityBit.CAPABILITY_BIT_CANCEL,
    CapabilityBit.CAPABILITY_BIT_QUIC_0RTT,
  ]),
  supportedDicts: [DictionaryId.DICTIONARY_ID_V1],
  device: DeviceSummary(
    deviceId: _bytes(32, 0x10),
    name: 'Test Device',
    osKind: 'macos',
    osVersion: '15.0',
    appVersion: '2.0.19',
    profile: ClientProfile.CLIENT_PROFILE_MOBILE,
    routes: RelayHint(relays: ['https://primary.relay.example']),
  ),
  catalogEpoch: Int64(7),
  catalogSeq: Int64(42),
  etags: EtagCursor(
    modelsEtag: 'models-v1',
    botsPersonaEtag: 'bots-v1',
    groupsRulesEtag: 'groups-v1',
    projectIconsEtag: 'icons-v1',
    extensionsEtag: 'ext-v1',
    relayDirEtag: 'relay-dir-v1',
  ),
);

void main() {
  group('StreamKind routing & 4-level QUIC priorities', () {
    test(
      'routes all 6 StreamKind prefixes and applies exact transport priorities',
      () async {
        final (clientConn, serverConn) = MemoryV3Connection.pair();
        final received = <(String, int, bool)>[];
        final allSeen = Completer<void>();

        void record(String label, int prefix, bool isRaw) {
          received.add((label, prefix, isRaw));
          if (received.length == 6 && !allSeen.isCompleted) {
            allSeen.complete();
          }
        }

        final serverRouter = V3Router(
          serverConn,
          onControl: (kind, _) => record('control', kind.value, false),
          onPush: (kind, _) => record('push', kind.value, false),
          onRpc: (kind, _) => record('rpc', kind.value, false),
          onBlob: (s) => record('blob', s.prefixByte, s is V3IncomingRawStream),
          onRawTunnel: (s) =>
              record('raw_tunnel', s.prefixByte, s is V3IncomingRawStream),
          onMedia: (s) =>
              record('media', s.prefixByte, s is V3IncomingRawStream),
        )..start();

        final clientRouter = V3Router(clientConn)..start();

        await clientRouter.openControl();
        await clientRouter.openPush();
        await clientRouter.openRpc(priority: QuicPriority.QUIC_PRIORITY_NORMAL);
        await clientRouter.openBlob();
        await clientRouter.openRawTunnel(
          priority: QuicPriority.QUIC_PRIORITY_HIGH,
        );
        await clientRouter.openMedia();

        await allSeen.future.timeout(const Duration(seconds: 2));

        expect(
          received,
          equals([
            ('control', 0x01, false),
            ('push', 0x02, false),
            ('rpc', 0x03, false),
            ('blob', 0x04, false),
            ('raw_tunnel', 0x05, true),
            ('media', 0x06, false),
          ]),
        );

        expect(
          clientConn.openedStreams.map((r) => (r.prefixByte, r.priority)),
          equals([
            (0x01, 100), // CRITICAL -> +100
            (0x02, 50), // HIGH -> +50
            (0x03, 0), // NORMAL -> 0
            (0x04, -50), // LOW -> -50
            (0x05, 50), // PTY override HIGH -> +50
            (0x06, -50), // LOW -> -50
          ]),
        );

        await clientRouter.stop();
        await serverRouter.stop();
        clientConn.close();
      },
    );

    test('rejects unknown StreamKind prefix bytes and resets stream', () async {
      final (clientConn, serverConn) = MemoryV3Connection.pair();
      final errors = <V3ProtocolException>[];
      final errorSeen = Completer<void>();

      final serverRouter = V3Router(
        serverConn,
        onInvalidStream: (error, _) {
          errors.add(error);
          if (errors.length == 2 && !errorSeen.isCompleted) {
            errorSeen.complete();
          }
        },
      )..start();

      final badZero = await clientConn.openFramedWithRawPrefix(0x00, 0);
      final badHigh = await clientConn.openFramedWithRawPrefix(0x7F, 0);

      await errorSeen.future.timeout(const Duration(seconds: 2));

      expect(errors, hasLength(2));
      expect(
        errors.every((e) => e.code == ErrorCode.ERROR_CODE_INVALID_ARGUMENT),
        isTrue,
      );
      expect(badZero.isClosed, isTrue);
      expect(badHigh.isClosed, isTrue);

      await serverRouter.stop();
      clientConn.close();
    });
  });

  group('Control 4 KiB frame limit & header flag validation', () {
    test(
      'rejects >4096 B on send and receive with ERROR_CODE_FRAME_TOO_LARGE',
      () async {
        final (clientConn, serverConn) = MemoryV3Connection.pair();
        final serverErrors = <V3ProtocolException>[];
        final errorSeen = Completer<void>();

        final serverControlReady = Completer<V3FramedStream>();
        final serverRouter = V3Router(
          serverConn,
          onControl: (_, stream) {
            if (!serverControlReady.isCompleted) {
              serverControlReady.complete(stream);
            }
          },
        )..start();

        final clientRouter = V3Router(clientConn)..start();
        final clientControl = await clientRouter.openControl();

        // Exactly 4096 B passes send.
        await clientControl.sendFrame(0, 0, _bytes(controlMaxFrameBytes));

        // 4097 B is immediately rejected on send without sending.
        await expectLater(
          () => clientControl.sendFrame(0, 0, _bytes(controlMaxFrameBytes + 1)),
          throwsA(
            isA<V3ProtocolException>().having(
              (e) => e.code,
              'code',
              ErrorCode.ERROR_CODE_FRAME_TOO_LARGE,
            ),
          ),
        );

        final serverControl = await serverControlReady.future.timeout(
          const Duration(seconds: 2),
        );
        final receivedValid = <int>[];
        final sub = serverControl.frames.listen(
          (frame) => receivedValid.add(frame.body.length),
          onError: (Object error) {
            if (error is V3ProtocolException) {
              serverErrors.add(error);
              if (!errorSeen.isCompleted) errorSeen.complete();
            }
          },
        );

        // Inject an oversized frame directly onto the underlying raw stream to
        // verify receiver-side enforcement.
        final serverSecondControl = Completer<V3FramedStream>();
        serverRouter.onControl = (_, stream) {
          if (!serverSecondControl.isCompleted) {
            serverSecondControl.complete(stream);
          }
        };
        final rawInjected = await clientConn.openFramed(
          StreamKind.STREAM_KIND_CONTROL,
          QuicPriority.QUIC_PRIORITY_CRITICAL,
        );
        final s2 = await serverSecondControl.future.timeout(
          const Duration(seconds: 2),
        );
        final sub2Errors = <V3ProtocolException>[];
        final sub2Done = Completer<void>();
        final sub2 = s2.frames.listen(
          (_) {},
          onError: (Object error) {
            if (error is V3ProtocolException) {
              sub2Errors.add(error);
              if (!sub2Done.isCompleted) sub2Done.complete();
            }
          },
        );
        await rawInjected.sendFrame(0, 0, _bytes(controlMaxFrameBytes + 1));
        await sub2Done.future.timeout(const Duration(seconds: 2));

        expect(receivedValid, equals([controlMaxFrameBytes]));
        expect(sub2Errors, hasLength(1));
        expect(sub2Errors.first.code, ErrorCode.ERROR_CODE_FRAME_TOO_LARGE);

        // Also validate unsupported codec (0b11) and reserved bits (0xC0).
        await expectLater(
          () => clientControl.sendFrame(
            CompressionCodec.COMPRESSION_CODEC_RESERVED.value,
            0,
            _bytes(16),
          ),
          throwsA(
            isA<V3ProtocolException>().having(
              (e) => e.code,
              'code',
              ErrorCode.ERROR_CODE_UNSUPPORTED_CODEC,
            ),
          ),
        );
        await expectLater(
          () => clientControl.sendFrame(0x80, 0, _bytes(16)),
          throwsA(
            isA<V3ProtocolException>().having(
              (e) => e.code,
              'code',
              ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
            ),
          ),
        );

        await sub.cancel();
        await sub2.cancel();
        await clientRouter.stop();
        await serverRouter.stop();
        clientConn.close();
      },
    );
  });

  group('trimSyncHelloToBudget (4 KiB priority trimming)', () {
    test('trims routes -> subscriptions -> roster_head_ids -> etags in order '
        'and preserves overflow cursors & protected fields', () {
      final hello = _baseSyncHello();
      hello.device.routes
        ..publicHosts.addAll([
          for (var i = 0; i < 8; i++)
            'https://public-host-$i.${'a' * 100}.example',
        ])
        ..addrs.addAll([for (var i = 0; i < 8; i++) '203.0.113.$i:${4000 + i}'])
        ..relays.addAll([
          for (var i = 1; i < 8; i++)
            'https://extra-relay-$i.${'r' * 95}.example',
        ]);

      // 5 subscriptions (exceeds max 3) each with 20 hashes (exceeds max 16).
      for (var s = 0; s < 5; s++) {
        hello.subscriptions.add(
          ActiveChunkCursor(
            scope: SyncStreamScope.SYNC_STREAM_SCOPE_SESSION,
            streamId: 'session-$s-${'x' * 90}',
            epoch: Int64(1),
            tailSeq: Int64(100 + s),
            viewportItems: 30,
            readOnly: true,
            knownChunkHashes: [
              for (var h = 0; h < 20; h++) _bytes(32, s * 31 + h),
            ],
          ),
        );
      }

      // 12 roster head IDs (exceeds max 8).
      hello.rosterHeadIds.addAll([for (var r = 0; r < 12; r++) _bytes(32, r)]);

      final beforeSnapshot = hello.writeToBuffer();
      final result = trimSyncHelloToBudget(hello);

      // Input message must never be mutated.
      expect(hello.writeToBuffer(), equals(beforeSnapshot));

      // Encoded FrameEnvelope fits within 4,096 B.
      final envBytes = FrameEnvelope(payloadBytes: result.hello.writeToBuffer())
          .writeToBuffer();
      expect(envBytes.length, lessThanOrEqualTo(controlMaxFrameBytes));
      expect(result.encodedEnvelopeBytes, equals(envBytes.length));

      // Strict ordering of executed trimming steps.
      expect(result.trimmedSteps.first, equals('routes'));
      expect(result.trimmedRoutes, isTrue);
      expect(result.trimmedKnownChunkHashes, isTrue);
      expect(result.needsFollowUpRpc, isTrue);

      // Primary home relay is kept (never dropped while extra relays exist).
      expect(result.hello.device.routes.relays, isNotEmpty);
      expect(
        result.hello.device.routes.relays.first,
        equals('https://primary.relay.example'),
      );

      // At least the 2 excess subscriptions spilled, retaining full original
      // 20 known_chunk_hashes for follow-up SessionSyncRequest RPCs.
      expect(result.hello.subscriptions.length, lessThanOrEqualTo(3));
      expect(result.overflowSubscriptions.length, greaterThanOrEqualTo(2));
      expect(
        result.overflowSubscriptions.every(
          (c) => c.knownChunkHashes.length == 20,
        ),
        isTrue,
      );
      // Verify original order preserved: spilled tail ends with session-4.
      expect(
        result.overflowSubscriptions.last.streamId,
        startsWith('session-4-'),
      );

      // Roster heads capped and spilled.
      expect(result.hello.rosterHeadIds.length, lessThanOrEqualTo(8));
      expect(result.overflowRosterHeadIds.length, greaterThanOrEqualTo(4));

      // Protected core fields untouched.
      expect(result.hello.protoVersion, equals(protocolV3Version));
      expect(result.hello.capabilities, equals(hello.capabilities));
      expect(result.hello.device.deviceId, equals(hello.device.deviceId));
      expect(result.hello.catalogEpoch, equals(Int64(7)));
      expect(result.hello.catalogSeq, equals(Int64(42)));
    });

    test('drops etags in step 4 when earlier trims are insufficient', () {
      // Force tight budget so routes, subscriptions, roster heads, and etags
      // all trim while keeping core fields intact.
      final hello = _baseSyncHello()
        ..device.routes.publicHosts.add('https://public.example')
        ..rosterHeadIds.addAll([for (var i = 0; i < 4; i++) _bytes(32, i)])
        ..etags = EtagCursor(
          modelsEtag: 'm' * 64,
          botsPersonaEtag: 'b' * 64,
          groupsRulesEtag: 'g' * 64,
          projectIconsEtag: 'p' * 64,
          extensionsEtag: 'e' * 64,
          relayDirEtag: 'r' * 64,
        );

      final coreSize = FrameEnvelope(
        payloadBytes:
            (hello.deepCopy()
                  ..device.routes.publicHosts.clear()
                  ..rosterHeadIds.clear()
                  ..clearEtags())
                .writeToBuffer(),
      ).writeToBuffer().length;

      final result = trimSyncHelloToBudget(hello, maxBytes: coreSize + 20);
      expect(
        result.trimmedSteps,
        equals(['routes', 'roster_head_ids', 'etags']),
      );
      expect(result.trimmedEtags, isTrue);
      expect(result.encodedEnvelopeBytes, lessThanOrEqualTo(coreSize + 20));
      expect(result.hello.device.deviceId, equals(hello.device.deviceId));
      expect(result.hello.catalogSeq, equals(Int64(42)));
    });
  });

  group('Authoritative 0-RTT handshake guard (V3HandshakeGuard)', () {
    test('allows read-only 0-RTT SyncHello and rejects pairing_* even when '
        'client spoofs idempotent=true', () async {
      final (clientConn, serverConn) = MemoryV3Connection.pair(
        isEarlyData: true,
        handshakeConfirmed: false,
      );
      final client = V3Peer(connection: clientConn);
      final server = V3Peer(connection: serverConn);

      // Safe read-only 0-RTT SyncHello is admitted.
      final safeHello = _baseSyncHello()
        ..subscriptions.add(
          ActiveChunkCursor(
            scope: SyncStreamScope.SYNC_STREAM_SCOPE_SESSION,
            streamId: 'session-ro',
            epoch: Int64(1),
            tailSeq: Int64(5),
            readOnly: true,
          ),
        );
      final okRes = await client.sendSyncHello(safeHello);
      expect(okRes.ack.status, SyncHelloStatus.SYNC_HELLO_STATUS_OK);
      expect(okRes.ack.earlyDataAccepted, isTrue);

      // Spoofed idempotent=true with pairing_nonce -> RETRY_1RTT!
      final pairingNonceHello = _baseSyncHello()
        ..pairingNonce = _bytes(16, 0xAA);
      final r1 = await client.sendSyncHello(
        pairingNonceHello,
        idempotent: true,
      );
      expect(r1.ack.status, SyncHelloStatus.SYNC_HELLO_STATUS_RETRY_1RTT);
      expect(r1.ack.earlyDataAccepted, isFalse);

      // Spoofed idempotent=true with pairing_token -> RETRY_1RTT!
      final pairingTokenHello = _baseSyncHello()
        ..pairingToken = _bytes(16, 0xBB);
      final r2 = await client.sendSyncHello(
        pairingTokenHello,
        idempotent: true,
      );
      expect(r2.ack.status, SyncHelloStatus.SYNC_HELLO_STATUS_RETRY_1RTT);
      expect(r2.ack.earlyDataAccepted, isFalse);

      // Spoofed idempotent=true with pairing_request=true -> RETRY_1RTT!
      final pairingReqHello = _baseSyncHello()..pairingRequest = true;
      final r3 = await client.sendSyncHello(pairingReqHello, idempotent: true);
      expect(r3.ack.status, SyncHelloStatus.SYNC_HELLO_STATUS_RETRY_1RTT);
      expect(r3.ack.earlyDataAccepted, isFalse);

      // Non-read-only subscription during 0-RTT -> RETRY_1RTT!
      final writeSubHello = _baseSyncHello()
        ..subscriptions.add(
          ActiveChunkCursor(
            scope: SyncStreamScope.SYNC_STREAM_SCOPE_SESSION,
            streamId: 'session-rw',
            readOnly: false,
          ),
        );
      final r4 = await client.sendSyncHello(writeSubHello, idempotent: true);
      expect(r4.ack.status, SyncHelloStatus.SYNC_HELLO_STATUS_RETRY_1RTT);

      // After 1-RTT handshake confirmation, pairing is accepted as pending.
      const guard = V3HandshakeGuard();
      final decision1Rtt = guard.evaluateSyncHello(
        pairingReqHello,
        transportIsEarlyData: false,
      );
      expect(decision1Rtt.accepted, isTrue);
      expect(
        decision1Rtt.status,
        SyncHelloStatus.SYNC_HELLO_STATUS_PAIRING_PENDING,
      );
      expect(decision1Rtt.earlyDataAccepted, isFalse);

      // Strict read-only RPC allowlist ignores spoofed envelope.idempotent.
      expect(
        guard.allowEarlyDataRpc(
          'message.send',
          envelope: FrameEnvelope(idempotent: true),
        ),
        isFalse,
      );
      expect(guard.allowEarlyDataRpc('session.sync', readOnly: false), isFalse);
      expect(guard.allowEarlyDataRpc('session.sync', readOnly: true), isTrue);

      await client.close();
      await server.close();
    });
  });

  group('9B Micro PING/PONG & adaptive probe timeout', () {
    test('measures RTT, smooths srttMs via EWMA, and clamps timeout to '
        '[2000ms, 8000ms]', () async {
      var fakeUs = 1_000_000;
      final tracker = V3MicroPingTracker(monotonicUsNow: () => fakeUs);

      // Low RTT: 5 ms -> 3 * 5 = 15 ms -> clamped to 2000 ms.
      final t1 = tracker.nextTimestampUs();
      fakeUs += 5_000;
      expect(tracker.recordEcho(t1), const Duration(milliseconds: 5));
      expect(tracker.srttMs, closeTo(5.0, 0.001));
      expect(tracker.probeTimeout, const Duration(milliseconds: 2000));

      // Jump to high RTT samples via fresh tracker to verify mid/high/clamp.
      final midTracker = V3MicroPingTracker(monotonicUsNow: () => fakeUs);
      final tm = midTracker.nextTimestampUs();
      fakeUs += 1_000_000; // 1000 ms -> 3000 ms
      midTracker.recordEcho(tm);
      expect(midTracker.probeTimeout, const Duration(milliseconds: 3000));

      final th = midTracker.nextTimestampUs();
      fakeUs += 2_000_000; // EWMA: 0.875*1000 + 0.125*2000 = 1125 ms -> 3375 ms
      midTracker.recordEcho(th);
      expect(midTracker.srttMs, closeTo(1125.0, 0.001));
      expect(midTracker.probeTimeout, const Duration(milliseconds: 3375));

      final hiTracker = V3MicroPingTracker(monotonicUsNow: () => fakeUs);
      final tx = hiTracker.nextTimestampUs();
      fakeUs += 5_000_000; // 5000 ms -> 15000 ms -> clamped to 8000 ms
      hiTracker.recordEcho(tx);
      expect(hiTracker.probeTimeout, const Duration(milliseconds: 8000));

      // End-to-end 15B wire Micro PING/PONG exchange over V3Peer.
      final (clientConn, serverConn) = MemoryV3Connection.pair(
        latency: const Duration(milliseconds: 10),
      );
      final client = V3Peer(connection: clientConn);
      final server = V3Peer(connection: serverConn);

      final rtt = await client.ping(timeout: const Duration(seconds: 2));
      expect(rtt, greaterThanOrEqualTo(const Duration(milliseconds: 15)));
      expect(client.srttMs, isNotNull);
      expect(client.probeTimeout, const Duration(milliseconds: 2000));

      // Verify exact 15B wire encoding compatibility with bao_proto.
      final pingWire = encodeMicroPing(123456789);
      expect(pingWire.length, microControlFrameBytes);
      expect(decodeMicroControl(pingWire).monotonicUs, 123456789);

      await client.close();
      await server.close();
    });
  });

  group('Multi-stream RPC isolation, client_op_id & first-class Cancel', () {
    test(
      'concurrent fast RPC and PING bypass a blocked slow RPC (zero HOL)',
      () async {
        final (clientConn, serverConn) = MemoryV3Connection.pair();
        final slowStarted = Completer<void>();
        final releaseSlow = Completer<void>();

        final server = V3Peer(
          connection: serverConn,
          onRpc: (req) async {
            if (req.method == 'slow.op') {
              if (!slowStarted.isCompleted) slowStarted.complete();
              await releaseSlow.future;
              return _utf8('slow-done');
            }
            if (req.method == 'fast.op') {
              return _utf8('fast:${utf8.decode(req.payload)}');
            }
            throw V3ProtocolException(
              ErrorCode.ERROR_CODE_UNKNOWN_METHOD,
              req.method,
            );
          },
        );
        final client = V3Peer(connection: clientConn);

        final opId = _bytes(16, 0x42);
        final slowFuture = client.callRpc(
          'slow.op',
          _utf8('wait'),
          priority: QuicPriority.QUIC_PRIORITY_NORMAL,
        );
        await slowStarted.future.timeout(const Duration(seconds: 2));

        // While slow.op is blocked, both fast.op and ping finish immediately.
        final fastRes = await client.callRpc(
          'fast.op',
          _utf8('hi'),
          priority: QuicPriority.QUIC_PRIORITY_HIGH,
          clientOpId: opId,
          traceId: 'trace-123',
        );
        final pingRtt = await client.ping(timeout: const Duration(seconds: 2));

        expect(utf8.decode(fastRes.payload), equals('fast:hi'));
        expect(fastRes.clientOpId, equals(opId));
        expect(fastRes.traceId, equals('trace-123'));
        expect(pingRtt, greaterThanOrEqualTo(Duration.zero));

        releaseSlow.complete();
        final slowRes = await slowFuture;
        expect(utf8.decode(slowRes.payload), equals('slow-done'));

        await client.close();
        await server.close();
      },
    );

    test('Cancel token and timeout immediately cancel server task & reset '
        'dedicated RPC stream', () async {
      final (clientConn, serverConn) = MemoryV3Connection.pair();
      final serverStarted = Completer<void>();
      final serverCancelled = Completer<String>();
      final timeoutStarted = Completer<void>();
      final timeoutCancelled = Completer<String>();

      final server = V3Peer(
        connection: serverConn,
        onRpc: (req) async {
          if (req.method == 'cancellable.op') {
            if (!serverStarted.isCompleted) serverStarted.complete();
            final reason = await req.cancelToken.whenCancelled;
            if (!serverCancelled.isCompleted) serverCancelled.complete(reason);
            return Uint8List(0);
          }
          if (req.method == 'timeout.op') {
            if (!timeoutStarted.isCompleted) timeoutStarted.complete();
            final reason = await req.cancelToken.whenCancelled;
            if (!timeoutCancelled.isCompleted) {
              timeoutCancelled.complete(reason);
            }
            return Uint8List(0);
          }
          return Uint8List(0);
        },
      );
      final client = V3Peer(connection: clientConn);

      // Explicit V3CancelToken cancellation.
      final token = V3CancelToken();
      final rpcFuture = client.callRpc(
        'cancellable.op',
        _utf8('work'),
        cancelToken: token,
      );
      await serverStarted.future.timeout(const Duration(seconds: 2));

      token.cancel('user aborted');

      await expectLater(
        rpcFuture,
        throwsA(
          isA<V3ProtocolException>().having(
            (e) => e.code,
            'code',
            ErrorCode.ERROR_CODE_CANCELLED,
          ),
        ),
      );
      expect(
        await serverCancelled.future.timeout(const Duration(seconds: 2)),
        anyOf('user aborted', 'stream reset'),
      );

      // Timeout-triggered Cancel + reset().
      await expectLater(
        client.callRpc(
          'timeout.op',
          _utf8('slow'),
          timeout: const Duration(milliseconds: 50),
        ),
        throwsA(
          isA<V3ProtocolException>().having(
            (e) => e.code,
            'code',
            ErrorCode.ERROR_CODE_DEADLINE_EXCEEDED,
          ),
        ),
      );
      await timeoutStarted.future.timeout(const Duration(seconds: 2));
      expect(
        await timeoutCancelled.future.timeout(const Duration(seconds: 2)),
        anyOf('timeout', 'stream reset'),
      );

      await client.close();
      await server.close();
    });

    test('delivers PUSH subscriptions and invokes BLOB/RAW_TUNNEL/MEDIA '
        'stream callbacks', () async {
      final (clientConn, serverConn) = MemoryV3Connection.pair();
      final blobSeen = Completer<V3IncomingStream>();
      final tunnelSeen = Completer<V3IncomingStream>();
      final mediaSeen = Completer<V3IncomingStream>();

      final client = V3Peer(
        connection: clientConn,
        onBlobStream: (s) {
          if (!blobSeen.isCompleted) blobSeen.complete(s);
        },
        onRawTunnelStream: (s) {
          if (!tunnelSeen.isCompleted) tunnelSeen.complete(s);
        },
        onMediaStream: (s) {
          if (!mediaSeen.isCompleted) mediaSeen.complete(s);
        },
      );
      final server = V3Peer(connection: serverConn);

      final subEvents = <String>[];
      final subDone = Completer<void>();
      final sub = client
          .subscribePush(77)
          .listen(
            (msg) => subEvents.add(utf8.decode(msg.payload)),
            onDone: () {
              if (!subDone.isCompleted) subDone.complete();
            },
          );

      final pushStream = await server.openPushStream();
      await server.sendPushFrame(
        pushStream,
        subscriptionId: 77,
        method: 'session.delta',
        payload: _utf8('chunk-1'),
      );
      await server.sendPushFrame(
        pushStream,
        subscriptionId: 77,
        method: 'session.delta',
        payload: _utf8('chunk-2'),
        endOfStream: true,
      );

      await subDone.future.timeout(const Duration(seconds: 2));
      expect(subEvents, equals(['chunk-1', 'chunk-2']));
      await sub.cancel();

      await server.openBlobStream();
      await server.openRawTunnelStream();
      await server.openMediaStream();

      expect(
        (await blobSeen.future.timeout(const Duration(seconds: 2))).prefixByte,
        StreamKind.STREAM_KIND_BLOB.value,
      );
      expect(
        (await tunnelSeen.future.timeout(const Duration(seconds: 2)))
            .prefixByte,
        StreamKind.STREAM_KIND_RAW_TUNNEL.value,
      );
      expect(
        (await mediaSeen.future.timeout(const Duration(seconds: 2))).prefixByte,
        StreamKind.STREAM_KIND_MEDIA.value,
      );

      await client.close();
      await server.close();
      expect(client.isClosed, isTrue);
      expect(server.isClosed, isTrue);
    });
  });

  group('Dual ALPN negotiation & v3 -> v2 downgrade', () {
    test('caches v2 fallback, skips v3 during TTL, and probes recovery after TTL', () async {
      var now = DateTime.utc(2026, 12, 29, 0, 0, 0);
      final negotiator = V3AlpnNegotiator(
        fallbackCacheTtl: const Duration(minutes: 5),
        clock: () => now,
      );

      // Fresh peer offers [baocode/v3, baocode/link/2].
      expect(
        negotiator.offeredAlpnsFor('legacy-host'),
        equals([alpnV3, alpnLinkV2]),
      );

      // Legacy host selects baocode/link/2 -> caches FALLBACK_V2.
      final fallback = await negotiator.negotiate('legacy-host', (alpns) async {
        expect(alpns, equals([alpnV3, alpnLinkV2]));
        return alpnLinkV2;
      });
      expect(fallback.isV2, isTrue);
      expect(
        fallback.state,
        AlpnDowngradeState.ALPN_DOWNGRADE_STATE_FALLBACK_V2,
      );

      // Within TTL, only baocode/link/2 is offered.
      now = now.add(const Duration(minutes: 2));
      expect(negotiator.offeredAlpnsFor('legacy-host'), equals([alpnLinkV2]));

      // After TTL expires, re-offers [baocode/v3, baocode/link/2] and recovers.
      now = now.add(const Duration(minutes: 4));
      expect(
        negotiator.offeredAlpnsFor('legacy-host'),
        equals([alpnV3, alpnLinkV2]),
      );
      final recovered = await negotiator.negotiate(
        'legacy-host',
        (alpns) async => alpns.first,
      );
      expect(recovered.isV3, isTrue);
      expect(
        recovered.state,
        AlpnDowngradeState.ALPN_DOWNGRADE_STATE_ACTIVE_V3,
      );

      // Framing mismatch on active v3 downgrades and caches v2 fallback.
      final downgraded = negotiator.recordV3FramingFailure('legacy-host');
      expect(downgraded.isV2, isTrue);
      expect(negotiator.offeredAlpnsFor('legacy-host'), equals([alpnLinkV2]));

      // Dial error while offering both automatically retries v2.
      final offeredLog = <List<String>>[];
      final retried = await negotiator.negotiate('flaky-host', (alpns) async {
        offeredLog.add(alpns);
        if (alpns.contains(alpnV3)) {
          throw StateError('v3 ALPN rejected');
        }
        return alpnLinkV2;
      });
      expect(
        offeredLog,
        equals([
          [alpnV3, alpnLinkV2],
          [alpnLinkV2],
        ]),
      );
      expect(retried.isV2, isTrue);
    });
  });

  group('Review regression fixes', () {
    test(
      'gates inbound 0-RTT RPCs against handshakeGuard allowlist and ignores '
      'spoofed idempotent=true',
      () async {
        final (clientConn, serverConn) = MemoryV3Connection.pair(
          isEarlyData: true,
          handshakeConfirmed: false,
        );
        final invokedMethods = <String>[];
        final server = V3Peer(
          connection: serverConn,
          onRpc: (req) async {
            invokedMethods.add(req.method);
            return _utf8('ok:${req.method}');
          },
        );
        final client = V3Peer(connection: clientConn);

        // Mutating RPC with spoofed idempotent=true MUST be rejected.
        await expectLater(
          client.callRpc('message.send', _utf8('hi'), idempotent: true),
          throwsA(
            isA<V3ProtocolException>()
                .having(
                  (e) => e.code,
                  'code',
                  ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
                )
                .having((e) => e.retryable, 'retryable', isTrue),
          ),
        );

        // session.sync with readOnly=false MUST be rejected.
        await expectLater(
          client.callRpc(
            'session.sync',
            SessionSyncRequest(
              sessionId: 's1',
              readOnly: false,
            ).writeToBuffer(),
            idempotent: true,
          ),
          throwsA(
            isA<V3ProtocolException>().having(
              (e) => e.retryable,
              'retryable',
              isTrue,
            ),
          ),
        );

        // session.sync with malformed bytes MUST fail closed.
        await expectLater(
          client.callRpc(
            'session.sync',
            Uint8List.fromList([0xFF, 0xFF, 0xFF]),
            idempotent: true,
          ),
          throwsA(isA<V3ProtocolException>()),
        );

        // Handler was never invoked for any rejected 0-RTT call.
        expect(invokedMethods, isEmpty);

        // Read-only allowlisted RPCs succeed during 0-RTT.
        final roSync = await client.callRpc(
          'session.sync',
          SessionSyncRequest(sessionId: 's1', readOnly: true).writeToBuffer(),
        );
        final catalog = await client.callRpc('catalog.sync', Uint8List(0));
        expect(utf8.decode(roSync.payload), equals('ok:session.sync'));
        expect(utf8.decode(catalog.payload), equals('ok:catalog.sync'));
        expect(invokedMethods, equals(['session.sync', 'catalog.sync']));

        await client.close();
        await server.close();
      },
    );

    test('sendSyncHello(autoTrim: false) rejects oversized payload with zero '
        'unhandled zone errors and handles multi-byte UTF-8 traceId', () async {
      final zoneErrors = <Object>[];
      await runZonedGuarded(
        () async {
          final (clientConn, serverConn) = MemoryV3Connection.pair();
          final client = V3Peer(connection: clientConn);
          final server = V3Peer(connection: serverConn);

          final huge = _baseSyncHello()
            ..device.routes.publicHosts.addAll([
              for (var i = 0; i < 12; i++) 'https://${'h' * 400}-$i.example',
            ]);

          await expectLater(
            client.sendSyncHello(huge, autoTrim: false),
            throwsA(
              isA<V3ProtocolException>().having(
                (e) => e.code,
                'code',
                ErrorCode.ERROR_CODE_FRAME_TOO_LARGE,
              ),
            ),
          );

          // Multi-byte UTF-8 traceId still fits within 4,096 B when trimmed.
          final traceId = '\u{1F50D}' * 40;
          final res = await client.sendSyncHello(
            huge,
            autoTrim: true,
            traceId: traceId,
          );
          expect(res.ack.status, SyncHelloStatus.SYNC_HELLO_STATUS_OK);

          // Give microtask queue a tick to surface any unhandled errors.
          await Future<void>.delayed(Duration.zero);

          await client.close();
          await server.close();
        },
        (error, _) {
          zoneErrors.add(error);
        },
      );
      expect(zoneErrors, isEmpty);
    });

    test('callRpc resets stream immediately without leaking timers when peer '
        'closes or cancels during openRpc', () async {
      final (clientConn, serverConn) = MemoryV3Connection.pair();
      final openEntered = Completer<void>();
      final releaseOpen = Completer<void>();
      final wrapped = _DelayedOpenV3Connection(
        clientConn,
        onOpenFramed: () async {
          if (!openEntered.isCompleted) openEntered.complete();
          await releaseOpen.future;
        },
      );
      final client = V3Peer(connection: wrapped);
      final token = V3CancelToken();

      final rpcFuture = client.callRpc(
        'slow.open',
        Uint8List(0),
        cancelToken: token,
        timeout: const Duration(seconds: 30),
      );
      await openEntered.future.timeout(const Duration(seconds: 2));
      token.cancel('cancelled mid-open');
      releaseOpen.complete();

      await expectLater(
        rpcFuture,
        throwsA(
          isA<V3ProtocolException>().having(
            (e) => e.code,
            'code',
            ErrorCode.ERROR_CODE_CANCELLED,
          ),
        ),
      );
      expect(wrapped.lastOpenedFramed?.wasReset, isTrue);

      // Also test close() mid-open.
      final openEntered2 = Completer<void>();
      final releaseOpen2 = Completer<void>();
      final (clientConn2, serverConn2) = MemoryV3Connection.pair();
      final wrapped2 = _DelayedOpenV3Connection(
        clientConn2,
        onOpenFramed: () async {
          if (!openEntered2.isCompleted) openEntered2.complete();
          await releaseOpen2.future;
        },
      );
      final client2 = V3Peer(connection: wrapped2);
      final rpcFuture2 = client2.callRpc(
        'slow.open',
        Uint8List(0),
        timeout: const Duration(seconds: 30),
      );
      await openEntered2.future.timeout(const Duration(seconds: 2));
      final closeFuture = client2.close();
      releaseOpen2.complete();

      await expectLater(rpcFuture2, throwsA(isA<V3ClosedException>()));
      await closeFuture;
      expect(wrapped2.lastOpenedFramed?.wasReset, isTrue);
      serverConn.close();
      serverConn2.close();
    });

    test('rejects requestId == 0 and duplicate active requestId without '
        'corrupting first in-flight RPC', () async {
      final (clientConn, serverConn) = MemoryV3Connection.pair();
      final firstStarted = Completer<void>();
      final firstCancelled = Completer<String>();
      final server = V3Peer(
        connection: serverConn,
        onRpc: (req) async {
          if (!firstStarted.isCompleted) firstStarted.complete();
          final reason = await req.cancelToken.whenCancelled;
          if (!firstCancelled.isCompleted) firstCancelled.complete(reason);
          return Uint8List(0);
        },
      );

      // Send requestId = 0 directly on a raw RPC stream.
      final zeroStream = await clientConn.openFramed(
        StreamKind.STREAM_KIND_RPC,
        QuicPriority.QUIC_PRIORITY_NORMAL,
      );
      final zeroReplyFuture = zeroStream.frames.first;
      await zeroStream.sendFrame(
        frameFlagEndOfStream,
        0,
        FrameEnvelope(requestId: Int64(0), method: 'bad.zero').writeToBuffer(),
      );
      final zeroReplyEnv = FrameEnvelope.fromBuffer(
        (await zeroReplyFuture).body,
      );
      expect(zeroReplyEnv.hasError(), isTrue);
      expect(zeroReplyEnv.error.code, ErrorCode.ERROR_CODE_INVALID_ARGUMENT);

      // Start legitimate requestId = 42.
      final firstStream = await clientConn.openFramed(
        StreamKind.STREAM_KIND_RPC,
        QuicPriority.QUIC_PRIORITY_NORMAL,
      );
      await firstStream.sendFrame(
        frameFlagEndOfStream,
        0,
        FrameEnvelope(requestId: Int64(42), method: 'long.op').writeToBuffer(),
      );
      await firstStarted.future.timeout(const Duration(seconds: 2));

      // Send duplicate active requestId = 42 on a second stream.
      final dupStream = await clientConn.openFramed(
        StreamKind.STREAM_KIND_RPC,
        QuicPriority.QUIC_PRIORITY_NORMAL,
      );
      final dupReplyFuture = dupStream.frames.first;
      await dupStream.sendFrame(
        frameFlagEndOfStream,
        0,
        FrameEnvelope(requestId: Int64(42), method: 'dup.op').writeToBuffer(),
      );
      final dupReplyEnv = FrameEnvelope.fromBuffer((await dupReplyFuture).body);
      expect(dupReplyEnv.hasError(), isTrue);
      expect(dupReplyEnv.error.code, ErrorCode.ERROR_CODE_INVALID_ARGUMENT);
      expect(dupReplyEnv.error.message, contains('42'));

      // First requestId = 42 must still be registered and cancellable.
      final client = V3Peer(connection: clientConn);
      await client.sendCancel(targetRequestId: 42, reason: 'cancel-first');
      expect(
        await firstCancelled.future.timeout(const Duration(seconds: 2)),
        anyOf('cancel-first', 'stream reset'),
      );

      await client.close();
      await server.close();
    });

    test(
      'catches onSyncHello exception, supports simultaneous dual control '
      'streams, reports push protocol errors, and cleans up on close()',
      () async {
        // 1. onSyncHello exception returns ProtocolError without hanging.
        final (c1, s1) = MemoryV3Connection.pair();
        final server1 = V3Peer(
          connection: s1,
          onSyncHello: (_, _) => throw StateError('boom'),
        );
        final client1 = V3Peer(connection: c1);
        await expectLater(
          client1.sendSyncHello(_baseSyncHello()),
          throwsA(
            isA<V3ProtocolException>()
                .having((e) => e.code, 'code', ErrorCode.ERROR_CODE_INTERNAL)
                .having((e) => e.message, 'message', contains('boom')),
          ),
        );
        await client1.close();
        await server1.close();

        // 2. Simultaneous full-duplex CONTROL stream open does not drop pings.
        final (c2, s2) = MemoryV3Connection.pair();
        final client2 = V3Peer(connection: c2);
        final server2 = V3Peer(connection: s2);
        final rtts = await Future.wait([
          client2.ping(timeout: const Duration(seconds: 2)),
          server2.ping(timeout: const Duration(seconds: 2)),
        ]);
        expect(rtts, hasLength(2));
        await client2.close();
        await server2.close();

        // 3. Push stream protocol error invokes onProtocolError.
        final (c3, s3) = MemoryV3Connection.pair();
        final pushErrors = <V3ProtocolException>[];
        final pushErrorSeen = Completer<void>();
        final client3 = V3Peer(
          connection: c3,
          onProtocolError: (error) {
            pushErrors.add(error);
            if (!pushErrorSeen.isCompleted) pushErrorSeen.complete();
          },
        );
        final serverRawPush = await s3.openFramed(
          StreamKind.STREAM_KIND_PUSH,
          QuicPriority.QUIC_PRIORITY_HIGH,
        );
        await serverRawPush.sendFrame(0x80, 0, _bytes(8));
        await pushErrorSeen.future.timeout(const Duration(seconds: 2));
        expect(pushErrors.first.code, ErrorCode.ERROR_CODE_INVALID_ARGUMENT);
        await client3.close();
        s3.close();

        // 4. close() completes all pending RPC, Ping, and SyncHello futures.
        final (c4, s4) = MemoryV3Connection.pair();
        final client4 = V3Peer(connection: c4);
        // Server intentionally has no handlers and does not reply.
        final server4Incoming = <StreamSubscription<V3Frame>>[];
        final s4Sub = s4.incomingStreams.listen((incoming) {
          if (incoming is V3IncomingFramedStream) {
            server4Incoming.add(
              incoming.stream.frames.listen((_) {}, onError: (_) {}),
            );
          }
        });

        final pendingRpc = expectLater(
          client4.callRpc('hang.op', Uint8List(0)),
          throwsA(isA<V3ClosedException>()),
        );
        final pendingPing = expectLater(
          client4.ping(timeout: const Duration(seconds: 30)),
          throwsA(isA<V3ClosedException>()),
        );
        final pendingHello = expectLater(
          client4.sendSyncHello(
            _baseSyncHello(),
            timeout: const Duration(seconds: 30),
          ),
          throwsA(isA<V3ClosedException>()),
        );

        await Future<void>.delayed(Duration.zero);
        await client4.close();

        await Future.wait([pendingRpc, pendingPing, pendingHello]);

        for (final sub in server4Incoming) {
          await sub.cancel();
        }
        await s4Sub.cancel();
        s4.close();
      },
    );

    test('concurrent close() during delayed sendFrame causes zero unhandled zone '
        'errors across ping, sendSyncHello, and callRpc', () async {
      final zoneErrors = <Object>[];
      await runZonedGuarded(
        () async {
          final (clientConn, serverConn) = MemoryV3Connection.pair(
            latency: const Duration(milliseconds: 40),
          );
          final client = V3Peer(connection: clientConn);
          final server = V3Peer(connection: serverConn);

          final pendingPing = expectLater(
            client.ping(timeout: const Duration(seconds: 5)),
            throwsA(isA<V3ClosedException>()),
          );
          final pendingHello = expectLater(
            client.sendSyncHello(
              _baseSyncHello(),
              timeout: const Duration(seconds: 5),
            ),
            throwsA(isA<V3ClosedException>()),
          );
          final pendingRpc = expectLater(
            client.callRpc(
              'delayed.op',
              _utf8('payload'),
              timeout: const Duration(seconds: 5),
            ),
            throwsA(isA<V3ClosedException>()),
          );

          // Close while all three sendFrame() awaits are suspended on latency.
          await Future<void>.delayed(const Duration(milliseconds: 5));
          await client.close();

          // Wait past transport latency to ensure delayed completions settle.
          await Future<void>.delayed(const Duration(milliseconds: 60));

          await Future.wait([pendingPing, pendingHello, pendingRpc]);

          await server.close();
        },
        (error, _) {
          zoneErrors.add(error);
        },
      );
      expect(zoneErrors, isEmpty);
    });
  });

  group('V3ScreenMediaHeader & V3BufferedRawStream', () {
    test('encodes and decodes 17-byte control/media headers and rejects invalid input', () {
      final pairId = Uint8List.fromList(List<int>.generate(16, (i) => i + 1));
      final ctrlBytes = V3ScreenMediaHeader.encode(
        role: V3ScreenMediaHeader.roleControl,
        pairId: pairId,
      );
      expect(ctrlBytes.length, 17);
      expect(ctrlBytes[0], 0x01);

      final decodedCtrl = V3ScreenMediaHeader.decode(ctrlBytes);
      expect(decodedCtrl.role, V3ScreenMediaHeader.roleControl);
      expect(decodedCtrl.pairId, equals(pairId));
      expect(decodedCtrl.pairIdHex, equals('0102030405060708090a0b0c0d0e0f10'));

      final mediaBytes = V3ScreenMediaHeader.encode(
        role: V3ScreenMediaHeader.roleMedia,
        pairId: pairId,
      );
      final decodedMedia = V3ScreenMediaHeader.decode(mediaBytes);
      expect(decodedMedia.role, V3ScreenMediaHeader.roleMedia);
      expect(decodedMedia.pairIdHex, equals(decodedCtrl.pairIdHex));

      expect(
        () => V3ScreenMediaHeader.encode(role: 0x03, pairId: pairId),
        throwsArgumentError,
      );
      expect(
        () => V3ScreenMediaHeader.encode(
          role: V3ScreenMediaHeader.roleControl,
          pairId: Uint8List(15),
        ),
        throwsArgumentError,
      );
      expect(
        () => V3ScreenMediaHeader.decode(Uint8List(16)),
        throwsFormatException,
      );
      expect(
        () => V3ScreenMediaHeader.decode(Uint8List.fromList([0x00, ...pairId])),
        throwsFormatException,
      );
    });

    test('V3BufferedRawStream handles split and coalesced 17B headers without dropping trailing chunks', () async {
      final (clientRaw, serverRaw) = MemoryV3RawStream.pair();
      final buffered = V3BufferedRawStream(serverRaw);
      final pairId = Uint8List.fromList(List<int>.filled(16, 0xAB));
      final header = V3ScreenMediaHeader.encode(
        role: V3ScreenMediaHeader.roleControl,
        pairId: pairId,
      );
      final handshake = Uint8List.fromList(utf8.encode('{"mode":"preview"}'));
      final packet = Uint8List.fromList([0x12, 1, 0, 0, 0, 2, 0, 0, 0]);

      // Write split header (first 5 bytes, then remaining 12 bytes coalesced with handshake JSON).
      await clientRaw.write(Uint8List.sublistView(header, 0, 5));
      await clientRaw.write(
        Uint8List.fromList([...header.sublist(5), ...handshake]),
      );
      await clientRaw.write(packet);

      final readHeader = await buffered.readExact(
        V3ScreenMediaHeader.headerLength,
        timeout: const Duration(seconds: 2),
      );
      expect(readHeader, equals(header));

      final readHandshake = await buffered.readNextChunk(
        timeout: const Duration(seconds: 2),
      );
      expect(readHandshake, equals(handshake));

      final nextPacket = await buffered.incoming.first.timeout(
        const Duration(seconds: 2),
      );
      expect(nextPacket, equals(packet));

      buffered.reset();
      clientRaw.reset();
    });
  });
}

class _DelayedOpenV3Connection implements V3Connection {
  _DelayedOpenV3Connection(this._inner, {required this.onOpenFramed});

  final MemoryV3Connection _inner;
  final Future<void> Function() onOpenFramed;
  MemoryV3FramedStream? lastOpenedFramed;

  @override
  String get remote => _inner.remote;

  @override
  String get negotiatedAlpn => _inner.negotiatedAlpn;

  @override
  bool get isEarlyData => _inner.isEarlyData;

  @override
  bool get handshakeConfirmed => _inner.handshakeConfirmed;

  @override
  Future<String> get closed => _inner.closed;

  @override
  bool get isClosed => _inner.isClosed;

  @override
  Future<V3FramedStream> openFramed(
    StreamKind kind,
    QuicPriority priority,
  ) async {
    final stream = await _inner.openFramed(kind, priority);
    lastOpenedFramed = stream as MemoryV3FramedStream;
    await onOpenFramed();
    return stream;
  }

  @override
  Future<V3RawStream> openRaw(StreamKind kind, QuicPriority priority) =>
      _inner.openRaw(kind, priority);

  @override
  Stream<V3IncomingStream> get incomingStreams => _inner.incomingStreams;

  @override
  void close([int code = 0]) => _inner.close(code);
}
