import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'protocol.dart';

/// Target operating system & locality metadata exposed to kernel plugins as
/// `host.platform`.
class PluginHostPlatform {
  const PluginHostPlatform({
    required this.os,
    required this.isRemote,
    this.hostId,
    this.homeDir,
  });

  /// `'macos'`, `'linux'`, or `'windows'`.
  final String os;
  final bool isRemote;

  /// Remote SSH / WSL host identifier when [isRemote] is true.
  final String? hostId;

  /// User home directory on the target execution machine, when known.
  final String? homeDir;

  Map<String, Object?> toJson() => {
    'os': os,
    'isRemote': isRemote,
    if (hostId != null) 'hostId': hostId,
    if (homeDir != null) 'homeDir': homeDir,
  };

  factory PluginHostPlatform.fromJson(Map<String, Object?> json) =>
      PluginHostPlatform(
        os: json['os'] is String ? json['os'] as String : 'linux',
        isRemote: json['isRemote'] == true,
        hostId: json['hostId'] is String ? json['hostId'] as String : null,
        homeDir: json['homeDir'] is String ? json['homeDir'] as String : null,
      );
}

/// Options for spawning a child process via [PluginExecutionEnvironment.spawn].
class PluginSpawnOptions {
  const PluginSpawnOptions({
    this.cwd,
    this.env = const {},
    this.tempFiles = const {},
  });

  /// Native working directory on the target execution machine.
  final String? cwd;

  /// Extra environment variables merged on top of the target machine's
  /// login-shell environment. Setting a key to `''` clears an inherited var.
  final Map<String, String> env;

  /// Map of logical filename -> UTF-8 content written into owner-only (0600)
  /// temporary files on the target machine before spawn and automatically
  /// removed when the process exits or fails to start.
  final Map<String, String> tempFiles;
}

/// Live handle to a process spawned on the target execution machine (local or
/// SSH remote).
abstract interface class PluginHostProcess {
  int? get pid;

  /// Actual paths created on the target machine for each key in
  /// [PluginSpawnOptions.tempFiles].
  Map<String, String> get tempFilePaths;

  /// UTF-8 chunks emitted by the process's stdout.
  Stream<String> get stdout;

  /// UTF-8 chunks emitted by the process's stderr.
  Stream<String> get stderr;

  /// Completes with the child's exit code AFTER all [tempFilePaths] have been
  /// cleaned up.
  Future<int> get exitCode;

  /// Writes UTF-8 text to the child's stdin.
  Future<void> write(String data);

  /// Closes the child's stdin pipe (EOF).
  Future<void> closeStdin();

  /// Sends a termination signal (`'SIGTERM'` by default; `'SIGKILL'` / `'KILL'`
  /// to force-kill).
  Future<void> kill([String signal = 'SIGTERM']);
}

/// Directory entry returned by [PluginExecutionEnvironment.listDir].
class PluginDirEntry {
  const PluginDirEntry({
    required this.name,
    required this.path,
    required this.type,
  });

  final String name;
  final String path;

  /// `'file'`, `'directory'`, `'symlink'`, or `'other'`.
  final String type;

  Map<String, Object?> toJson() => {'name': name, 'path': path, 'type': type};
}

/// File metadata returned by [PluginExecutionEnvironment.stat].
class PluginFileStat {
  const PluginFileStat({
    required this.exists,
    this.type,
    this.size,
    this.mtimeMs,
  });

  final bool exists;

  /// `'file'`, `'directory'`, `'symlink'`, or `'other'` when [exists] is true.
  final String? type;
  final int? size;
  final int? mtimeMs;

  Map<String, Object?> toJson() => {
    'exists': exists,
    if (type != null) 'type': type,
    if (size != null) 'size': size,
    if (mtimeMs != null) 'mtimeMs': mtimeMs,
  };
}

/// Location-transparent execution environment exposed to plugin agent kernels
/// (`host.platform`, `host.which`, `host.spawn`, `host.fs`).
///
/// Implementations run either directly on the local machine
/// ([LocalExecutionEnvironment]) or transparently over an SSH remote server
/// (`RemoteExecutionEnvironment` in `lib/remote/remote_plugin_env.dart`).
abstract interface class PluginExecutionEnvironment {
  PluginHostPlatform get platform;

  /// Normalizes [path] (e.g. stripping `ssh://<host>`) into the native path
  /// format expected on this target machine.
  String normalizePath(String path);

