// The server of a remote project, started over SSH by the app:
//
//   baocode-server [--data <dir>]
//       answers JSON-RPC on stdin and stdout (see RemoteProtocol), logs on
//       stderr, and ends, with every process it started, when the
//       connection does.
//   baocode-server --session <id> [--resume] [--grace <s>] [--data <dir>]
//       the same over a session that outlives the connection (see
//       ServerSession): a bridge to the session's daemon, started first
//       unless resuming one.
//   baocode-server --daemon <id> …
//       that daemon, out of the SSH session.
//   baocode-server code <cwd> <args…>
//       the `code` command of its terminals (see ServerCli).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show runAgentCommandLine;
import 'package:bao_remote/server.dart';
import 'package:path/path.dart' as p;

/// The app's version the server came with (`-Dbaocode.version=…`).
const _version = String.fromEnvironment('baocode.version');

/// The binary the `code` command runs: this one, compiled; none when run
/// from its sources (`dart bin/baocode_server.dart`) or a VM kernel/snapshot.
final String? _cliExecutable = _isVmScript(Platform.script.path)
    ? null
    : Platform.resolvedExecutable;

bool _isVmScript(String path) =>
    path.endsWith('.dart') ||
    path.endsWith('.dill') ||
    path.endsWith('.snapshot');

Future<void> main(List<String> arguments) async {
  final resetOomAdjFrom = resetInheritedNegativeOomScoreAdj();
  // `agent <claude's arguments>`: BaoCode's own core, run here as the CLI
  // would be (see ServerClaude.startBuiltin).
  if (arguments.firstOrNull == ServerClaude.agentCommand) {
    exit(
      await runAgentCommandLine(
        arguments.sublist(1),
        input: stdin,
        output: stdout,
        errors: stderr,
        cwd: Directory.current.path,
        environment: Platform.environment,
      ),
    );
  }
  if (arguments.firstOrNull == ServerCli.cliArgument) {
    final code = await runCodeCommand(
      arguments.sublist(1),
      environment: Platform.environment,
      errors: stderr,
    );
    await stderr.flush();
    exit(code);
  }
  final home =
      Platform.environment['HOME'] ??
      Platform.environment['USERPROFILE'] ??
      Directory.current.path;
  final defaultDataDir = p.join(home, '.baocode-server', 'data');
  final at = arguments.indexOf('--data');
  final dataDir = at >= 0 && at + 1 < arguments.length
      ? arguments[at + 1]
      : defaultDataDir;
  final muxAt = arguments.indexOf('--mux-port');
  final rawMuxPort = muxAt >= 0 && muxAt + 1 < arguments.length
      ? int.tryParse(arguments[muxAt + 1])
      : null;
  final muxPort = rawMuxPort != null && rawMuxPort >= 0 && rawMuxPort <= 65535
      ? rawMuxPort
      : null;
  Directory(dataDir).createSync(recursive: true);
  // A key Claude Code is given stays in memory where there is a place for
  // it, not on disk. A session's daemon outlives the login, whose
  // XDG_RUNTIME_DIR systemd removes as the last connection goes: /dev/shm.
  final runtime = arguments.contains('--daemon')
      ? '/dev/shm'
      : Platform.environment['XDG_RUNTIME_DIR'];
  if (runtime != null &&
      runtime.isNotEmpty &&
      Directory(runtime).existsSync()) {
    ClaudeSettingsFile.parent = Directory(runtime);
  }
  if (ServerSession.fromArguments(arguments, home) case final session?) {
    if (arguments.contains('--daemon')) {
      // Where the log cannot be (a folder of the user's alone, refused
      // there), none is kept. Writes are synchronous appends so critical
      // lifecycle lines survive SIGKILL / OOM kills.
      File? logFile;
      try {
        Directory(File(session.logPath).parent.path)
            .createSync(recursive: true);
        logFile = File(session.logPath);
      } on FileSystemException {
        logFile = null;
      }
      void say(String message) {
        try {
          logFile?.writeAsStringSync(
            '${DateTime.now()} $message\n',
            mode: FileMode.append,
            flush: true,
          );
        } on Object {
          // Gone with its file.
        }
      }

      if (resetOomAdjFrom != null) {
        say('reset inherited oom_score_adj $resetOomAdjFrom -> 0');
      }

      var hadUncaught = false;
      final done = Completer<bool>();
      runZonedGuarded(
        () {
          unawaited(
            session
                .runDaemon(
                  serve: (peer) => RemoteServer(
                    peer,
                    dataDir: dataDir,
                    version: _version,
                    cliExecutable: _cliExecutable,
                    sessionId: session.id,
                    muxPort: session.muxPort,
                    log: say,
                  ),
                  log: say,
                )
                .then(
                  (clean) {
                    if (!done.isCompleted) done.complete(clean);
                  },
                  onError: (Object error, StackTrace stack) {
                    hadUncaught = true;
                    final top = stack
                        .toString()
                        .split('\n')
                        .take(12)
                        .join('\n');
                    say('uncaught: ${error.runtimeType}: $error\n$top');
                    if (!done.isCompleted) done.complete(false);
                  },
                ),
          );
          if (_cliExecutable case final executable?) {
            unawaited(pruneServerBuildsForExecutable(executable));
          }
        },
        (error, stack) {
          hadUncaught = true;
          final top = stack.toString().split('\n').take(12).join('\n');
          say('uncaught: ${error.runtimeType}: $error\n$top');
        },
      );

      final clean = await done.future;
      if (clean && !hadUncaught) {
        try {
          await File(session.logPath).delete();
        } on FileSystemException {
          // Gone already.
        }
      }
      exit(0);
    }
    final runner = session.tcp ? session.runTcpSession : session.runBridge;
    exit(
      await runner(
        resume: arguments.contains('--resume'),
        daemon: () => session.startDaemon(['--data', dataDir]),
        serve: (peer) => RemoteServer(
          peer,
          dataDir: dataDir,
          version: _version,
          cliExecutable: _cliExecutable,
          sessionId: session.id,
          log: (message) => stderr.writeln('baocode-server: $message'),
        ),
      ),
    );
  }
  void log(String message) => stderr.writeln('baocode-server: $message');

  final peer = RpcPeer(
    stdin.transform(utf8.decoder).transform(const LineSplitter()),
    stdout.writeln,
  );
  final server = RemoteServer(
    peer,
    dataDir: dataDir,
    version: _version,
    cliExecutable: _cliExecutable,
    muxPort: muxPort,
    log: log,
  );
  if (muxPort != null) {
    unawaited(
      server.muxReady.then((_) {
        if (server.muxPort case final port?) {
          // Never log the bearer token; clients receive it over the
          // authenticated RPC initialize response (RemoteHello.muxToken).
          log('mux listening on 127.0.0.1:$port');
        }
      }, onError: (Object error) => log('mux failed to start: $error')),
    );
  }
  if (_cliExecutable case final executable?) {
    unawaited(pruneServerBuildsForExecutable(executable));
  }
  Future<void> exitWith(int code) async {
    await server.shutdown();
    await stdout.flush();
    exit(code);
  }

  // The connection gone: sshd hangs up the session.
  for (final signal in ServerSession.hangups) {
    signal.watch().listen((_) => unawaited(exitWith(0)));
  }
  await peer.done;
  await exitWith(0);
}
