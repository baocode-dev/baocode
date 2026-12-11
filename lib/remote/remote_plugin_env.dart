import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:bao_plugin_host/bao_plugin_host.dart';
import 'package:bao_remote/client.dart';
import 'package:bao_remote/files.dart'
    show IdeFileExistsException, IdeFileNotFoundException;
import 'package:bao_remote/local.dart' show ClaudeEnvironment;
import 'package:path/path.dart' as p;

import 'remote_location.dart';
import 'remote_proxy.dart';
import 'ssh_host.dart';

/// Resolves the appropriate [PluginExecutionEnvironment] for [cwd]:
/// - When `RemoteLocation.hostOf(cwd)` is `null`, returns
///   [LocalExecutionEnvironment] (local `Process.start`, `dart:io`, login-shell
///   environment, and direct local `ModelProxy` loopback URL).
/// - When `RemoteLocation.hostOf(cwd)` names an SSH / WSL host, connects via
///   [SshHosts] (or [connectRemote] under test) and returns
///   [RemoteExecutionEnvironment], which transparently bridges `host.spawn`,
///   `host.which`, `host.fs`, owner-only `tempFiles`, and reverse-forwarded
///   `ModelProxy` URLs over `bao_remote`.
Future<PluginExecutionEnvironment> resolvePluginExecutionEnvironment(
  String? cwd, {
  SshHosts? sshHosts,
  Future<RemoteClient> Function(String hostId)? connectRemote,
  Future<Map<String, String>> Function()? localBaseEnvironment,
  bool includeRemoteNetworkProxy = true,
}) async {
  final hostId = cwd == null ? null : RemoteLocation.hostOf(cwd);
  if (hostId == null) {
    return LocalExecutionEnvironment(
      defaultCwd: cwd,
      baseEnvironment: localBaseEnvironment ?? ClaudeEnvironment.of,
    );
  }

  final RemoteClient client;
  try {
    if (connectRemote != null) {
      client = await connectRemote(hostId);
    } else {
      client = await (sshHosts ?? SshHosts.instance)[hostId].ready;
    }
  } on Object catch (error) {
    throw PluginHostException(
      code: 'REMOTE_UNAVAILABLE',
      message:
          'Could not connect to remote host "${RemoteLocation.hostName(hostId)}": $error',
    );
  }

  return RemoteExecutionEnvironment(
    hostId: hostId,
    client: client,
    defaultCwd: RemoteLocation.pathOf(cwd!),
    includeNetworkProxy: includeRemoteNetworkProxy,
  );
}

/// Location-transparent [PluginExecutionEnvironment] backed by an active
/// `bao_remote` [RemoteClient] over SSH / WSL.
class RemoteExecutionEnvironment implements PluginExecutionEnvironment {
  RemoteExecutionEnvironment({
    required this.hostId,
    required this.client,
    this.defaultCwd,
    this.includeNetworkProxy = true,
  });

  /// SSH / WSL host identifier (e.g. `'devbox'`, `'wsl+Ubuntu'`).
  final String hostId;

  /// Active RPC client connected to `baocode-server` on [hostId].
  final RemoteClient client;

  /// Native working directory on the remote host used when spawn `cwd` is
  /// omitted.
  final String? defaultCwd;

  /// Whether to forward local HTTP/HTTPS proxy settings (`remoteProxyEnvironment`)
  /// into spawned remote processes as base environment variables.
  final bool includeNetworkProxy;

  bool get _isWindows => switch (client.hello?.platform.os) {
    'win' || 'windows' => true,
    _ => false,
  };

  p.Context get _paths => _isWindows ? p.windows : p.posix;

  @override
  PluginHostPlatform get platform {
    final remoteOs = client.hello?.platform.os ?? 'linux';
    final os = switch (remoteOs) {
      'darwin' || 'macos' => 'macos',
      'win' || 'windows' => 'windows',
      _ => 'linux',
    };
    final home = client.hello?.home;
    return PluginHostPlatform(
      os: os,
      isRemote: true,
      hostId: hostId,
      homeDir: home != null && home.isNotEmpty ? home : null,
    );
  }

  @override
  String normalizePath(String path) {
    if (RemoteLocation.isRemote(path) &&
        RemoteLocation.hostOf(path) == hostId) {
      return RemoteLocation.pathOf(path);
    }
    return path;
  }

  @override
  Future<String> resolveProxyUrl(String localProxyUrl) =>
      forwardLoopbackUrlToRemote(client, localProxyUrl);

