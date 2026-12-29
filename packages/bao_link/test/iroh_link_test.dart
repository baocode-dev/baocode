// The link over real iroh endpoints: on the loopback always; through real
// baocode-relay processes (dev mode) when BAOCODE_RELAY names its binary.
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:bao_link/bao_link_io.dart';
import 'package:flutter_test/flutter_test.dart';

/// [info]'s port on the loopback.
List<String> loopback(LinkNodeInfo info) => ['127.0.0.1:${info.port}'];

/// A file larger than one message may be (32 MiB), sent in pieces.
const hugeSize = 36 << 20;

/// Bytes that do not deflate, as a video's.
final noise = () {
  final random = Random(7);
  return Uint8List.fromList([
    for (var i = 0; i < 3 << 20; i++) random.nextInt(256),
  ]);
}();

Stream<Uint8List> hugePieces() async* {
  for (var sent = 0; sent < hugeSize; sent += noise.length) {
    final length = min(hugeSize - sent, noise.length);
    yield Uint8List.sublistView(noise, 0, length);
  }
}

/// A desktop's answers: a big file, and events while it goes.
LinkRequestHandler desktopAnswers(LinkPeer Function() peer) =>
    (method, params) async {
      switch (method) {
        case LinkMethods.hello:
          return {'device': 'mac'};
        case LinkMethods.read:
          // Events while the file is on its way.
          for (var i = 0; i < 50; i++) {
            peer().emit(LinkEvents.state, {'n': i});
          }
          return {'text': 'y' * (3 << 20)};
        case LinkMethods.download:
          return LinkPieces(hugeSize, hugePieces());
        case LinkMethods.uploadPieces:
          var got = 0;
          await for (final piece in LinkPeer.piecesOf(params)!.bytes) {
            got += piece.length;
          }
          return {'got': got};
      }
      throw const LinkRemoteException('unknown', 'no');
    };

/// A desktop taking connections as LinkHost does: a peer for each.
class Desktop {
  Desktop(this.node) {
    node.incoming.listen((connection) async {
      late LinkPeer peer;
      try {
        peer = await LinkPeer.accept(
          connection,
          onRequest: desktopAnswers(() => peer),
        );
        peers.add(peer);
      } on Object {
        // Closed before it said anything.
      }
    });
  }

  final LinkNode node;
  final List<LinkPeer> peers = [];
}

/// A pairing-like exchange, and a big file with events flowing beside it.
Future<void> exercise(
  LinkNode phoneNode,
  LinkAddress address,
  Desktop desktop,
) async {
  final connection = await phoneNode.connect(address);
  expect(connection.remote, address.id);
  final phone = await LinkPeer.connect(connection);
  expect(await phone.call(LinkMethods.hello), {'device': 'mac'});
  final theirs = desktop.peers.last;
  expect(theirs.remote, phoneNode.id);

  final events = <int>[];
  phone.events.listen((e) => events.add((e.data! as Map)['n'] as int));
  final read = await phone.call(LinkMethods.read, {'path': 'big'});
  expect(((read! as Map)['text'] as String).length, 3 << 20);
  await Future<void>.delayed(const Duration(milliseconds: 200));
  expect(events, [for (var i = 0; i < 50; i++) i]);

  // A file larger than a message, each way, the control stream answering
  // while it goes.
  final down = await phone.fetch(LinkMethods.download) as LinkPieces;
  expect(down.size, hugeSize);
  var got = 0;
  final hello = phone.call(LinkMethods.hello);
  await for (final piece in down.bytes) {
    expect(piece.length, lessThanOrEqualTo(LinkLimits.piece));
    got += piece.length;
  }
  expect(got, hugeSize);
  expect(await hello, {'device': 'mac'});
  expect(
    await phone.callWithPieces(
      LinkMethods.uploadPieces,
      const {},
      hugeSize,
      hugePieces(),
    ),
    {'got': hugeSize},
  );
  // Turned down by one that reads none of them (a desktop before pieces):
  // its answer at once, not a send held back by flow control till it
  // times out.
  final turnedDown = Stopwatch()..start();
  await expectLater(
    phone.callWithPieces('uploadLater', const {}, hugeSize, hugePieces()),
    throwsA(
      isA<LinkRemoteException>().having((e) => e.code, 'code', 'unknown'),
    ),
  );
  expect(turnedDown.elapsed, lessThan(const Duration(seconds: 5)));
  await phone.close();
  await theirs.done;
}

