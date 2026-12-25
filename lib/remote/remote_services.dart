// The IDE's services for a remote project: its files, Git, search,
// terminals and language servers' processes, each a call to the host's
// server over the host's connection (made again when lost: what watches
// goes on once it is).

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bao_remote/client.dart';
import 'package:bao_remote/terminal.dart' show generateShellIntegrationNonce;
import 'package:path/path.dart' as p;

import '../ide/file_service.dart';
import '../ide/git/git_service.dart';
import '../ide/host_paths.dart';
import '../ide/lsp/lsp_process.dart';
import '../ide/lsp/lsp_workspace_resolver.dart' show lspWatchExcludedDirs;
import '../ide/search/text_search.dart';
import '../ide/terminal/links/terminal_link_parsing.dart';
import '../ide/terminal/pty.dart';
import '../ide/terminal/terminal_instance.dart';
import '../ide/terminal/terminal_profiles.dart';
import 'remote_location.dart';
import 'ssh_host.dart';
import 'port_forwards.dart';

/// [open]'s items on [host]'s connection, opened again (after what
/// [resumed] gives, if anything) each time the connection is made again;
/// ends when [open]'s stream does. [resumed] is given too when the first
/// had to wait for a connection (one that failed, made by a retry): what
/// was read before it may have failed.
Stream<T> resilientStream<T>(
  SshHost host,
  Stream<T> Function(RemoteClient client) open, {
  T Function()? resumed,
}) {
  late final StreamController<T> controller;
  StreamSubscription<T>? subscription;
  RemoteClient? previous;
  void Function()? stopWaiting;
  var waited = false;

  void listen(RemoteClient client) {
    if ((previous != null || waited) && resumed != null) {
      controller.add(resumed());
    }
    waited = false;
    previous = client;
    var lost = false;
    late void Function() wait;
    subscription = open(client).listen(
      controller.add,
      onError: (Object error, StackTrace stack) {
        if (error is! RpcClosed) return controller.addError(error, stack);
        lost = true;
        subscription?.cancel().ignore();
        subscription = null;
        wait();
      },
      onDone: () {
        if (!lost) controller.close().ignore();
      },
    );
    wait = () => _awaitClient(host, previous, listen, (stop) {
      stopWaiting = stop;
    });
  }

  controller = StreamController<T>(
    onListen: () {
      waited = host.client == null;
      _awaitClient(host, null, listen, (stop) {
        stopWaiting = stop;
      });
    },
    onCancel: () {
      stopWaiting?.call();
      stopWaiting = null;
      return subscription?.cancel();
    },
  );
  return controller.stream;
}

/// Calls [then] with [host]'s client once it has one other than
/// [previous] (connecting it first when there was none): a stream's
/// connection lost waits for the next. [waiting] is given how to stop.
void _awaitClient(
  SshHost host,
  RemoteClient? previous,
  void Function(RemoteClient client) then,
  void Function(void Function()? stop) waiting,
) {
  void check() {
    final client = host.client;
    if (client == null || identical(client, previous)) return;
    host.removeListener(check);
    waiting(null);
    then(client);
  }

  host.addListener(check);
  waiting(() => host.removeListener(check));
  if (previous == null && host.client == null) host.ready.ignore();
  check();
}