  @override
  Future<String?> which(String executable) async {
    final trimmed = executable.trim();
    if (trimmed.isEmpty) return null;

    if (_isWindows) {
      if (trimmed.contains('\\') || trimmed.contains('/')) {
        final kind = await client.stat(trimmed);
        return kind == 'file' ? trimmed : null;
      }
      final res = await client.run('where.exe', [trimmed], login: true);
      if (res.exitCode != 0) return null;
      for (final line in const LineSplitter().convert(res.stdout)) {
        final candidate = line.trim();
        if (candidate.isNotEmpty) return candidate;
      }
      return null;
    }

    final res = await client.run(
      'sh',
      [
        '-c',
        r'p=$(command -v -- "$1" 2>/dev/null) || exit 1; '
            r'case "$p" in */*) [ -f "$p" ] && [ -x "$p" ] && '
            r'printf "%s\n" "$p" ;; *) exit 1 ;; esac',
        '_',
        trimmed,
      ],
      login: true,
    );
    if (res.exitCode != 0) return null;
    final found = res.stdout.trim();
    return found.isEmpty ? null : found;
  }

  @override
  Future<PluginHostProcess> spawn(
    String executable,
    List<String> args, {
    PluginSpawnOptions options = const PluginSpawnOptions(),
  }) async {
    if (executable.trim().isEmpty) {
      throw const PluginHostException(
        code: 'INVALID_PARAMS',
        message: 'host.spawn requires a non-empty executable.',
      );
    }

    String? tempDir;
    final tempFilePaths = <String, String>{};

    Future<void> cleanupTempDir() async {
      final dir = tempDir;
      if (dir == null) return;
      tempDir = null;
      if (client.peer.isClosed) return;
      try {
        await client.delete(_paths.dirname(dir), dir);
      } on Object {
        if (!_isWindows && !client.peer.isClosed) {
          try {
            await client.run('rm', ['-rf', dir], login: false);
          } on Object {
            // Best-effort remote cleanup.
          }
        }
      }
    }

    try {
      if (options.tempFiles.isNotEmpty) {
        final nonce = _randomNonce();
        final dataDir = client.hello?.dataDir;
        final baseDir = dataDir != null && dataDir.isNotEmpty
            ? dataDir
            : (_isWindows ? r'C:\Windows\Temp' : '/tmp');
        final createdDir = _paths.join(baseDir, 'baocode-pexec-$nonce');
        tempDir = createdDir;

        if (_isWindows) {
          await mkdir(createdDir, recursive: true);
          for (final entry in options.tempFiles.entries) {
            PluginTempFileHelper.validateLogicalName(entry.key);
            final filePath = _paths.join(createdDir, entry.key);
            await client.writeBytes(
              createdDir,
              filePath,
              utf8.encode(entry.value),
            );
            tempFilePaths[entry.key] = filePath;
          }
        } else {
          for (final entry in options.tempFiles.entries) {
            PluginTempFileHelper.validateLogicalName(entry.key);
            final filePath = _paths.join(createdDir, entry.key);
            // Write via stdin under umask 077 so secrets never appear in argv
            // and the file is owner-only (0600) from creation. Avoid `--`
            // after chmod mode for BSD/macOS compatibility (paths are absolute).
            final res = await client.run(
              'sh',
              [
                '-c',
                r'umask 077 && mkdir -p "$1" && chmod 700 "$1" && '
                    r'cat > "$2" && chmod 600 "$2"',
                '_',
                createdDir,
                filePath,
              ],
              stdin: entry.value,
              login: false,
            );
            if (res.exitCode != 0) {
              throw PluginHostException(
                code: 'TEMP_FILE_ERROR',
                message:
                    'Failed creating remote tempFile "${entry.key}" on '
                    '"$hostId": ${res.stderr.trim()}',
              );
            }
            tempFilePaths[entry.key] = filePath;
          }
        }
      }

      final expandedArgs = PluginTempFileHelper.expandArgs(args, tempFilePaths);
      final expandedEnv = PluginTempFileHelper.expandEnv(
        options.env,
        tempFilePaths,
      );

      Map<String, String> proxyEnv = const {};
      if (includeNetworkProxy) {
        try {
          proxyEnv = await remoteProxyEnvironment(client);
        } on Object {
          proxyEnv = const {};
        }
      }

      final mergedEnv = <String, String>{...proxyEnv, ...expandedEnv};
      final effectiveCwd = options.cwd != null
          ? normalizePath(options.cwd!)
          : defaultCwd;

      final remoteProc = await client.start(
        executable,
        expandedArgs,
        cwd: effectiveCwd,
        environment: mergedEnv.isEmpty ? null : mergedEnv,
        login: true,
      );

      return _RemoteHostProcess(
        remoteProc,
        cleanupTempDir,
        tempFilePaths: Map.unmodifiable(tempFilePaths),
      );
    } on PluginHostException {
      await cleanupTempDir();
      rethrow;
    } on Object catch (error) {
      await cleanupTempDir();
      throw PluginHostException(
        code: 'PROCESS_START_FAILED',
        message: 'Failed to spawn "$executable" on remote "$hostId": $error',
      );
    }
  }

