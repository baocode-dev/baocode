// A session's bridge on a host with no place for its socket where it is
// looked for first, or none at all: the server built from the sources, run
// as `ssh` would run it, its stdin and stdout the link.
@TestOn('mac-os || linux')
@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:bao_remote/server.dart' show RemoteServer, ServerSession;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late String server;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('bao session ');
    server = p.join(dir.path, 'baocode_server.dill');
    final built = await Process.run('dart', [
      'compile',
      'kernel',
      '-o',
      server,
      'bin/baocode_server.dart',
    ], workingDirectory: 'packages/bao_remote');
    expect(built.exitCode, 0, reason: '${built.stdout}${built.stderr}');
  });

  tearDownAll(() => dir.delete(recursive: true));

  /// A bridge to session [id], as `ssh` runs it, with [run] its folder of
  /// sockets and [temp] the system's temporary one: the link of [channel]
  /// (one of its own by default).
  Future<({Process process, ResumableChannel channel, List<String> said})>
  bridge(
    String id, {
    required String run,
    String? temp,
    bool resume = false,
    ResumableChannel? channel,
  }) async {
    final process = await Process.start(
      'dart',
      [
        server,
        '--session',
        id,
        '--run',
        run,
        '--data',
        p.join(dir.path, 'data'),
        if (resume) '--resume',
      ],
      environment: {'TMPDIR': ?temp},
    );
    final said = <String>[];
    process.stderr
        .transform(const SystemEncoding().decoder)
        .listen((text) => said.add(text));
    channel ??= ResumableChannel();
    unawaited(
      channel.attach(
        ChannelLink(
          input: process.stdout,
          write: process.stdin.add,
          close: process.kill,
        ),
      ),
    );
    return (process: process, channel: channel, said: said);
  }

  /// A path no folder can be made at: a file is there.
  String blocked(String name) =>
      (File(p.join(dir.path, name))..writeAsStringSync('')).path;

  test(
    'no socket in its folder: the session is in /tmp, resumed there',
    () async {
      final run = p.join(blocked('run-file'), 'run');
      final id = 'a1b2c3d4e5f60718';
      final first = await bridge(id, run: run);
      final client = RemoteClient(
        RpcPeer(first.channel.messages, first.channel.send),
      );
      await client.initialize().timeout(const Duration(seconds: 30));
      expect(
        first.said.join(),
        isNot(contains('serving this connection alone')),
      );
      // The link lost: the next bridge carries on the same session.
      final relinked = first.channel.linkChanges.firstWhere((up) => up);
      first.process.kill();
      await first.process.exitCode;
      final second = await bridge(
        id,
        run: run,
        resume: true,
        channel: first.channel,
      );
      expect(await relinked.timeout(const Duration(seconds: 10)), isTrue);
      await client.initialize().timeout(const Duration(seconds: 30));
      await client.shutdown();
      await second.process.exitCode.timeout(const Duration(seconds: 10));
    },
  );

  test('no place for a socket at all: this connection is served alone, '
      'not to be resumed', () async {
    final run = p.join(blocked('run-file-2'), 'run');
    final temp = blocked('tmp-file');
    final id = 'b1b2c3d4e5f60718';
    final first = await bridge(id, run: run, temp: temp);
    final client = RemoteClient(
      RpcPeer(first.channel.messages, first.channel.send),
    );
    final hello = await client.initialize().timeout(
      const Duration(seconds: 30),
    );
    expect(hello, isNotNull);
    expect(first.said.join(), contains('serving this connection alone'));
    first.process.kill();
    await first.process.exitCode;

    final second = await bridge(id, run: run, temp: temp, resume: true);
    expect(
      await second.channel.ended.timeout(const Duration(seconds: 10)),
      ChannelEnd.gone,
    );
  });

  test('as on Windows: the daemon listens on a port of the loopback, said '
      'in a file with a token, and only one that says it is let in; the '
      'link lost, the next carries on', () async {
    final run = p.join(dir.path, 'tcp-run');
    final session = ServerSession(
      id: 'c0ffee0123456789',
      runDirectory: run,
      heartbeat: const Duration(seconds: 1),
      tcp: true,
    );
    final ended = session.runDaemon(
      serve: (peer) => RemoteServer(
        peer,
        dataDir: p.join(dir.path, 'tcp-data'),
        version: 'test',
      ),
    );
    final file = File(session.portPath);
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!file.existsSync() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final [port, token] = file.readAsStringSync().split(' ');
    expect(token, matches(RegExp(r'^[0-9a-f]{32}$')));

    Future<Socket> dial(String said) async {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        int.parse(port),
      );
      socket.add(utf8.encode('$said\n'));
      return socket;
    }

    // Another's: closed, never served.
    final stranger = await dial('not-the-token');
    expect(await stranger.fold<int>(0, (n, data) => n + data.length), 0);

    final channel = ResumableChannel(heartbeat: const Duration(seconds: 1));
    Future<void> link() async {
      final socket = await dial(token);
      unawaited(
        channel.attach(
          ChannelLink(input: socket, write: socket.add, close: socket.destroy),
        ),
      );
    }

    await link();
    final client = RemoteClient(RpcPeer(channel.messages, channel.send));
    await client.initialize().timeout(const Duration(seconds: 30));
    final relinked = channel.linkChanges
        .firstWhere((up) => !up)
        .then((_) => channel.linkChanges.firstWhere((up) => up));
    channel.detach();
    await link();
    expect(await relinked.timeout(const Duration(seconds: 10)), isTrue);
    await client.initialize().timeout(const Duration(seconds: 30));
    await client.shutdown();
    expect(await ended.timeout(const Duration(seconds: 10)), isTrue);
    // Gone with it.
    expect(file.existsSync(), isFalse);
  });

  test('classifyLog summarizes daemon death causes without leaking text', () {
    expect(ServerSession.classifyLog(null), 'no_log');
    expect(
      ServerSession.classifyLog('connected\nthe session ended (overflow)\n'),
      'overflow',
    );
    expect(
      ServerSession.classifyLog(
        'overflow: top=process/output total=256.1MB msgs=100\n'
        'the session ended (overflow)\n',
      ),
      'overflow_process',
    );
    expect(
      ServerSession.classifyLog(
        'overflow: top=stream/data total=256.1MB msgs=100\n'
        'the session ended (overflow)\n',
      ),
      'overflow_stream',
    );
    expect(
      ServerSession.classifyLog(
        'overflow: top=tcp/data total=256.1MB msgs=100\n'
        'the session ended (overflow)\n',
      ),
      'overflow_tcp',
    );
    expect(
      ServerSession.classifyLog('the session ended (mismatch)\n'),
      'mismatch',
    );
    expect(
      ServerSession.classifyLog(
        'connection lost\nno connection for 10800s: ending the session\n',
      ),
      'grace_timeout',
    );
    expect(
      ServerSession.classifyLog('connected\nreceived SIGTERM: ending\n'),
      'sigterm',
    );
    expect(
      ServerSession.classifyLog('connected\nuncaught: StateError: boom\n'),
      'uncaught',
    );
    expect(
      ServerSession.classifyLog('connected\nconnection lost\n'),
      'killed_while_unlinked',
    );
    expect(ServerSession.classifyLog('connected\n'), 'killed_while_linked');
    expect(ServerSession.classifyLog('the session ended (closed)\n'), 'closed');
    expect(ServerSession.classifyLog('something else\n'), 'log_other');
  });

  test('--resume reports privacy-safe death cause on stderr when the daemon '
      'was terminated or SIGKILLed', () async {
    final run = p.join(dir.path, 'cause-run');
    final id = 'deadbeef01234567';
    final first = await bridge(id, run: run);
    final client = RemoteClient(
      RpcPeer(first.channel.messages, first.channel.send),
    );
    // Kill the daemon with SIGTERM; it records the signal and keeps its log.
    final hello1 = await client.initialize().timeout(
      const Duration(seconds: 30),
    );
    Process.killPid(hello1.pid, ProcessSignal.sigterm);
    await first.process.exitCode.timeout(const Duration(seconds: 10));

    final resumed = await bridge(id, run: run, resume: true);
    expect(
      await resumed.channel.ended.timeout(const Duration(seconds: 10)),
      ChannelEnd.gone,
    );
    await resumed.process.exitCode.timeout(const Duration(seconds: 10));
    expect(
      resumed.said.join(),
      contains('baocode-server: session gone (cause=sigterm)'),
    );

    // A second daemon killed with SIGKILL while unlinked still has its flushed
    // lifecycle log on disk, so --resume identifies killed_while_unlinked.
    final id2 = 'deadbeef89abcdef';
    final second = await bridge(id2, run: run);
    final client2 = RemoteClient(
      RpcPeer(second.channel.messages, second.channel.send),
    );
    final hello2 = await client2.initialize().timeout(
      const Duration(seconds: 30),
    );
    second.process.kill();
    await second.process.exitCode.timeout(const Duration(seconds: 10));
    // Wait briefly for the daemon to log `connection lost`.
    final logFile = File(ServerSession(id: id2, runDirectory: run).logPath);
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(deadline) &&
        (!logFile.existsSync() ||
            !logFile.readAsStringSync().contains('connection lost'))) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    Process.killPid(hello2.pid, ProcessSignal.sigkill);
    final resumed2 = await bridge(id2, run: run, resume: true);
    expect(
      await resumed2.channel.ended.timeout(const Duration(seconds: 10)),
      ChannelEnd.gone,
    );
    await resumed2.process.exitCode.timeout(const Duration(seconds: 10));
    expect(
      resumed2.said.join(),
      contains('baocode-server: session gone (cause=killed_while_unlinked)'),
    );
  });

  test(
    '--tcp starts a loopback TCP daemon, supports SOCKS-style token '
    'connect, same-connection fallback, and --resume gone reporting',
    () async {
      final run = p.join(dir.path, 'tcp-run');
      final id = 'cafebabe01234567';
      final process = await Process.start('dart', [
        server,
        '--session',
        id,
        '--tcp',
        '--run',
        run,
        '--data',
        p.join(dir.path, 'data'),
      ]);
      addTearDown(process.kill);
      final lines = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      final firstLine = await lines.first.timeout(const Duration(seconds: 25));
      expect(firstLine, startsWith('BAOCODE-TCP '));
      final parts = firstLine.split(' ');
      expect(parts.length, 3);
      final port = int.parse(parts[1]);
      final token = parts[2];

      // Connect directly to the daemon TCP port with the token and run an RPC.
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
      socket.add(utf8.encode('$token\n'));
      final channel = ResumableChannel(heartbeat: const Duration(seconds: 1));
      final peer = RpcPeer(channel.messages, channel.send);
      final client = RemoteClient(peer);
      unawaited(
        channel.attach(
          ChannelLink(input: socket, write: socket.add, close: socket.destroy),
        ),
      );
      final hello = await client.initialize().timeout(
        const Duration(seconds: 15),
      );
      expect(hello.pid, greaterThan(0));
      socket.destroy();
      channel.close();

      // Close the first idle --tcp session process; daemon stays alive.
      await process.stdin.close();
      expect(await process.exitCode.timeout(const Duration(seconds: 10)), 0);

      // Resume in --tcp mode and send `fallback\n` on stdin to verify
      // same-connection stdio bridge fallback to the still-running TCP daemon.
      final fallbackProc = await Process.start('dart', [
        server,
        '--session',
        id,
        '--resume',
        '--tcp',
        '--run',
        run,
        '--data',
        p.join(dir.path, 'data'),
      ]);
      addTearDown(fallbackProc.kill);
      final outCtrl = StreamController<List<int>>();
      final tcpLineCompleter = Completer<String>();
      final partial = <int>[];
      fallbackProc.stdout.listen((chunk) {
        if (tcpLineCompleter.isCompleted) {
          outCtrl.add(chunk);
          return;
        }
        partial.addAll(chunk);
        final nl = partial.indexOf(10);
        if (nl >= 0) {
          final header = utf8.decode(partial.sublist(0, nl)).trim();
          final rest = partial.sublist(nl + 1);
          tcpLineCompleter.complete(header);
          if (rest.isNotEmpty) outCtrl.add(rest);
        }
      }, onDone: outCtrl.close);
      final resumeHeader = await tcpLineCompleter.future.timeout(
        const Duration(seconds: 15),
      );
      expect(resumeHeader, 'BAOCODE-TCP $port $token');

      fallbackProc.stdin.add(utf8.encode('fallback\n'));
      final fbChannel = ResumableChannel(heartbeat: const Duration(seconds: 1));
      final fbPeer = RpcPeer(fbChannel.messages, fbChannel.send);
      final fbClient = RemoteClient(fbPeer);
      unawaited(
        fbChannel.attach(
          ChannelLink(
            input: outCtrl.stream,
            write: fallbackProc.stdin.add,
            close: fallbackProc.kill,
          ),
        ),
      );
      final hello2 = await fbClient.initialize().timeout(
        const Duration(seconds: 15),
      );
      expect(hello2.pid, hello.pid);

      // Shut down the daemon cleanly and verify a subsequent --resume --tcp
      // emits BAOCODE-GONE with goneExitCode.
      await fbClient.shutdown();
      fbChannel.close();
      await fallbackProc.exitCode.timeout(const Duration(seconds: 10));

      final goneProc = await Process.run('dart', [
        server,
        '--session',
        id,
        '--resume',
        '--tcp',
        '--run',
        run,
        '--data',
        p.join(dir.path, 'data'),
      ]);
      expect(goneProc.exitCode, ResumableChannel.goneExitCode);
      expect('${goneProc.stdout}'.trim(), ResumableChannel.goneLine);
    },
  );
}