/// The files of the project at [root] on [host].
class RemoteIdeFileService
    implements IdeHostFiles, IdeRangeFiles, IdeEncodedFiles {
  RemoteIdeFileService(this.host, this.root);

  final SshHost host;
  final String root;

  Future<RemoteClient> get _client => host.ready;

  @override
  Future<List<IdeFile>> list(String directory) async =>
      (await _client).list(root, directory);

  @override
  Future<String> read(String path, {bool force = false}) async =>
      (await _client).read(root, path, force: force);

  @override
  Future<DecodedFileText> readEncoded(
    String path, {
    bool force = false,
    String? encoding,
    String defaultEncoding = TextEncodings.utf8Id,
    bool autoGuess = true,
  }) async => (await _client).readEncoded(
    root,
    path,
    force: force,
    encoding: encoding,
    defaultEncoding: defaultEncoding,
    autoGuess: autoGuess,
  );

  @override
  Future<void> write(String path, String text, {String? expectedText}) async =>
      (await _client).write(root, path, text, expectedText: expectedText);

  @override
  Future<void> writeEncoded(
    String path,
    String text, {
    String? expectedText,
    String? encoding,
  }) async => (await _client).writeEncoded(
    root,
    path,
    text,
    expectedText: expectedText,
    encoding: encoding,
  );

  @override
  Future<void> create(String path, {bool directory = false}) async =>
      (await _client).create(root, path, directory: directory);

  @override
  Future<void> rename(String from, String to) async =>
      (await _client).rename(root, from, to);

  @override
  Future<void> copy(String from, String to) async =>
      (await _client).copy(root, from, to);

  @override
  Future<void> delete(String path) async => (await _client).delete(root, path);

  @override
  Future<void> writeBytes(String path, Uint8List bytes) async =>
      (await _client).writeBytes(root, path, bytes);

  @override
  Future<Uint8List> readBytes(String path) async =>
      (await _client).readBytes(path);

  @override
  Future<({Uint8List bytes, int size})> readRange(
    String path,
    int offset,
    int length, {
    Future<void>? cancel,
  }) async => (await _client).readRange(path, offset, length, cancel: cancel);

  @override
  Future<int> sizeOf(List<String> paths, {int? limit}) async =>
      (await _client).sizeOf(paths, limit: limit);

  @override
  Future<void> appendBytes(String path, int offset, Uint8List bytes) async =>
      (await _client).appendBytes(root, path, offset, bytes);

  @override
  Stream<void> watchDirectory(String directory) => resilientStream(
    host,
    (client) => client.watchDirectory(directory),
    // Changed, for all the app knows, while the connection was gone.
    resumed: () {},
  );

  @override
  Future<IdeFileListing> listProject(String root, {int limit = 50000}) async =>
      (await _client).walk(root, limit: limit);

  @override
  Stream<Object> searchText(String root, IdeTextQuery query) async* {
    final client = await _client;
    yield* client.searchText(root, query);
  }
}

/// The Git of the project at [root] on [host]: its commands run there.
IdeGitService remoteGitService(SshHost host, String root) => IdeGitService(
  root,
  pathContext: RemoteLocation.pathsFor(root),
  runner:
      (
        arguments, {
        required workingDirectory,
        limit,
        stdin,
        environment,
      }) async => (await host.ready).git(
        arguments,
        cwd: workingDirectory,
        limit: limit,
        stdin: stdin,
        environment: environment,
      ),
  watcher: (repository) => resilientStream(
    host,
    (client) => client.watchRepository(repository),
    // Where is not known: changes may have been missed meanwhile.
    resumed: () => '',
  ),
);

/// The terminals of [host]'s projects: the user's shell there, on a pseudo
/// terminal of the server's, with shell integration; in the server's
/// environment (an extension's `env`, and the environment variable
/// collections, do not reach it).
TerminalBackend remoteTerminalBackend(SshHost host) => TerminalBackend(
  launch: (root, {columns = 80, rows = 24, shell, environment}) async =>
      PtyLaunch(
        executable: shell?.executable ?? '',
        arguments: shell?.arguments ?? const [],
        workingDirectory: root,
        // What the shell integration trusts, given to the shell there.
        environment: {'VSCODE_NONCE': generateShellIntegrationNonce()},
        columns: columns,
        rows: rows,
      ),
  start: (launch) async {
    final client = await host.ready;
    final pty = await client.startPty(
      cwd: launch.workingDirectory,
      columns: launch.columns,
      rows: launch.rows,
      shell: launch.executable.isEmpty
          ? null
          : [launch.executable, ...launch.arguments],
      nonce: launch.environment?['VSCODE_NONCE'],
      // Where adb's server here is, while the host may act on this machine.
      environment: await PortForwards.instance.remoteEnvironment(host.host),
    );
    // A server started in it forwarded here as it says where it listens.
    return RemotePtyAdapter(
      pty,
      onText: (text) => PortForwards.instance.notice(host.host, text),
    );
  },
  detectProfiles: ({configured}) async {
    final client = await host.ready;
    final found = await client.ptyProfiles();
    final shell = found.shell;
    return (
      profiles: [
        for (final path in found.shells)
          TerminalProfile(
            // A Windows host's without .exe: `pwsh`, `cmd`.
            name: isWindowsPath(path)
                ? p.windows.basenameWithoutExtension(path)
                : p.posix.basename(path),
            path: path,
            isAutoDetected: true,
          ),
      ],
      systemShell: (
        executable: shell.isEmpty ? '/bin/sh' : shell.first,
        arguments: shell.skip(1).toList(),
      ),
    );
  },
  linkStat: (path) async {
    try {
      return switch (await (await host.ready).stat(path)) {
        null => null,
        'directory' => true,
        _ => false,
      };
    } on Object {
      return null;
    }
  },
  // The host's paths, not this machine's: a WSL distribution's terminals
  // are Linux, a Mac's are macOS, and a Windows host's are Windows.
  os: () => switch (host.hello?.platform.os) {
    'win' => OperatingSystem.windows,
    'darwin' => OperatingSystem.macintosh,
    _ => OperatingSystem.linux,
  },
  userHome: () => host.home,
  supported: true,
);