  @override
  Future<String> readText(String path) async {
    final target = normalizePath(path);
    try {
      final bytes = await client.readBytes(target);
      return utf8.decode(bytes);
    } on IdeFileNotFoundException {
      throw PluginHostException(
        code: 'ENOENT',
        message: 'Remote file not found on "$hostId": $target',
      );
    } on Object catch (error) {
      throw _mapRemoteFsError(error, target);
    }
  }

  @override
  Future<void> writeText(String path, String content) async {
    final target = normalizePath(path);
    final parent = _paths.dirname(target);
    try {
      final existing = await client.stat(target);
      if (existing == 'directory') {
        throw PluginHostException(
          code: 'FS_ERROR',
          message: 'Cannot write text to remote directory on "$hostId": $target',
        );
      }
      if (existing == null) {
        await client.writeBytes(parent, target, utf8.encode(content));
        return;
      }
      // Update existing file via exclusive-locked LocalFiles read+write,
      // falling back to delete+writeBytes when snapshot baseline fails.
      try {
        await client.read(parent, target, force: true);
        await client.write(parent, target, content);
      } on Object {
        await client.delete(parent, target);
        await client.writeBytes(parent, target, utf8.encode(content));
      }
    } on PluginHostException {
      rethrow;
    } on Object catch (error) {
      throw _mapRemoteFsError(error, target);
    }
  }

  @override
  Future<bool> exists(String path) async {
    final target = normalizePath(path);
    try {
      return (await client.stat(target)) != null;
    } on Object catch (error) {
      throw _mapRemoteFsError(error, target);
    }
  }

  @override
  Future<List<PluginDirEntry>> listDir(String path) async {
    final target = normalizePath(path);
    try {
      final kind = await client.stat(target);
      if (kind == null) {
        throw PluginHostException(
          code: 'ENOENT',
          message: 'Remote directory not found on "$hostId": $target',
        );
      }
      if (kind != 'directory') {
        throw PluginHostException(
          code: 'FS_ERROR',
          message: 'Remote path is not a directory on "$hostId": $target',
        );
      }
      final browsed = await client.browse(target);
      final entries = [
        for (final entry in browsed)
          PluginDirEntry(
            name: entry.name,
            path: _paths.join(target, entry.name),
            type: entry.isDirectory ? 'directory' : 'file',
          ),
      ]..sort((a, b) => a.name.compareTo(b.name));
      return entries;
    } on PluginHostException {
      rethrow;
    } on Object catch (error) {
      throw _mapRemoteFsError(error, target);
    }
  }

  @override
  Future<PluginFileStat> stat(String path) async {
    final target = normalizePath(path);
    try {
      final kind = await client.stat(target);
      if (kind == null) {
        return const PluginFileStat(exists: false);
      }
      int? size;
      if (kind == 'file') {
        try {
          size = await client.sizeOf([target]);
        } on Object {
          size = null;
        }
      }
      return PluginFileStat(exists: true, type: kind, size: size);
    } on Object catch (error) {
      throw _mapRemoteFsError(error, target);
    }
  }

  @override
  Future<void> mkdir(String path, {bool recursive = false}) async {
    final target = _paths.normalize(normalizePath(path));
    try {
      final existing = await client.stat(target);
      if (existing == 'directory') return;
      if (existing != null) {
        throw PluginHostException(
          code: 'FS_ERROR',
          message: 'Remote path exists and is not a directory: $target',
        );
      }
      if (!recursive) {
        await client.create(_paths.dirname(target), target, directory: true);
        return;
      }

      // Walk upward to the first existing ancestor, then create missing
      // segments top-down so recursive mkdir works on POSIX & Windows without
      // requiring shell execution.
      final toCreate = <String>[];
      var current = target;
      while (true) {
        final kind = await client.stat(current);
        if (kind == 'directory') break;
        if (kind != null) {
          throw PluginHostException(
            code: 'FS_ERROR',
            message: 'Remote ancestor is not a directory: $current',
          );
        }
        toCreate.add(current);
        final parent = _paths.dirname(current);
        if (parent == current) break;
        current = parent;
      }
      for (final dir in toCreate.reversed) {
        try {
          await client.create(_paths.dirname(dir), dir, directory: true);
        } on IdeFileExistsException {
          // Created concurrently.
        }
      }
    } on PluginHostException {
      rethrow;
    } on Object catch (error) {
      throw _mapRemoteFsError(error, target);
    }
  }

