import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:bao_iroh/bao_iroh.dart';
import 'package:flutter_test/flutter_test.dart';

const _v3Alpn = 'baocode/v3';

Uint8List _secret() {
  final random = Random.secure();
  return Uint8List.fromList(List.generate(32, (_) => random.nextInt(256)));
}

List<String> _loopback(IrohEndpointInfo info) => [
  for (final bound in info.bound)
    if (bound.startsWith('0.0.0.0:'))
      '127.0.0.1:${bound.substring('0.0.0.0:'.length)}'
    else if (bound.startsWith('[::]:'))
      '[::1]:${bound.substring('[::]:'.length)}',
];

/// Lightweight rootless userspace UDP proxy for Dart-side weak-network tests.
class _DartImpairedUdpProxy {
  _DartImpairedUdpProxy._(this._front, this._back, this._targetPort);

  final RawDatagramSocket _front;
  final RawDatagramSocket _back;
  final int _targetPort;
  int? _clientPort;
  int droppedPackets = 0;
  int forwardedPackets = 0;
  bool blackhole = false;
  final _rng = Random(42);
  final _timers = <Timer>[];

  int get port => _front.port;

  static Future<_DartImpairedUdpProxy> start(
    int targetPort, {
    Duration rtt = Duration.zero,
    double lossRate = 0.0,
  }) async {
    final host = InternetAddress.loopbackIPv4;
    final front = await RawDatagramSocket.bind(host, 0);
    final back = await RawDatagramSocket.bind(host, 0);
    final proxy = _DartImpairedUdpProxy._(front, back, targetPort);
    final halfRtt = rtt ~/ 2;

    void sendDelayed(RawDatagramSocket sock, Uint8List data, int port) {
      if (proxy.blackhole ||
          (lossRate > 0 && proxy._rng.nextDouble() < lossRate)) {
        proxy.droppedPackets++;
        return;
      }
      if (halfRtt == Duration.zero) {
        sock.send(data, host, port);
        proxy.forwardedPackets++;
      } else {
        final t = Timer(halfRtt, () {
          sock.send(data, host, port);
          proxy.forwardedPackets++;
        });
        proxy._timers.add(t);
      }
    }

    front.listen((_) {
      for (Datagram? pkt; (pkt = front.receive()) != null;) {
        proxy._clientPort = pkt!.port;
        sendDelayed(back, Uint8List.fromList(pkt.data), proxy._targetPort);
      }
    });
    back.listen((_) {
      for (Datagram? pkt; (pkt = back.receive()) != null;) {
        final dst = proxy._clientPort;
        if (dst != null) {
          sendDelayed(front, Uint8List.fromList(pkt!.data), dst);
        }
      }
    });
    return proxy;
  }

  void close() {
    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
    _front.close();
    _back.close();
  }
}