/// A terminal of the remote host as the terminal view drives one.
class RemotePtyAdapter extends Pty {
  RemotePtyAdapter(this._pty, {this._onText}) {
    _open++;
    unawaited(_pty.exitCode.whenComplete(() => _open--));
  }

  final RemotePty _pty;

  /// What it prints, as text (a line split across reads whole, by the end
  /// of the read before kept with it).
  final void Function(String text)? _onText;
  String _tail = '';

  /// The terminals open on remote hosts, for the quit confirmation.
  static int get open => _open;
  static int _open = 0;

  @override
  int get pid => _pty.pid;

  @override
  Stream<Uint8List> get output => switch (_onText) {
    null => _pty.output,
    final onText => _pty.output.map((data) {
      final text = _tail + latin1.decode(data, allowInvalid: true);
      _tail = text.length > 256 ? text.substring(text.length - 256) : text;
      onText(text);
      return data;
    }),
  };

  @override
  Future<int> get exitCode => _pty.exitCode;

  @override
  void write(Uint8List data) => _pty.write(data);

  @override
  void resize(int columns, int rows) => _pty.resize(columns, rows);

  @override
  void kill([PtySignal signal = PtySignal.hangup]) => _pty.kill(signal.number);

  // The terminal's flow control, carried to the host: what waits to be
  // parsed holds the program there, not the connection.
  @override
  void pause() => _pty.pause();

  @override
  void resume() => _pty.resume();
}

/// A language server's process on the remote host.
class RemoteLspProcess implements HibernatableLspProcess {
  RemoteLspProcess(this._process);

  final RemoteProcess _process;
  bool _stopRequested = false;

  @override
  int get pid => _process.pid;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  void write(List<int> bytes) => _process.write(bytes);

  @override
  Future<void> closeStdin() => _process.closeStdin();

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  bool get hibernatedRemotely => _process.exitReason == 'idle_unlinked';

  @override
  bool get stopRequested => _stopRequested || hibernatedRemotely;

  @override
  void kill({bool force = false}) {
    _stopRequested = true;
    _process.kill(force: force);
  }
}

/// Starts language servers on [host], in its login shell's environment.
LspProcessStarter remoteLspStarter(SshHost host) => (launch) async {
  final client = await host.ready;
  try {
    return RemoteLspProcess(
      await client.start(
        launch.executable,
        launch.arguments,
        cwd: launch.workingDirectory,
        environment: launch.environment.isEmpty ? null : launch.environment,
        role: 'lsp',
        serverId: launch.serverId,
      ),
    );
  } on RemoteException catch (error) {
    throw LspStartException(
      'Could not start ${launch.serverId} on ${RemoteLocation.hostName(host.host)}',
      detail: error.message,
    );
  }
};

/// Changes under a folder of [host], as language servers are told them.
LspDirectoryWatcher remoteLspWatcher(SshHost host) =>
    (root) =>
        resilientStream(
          host,
          (client) => client.watchTree(
            root,
            excluded: {...ideIndexExcludedDirectories, ...lspWatchExcludedDirs},
          ),
        ).map(
          (event) => LspFileEvent(event.path, switch (event.change) {
            WatchChange.created => LspFileChangeType.created,
            WatchChange.modified => LspFileChangeType.changed,
            WatchChange.deleted => LspFileChangeType.deleted,
          }),
        );