  /// Translates a local loopback ModelProxy URL (e.g. `http://127.0.0.1:12345`)
  /// into a URL reachable from THIS target machine (no-op locally; reverse
  /// TCP port-forward onto remote `127.0.0.1:<remotePort>` over SSH).
  Future<String> resolveProxyUrl(String localProxyUrl);

  /// Resolves [executable] on the target machine's login-shell `PATH`, or
  /// returns null when not found.
  Future<String?> which(String executable);

  /// Spawns [executable] with [args] on the target machine.
  Future<PluginHostProcess> spawn(
    String executable,
    List<String> args, {
    PluginSpawnOptions options = const PluginSpawnOptions(),
  });

  /// Reads UTF-8 text from [path] on the target machine.
  Future<String> readText(String path);

  /// Writes UTF-8 [content] to [path] on the target machine.
  Future<void> writeText(String path, String content);

  /// Returns true if a file, directory, or symlink exists at [path].
  Future<bool> exists(String path);

  /// Lists direct children of directory [path], sorted by name.
  Future<List<PluginDirEntry>> listDir(String path);

  /// Returns existence, type, and optional size/mtime metadata for [path].
  Future<PluginFileStat> stat(String path);

  /// Creates a directory at [path].
  Future<void> mkdir(String path, {bool recursive = false});

  /// Removes the file, symlink, or directory at [path].
  Future<void> remove(String path, {bool recursive = false});
}

/// Resolves the [PluginExecutionEnvironment] appropriate for a session [cwd]
/// (e.g. local vs SSH remote host).
typedef PluginExecutionEnvironmentResolver =
    Future<PluginExecutionEnvironment> Function(String? cwd);

/// Shared utilities for validating logical `tempFiles` names and expanding
/// `${tempFile:<name>}` placeholders in spawn arguments and environment values.
abstract final class PluginTempFileHelper {
  static final _safeNamePattern = RegExp(r'^[a-zA-Z0-9._-]{1,128}$');
  static final _placeholderPattern = RegExp(r'\$\{tempFile:([^}]+)\}');

  /// Validates that [name] is a safe plain filename without path separators or
  /// traversal segments.
  static void validateLogicalName(String name) {
    if (!_safeNamePattern.hasMatch(name) ||
        name == '.' ||
        name == '..' ||
        name.contains('..')) {
      throw PluginHostException(
        code: 'INVALID_TEMP_FILE',
        message:
            'Invalid tempFile logical name "$name": must be a plain filename '
            'matching [a-zA-Z0-9._-] without path separators or "..".',
      );
    }
  }

  /// Replaces every `${tempFile:<name>}` token in [input] with the actual path
  /// from [tempFilePaths]. Throws [PluginHostException] if a placeholder names
  /// an undeclared tempFile.
  static String expandPlaceholders(
    String input,
    Map<String, String> tempFilePaths,
  ) {
    if (!input.contains(r'${tempFile:')) return input;
    return input.replaceAllMapped(_placeholderPattern, (match) {
      final name = match.group(1)!;
      final resolved = tempFilePaths[name];
      if (resolved == null) {
        throw PluginHostException(
          code: 'INVALID_TEMP_FILE',
          message:
              'Referenced tempFile placeholder "\${tempFile:$name}" was not '
              'declared in spawn options.tempFiles.',
        );
      }
      return resolved;
    });
  }

  static List<String> expandArgs(
    List<String> args,
    Map<String, String> tempFilePaths,
  ) => [for (final arg in args) expandPlaceholders(arg, tempFilePaths)];

  static Map<String, String> expandEnv(
    Map<String, String> env,
    Map<String, String> tempFilePaths,
  ) => {
    for (final entry in env.entries)
      entry.key: expandPlaceholders(entry.value, tempFilePaths),
  };
}

/// Default [PluginExecutionEnvironment] backed directly by the local machine's
/// `dart:io` [Process] and filesystem APIs.
class LocalExecutionEnvironment implements PluginExecutionEnvironment {
  LocalExecutionEnvironment({
    this.defaultCwd,
    this.baseEnvironment,
    this.tempBaseDir,
  });

  /// Fallback working directory used when [PluginSpawnOptions.cwd] is omitted.
  final String? defaultCwd;