void main() {
  test('v3 framed streams round-trip dict_v1, zstd, raw, and micro ping/pong', () async {
    final server = await IrohEndpoint.bind(
      secret: _secret(),
      alpn: _v3Alpn,
      alpns: const [_v3Alpn, 'baocode/link/2'],
      accept: true,
      portmap: false,
    );
    final client = await IrohEndpoint.bind(
      secret: _secret(),
      alpn: _v3Alpn,
      portmap: false,
    );
    addTearDown(server.close);
    addTearDown(client.close);

    final addr = IrohAddr(server.id, addrs: _loopback(await server.info()));
    final accepted = server.incoming.first;
    final cConn = await client.connect(addr, alpn: _v3Alpn);
    final sConn = await accepted;
    expect(cConn.isV3, isTrue);
    expect(sConn.isV3, isTrue);

    final cStream = await cConn.openV3();
    expect(cStream.setPriority(IrohStreamPriority.control), isTrue);
    final sStreamFut = sConn.acceptV3();

    // 1. Small (< 256 B): stays RAW with IDEMPOTENT flag preserved.
    final small = utf8.encode('{"method":"catalog.sync","ok":true}');
    await cStream.send(small, flags: IrohFrameV3Flags.idempotent);
    final sStream = await sStreamFut;
    final gotSmall = await sStream.receive();
    expect(gotSmall, isNotNull);
    expect(gotSmall!.payload, small);
    expect(gotSmall.codec, IrohFrameV3Flags.codecRaw);
    expect(gotSmall.dictId, IrohFrameV3Flags.dictIdNone);
    expect(gotSmall.isIdempotent, isTrue);
    expect(gotSmall.isEarlyData, isFalse);

    // 2. Medium structured payload (256 B..16 KiB): uses ZSTD_DICT with dict_id=1.
    final medium = utf8.encode(
      '{"event":"item_delta","sessionId":"sess_000012","itemId":"msg_000099",'
      '"deltaSeq":42,"timestampMs":1766900001234,"status":"running",'
      '"toolCall":{"name":"read_file","path":"packages/core/lib/src/sync_client.dart",'
      '"lineStart":10,"lineEnd":48},'
      '"appendUtf8":"Updated handler in packages/core/lib/src/sync_client.dart '
      'to preserve strict FIFO ordering and validate the 6-byte frame header."}',
    );
    await cStream.send(medium);
    final gotMedium = await sStream.receive();
    expect(gotMedium!.payload, medium);
    expect(gotMedium.codec, IrohFrameV3Flags.codecZstdDict);
    expect(gotMedium.dictId, IrohFrameV3Flags.dictIdV1);

    // 3. Large text (> 16 KiB): uses stateless ZSTD with END_OF_STREAM.
    final large = utf8.encode(
      '{"items":[${List.generate(1200, (i) => '{"text":"hello world $i"}').join(',')}]}',
    );
    expect(large.length, greaterThan(16 * 1024));
    await cStream.send(large, flags: IrohFrameV3Flags.endOfStream);
    final gotLarge = await sStream.receive();
    expect(gotLarge!.payload, large);
    expect(gotLarge.codec, IrohFrameV3Flags.codecZstd);
    expect(gotLarge.dictId, IrohFrameV3Flags.dictIdNone);
    expect(gotLarge.isEndOfStream, isTrue);

    // 4. Micro PING / PONG (9-byte body, 15-byte wire frame).
    await cStream.sendMicroPing(123456789);
    final gotPing = await sStream.receive();
    expect(gotPing!.isMicroControl, isTrue);
    expect(gotPing.payload.length, 9);
    expect(gotPing.payload[0], IrohFrameV3Flags.microPingType);
    final ts = ByteData.sublistView(gotPing.payload).getUint64(1, Endian.big);
    expect(ts, 123456789);

    await sStream.sendMicroPong(ts);
    final gotPong = await cStream.receive();
    expect(gotPong!.isMicroControl, isTrue);
    expect(gotPong.payload[0], IrohFrameV3Flags.microPongType);
    expect(ByteData.sublistView(gotPong.payload).getUint64(1, Endian.big), ts);

    // 5. RAW_PAYLOAD skips compression.
    await cStream.send(medium, flags: IrohFrameV3Flags.rawPayload);
    final gotRaw = await sStream.receive();
    expect(gotRaw!.payload, medium);
    expect(gotRaw.codec, IrohFrameV3Flags.codecRaw);
    expect(gotRaw.isRawPayload, isTrue);

    final stats = await Iroh.frameStats();
    expect(stats.v3EncodeFrames, greaterThan(0));
    expect(stats.v3EncodeDictFrames, greaterThan(0));
    expect(stats.v3DictId, IrohFrameV3Flags.dictIdV1);
    expect(stats.v3DictSha256, hasLength(64));

    // Clean loopback must stay on Cubic.
    final connStats = await cConn.stats();
    expect(connStats.selected?.ccMode, 'cubic');

    await cStream.finish();
    expect(await sStream.receive(), isNull);
    cStream.release();
    sStream.release();
    cConn.close();
    await sConn.closed;
  });

  test('0-RTT second connection delivers TLS-authoritative isEarlyData', () async {
    final server = await IrohEndpoint.bind(
      secret: _secret(),
      alpn: _v3Alpn,
      accept: true,
      enable0Rtt: true,
      portmap: false,
    );
    addTearDown(server.close);

    final port = int.parse(
      _loopback(await server.info())
          .firstWhere((a) => a.startsWith('127.'))
          .split(':')
          .last,
    );
    // Pin client direct selection to the 80ms RTT proxy so iroh cannot
    // bypass it onto cached loopback/LAN between connection 1 and connection 2.
    final proxy = await _DartImpairedUdpProxy.start(
      port,
      rtt: const Duration(milliseconds: 200),
    );
    addTearDown(proxy.close);
    final client = await IrohEndpoint.bind(
      secret: _secret(),
      alpn: _v3Alpn,
      sessionCachePath: '/tmp/bao-test-tickets.bin',
      allowedDirectAddrs: ['127.0.0.1:${proxy.port}'],
      portmap: false,
    );
    addTearDown(client.close);

    final cInfo = await client.info();
    expect(cInfo.sessionCache?.mode, 'in_memory_per_endpoint');
    expect(cInfo.sessionCache?.crossProcessTickets, isFalse);

    final addr = IrohAddr(server.id, addrs: ['127.0.0.1:${proxy.port}']);
    final incomingIt = StreamIterator(server.incoming);

    // First connection: primes TLS session ticket in memory, falls back to 1-RTT.
    final c1 = await client.connect0Rtt(addr, alpn: _v3Alpn);
    expect(c1.zeroRttAttempted, isFalse);
    final s1StreamFut = () async {
      await incomingIt.moveNext();
      final s1 = incomingIt.current;
      final st = await s1.acceptV3();
      final f = await st.receive();
      await st.sendMicroPong(
        ByteData.sublistView(f!.payload).getUint64(1, Endian.big),
      );
      final sConf = await s1.handshakeConfirmed;
      return (s1, f.isEarlyData, sConf);
    }();
    final st1 = await c1.openV3();
    await st1.sendMicroPing(1);
    expect((await st1.receive())!.isMicroControl, isTrue);
    final (s1, firstEarly, sConf1) = await s1StreamFut;
    expect(firstEarly, isFalse);
    // Pure 1-RTT connection accepted under enable0Rtt=true must NOT report 0-RTT.
    expect(sConf1.zeroRttAccepted, isFalse);
    expect(sConf1.zeroRttStatus, 'completed1Rtt');
    // Allow NewSessionTicket delivery across the 80ms RTT before closing.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    st1.release();
    c1.close();
    await s1.closed;

    // Pre-start the server accept loop BEFORE dialing c2 (matching production
    // hosts) so accept_bi() runs while the TLS handshake is still in progress
    // and noq reports recv.is_0rtt() == true.
    final s2StreamFut = () async {
      await incomingIt.moveNext();
      final s2 = incomingIt.current;
      final st = await s2.acceptV3();
      final f = await st.receive();
      await st.sendMicroPong(
        ByteData.sublistView(f!.payload).getUint64(1, Endian.big),
      );
      final conf = await s2.handshakeConfirmed;
      return (s2, st.isEarlyData, f.isEarlyData, conf);
    }();
    final pingBody = ByteData(9)
      ..setUint8(0, IrohFrameV3Flags.microPingType)
      ..setUint64(1, 2, Endian.big);
    final (c2, st2Maybe) = await client.connect0RttV3(
      addr,
      alpn: _v3Alpn,
      initialV3Payload: pingBody.buffer.asUint8List(),
      initialV3Flags: IrohFrameV3Flags.microControl,
    );
    expect(c2.zeroRttAttempted, isTrue);
    final st2 = st2Maybe!;
    final conf2 = await c2.handshakeConfirmed;
    expect(conf2.confirmed, isTrue);
    expect(conf2.zeroRttAccepted, isTrue);
    expect((await st2.receive())!.isMicroControl, isTrue);
    final (s2, streamEarly, frameEarly, sConf2) = await s2StreamFut;
    expect(streamEarly, isTrue);
    expect(frameEarly, isTrue);
    expect(sConf2.confirmed, isTrue);
    expect(sConf2.zeroRttAccepted, isTrue);

    st2.release();
    c2.close();
    await s2.closed;
    await incomingIt.cancel();
  });

  test(
    'forceNetworkChange triggers and impaired UDP switches CC to bbr3',
    () async {
      final server = await IrohEndpoint.bind(
        secret: _secret(),
        alpn: _v3Alpn,
        accept: true,
        portmap: false,
      );
      addTearDown(server.close);

      final port = int.parse(
        _loopback(await server.info())
            .firstWhere((a) => a.startsWith('127.'))
            .split(':')
            .last,
      );
      final proxy = await _DartImpairedUdpProxy.start(
        port,
        rtt: const Duration(milliseconds: 120),
        lossRate: 0.01,
      );
      addTearDown(proxy.close);

      final client = await IrohEndpoint.bind(
        secret: _secret(),
        alpn: _v3Alpn,
        allowedDirectAddrs: ['127.0.0.1:${proxy.port}'],
        portmap: false,
      );
      addTearDown(client.close);

      final forced = await client.forceNetworkChange();
      expect(forced.triggered, isTrue);
      expect(forced.upstreamMajorForceAvailable, isFalse);
      expect(forced.pathSelector?.forceNetworkChanges, greaterThanOrEqualTo(1));

      final accepted = server.incoming.first;
      final cConn = await client.connect(
        IrohAddr(server.id, addrs: ['127.0.0.1:${proxy.port}']),
        alpn: _v3Alpn,
      );
      final sConn = await accepted;

      final cStream = await cConn.openV3();
      final sStreamFut = sConn.acceptV3();
      for (var i = 0; i < 6; i++) {
        await cStream.sendMicroPing(i);
      }
      final sStream = await sStreamFut;
      for (var i = 0; i < 6; i++) {
        final f = await sStream.receive();
        expect(f!.isMicroControl, isTrue);
      }
      final stats = await cConn.stats();
      expect(proxy.forwardedPackets, greaterThan(0));
      expect(stats.pathSelector?.forceNetworkChanges, greaterThanOrEqualTo(1));
      expect(stats.selected?.ccMode, 'bbr3');

      cStream.release();
      sStream.release();
      cConn.close();
      await sConn.closed;
    },
  );
}