Future<int> freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

Future<(Process, String)> startRelay(String binary) async {
  final port = await freePort();
  final process = await Process.start(binary, ['--dev', '--dev-port', '$port']);
  process.stderr.drain<void>();
  process.stdout.drain<void>();
  final url = 'http://127.0.0.1:$port';
  for (var i = 0; i < 100; i++) {
    try {
      final socket = await Socket.connect('127.0.0.1', port);
      socket.destroy();
      return (process, url);
    } on SocketException {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
  process.kill();
  throw StateError('relay did not start');
}

class _StubIpv6Address implements InternetAddress {
  const _StubIpv6Address(this.address);

  @override
  final String address;

  @override
  String get host => address;

  @override
  InternetAddressType get type => InternetAddressType.IPv6;

  @override
  bool get isLinkLocal => true;

  @override
  bool get isLoopback => false;

  @override
  bool get isMulticast => false;

  @override
  Uint8List get rawAddress => Uint8List(16);

  @override
  Future<InternetAddress> reverse() async => this;
}

void main() {
  test('the node is the identity, on the network', () async {
    final identity = LinkIdentity.generate();
    final node = await IrohLinkNode.bind(identity: identity, relays: const []);
    expect(node.id, identity.id);
    await node.close();
  });

  group('resolveDialAddrs', () {
    test('skips DNS lookup completely for literal IP lists', () async {
      var calls = 0;
      final result = await resolveDialAddrs(
        const ['192.168.1.5:47100', '[2001:db8::7]:47100'],
        hasRelays: false,
        timeout: const Duration(seconds: 10),
        lookupHost:
            (host, {InternetAddressType type = InternetAddressType.any}) async {
              calls++;
              return const [];
            },
      );
      expect(calls, 0);
      expect(result, const ['192.168.1.5:47100', '[2001:db8::7]:47100']);
    });

    test('resolves dual-stack A and AAAA, strips IPv6 zone, and degrades on failure', () async {
      final result = await resolveDialAddrs(
        const [
          '192.168.1.5:47100',
          'home.example.com:51000',
          'broken.example.com:51000',
        ],
        hasRelays: true,
        timeout: const Duration(seconds: 12),
        lookupHost: (host, {InternetAddressType type = InternetAddressType.any}) async {
          expect(type, InternetAddressType.any);
          if (host == 'home.example.com') {
            return [
              InternetAddress('203.0.113.7'),
              // Use a stub rather than InternetAddress('fe80::1%en0') so
              // the test does not fail on Linux hosts lacking interface en0.
              const _StubIpv6Address('fe80::1%en0'),
              InternetAddress('2001:db8::7'),
              InternetAddress('203.0.113.7'),
            ];
          }
          throw const SocketException('NXDOMAIN');
        },
      );
      expect(result, const [
        '192.168.1.5:47100',
        '203.0.113.7:51000',
        '[fe80::1]:51000',
        '[2001:db8::7]:51000',
      ]);
    });

    test(
      'bounds DNS wait when other paths exist without blocking dial',
      () async {
        final watch = Stopwatch()..start();
        final result = await resolveDialAddrs(
          const ['192.168.1.5:47100', 'slow.example.com:47100'],
          hasRelays: false,
          timeout: const Duration(milliseconds: 600),
          lookupHost: (
            host, {
            InternetAddressType type = InternetAddressType.any,
          }) => Completer<List<InternetAddress>>().future,
        );
        watch.stop();
        expect(result, const ['192.168.1.5:47100']);
        expect(watch.elapsed, lessThan(const Duration(milliseconds: 500)));
      },
    );
  });

  test(
    'dials a domain name (localhost) over loopback with portmap disabled',
    () async {
      final desktopId = LinkIdentity.generate();
      final desktopNode = await IrohLinkNode.bind(
        identity: desktopId,
        relays: const [],
        accept: true,
        portmap: false,
      );
      final phoneNode = await IrohLinkNode.bind(
        identity: LinkIdentity.generate(),
        relays: const [],
        portmap: false,
      );
      addTearDown(() async {
        await phoneNode.close();
        await desktopNode.close();
      });

      final accepted = desktopNode.incoming.first;
      final info = await desktopNode.info();
      final connection = await phoneNode.connect(
        LinkAddress(desktopId.id, addrs: ['localhost:${info.port}']),
        timeout: const Duration(seconds: 10),
      );
      final theirs = await accepted;
      expect(connection.remote, desktopId.id);
      expect(theirs.remote, phoneNode.id);
      expect((await connection.path()).kind, LinkPathKind.lan);
      connection.close();
      await theirs.closed;
    },
  );

  test('on the loopback: a direct path, a big file beside events', () async {
    final desktopId = LinkIdentity.generate();
    final desktopNode = await IrohLinkNode.bind(
      identity: desktopId,
      relays: const [],
      accept: true,
    );
    final desktop = Desktop(desktopNode);
    final phoneNode = await IrohLinkNode.bind(
      identity: LinkIdentity.generate(),
      relays: const [],
    );
    final info = await desktopNode.info();
    final address = LinkAddress(desktopId.id, addrs: loopback(info));

    final connection = await phoneNode.connect(address);
    expect((await connection.path()).kind, LinkPathKind.lan);
    connection.close();

    await exercise(phoneNode, address, desktop);
    await phoneNode.close();
    await desktopNode.close();
  });

  test(
    'on the loopback: duplex screen channel with sendRaw beside control RPCs',
    () async {
      final desktopId = LinkIdentity.generate();
      final desktopNode = await IrohLinkNode.bind(
        identity: desktopId,
        relays: const [],
        accept: true,
      );
      final phoneNode = await IrohLinkNode.bind(
        identity: LinkIdentity.generate(),
        relays: const [],
      );
      addTearDown(() async {
        await phoneNode.close();
        await desktopNode.close();
      });

      final serverFrames = <Uint8List>[];
      final serverPeerReady = Completer<LinkPeer>();
      final serverChannelReady = Completer<LinkChannel>();
      desktopNode.incoming.listen((connection) async {
        final peer = await LinkPeer.accept(
          connection,
          onRequest: (method, params) => switch (method) {
            LinkMethods.hello => {'device': 'mac'},
            LinkMethods.screenStatus => {'enabled': true, 'canControl': true},
            _ => throw const LinkRemoteException(LinkErrors.unknown, 'no'),
          },
          onChannel: (method, params, channel) async {
            if (method != LinkMethods.screenStream) {
              throw const LinkRemoteException(LinkErrors.unknown, 'no channel');
            }
            if (!serverChannelReady.isCompleted) {
              serverChannelReady.complete(channel);
            }
            channel.incoming.listen(serverFrames.add, onError: (Object _) {});
            return {'ok': true, 'codec': 'h264', 'mode': params['mode']};
          },
        );
        if (!serverPeerReady.isCompleted) serverPeerReady.complete(peer);
      });

      final info = await desktopNode.info();
      final address = LinkAddress(desktopId.id, addrs: loopback(info));
      final connection = await phoneNode.connect(address);
      final phone = await LinkPeer.connect(connection);
      expect(await phone.call(LinkMethods.hello), {'device': 'mac'});
      final serverPeer = await serverPeerReady.future;

      // Unknown channel method returns LinkRemoteException('unknown').
      await expectLater(
        phone.openChannel('noSuchChannel'),
        throwsA(
          isA<LinkRemoteException>().having(
            (e) => e.code,
            'code',
            LinkErrors.unknown,
          ),
        ),
      );

      // Open duplex screen channel and stream raw video-like frames while
      // sending control RPCs concurrently.
      final clientChannel = await phone.openChannel(LinkMethods.screenStream, {
        'mode': 'preview',
      });
      expect(clientChannel.handshake, {
        'ok': true,
        'codec': 'h264',
        'mode': 'preview',
      });
      final serverChannel = await serverChannelReady.future;

      final clientFrames = <Uint8List>[];
      final allReceived = Completer<void>();
      final sub = clientChannel.incoming.listen((frame) {
        clientFrames.add(frame);
        if (clientFrames.length == 20 && !allReceived.isCompleted) {
          allReceived.complete();
        }
      }, onError: (Object _) {});

      final sendingFrames = () async {
        for (var i = 0; i < 20; i++) {
          final frame = Uint8List(32 * 1024);
          frame[0] = 0x01;
          frame[1] = i;
          await serverChannel.sendRaw(frame);
        }
      }();

      // Interleave uplink input events and control RPCs during video burst.
      for (var i = 0; i < 5; i++) {
        await clientChannel.sendRaw(Uint8List.fromList([0x10, 0x01, i]));
        expect(await phone.call(LinkMethods.screenStatus), {
          'enabled': true,
          'canControl': true,
        });
      }

      await sendingFrames;
      await allReceived.future.timeout(const Duration(seconds: 10));
      expect(clientFrames, hasLength(20));
      for (var i = 0; i < 20; i++) {
        expect(clientFrames[i][0], 0x01);
        expect(clientFrames[i][1], i);
        expect(clientFrames[i].length, 32 * 1024);
      }

      // Wait briefly for all 5 uplink events to land on server.
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (serverFrames.length < 5 && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(serverFrames, [
        for (var i = 0; i < 5; i++) Uint8List.fromList([0x10, 0x01, i]),
      ]);

      await clientChannel.close();
      await serverChannel.done.timeout(const Duration(seconds: 5));
      await sub.cancel();
      await phone.close();
      await serverPeer.done;
    },
  );

  test('connectNegotiated wraps IrohException from ALPN handshake mismatch as LinkClosedException', () async {
    final incompatibleId = LinkIdentity.generate();
    final incompatibleNode = await IrohLinkNode.bind(
      identity: incompatibleId,
      relays: const [],
      alpn: 'baocode/other/99',
      accept: true,
      portmap: false,
    );
    final clientNode = await IrohLinkNode.bindDual(
      identity: LinkIdentity.generate(),
      relays: const [],
      accept: false,
      portmap: false,
    );
    addTearDown(() async {
      await clientNode.close();
      await incompatibleNode.close();
    });

    final info = await incompatibleNode.info();
    final address = LinkAddress(incompatibleId.id, addrs: loopback(info));

    await expectLater(
      clientNode.connectNegotiated(
        address,
        timeout: const Duration(seconds: 5),
      ),
      throwsA(
        isA<LinkClosedException>().having(
          (e) => e.reason.toLowerCase(),
          'reason',
          anyOf(
            contains('120'),
            contains('protocol'),
            contains('handshake'),
            contains('alpn'),
          ),
        ),
      ),
    );
  });

  final relay = Platform.environment['BAOCODE_RELAY'];
  group(
    'through baocode-relay',
    skip: relay == null ? 'BAOCODE_RELAY not set' : null,
    () {
      test(
        'a relay alone carries it all, and again after a reconnect',
        () async {
          final (process, url) = await startRelay(relay!);
          addTearDown(process.kill);
          final desktopId = LinkIdentity.generate();
          final desktopNode = await IrohLinkNode.bind(
            identity: desktopId,
            relays: [url],
            accept: true,
            direct: false,
          );
          final desktop = Desktop(desktopNode);
          final phoneNode = await IrohLinkNode.bind(
            identity: LinkIdentity.generate(),
            relays: [url],
            direct: false,
          );
          final address = LinkAddress(desktopId.id, relays: [url]);
          final connection = await phoneNode.connect(address);
          expect((await connection.path()).kind, LinkPathKind.relay);
          connection.close();
          await exercise(phoneNode, address, desktop);
          // A new connection, as the phone makes coming back.
          await exercise(phoneNode, address, desktop);
          await phoneNode.close();
          await desktopNode.close();
        },
      );

      test(
        'when the relay the desktop keeps to goes, the other takes over',
        () async {
          final (first, a) = await startRelay(relay!);
          final (second, b) = await startRelay(relay);
          addTearDown(first.kill);
          addTearDown(second.kill);
          final desktopId = LinkIdentity.generate();
          final desktopNode = await IrohLinkNode.bind(
            identity: desktopId,
            relays: [a, b],
            accept: true,
            direct: false,
          );
          final desktop = Desktop(desktopNode);
          final phoneNode = await IrohLinkNode.bind(
            identity: LinkIdentity.generate(),
            relays: [a, b],
            direct: false,
          );
          final address = LinkAddress(desktopId.id, relays: [a, b]);
          await exercise(phoneNode, address, desktop);

          // Whichever it keeps to goes.
          final home = (await desktopNode.info()).relays.first;
          (home.startsWith(a) ? first : second).kill();
          // bao_iroh looks for another 3 s after; give it some more.
          final deadline = DateTime.now().add(const Duration(seconds: 25));
          while (true) {
            try {
              await exercise(phoneNode, address, desktop);
              break;
            } on Object {
              if (DateTime.now().isAfter(deadline)) rethrow;
              await Future<void>.delayed(const Duration(seconds: 1));
            }
          }
          await phoneNode.close();
          await desktopNode.close();
        },
        timeout: const Timeout(Duration(minutes: 2)),
      );
    },
  );
}