  /// Optional provider returning the user's login-shell environment (e.g.
  /// `ClaudeEnvironment.of` in BaoCode desktop). Defaults to
  /// [Platform.environment].
  final Future<Map<String, String>> Function()? baseEnvironment;

  /// Optional parent directory for `tempFiles` directories (defaults to
  /// [Directory.systemTemp]).
  final String? tempBaseDir;

  @override
  PluginHostPlatform get platform => PluginHostPlatform(
    os: Platform.isMacOS
        ? 'macos'
        : Platform.isWindows
        ? 'windows'
        : 'linux',
    isRemote: false,
    homeDir: Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'],
  );

  @override
  String normalizePath(String path) => path;

  @override
  Future<String> resolveProxyUrl(String localProxyUrl) async => localProxyUrl;

  Future<Map<String, String>> _loadBaseEnv() async {
    final provider = baseEnvironment;
    if (provider == null) return Map<String, String>.of(Platform.environment);
    try {
      return Map<String, String>.of(await provider());
    } on Object {
      return Map<String, String>.of(Platform.environment);
    }
  }

  @override
  Future<String?> which(String executable) async {
    final trimmed = executable.trim();
    if (trimmed.isEmpty) return null;
    final env = await _loadBaseEnv();
    return _resolveExecutable(trimmed, env);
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

    Directory? tempDir;
    final tempFilePaths = <String, String>{};

    Future<void> cleanupTempDir() async {
      final dir = tempDir;
      if (dir == null) return;
      tempDir = null;
      try {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      } on Object {
        // Best-effort cleanup; directory may already be removed.
      }
    }

    try {
      if (options.tempFiles.isNotEmpty) {
        final parent = tempBaseDir != null
            ? Directory(tempBaseDir!)
            : Directory.systemTemp;
        if (!await parent.exists()) {
          await parent.create(recursive: true);
        }
        final createdDir = await parent.createTemp('baocode-pexec-');
        tempDir = createdDir;
        if (!Platform.isWindows) {
          await Process.run('chmod', ['700', createdDir.path]);
        }
        for (final entry in options.tempFiles.entries) {
          PluginTempFileHelper.validateLogicalName(entry.key);
          final filePath = p.join(createdDir.path, entry.key);
          final file = File(filePath);
          await file.writeAsString(entry.value, flush: true);
          if (!Platform.isWindows) {
            await Process.run('chmod', ['600', filePath]);
          }
          tempFilePaths[entry.key] = filePath;
        }
      }

      final expandedArgs = PluginTempFileHelper.expandArgs(args, tempFilePaths);
      final expandedEnv = PluginTempFileHelper.expandEnv(
        options.env,
        tempFilePaths,
      );

      final baseEnv = await _loadBaseEnv();
      final mergedEnv = _mergeEnv(baseEnv, expandedEnv);

      final resolvedExecutable =
          await _resolveExecutable(executable, mergedEnv) ?? executable;
      final effectiveCwd = options.cwd ?? defaultCwd;
      final runInShell =
          Platform.isWindows &&
          (resolvedExecutable.toLowerCase().endsWith('.cmd') ||
              resolvedExecutable.toLowerCase().endsWith('.bat'));

      final process = await Process.start(
        resolvedExecutable,
        expandedArgs,
        workingDirectory: effectiveCwd,
        environment: mergedEnv,
        includeParentEnvironment: false,
        runInShell: runInShell,
      );

      return _LocalHostProcess(
        process,
        cleanupTempDir,
        tempFilePaths: Map.unmodifiable(tempFilePaths),
      );
    } on PluginHostException {
      await cleanupTempDir();
      rethrow;
    } on ProcessException catch (error) {
      await cleanupTempDir();
      throw PluginHostException(
        code: 'PROCESS_START_FAILED',
        message: 'Failed to spawn "$executable": ${error.message}',
        details: {
          'executable': executable,
          if (error.errorCode != 0) 'osErrorCode': error.errorCode,
        },
      );
    } on Object catch (error) {
      await cleanupTempDir();
      throw PluginHostException(
        code: 'PROCESS_START_FAILED',
        message: 'Failed to spawn "$executable": $error',
      );
    }
  }

  @override
  Future<String> readText(String path) async {
    try {
      return await File(path).readAsString();
    } on PathNotFoundException catch (error) {
      throw PluginHostException(
        code: 'ENOENT',
        message: 'File not found: $path (${error.message})',
      );
    } on FileSystemException catch (error) {
      throw _mapFsError(error, path);
    }
  }