  @override
  Future<void> remove(String path, {bool recursive = false}) async {
    final target = _paths.normalize(normalizePath(path));
    try {
      final kind = await client.stat(target);
      if (kind == null) {
        throw PluginHostException(
          code: 'ENOENT',
          message: 'Remote path not found on "$hostId": $target',
        );
      }
      if (kind == 'directory' && !recursive) {
        final children = await client.entries(target);
        if (children.isNotEmpty) {
          throw PluginHostException(
            code: 'ENOTEMPTY',
            message: 'Remote directory is not empty on "$hostId": $target',
          );
        }
      }
      await client.delete(_paths.dirname(target), target);
    } on PluginHostException {
      rethrow;
    } on IdeFileNotFoundException {
      throw PluginHostException(
        code: 'ENOENT',
        message: 'Remote path not found on "$hostId": $target',
      );
    } on Object catch (error) {
      throw _mapRemoteFsError(error, target);
    }
  }

  static String _randomNonce() {
    final random = Random.secure();
    return [
      for (var i = 0; i < 8; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  PluginHostException _mapRemoteFsError(Object error, String path) {
    if (error is IdeFileNotFoundException) {
      return PluginHostException(
        code: 'ENOENT',
        message: 'Remote path not found on "$hostId": $path',
      );
    }
    return PluginHostException(
      code: 'FS_ERROR',
      message: 'Remote fs error on "$hostId" ($path): $error',
    );
  }
}

class _RemoteHostProcess implements PluginHostProcess {
  _RemoteHostProcess(
    this._process,
    this._cleanupTempFiles, {
    required this.tempFilePaths,
  }) {
    _stdoutSub = _process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(
          (chunk) {
            if (!_stdoutController.isClosed) _stdoutController.add(chunk);
          },
          onError: (Object _) {},
          onDone: () {
            if (!_stdoutController.isClosed) {
              unawaited(_stdoutController.close());
            }
          },
        );
    _stderrSub = _process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(
          (chunk) {
            if (!_stderrController.isClosed) _stderrController.add(chunk);
          },
          onError: (Object _) {},
          onDone: () {
            if (!_stderrController.isClosed) {
              unawaited(_stderrController.close());
            }
          },
        );

    final outDone = _stdoutSub.asFuture<void>().catchError((Object _) {});
    final errDone = _stderrSub.asFuture<void>().catchError((Object _) {});

    unawaited(() async {
      final code = await _process.exitCode;
      await Future.wait([outDone, errDone]).timeout(
        const Duration(seconds: 2),
        onTimeout: () => const [],
      );
      unawaited(_stdoutSub.cancel());
      unawaited(_stderrSub.cancel());
      if (!_stdoutController.isClosed) unawaited(_stdoutController.close());
      if (!_stderrController.isClosed) unawaited(_stderrController.close());
      await _runCleanupOnce();
      _exited = true;
      if (!_exitCode.isCompleted) _exitCode.complete(code);
    }());
  }

  final RemoteProcess _process;
  final Future<void> Function() _cleanupTempFiles;
  Future<void>? _cleanupFlight;

  @override
  final Map<String, String> tempFilePaths;

  final StreamController<String> _stdoutController = StreamController<String>();
  final StreamController<String> _stderrController = StreamController<String>();
  final Completer<int> _exitCode = Completer<int>();
  late final StreamSubscription<String> _stdoutSub;
  late final StreamSubscription<String> _stderrSub;
  bool _stdinClosed = false;
  bool _exited = false;

  @override
  int? get pid => _process.pid > 0 ? _process.pid : null;

  @override
  Stream<String> get stdout => _stdoutController.stream;

  @override
  Stream<String> get stderr => _stderrController.stream;

  @override
  Future<int> get exitCode => _exitCode.future;

  Future<void> _runCleanupOnce() => _cleanupFlight ??= _cleanupTempFiles();

  @override
  Future<void> write(String data) async {
    if (_exited) {
      throw const PluginHostException(
        code: 'PROCESS_EXITED',
        message: 'Cannot write to stdin: remote process has already exited.',
      );
    }
    if (_stdinClosed) {
      throw const PluginHostException(
        code: 'STDIN_CLOSED',
        message: 'Cannot write to stdin: remote stdin pipe is already closed.',
      );
    }
    _process.write(utf8.encode(data));
  }

  @override
  Future<void> closeStdin() async {
    if (_stdinClosed) return;
    _stdinClosed = true;
    await _process.closeStdin();
  }

  @override
  Future<void> kill([String signal = 'SIGTERM']) async {
    if (_exited) return;
    final upper = signal.trim().toUpperCase();
    final force = upper == 'SIGKILL' || upper == 'KILL';
    _process.kill(force: force);
  }
}
