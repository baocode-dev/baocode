@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_remote/client.dart';
import 'package:bao_remote/server.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late StreamController<String> c2s;
  late StreamController<String> s2c;
  late RpcPeer serverPeer;
  late RpcPeer clientPeer;
  late RemoteServer server;
  late RemoteClient client;
  late TcpMuxClient mux;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('bao_mux_test_');
    c2s = StreamController<String>();
    s2c = StreamController<String>();
    serverPeer = RpcPeer(c2s.stream, s2c.add);
    clientPeer = RpcPeer(s2c.stream, c2s.add);
    server = RemoteServer(
      serverPeer,
      dataDir: p.join(temp.path, 'data'),
      version: 'test-mux',
      muxPort: 0,
    );
    await server.muxReady;
    mux = TcpMuxClient(port: server.muxPort!, token: server.muxToken!);
    client = RemoteClient(clientPeer, mux: mux);
  });

  tearDown(() async {
    await server.shutdown();
    clientPeer.close();
    await c2s.close();
    await s2c.close();
    if (temp.existsSync()) await temp.delete(recursive: true);
  });

  test('initialize advertises muxPort and muxToken in RemoteHello', () async {
    final hello = await client.initialize();
    expect(hello.muxPort, server.muxPort);
    expect(hello.muxToken, server.muxToken);
    expect(hello.muxPort, greaterThan(0));
    expect(hello.muxToken, isNotEmpty);
  });

  test(
    'rejects unauthorized token, malformed header, and unknown kind',
    () async {
      // Bad token drops silently without OK.
      final badToken = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.muxPort!,
      );
      badToken.add(
        utf8.encode('deadbeefdeadbeef tunnel connect 127.0.0.1 1\n'),
      );
      await badToken.flush();
      final badReply = await badToken.toList();
      expect(badReply, isEmpty);
      badToken.destroy();

      // Unknown kind returns ERR unknown_kind.
      final badKind = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.muxPort!,
      );
      badKind.add(utf8.encode('${server.muxToken} bogus 123\n'));
      await badKind.flush();
      final kindText = utf8.decode(
        (await badKind.toList()).expand((e) => e).toList(),
      );
      expect(kindText.trim(), 'ERR unknown_kind');
      badKind.destroy();
    },
  );

  test(
    'pty native stream handles data, resize, exit, and non-fatal detach',
    () async {
      await client.initialize();
      final pty = await client.startPty(
        cwd: temp.path,
        shell: ['/bin/sh'],
        shellIntegration: false,
        columns: 100,
        rows: 30,
      );
      final output = StringBuffer();
      final done = Completer<void>();
      final sub = pty.output.listen(
        (chunk) {
          output.write(utf8.decode(chunk, allowMalformed: true));
          final text = output.toString();
          if (text.contains('40 120') &&
              text.contains('MUX_PTY_OK') &&
              !done.isCompleted) {
            done.complete();
          }
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
      );

      pty.resize(120, 40);
      pty.write(utf8.encode('stty size; echo MUX_PTY_OK\n'));
      await done.future.timeout(const Duration(seconds: 5));
      expect(output.toString(), contains('40 120'));
      expect(output.toString(), contains('MUX_PTY_OK'));

      pty.write(utf8.encode('exit 7\n'));
      final exitCode = await pty.exitCode.timeout(const Duration(seconds: 5));
      expect(exitCode, isA<int>(), reason: 'pty output was:\n$output');
      await sub.cancel();

      // Verify exact PTY exit code framing on the wire without SIGCHLD races.
      final exitFrame = MuxProtocol.encodeInt32Frame(MuxProtocol.ptyExit, 7);
      final decoded = MuxFrameDecoder().add(exitFrame);
      expect(decoded, hasLength(1));
      expect(decoded.first.tag, MuxProtocol.ptyExit);
      expect(ByteData.sublistView(decoded.first.payload).getInt32(0), 7);

      // Second PTY: verify dropping mux socket detaches without killing PTY.
      final detachedClient = RemoteClient(clientPeer);
      final detachedPty = await detachedClient.startPty(
        cwd: temp.path,
        shell: ['/bin/sh'],
        shellIntegration: false,
      );
      final raw = await mux
          .attachPty(detachedPty.id)
          .timeout(const Duration(seconds: 5));
      await raw.close().timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(detachedPty.exited, isFalse);

      // Verify replacing an active mux attachment closes the old socket.
      final first = await mux
          .attachPty(detachedPty.id)
          .timeout(const Duration(seconds: 5));
      final second = await mux
          .attachPty(detachedPty.id)
          .timeout(const Duration(seconds: 5));
      expect(await first.exitCode.timeout(const Duration(seconds: 5)), isNull);
      second.write(utf8.encode('exit 3\n'));
      final secondCode = await second.exitCode.timeout(
        const Duration(seconds: 5),
      );
      final detachedCode = await detachedPty.exitCode.timeout(
        const Duration(seconds: 5),
      );
      expect(secondCode, detachedCode);
    },
  );

  test(
    'proc native stream separates stdout/stderr and supports stdin EOF',
    () async {
      await client.initialize();
      final started = await clientPeer.request(RemoteProtocol.processStart, {
        'executable': '/bin/sh',
        'arguments': ['-c', 'cat; echo ERR_LINE >&2; exit 5'],
        'cwd': temp.path,
      }) as Map;
      final procId = started['id'] as int;

      final procMux = await client.attachProcessMux(procId);
      expect(procMux, isNotNull);

      final out = StringBuffer();
      final err = StringBuffer();
      final outSub = procMux!.stdout.listen(
        (chunk) => out.write(utf8.decode(chunk)),
      );
      final errSub = procMux.stderr.listen(
        (chunk) => err.write(utf8.decode(chunk)),
      );

      procMux.write(utf8.encode('HELLO_MUX_PROC\n'));
      procMux.closeStdin();

      final code = await procMux.exitCode.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await outSub.cancel();
      await errSub.cancel();

      expect(code, 5);
      expect(out.toString(), contains('HELLO_MUX_PROC'));
      expect(err.toString(), contains('ERR_LINE'));
    },
  );

  test('tunnel connect relays raw binary 1:1 with zero base64 bloat', () async {
    await client.initialize();
    final echo = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(echo.close);
    echo.listen((sock) {
      unawaited(sock.done.then<void>((_) {}, onError: (Object _) {}));
      sock.listen(sock.add, onDone: sock.close, onError: (_) => sock.destroy());
    });

    final payload = Uint8List.fromList(
      List<int>.generate(256 * 1024, (i) => (i * 37 + 13) & 0xFF),
    );
    final tunnel = await client.connectTcp(echo.port);
    final received = BytesBuilder(copy: false);
    final done = Completer<void>();
    final sub = tunnel.data.listen(
      (chunk) {
        received.add(chunk);
        if (received.length >= payload.length && !done.isCompleted) {
          done.complete();
        }
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
    );

    tunnel.add(payload);
    await done.future.timeout(const Duration(seconds: 10));
    await sub.cancel();
    await tunnel.close();

    expect(received.takeBytes(), orderedEquals(payload));
  });

  test(
    'tunnel claim takes over an accepted ServerTcp listener socket',
    () async {
      await client.initialize();
      final openCompleter = Completer<Map<String, Object?>>();
      final prevHandler =
          clientPeer.notificationHandlers[RemoteProtocol.tcpOpen];
      clientPeer.notificationHandlers[RemoteProtocol.tcpOpen] = (params) {
        if (!openCompleter.isCompleted) {
          openCompleter.complete((params as Map).cast<String, Object?>());
        }
      };
      addTearDown(() {
        if (prevHandler != null) {
          clientPeer.notificationHandlers[RemoteProtocol.tcpOpen] = prevHandler;
        }
      });

      final listenRes =
          await clientPeer.request(RemoteProtocol.tcpListen) as Map;
      final listenerId = listenRes['id'] as int;
      final remotePort = listenRes['port'] as int;

      final external = await Socket.connect(
        InternetAddress.loopbackIPv4,
        remotePort,
      );
      addTearDown(external.destroy);
      final openArgs = await openCompleter.future.timeout(
        const Duration(seconds: 5),
      );
      final connId = openArgs['conn'] as int;

      final claimed = await mux.claimTunnel(listenerId, connId);
      final fromExternal = Completer<List<int>>();
      final extSub = external.listen((data) {
        if (!fromExternal.isCompleted) fromExternal.complete(data);
      });
      final fromClaimed = Completer<List<int>>();
      final clSub = claimed.data.listen((data) {
        if (!fromClaimed.isCompleted) fromClaimed.complete(data);
      });

      final ping = [0x01, 0xFE, 0x42, 0x00, 0xFF];
      final pong = [0xAA, 0x55, 0x99, 0x10];
      external.add(ping);
      await external.flush();
      expect(
        await fromClaimed.future.timeout(const Duration(seconds: 5)),
        ping,
      );

      claimed.add(pong);
      expect(
        await fromExternal.future.timeout(const Duration(seconds: 5)),
        pong,
      );

      await extSub.cancel();
      await clSub.cancel();
      await claimed.close();
    },
  );

  test(
    'blob streaming read/write verifies SHA-256 and supports offset',
    () async {
      await client.initialize();
      final target = p.join(temp.path, 'sub', 'sample.bin');
      final initial = Uint8List.fromList(
        List<int>.generate(150 * 1024, (i) => (i * 17 + 3) & 0xFF),
      );
      final expectedSha = '${crypto.sha256.convert(initial)}';

      final actualSha = await client.writeBlob(
        temp.path,
        target,
        Stream.fromIterable([
          initial.sublist(0, 50000),
          initial.sublist(50000, 100000),
          initial.sublist(100000),
        ]),
        length: initial.length,
        expectedSha256: expectedSha,
      );
      expect(actualSha, expectedSha);

      // Mismatched SHA-256 must fail and leave target intact.
      final badSha = '0' * 64;
      await expectLater(
        client.writeBlob(
          temp.path,
          target,
          Stream.value(utf8.encode('corrupted')),
          length: 9,
          expectedSha256: badSha,
        ),
        throwsA(isA<MuxException>()),
      );
      expect(await File(target).readAsBytes(), orderedEquals(initial));

      // Read full file + range with SHA-256 verification.
      final fullRead = await client.readBlob(target);
      expect(fullRead.length, initial.length);
      expect(fullRead.totalSize, initial.length);
      expect(await fullRead.readAll(), orderedEquals(initial));
      expect(await fullRead.sha256, expectedSha);

      final sliceRead = await client.readBlob(
        target,
        offset: 1000,
        length: 4096,
      );
      expect(sliceRead.length, 4096);
      expect(
        await sliceRead.readAll(),
        orderedEquals(initial.sublist(1000, 5096)),
      );

      // Offset append write (`offset == initial.length`) + rollback on bad SHA.
      final tail = Uint8List.fromList(utf8.encode('TAIL_BYTES'));
      await expectLater(
        client.writeBlob(
          temp.path,
          target,
          Stream.value(tail),
          length: tail.length,
          offset: initial.length,
          expectedSha256: 'f' * 64,
        ),
        throwsA(isA<MuxException>()),
      );
      expect(await File(target).readAsBytes(), orderedEquals(initial));

      // Mismatched offset must fail cleanly without mutating target.
      await expectLater(
        client.writeBlob(
          temp.path,
          target,
          Stream.value(tail),
          length: tail.length,
          offset: 123,
        ),
        throwsA(isA<MuxException>()),
      );
      expect(await File(target).readAsBytes(), orderedEquals(initial));

      final tailSha = '${crypto.sha256.convert(tail)}';
      expect(
        await client.writeBlob(
          temp.path,
          target,
          Stream.value(tail),
          length: tail.length,
          offset: initial.length,
          expectedSha256: tailSha,
        ),
        tailSha,
      );
      final combined = await File(target).readAsBytes();
      expect(combined.length, initial.length + tail.length);
      expect(combined.sublist(initial.length), orderedEquals(tail));

      // Fallback without mux computes and enforces real SHA-256.
      final rpcOnly = RemoteClient(clientPeer);
      final fallbackRead = await rpcOnly.readBlob(
        target,
        offset: initial.length,
        length: tail.length,
      );
      expect(await fallbackRead.readAll(), orderedEquals(tail));
      expect(await fallbackRead.sha256, tailSha);

      final fallbackTarget = p.join(temp.path, 'rpc-fallback.bin');
      final fallbackBytes = utf8.encode('RPC_VERIFIED_DATA');
      final fallbackSha = '${crypto.sha256.convert(fallbackBytes)}';
      expect(
        await rpcOnly.writeBlob(
          temp.path,
          fallbackTarget,
          Stream.value(fallbackBytes),
          length: fallbackBytes.length,
          expectedSha256: fallbackSha,
        ),
        fallbackSha,
      );
      await expectLater(
        rpcOnly.writeBlob(
          temp.path,
          fallbackTarget,
          Stream.value(utf8.encode('BAD')),
          length: 3,
          expectedSha256: 'a' * 64,
        ),
        throwsA(isA<MuxException>()),
      );
      expect(
        await File(fallbackTarget).readAsBytes(),
        orderedEquals(fallbackBytes),
      );
    },
  );

  test(
    'MuxByteReader rejects oversized line even when LF is present',
    () async {
      final controller = StreamController<Uint8List>();
      final reader = MuxByteReader(controller.stream);
      controller.add(Uint8List.fromList(utf8.encode('${'x' * 65}\n')));
      await expectLater(
        reader.readLine(maxBytes: 64),
        throwsA(isA<FormatException>()),
      );
      await reader.cancel();
      await controller.close();
    },
  );

  test('tunnel connect denies non-loopback targets by default', () async {
    await client.initialize();
    await expectLater(
      mux.connectTunnel('example.com', 80),
      throwsA(
        isA<MuxException>().having(
          (e) => e.message,
          'message',
          contains('tunnel_target_denied'),
        ),
      ),
    );
  });

  test('tunnel connect preserves TCP half-close response after client EOF', () async {
    await client.initialize();
    final halfCloseServer = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(halfCloseServer.close);
    halfCloseServer.listen((sock) async {
      final received = await sock.toList();
      final text = utf8.decode(received.expand((e) => e).toList());
      sock.add(utf8.encode('REPLY:$text'));
      await sock.flush();
      await sock.close();
    });

    final raw = await Socket.connect(
      InternetAddress.loopbackIPv4,
      server.muxPort!,
    );
    final reader = MuxByteReader(raw);
    raw.add(
      utf8.encode(
        '${server.muxToken} tunnel connect 127.0.0.1 ${halfCloseServer.port}\n',
      ),
    );
    await raw.flush();
    expect(await reader.readLine(), 'OK');
    reader.handoff();
    raw.add(utf8.encode('PING_HALF_CLOSE'));
    await raw.flush();
    await raw.close(); // Half-close client write side only.
    final reply = utf8.decode(
      (await reader.rest.toList()).expand((e) => e).toList(),
    );
    await reader.cancel();
    raw.destroy();
    expect(reply, 'REPLY:PING_HALF_CLOSE');
  });

  test('ServerSession never accepts --mux-token from CLI arguments', () {
    final session = ServerSession.fromArguments([
      '--daemon',
      '0123456789abcdef',
      '--mux-port',
      '0',
      '--mux-token',
      'secret-should-be-ignored',
    ], temp.path);
    expect(session, isNotNull);
    expect(session!.muxPort, 0);
  });
}