  @override
  Future<void> writeText(String path, String content) async {
    try {
      await File(path).writeAsString(content, flush: true);
    } on FileSystemException catch (error) {
      throw _mapFsError(error, path);
    }
  }

  @override
  Future<bool> exists(String path) async =>
      await FileSystemEntity.type(path, followLinks: false) !=
      FileSystemEntityType.notFound;

  @override
  Future<List<PluginDirEntry>> listDir(String path) async {
    try {
      final entries = <PluginDirEntry>[];
      await for (final entity in Directory(path).list(followLinks: false)) {
        final type = switch (entity) {
          Directory() => 'directory',
          File() => 'file',
          Link() => 'symlink',
          _ => 'other',
        };
        entries.add(
          PluginDirEntry(name: p.basename(entity.path), path: entity.path, type: type),
        );
      }
      entries.sort((a, b) => a.name.compareTo(b.name));
      return entries;
    } on PathNotFoundException catch (error) {
      throw PluginHostException(
        code: 'ENOENT',
        message: 'Directory not found: $path (${error.message})',
      );
    } on FileSystemException catch (error) {
      throw _mapFsError(error, path);
    }
  }

  @override
  Future<PluginFileStat> stat(String path) async {
    final linkType = await FileSystemEntity.type(path, followLinks: false);
    if (linkType == FileSystemEntityType.notFound) {
      return const PluginFileStat(exists: false);
    }
    final st = await FileStat.stat(path);
    final type = switch (linkType) {
      FileSystemEntityType.link => 'symlink',
      FileSystemEntityType.file => 'file',
      FileSystemEntityType.directory => 'directory',
      _ => 'other',
    };
    return PluginFileStat(
      exists: true,
      type: type,
      size: st.size,
      mtimeMs: st.modified.millisecondsSinceEpoch,
    );
  }

  @override
  Future<void> mkdir(String path, {bool recursive = false}) async {
    try {
      await Directory(path).create(recursive: recursive);
    } on FileSystemException catch (error) {
      throw _mapFsError(error, path);
    }
  }

  @override
  Future<void> remove(String path, {bool recursive = false}) async {
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      throw PluginHostException(
        code: 'ENOENT',
        message: 'Path not found: $path',
      );
    }
    try {
      switch (type) {
        case FileSystemEntityType.directory:
          await Directory(path).delete(recursive: recursive);
        case FileSystemEntityType.link:
          await Link(path).delete();
        case FileSystemEntityType.file:
        default:
          await File(path).delete();
      }
    } on FileSystemException catch (error) {
      throw _mapFsError(error, path);
    }
  }

  static Map<String, String> _mergeEnv(
    Map<String, String> base,
    Map<String, String> overlay,
  ) {
    if (overlay.isEmpty) return base;
    if (!Platform.isWindows) {
      return {...base, ...overlay};
    }
    // Preserve Windows case-insensitive environment keys.
    final result = <String, String>{...base};
    final lowerToOriginal = <String, String>{
      for (final key in result.keys) key.toLowerCase(): key,
    };
    for (final entry in overlay.entries) {
      final existingKey = lowerToOriginal[entry.key.toLowerCase()];
      if (existingKey != null && existingKey != entry.key) {
        result.remove(existingKey);
      }
      result[entry.key] = entry.value;
      lowerToOriginal[entry.key.toLowerCase()] = entry.key;
    }
    return result;
  }

  static Future<String?> _resolveExecutable(
    String executable,
    Map<String, String> env,
  ) async {
    final hasSeparator = executable.contains('/') || executable.contains('\\');
    if (hasSeparator) {
      final abs = p.normalize(p.absolute(executable));
      return await _isExecutableFile(abs) ? abs : null;
    }

    final pathVar = _lookupEnvCaseInsensitive(env, 'PATH') ?? '';
    final sep = Platform.isWindows ? ';' : ':';
    final dirs = pathVar.split(sep).where((d) => d.trim().isNotEmpty);
    final extensions = Platform.isWindows
        ? (_lookupEnvCaseInsensitive(env, 'PATHEXT') ?? '.COM;.EXE;.BAT;.CMD')
              .split(';')
              .where((e) => e.trim().isNotEmpty)
              .toList()
        : const <String>[''];

    final hasKnownExt =
        Platform.isWindows &&
        extensions.any(
          (ext) => executable.toLowerCase().endsWith(ext.toLowerCase()),
        );

    for (final dir in dirs) {
      final candidates = Platform.isWindows && !hasKnownExt
          ? [for (final ext in extensions) p.join(dir, '$executable$ext')]
          : [p.join(dir, executable)];
      for (final candidate in candidates) {
        if (await _isExecutableFile(candidate)) {
          return p.normalize(p.absolute(candidate));
        }
      }
    }
    return null;
  }

  static Future<bool> _isExecutableFile(String candidate) async {
    final stat = await FileStat.stat(candidate);
    if (stat.type != FileSystemEntityType.file) return false;
    if (Platform.isWindows) return true;
    return (stat.mode & 0x49) != 0; // 0o111: any execute bit
  }

  static String? _lookupEnvCaseInsensitive(
    Map<String, String> env,
    String name,
  ) {
    if (env.containsKey(name)) return env[name];
    final lower = name.toLowerCase();
    for (final entry in env.entries) {
      if (entry.key.toLowerCase() == lower) return entry.value;
    }
    return null;
  }

  static PluginHostException _mapFsError(FileSystemException error, String path) {
    final errno = error.osError?.errorCode;
    final isNotFound =
        error is PathNotFoundException ||
        (!Platform.isWindows && errno == 2) ||
        (Platform.isWindows && (errno == 2 || errno == 3));
    return PluginHostException(
      code: isNotFound ? 'ENOENT' : 'FS_ERROR',
      message: '${error.message}: $path',
      details: {
        'path': path,
        'osErrorCode': ?errno,
      },
    );
  }
}

class _LocalHostProcess implements PluginHostProcess {
  _LocalHostProcess(
    this._process,
    this._cleanupTempFiles, {
    required this.tempFilePaths,
  }) {
    unawaited(_process.stdin.done.catchError((Object _) {}));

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

  final Process _process;
  final Future<void> Function() _cleanupTempFiles;
  Future<void>? _cleanupFlight;
  Future<void> _stdinChain = Future<void>.value();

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
  int? get pid => _process.pid;

  @override
  Stream<String> get stdout => _stdoutController.stream;

  @override
  Stream<String> get stderr => _stderrController.stream;

  @override
  Future<int> get exitCode => _exitCode.future;

  Future<void> _runCleanupOnce() => _cleanupFlight ??= _cleanupTempFiles();

  Future<void> _enqueueStdin(Future<void> Function() action) {
    final next = _stdinChain.then((_) => action());
    _stdinChain = next.catchError((Object _) {});
    return next;
  }

  @override
  Future<void> write(String data) {
    if (_exited) {
      return Future.error(
        const PluginHostException(
          code: 'PROCESS_EXITED',
          message: 'Cannot write to stdin: child process has already exited.',
        ),
      );
    }
    if (_stdinClosed) {
      return Future.error(
        const PluginHostException(
          code: 'STDIN_CLOSED',
          message: 'Cannot write to stdin: stdin pipe is already closed.',
        ),
      );
    }
    return _enqueueStdin(() async {
      if (_exited) {
        throw const PluginHostException(
          code: 'PROCESS_EXITED',
          message: 'Cannot write to stdin: child process has already exited.',
        );
      }
      try {
        _process.stdin.add(utf8.encode(data));
        await _process.stdin.flush();
      } on Object catch (error) {
        throw PluginHostException(
          code: 'STDIN_WRITE_FAILED',
          message: 'Failed writing to child process stdin: $error',
        );
      }
    });
  }

  @override
  Future<void> closeStdin() {
    if (_stdinClosed) return _stdinChain;
    _stdinClosed = true;
    return _enqueueStdin(() async {
      try {
        await _process.stdin.close();
      } on Object {
        // Pipe may already be closed if process exited concurrently.
      }
    });
  }

  @override
  Future<void> kill([String signal = 'SIGTERM']) async {
    if (_exited) return;
    final parsed = switch (signal.trim().toUpperCase()) {
      'SIGKILL' || 'KILL' => ProcessSignal.sigkill,
      'SIGINT' || 'INT' => ProcessSignal.sigint,
      'SIGHUP' || 'HUP' => ProcessSignal.sighup,
      _ => ProcessSignal.sigterm,
    };
    _process.kill(parsed);
  }
}
