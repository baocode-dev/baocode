import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:bao_agent/bao_agent.dart' show AgentPaths, isSafeId, randomId;
import 'package:path/path.dart' as p;

import '../claude/claude_environment.dart';
import '../claude/claude_sessions.dart';
import '../claude/claude_settings_file.dart';
import '../claude/claude_release.dart';
import '../files/browse.dart';
import '../files/ide_file.dart';
import '../files/local_files.dart';
import '../files/recursive_watch.dart';
import '../git/git_runner.dart';
import '../platform/app_paths.dart';
import '../platform/machine_platform.dart';
import '../protocol.dart';
import '../rpc/resumable_channel.dart';
import '../rpc/rpc_error.dart';
import '../rpc/rpc_peer.dart';
import '../search/local_search.dart';
import 'server_lsp.dart';
import 'server_claude.dart';
import 'server_cli.dart';
import 'server_mux.dart';
import 'server_plugins.dart';
import 'server_pty.dart';
import 'server_review.dart';
import 'server_skills.dart';
import 'server_streams.dart';
import 'server_tcp.dart';
import 'server_tools.dart';
import 'remote_lsp_registry.dart';
import '../platform/process_tree.dart';
import '../platform/windows_executable.dart';

/// Params as a map, whatever came.
Map<String, Object?> paramsOf(Object? params) => switch (params) {
  final Map map => map.cast<String, Object?>(),
  _ => const {},
};

/// The server's side of a connection: everything a remote project needs
/// of this machine, answered over [peer]. Each process it starts (Claude
/// Code, language servers, terminals, commands) is its own to end: all of
/// them go with [shutdown], which the connection ending calls (a session's
/// connection: see ServerSession).
class RemoteServer {
  RemoteServer(
    this.peer, {
    required this.dataDir,
    this.version = '',
    String? cliExecutable,
    String? sessionId,
    this.lspUnlinkedTimeout = defaultLspUnlinkedTimeout,
    int? muxPort,
    String? muxToken,
    void Function(String message)? log,
  }) : _log = log ?? ((_) {}),
       _sessionId = sessionId ?? 'direct-$pid-${randomId(6)}' {
    _sessionIndexDir = prepareSessionIndexDir(dataDir, log: _log);
    if (_sessionIndexDir != null) {
      _indexCacheOwners.add(this);
      if (ClaudeSessions.indexCacheDir == null) {
        ClaudeSessions.indexCacheDir = _sessionIndexDir;
        _ownsGlobalIndexCacheDir = true;
      }
    }
    _lspRegistry = RemoteLspRegistry(
      file: File(p.join(dataDir, 'lsp-processes.json')),
      sessionId: _sessionId,
      log: _log,
    );
    unawaited(_lspRegistry.reapDeadOrphans());
    _streams = ServerStreams(peer);
    _cli = ServerCli(
      peer,
      directory: p.join(dataDir, 'remote-cli'),
      executable: cliExecutable,
    );
    ServerReview(peer, checkpoints: p.join(dataDir, 'checkpoints'));
    _pty = ServerPty(
      peer,
      log: _log,
      claudeDirectory: () => _claude.commandDirectory(),
      cli: _cli,
    );
    _tcp = ServerTcp(peer);
    _lsp = ServerLsp(
      peer,
      _streams,
      installRoot: p.join(dataDir, 'lsp', 'servers'),
    );
    _claude = ServerClaude(
      peer,
      _streams,
      managed: ManagedClaude(p.join(dataDir, 'claude')),
      platform: ClaudeRelease.platformOf(currentPlatform()),
    );
    _plugins = ServerPlugins(
      peer,
      _streams,
      dataDir: dataDir,
      platform: currentPlatform(),
    );
    _tools = ServerTools(peer, dataDir: dataDir);
    _register();
    if (muxPort != null) {
      _tcp.setMuxMode(true);
      final mux = _mux = ServerMux(
        pty: _pty,
        tcp: _tcp,
        attachProcess: attachProcessMux,
        token: muxToken,
        log: _log,
      );
      _muxReady = mux.start(requestedPort: muxPort).then<void>((_) {});
    }
    unawaited(peer.done.then((_) => shutdown()));
  }

  final RpcPeer peer;

  /// Where the server keeps its state: `~/.baocode-server/data`.
  final String dataDir;

  /// How long language server processes stay alive while the SSH client is
  /// unlinked before the daemon hibernates them (terminals and agents keep the
  /// full 3-hour [ServerSession.defaultGrace]).
  static const defaultLspUnlinkedTimeout = Duration(seconds: 90);

  /// Upper clamp applied to client-supplied `claude/readRaw` `maxBytes` so a
  /// buggy or hostile request cannot force an unbounded tail buffer allocation.
  static const maxClaudeReadRawBytes = 64 * 1024 * 1024;

  /// Active [RemoteServer] instances with a valid per-instance index directory,
  /// used to keep [ClaudeSessions.indexCacheDir] clean across multi-instance
  /// lifecycles without leaking deleted temp dirs between tests.
  static final List<RemoteServer> _indexCacheOwners = [];

  /// Where per-session binary turn indexes (`.idx` / `.txt.gz`) are persisted
  /// under [dataDir], or `null` if directory setup failed and paging degraded
  /// to in-memory indexing.
  String? get sessionIndexDir => _sessionIndexDir;

  /// Creates and validates `<dataDir>/session-index` for persistent
  /// [ClaudeSessions.indexCacheDir] storage, returning `null` on failure so
  /// server startup degrades gracefully instead of crashing.
  static String? prepareSessionIndexDir(
    String dataDir, {
    void Function(String message)? log,
  }) {
    if (dataDir.trim().isEmpty) return null;
    try {
      final base = p.normalize(p.absolute(dataDir));
      final dir = p.normalize(p.join(base, 'session-index'));
      if (!p.isWithin(base, dir)) {
        log?.call('ignoring unsafe session-index path: $dir');
        return null;
      }
      Directory(dir).createSync(recursive: true);
      return dir;
    } on Object catch (error) {
      log?.call('failed to prepare session-index cache dir: $error');
      return null;
    }
  }

  /// The build of the server, said in [RemoteHello.version].
  final String version;
  final Duration lspUnlinkedTimeout;
  final String _sessionId;
  final void Function(String message) _log;
  late final String? _sessionIndexDir;
  bool _ownsGlobalIndexCacheDir = false;
  late final RemoteLspRegistry _lspRegistry;
  late final ServerStreams _streams;
  late final ServerCli _cli;
  late final ServerPty _pty;
  late final ServerTcp _tcp;
  ServerMux? _mux;
  Future<void>? _muxReady;
  late final ServerLsp _lsp;
  late final ServerClaude _claude;
  late final ServerPlugins _plugins;
  late final ServerTools _tools;
  late final ServerSkills _skills = ServerSkills();
  final Map<String, LocalFiles> _files = {};
  final Map<int, _ServerProcess> _processes = {};
  ResumableChannel? _channel;
  StreamSubscription<bool>? _linkSub;
  Timer? _lspUnlinkedTimer;
  int _nextProcess = 0;
  Future<void>? _shutdown;

  /// Binds the underlying [ResumableChannel] so watch streams coalesce while
  /// unlinked, TCP / process outputs apply backpressure before hitting
  /// [ResumableChannel.maxUnlinked], and unlinked sessions hibernate heavy
  /// language servers after [lspUnlinkedTimeout].
  void attachChannel(ResumableChannel channel) {
    _channel?.removeDrainListener(_resumeProcesses);
    unawaited(_linkSub?.cancel());
    _lspUnlinkedTimer?.cancel();
    _lspUnlinkedTimer = null;
    _channel = channel;
    channel.addDrainListener(_resumeProcesses);
    _streams.attachChannel(channel);
    _tcp.attachChannel(channel);
    _onLinkChanged(channel.linked);
    _linkSub = channel.linkChanges.listen(_onLinkChanged);
  }

  void _onLinkChanged(bool up) {
    if (_shutdown != null) return;
    unawaited(_lspRegistry.setLinked(up));
    if (up) {
      _lspUnlinkedTimer?.cancel();
      _lspUnlinkedTimer = null;
      return;
    }
    if (_lspUnlinkedTimer != null) return;
    _lspUnlinkedTimer = Timer(lspUnlinkedTimeout, () {
      _lspUnlinkedTimer = null;
      if (_shutdown != null || (_channel?.linked ?? false)) return;
      unawaited(_hibernateUnlinkedLspProcesses());
    });
  }

  Future<void> _hibernateUnlinkedLspProcesses() async {
    final lspProcesses = [
      for (final process in _processes.values)
        if (process.role == 'lsp') process,
    ];
    if (lspProcesses.isEmpty) return;
    _log(
      'hibernating ${lspProcesses.length} LSP process(es) after '
      '${lspUnlinkedTimeout.inSeconds}s unlinked',
    );
    await Future.wait([
      for (final process in lspProcesses) process.stop(reason: 'idle_unlinked'),
    ]);
  }

  void _resumeProcesses() {
    for (final process in [..._processes.values]) {
      process.maybeResume();
    }
  }

  void _register() {
    final handlers = peer.handlers;
    handlers[RemoteProtocol.initialize] = (_, _) async {
      await muxReady;
      return hello().toJson();
    };
    handlers[RemoteProtocol.shutdown] = (_, _) async {
      // Answered first, then gone.
      Timer.run(() => unawaited(shutdown()));
      return null;
    };

    // Files.
    handlers[RemoteProtocol.fsList] = (params, _) async {
      final args = paramsOf(params);
      final files = await _filesOf(args).list(args['path'] as String);
      // Without `links: true`, stay a 3-tuple: shipped clients match that
      // length exactly and drop anything longer. Old servers ignore `links`.
      final links = args['links'] == true;
      return [
        for (final file in files)
          [
            file.path,
            file.name,
            file.isDirectory,
            if (links) ...[
              file.isSymbolicLink,
              file.linkTarget,
              file.linkBroken,
            ],
          ],
      ];
    };
    handlers[RemoteProtocol.fsRead] = (params, _) {
      final args = paramsOf(params);
      return _filesOf(args)
          .read(args['path'] as String, force: args['force'] == true);
    };
    handlers[RemoteProtocol.fsReadEncoded] = (params, _) async {
      final args = paramsOf(params);
      final decoded = await _filesOf(args).readEncoded(
        args['path'] as String,
        force: args['force'] == true,
        encoding: args['encoding'] as String?,
        defaultEncoding: args['defaultEncoding'] as String? ?? 'utf8',
        autoGuess: args['autoGuess'] != false,
      );
      return {
        'text': decoded.text,
        'encoding': decoded.encoding,
        'guessed': decoded.guessed,
      };
    };
    handlers[RemoteProtocol.fsWrite] = (params, _) async {
      final args = paramsOf(params);
      await _filesOf(args).write(
        args['path'] as String,
        args['text'] as String,
        expectedText: args['expectedText'] as String?,
      );
      return null;
    };
    handlers[RemoteProtocol.fsWriteEncoded] = (params, _) async {
      final args = paramsOf(params);
      await _filesOf(args).writeEncoded(
        args['path'] as String,
        args['text'] as String,
        expectedText: args['expectedText'] as String?,
        encoding: args['encoding'] as String?,
      );
      return null;
    };
    handlers[RemoteProtocol.fsCreate] = (params, _) async {
      final args = paramsOf(params);
      await _filesOf(args)
          .create(args['path'] as String, directory: args['directory'] == true);
      return null;
    };
    handlers[RemoteProtocol.fsRename] = (params, _) async {
      final args = paramsOf(params);
      await _filesOf(args).rename(args['from'] as String, args['to'] as String);
      return null;
    };
    handlers[RemoteProtocol.fsCopy] = (params, _) async {
      final args = paramsOf(params);
      await _filesOf(args).copy(args['from'] as String, args['to'] as String);
      return null;
    };
    handlers[RemoteProtocol.fsDelete] = (params, _) async {
      final args = paramsOf(params);
      await _filesOf(args).delete(args['path'] as String);
      return null;
    };
    handlers[RemoteProtocol.fsWriteBytes] = (params, _) async {
      final args = paramsOf(params);
      await _filesOf(args)
          .writeBytes(args['path'] as String, decodeBytes(args['data']));
      return null;
    };
    handlers[RemoteProtocol.fsAppendBytes] = (params, _) async {
      final args = paramsOf(params);
      await _filesOf(args).appendBytes(
        args['path'] as String,
        args['offset'] as int,
        decodeBytes(args['data']),
      );
      return null;
    };
    handlers[RemoteProtocol.fsReadBytes] = (params, _) async =>
        encodeBytes(await readFileBytes(paramsOf(params)['path'] as String));
    handlers[RemoteProtocol.fsReadRange] = (params, _) async {
      final args = paramsOf(params);
      final range = await readFileRange(
        args['path'] as String,
        args['offset'] as int,
        args['length'] as int,
      );
      return {'data': encodeBytes(range.bytes), 'size': range.size};
    };
    handlers[RemoteProtocol.fsSize] = (params, _) async {
      final args = paramsOf(params);
      return sizeOfFiles(
        (args['paths'] as List).cast<String>(),
        limit: args['limit'] as int?,
      );
    };
    handlers[RemoteProtocol.fsWalk] = (params, _) async {
      final args = paramsOf(params);
      final listing = await walkProjectFiles(args['root'] as String, {
        ...?(args['excluded'] as List?)?.cast<String>(),
      }, args['limit'] as int? ?? 50000);
      return {'paths': listing.paths, 'truncated': listing.truncated};
    };
    handlers[RemoteProtocol.fsWatch] = (params, _) {
      final args = paramsOf(params);
      final path = args['path'] as String;
      if (args['recursive'] != true) {
        return _streams.open(
          watchDirectory(path).map((_) => null),
          coalesce: FlagStreamCoalescer(),
        );
      }
      final excluded = {...?(args['excluded'] as List?)?.cast<String>()};
      return _streams.open(
        watchRecursively(
          path,
          skip: (dir) => _skipWatchDirectory(dir, excluded),
          onLimit: _log,
        ).map((event) => [event.path, event.change.index]),
        coalesce: TreeWatchCoalescer(),
      );
    };
    handlers[RemoteProtocol.fsStat] = (params, _) async {
      final path = paramsOf(params)['path'] as String;
      return switch (await FileSystemEntity.type(path)) {
        FileSystemEntityType.file => 'file',
        FileSystemEntityType.directory => 'directory',
        FileSystemEntityType.notFound => null,
        _ => 'other',
      };
    };
    handlers[RemoteProtocol.fsEntries] = (params, _) async {
      final path = paramsOf(params)['path'] as String;
      try {
        return [
          await for (final entity in Directory(path).list())
            p.basename(entity.path),
        ];
      } on FileSystemException {
        return const <String>[];
      }
    };
    handlers[RemoteProtocol.fsRoots] = (_, _) => [
      for (final root in browseRoots()) root.toJson(),
    ];
    handlers[RemoteProtocol.fsBrowse] = (params, _) async => [
      for (final entry in await browseDirectory(
        paramsOf(params)['path'] as String,
      ))
        entry.toJson(),
    ];
    handlers[RemoteProtocol.fsRealPath] = (params, _) async {
      final path = AppPaths.expandHome(paramsOf(params)['path'] as String);
      final absolute = p.normalize(p.absolute(path));
      try {
        return await Directory(absolute).resolveSymbolicLinks();
      } on FileSystemException {
        throw IdeFileNotFoundException(absolute);
      }
    };

    // Search and Git.
    handlers[RemoteProtocol.searchText] = (params, _) {
      final args = paramsOf(params);
      return _streams.open(
        searchText(
          args['root'] as String,
          textQueryFromJson(paramsOf(args['query'])),
        ).map(searchItemToJson),
      );
    };
    handlers[RemoteProtocol.gitRun] = (params, _) async {
      final args = paramsOf(params);
      final output = await runGit(
        (args['arguments'] as List).cast<String>(),
        workingDirectory: args['cwd'] as String,
        limit: args['limit'] as int?,
        stdin: args['stdin'] as String?,
        environment: (args['environment'] as Map?)?.cast<String, String>(),
      );
      return {
        'exitCode': output.exitCode,
        'stdout': output.stdout,
        'stderr': output.stderr,
        if (output.truncated) 'truncated': true,
      };
    };
    handlers[RemoteProtocol.gitWatch] = (params, _) => _streams.open(
      watchRepositoryRecursively(paramsOf(params)['root'] as String),
      coalesce: GitWatchCoalescer(),
    );

    // Processes.
    handlers[RemoteProtocol.processStart] = (params, _) async {
      final args = paramsOf(params);
      final role = args['role'] as String?;
      final serverId = args['serverId'] as String?;
      final cwd = args['cwd'] as String?;
      final environment = await _environment(args);
      final executable = _executable(args, environment);
      if (role == 'lsp' && cwd != null) {
        await _lspRegistry.reapConflicting(
          serverId: serverId ?? p.basename(executable),
          cwd: cwd,
        );
      }
      final process = await Process.start(
        executable,
        (args['arguments'] as List? ?? const []).cast<String>(),
        workingDirectory: cwd,
        environment: environment,
        includeParentEnvironment: args['login'] != true,
      );
      trackManagedChildProcess(process.pid);
      if (role == 'lsp' && cwd != null) {
        unawaited(
          _lspRegistry.register(
            processPid: process.pid,
            serverId: serverId ?? p.basename(executable),
            cwd: cwd,
            executable: executable,
          ),
        );
      }
      return _track(process, role: role);
    };
    handlers[RemoteProtocol.processRun] = (params, call) async {
      final args = paramsOf(params);
      final environment = await _environment(args);
      final process = await Process.start(
        _executable(args, environment),
        (args['arguments'] as List? ?? const []).cast<String>(),
        workingDirectory: args['cwd'] as String?,
        environment: environment,
        includeParentEnvironment: args['login'] != true,
      );
      trackManagedChildProcess(process.pid);
      unawaited(
        call.cancelled.then(
          (_) => stopProcessTree(
            process.pid,
            exited: process.exitCode.then<void>((_) {}),
            useIsolate: false,
          ),
        ),
      );
      final stdout = process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      final stderr = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      process.stdin.done.then<void>((_) {}, onError: (Object _) {});
      if (args['stdin'] case final String input) {
        process.stdin.add(utf8.encode(input));
      }
      unawaited(process.stdin.close().catchError((Object _) {}));
      return {
        'exitCode': await process.exitCode,
        'stdout': await stdout,
        'stderr': await stderr,
      };
    };
    handlers[RemoteProtocol.processWrite] = (params, _) {
      final args = paramsOf(params);
      _processes[args['id']]?.write(decodeBytes(args['data']));
      return null;
    };
    handlers[RemoteProtocol.processCloseStdin] = (params, _) async {
      await _processes[paramsOf(params)['id']]?.closeStdin();
      return null;
    };
    handlers[RemoteProtocol.processKill] = (params, _) {
      final args = paramsOf(params);
      _processes[args['id']]?.kill(force: args['force'] == true);
      return null;
    };

    // Claude Code.
    handlers[RemoteProtocol.claudeLocate] = (_, _) async =>
        (await _claude.locate()).executable;
    handlers[RemoteProtocol.claudeStart] = (params, _) async {
      final args = paramsOf(params);
      final cwd = args['cwd'] as String;
      if (args['core'] == 'builtin') {
        if (!Directory(cwd).existsSync()) {
          throw IdeFileNotFoundException(cwd);
        }
        return _track(
          await ServerClaude.startBuiltin(
            cwd: cwd,
            arguments: (args['arguments'] as List).cast<String>(),
            settings: (args['settings'] as Map?)?.cast<String, Object?>(),
            cleared: (args['cleared'] as List? ?? const []).cast<String>(),
            environment:
                (args['environment'] as Map?)?.cast<String, String>() ??
                const {},
          ),
        );
      }
      final cli = await _claude.locate();
      if (!Directory(cwd).existsSync()) {
        throw IdeFileNotFoundException(cwd);
      }
      // A key goes in a file only the user reads (in memory where there is
      // a place for it), never the command line.
      final environment = {
        ...cli.environment,
        for (final name in (args['cleared'] as List? ?? const []))
          name as String: '',
        ...?(args['environment'] as Map?)?.cast<String, String>(),
        ...ClaudeEnvironment.stateDirectory(cli.environment),
      };
      final arguments = ServerClaude.argumentsFor(
        (args['arguments'] as List).cast<String>(),
        root: ServerClaude.runsAsRoot,
        environment: environment,
      );
      final settings = switch (args['settings']) {
        final Map settings => await ClaudeSettingsFile.write(
          settings.cast<String, Object?>(),
        ),
        _ => null,
      };
      final Process process;
      try {
        process = await Process.start(
          cli.executable,
          [
            ...arguments,
            if (settings != null) ...['--settings', settings],
          ],
          workingDirectory: cwd,
          environment: environment,
          includeParentEnvironment: false,
        );
        trackManagedChildProcess(process.pid);
      } on Object {
        if (settings != null) await ClaudeSettingsFile.delete(settings);
        rethrow;
      }
      if (settings != null) {
        unawaited(
          process.exitCode.then((_) => ClaudeSettingsFile.delete(settings)),
        );
      }
      return _track(process);
    };
    handlers[RemoteProtocol.claudeProjects] = (_, _) async => [
      for (final project in await _sessions.projects()) project.toJson(),
    ];
    handlers[RemoteProtocol.claudeRead] = (params, _) async {
      final args = paramsOf(params);
      final path = args['path'] as String;
      // Whole, as to a client before pages.
      if (args['turns'] case final int turns) {
        final page = await ClaudeSessions.readPage(
          path,
          turns: turns,
          before: args['before'] as String?,
          until: args['until'] as String?,
          bytes: args['bytes'] as int? ?? ClaudeSessions.pageBytes,
          maxSingleTurnBytes:
              args['maxSingleTurnBytes'] as int? ?? ClaudeSessions.maxTurnBytes,
          indexDir: _sessionIndexDir,
          useIndexCache: _sessionIndexDir != null,
        );
        return page.toJson();
      }
      return ClaudeSessions.read(path);
    };
    handlers[RemoteProtocol.claudeGoal] = (params, _) =>
        _sessions.goal(paramsOf(params)['id'] as String);
    handlers[RemoteProtocol.claudeDelete] = (params, _) async {
      final id = paramsOf(params)['id'] as String;
      var linked = const <String, List<String>>{};
      try {
        final found = await _sessions.linkedPluginSessions(id);
        if (found.isNotEmpty) {
          linked = {
            for (final MapEntry(:key, :value) in found.entries)
              key: value.toList(),
          };
        }
      } on Object {
        // The conversation goes all the same; `_sessions.delete` still checks id.
      }
      await _sessions.delete(id);
      return linked.isEmpty ? null : {'linkedPlugins': linked};
    };
    handlers[RemoteProtocol.claudeFork] = (params, _) {
      final args = paramsOf(params);
      return _sessions.fork(
        args['id'] as String,
        args['into'] as String,
        before: args['before'] as String?,
        title: args['title'] as String?,
      );
    };
    handlers[RemoteProtocol.claudeUsageOffBy] = (_, _) async {
      const setting = ClaudeEnvironment.essentialTrafficVariable;
      final value = (await ClaudeEnvironment.of())[setting];
      return value == null || value.isEmpty ? null : setting;
    };
    handlers[RemoteProtocol.claudeStageSkills] = (params, _) =>
        _skills.stage(paramsOf(params));
    handlers[RemoteProtocol.claudeReadRaw] = (params, _) async {
      final args = paramsOf(params);
      final (cwd, sessionId) = _requireSessionTarget(args);
      final rawMaxBytes = args['maxBytes'];
      int? maxBytes;
      if (rawMaxBytes != null) {
        if (rawMaxBytes is! int || rawMaxBytes <= 0) {
          throw const RemoteException(
            'maxBytes must be a positive integer',
            code: RpcError.invalidParams,
          );
        }
        maxBytes = math.min(rawMaxBytes, maxClaudeReadRawBytes);
      }
      final path = await _claudeSessionFile(cwd, sessionId);
      final raw = await ClaudeSessions.readRawTail(path, maxBytes: maxBytes);
      if (raw == null) return null;
      return {
        'file': path,
        'text': raw.text,
        if (raw.truncated) 'truncated': true,
      };
    };
    handlers[RemoteProtocol.claudeAppend] = (params, _) async {
      final args = paramsOf(params);
      final (cwd, sessionId) = _requireSessionTarget(args);
      final rawLines = args['lines'];
      if (rawLines is! List || rawLines.any((item) => item is! String)) {
        throw const RemoteException(
          'lines must be a list of strings',
          code: RpcError.invalidParams,
        );
      }
      final lines = rawLines.cast<String>();
      final replace = args['replace'] == true;
      final path = await _claudeSessionFile(cwd, sessionId);
      if (lines.isEmpty && !replace) return {'file': path};
      final buffer = StringBuffer();
      for (final line in lines) {
        buffer.write(line);
        if (!line.endsWith('\n')) buffer.write('\n');
      }
      final payload = buffer.toString();
      final file = File(path);
      await file.parent.create(recursive: true);
      if (replace) {
        final temp = File('$path.$pid.${randomId(6)}.tmp');
        try {
          await temp.writeAsString(payload, flush: true);
          if (Platform.isWindows && await file.exists()) await file.delete();
          await temp.rename(path);
        } on Object {
          try {
            if (await temp.exists()) await temp.delete();
          } on FileSystemException {
            // Best-effort cleanup.
          }
          rethrow;
        }
      } else {
        await file.writeAsString(payload, mode: FileMode.append, flush: true);
      }
      return {'file': path};
    };
  }

  static (String, String) _requireSessionTarget(Map<String, Object?> args) {
    final cwd = args['cwd'];
    final sessionId = args['sessionId'];
    if (cwd is! String || cwd.isEmpty) {
      throw const RemoteException(
        'cwd is required',
        code: RpcError.invalidParams,
      );
    }
    if (sessionId is! String || !isSafeId(sessionId)) {
      throw const RemoteException(
        'Invalid sessionId',
        code: RpcError.invalidParams,
      );
    }
    return (cwd, sessionId);
  }

  Future<String> _claudeSessionFile(String cwd, String sessionId) async {
    final env = await ClaudeEnvironment.of();
    final paths = AgentPaths.from({
      ...env,
      ...ClaudeEnvironment.stateDirectory(env),
    });
    final direct = paths.sessionFile(cwd, sessionId);
    if (await File(direct).exists()) return direct;
    return paths.findSession(sessionId) ?? direct;
  }

  ClaudeSessions get _sessions =>
      ClaudeSessions(cacheFile: p.join(dataDir, 'claude-sessions.json'));

  LocalFiles _filesOf(Map<String, Object?> args) {
    final root = args['root'] as String;
    return _files[root] ??= LocalFiles(root);
  }

  /// Whether a directory should be skipped during recursive tree watching:
  /// explicit [excluded] names, CMake build directories, and Rust/Maven
  /// build-output `target/` directories (avoiding inotify exhaustion and build
  /// I/O storms without hiding unrelated source folders named `target`).
  static bool _skipWatchDirectory(String dir, Set<String> excluded) {
    final name = p.basename(dir);
    if (excluded.contains(name)) return true;
    final lower = name.toLowerCase();
    if (lower.startsWith('cmake-build-')) return true;
    if (lower == 'target') {
      bool exists(String path) =>
          FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;
      if (exists(p.join(dir, 'CACHEDIR.TAG')) ||
          exists(p.join(dir, '.rustc_info.json')) ||
          exists(p.join(dir, 'debug')) ||
          exists(p.join(dir, 'release')) ||
          exists(p.join(dir, 'classes'))) {
        return true;
      }
      final parent = p.dirname(dir);
      if (exists(p.join(parent, 'Cargo.toml')) ||
          exists(p.join(parent, 'pom.xml')) ||
          exists(p.join(parent, 'build.sbt'))) {
        return true;
      }
    }
    return false;
  }

  /// A process's environment: the login shell's under [args]' own when it
  /// asks for it (`login`), else the server's with them.
  Future<Map<String, String>?> _environment(Map<String, Object?> args) async {
    final overlay = (args['environment'] as Map?)?.cast<String, String>();
    if (args['login'] != true) return overlay;
    return {...await ClaudeEnvironment.of(), ...?overlay};
  }

  /// The executable [args] name, found as `cmd.exe` would on Windows (see
  /// [windowsExecutable]) in the [environment] it runs in.
  static String _executable(
    Map<String, Object?> args,
    Map<String, String>? environment,
  ) {
    final executable = args['executable'] as String;
    if (!Platform.isWindows) return executable;
    return windowsExecutable(executable, {
      if (args['login'] != true) ...Platform.environment,
      ...?environment,
    });
  }

  Map<String, Object?> _track(Process process, {String? role}) {
    final id = ++_nextProcess;
    _processes[id] = _ServerProcess(
      peer,
      id,
      process,
      () {
        _processes.remove(id);
        if (role == 'lsp') unawaited(_lspRegistry.unregister(process.pid));
      },
      role: role,
      channel: () => _channel,
    );
    return {'id': id, 'pid': process.pid};
  }

  /// Bound loopback port of the optional binary mux server (`--mux-port`).
  int? get muxPort => _mux?.port;

  /// Bearer token required for the optional binary mux server.
  String? get muxToken => _mux?.token;

  /// Completes once the optional binary mux server is bound and listening.
  Future<void> get muxReady => _muxReady ?? Future.value();

  /// Attaches a raw binary mux stream to active process [id], bypassing
  /// Base64 JSON-RPC output notifications. Returns null if [id] is not running.
  ProcMuxAttachment? attachProcessMux(
    int id, {
    required void Function(int fd, List<int> data) onOutput,
    required void Function(int code) onExit,
    void Function()? onDetach,
  }) {
    final process = _processes[id];
    if (process == null) return null;
    final previousDetach = process._muxOnDetach;
    process._muxOnOutput = onOutput;
    process._muxOnExit = onExit;
    process._muxOnDetach = onDetach;
    previousDetach?.call();
    process.maybeResume();
    return ProcMuxAttachment._(process, onOutput: onOutput, onExit: onExit);
  }

  RemoteHello hello() => RemoteHello(
    protocol: RemoteProtocol.version,
    version: version,
    platform: currentPlatform(),
    pid: pid,
    home: AppPaths.home(Platform.environment),
    dataDir: dataDir,
    muxPort: _mux?.port,
    muxToken: _mux?.token,
  );

  /// This machine, as mason names it.
  static RemotePlatform currentPlatform() => machinePlatform();

  /// Ends every process the server started (politely, then killed),
  /// closes its streams and listeners: once, however often asked.
  Future<void> shutdown() => _shutdown ??= () async {
    _lspUnlinkedTimer?.cancel();
    _lspUnlinkedTimer = null;
    unawaited(_linkSub?.cancel());
    _linkSub = null;
    _channel?.removeDrainListener(_resumeProcesses);
    _channel = null;
    await Future.wait([
      if (_mux case final mux?) mux.close(),
      for (final process in [..._processes.values]) process.stop(),
      _pty.stopAll(),
      _streams.closeAll(),
      _tcp.closeAll(),
      _lsp.cancelAll(),
      _plugins.dispose(),
      _tools.dispose(),
      _cli.close(),
      _skills.dispose(),
    ]);
    await _lspRegistry.clearSession();
    _indexCacheOwners.remove(this);
    if (_ownsGlobalIndexCacheDir &&
        ClaudeSessions.indexCacheDir == _sessionIndexDir) {
      _ownsGlobalIndexCacheDir = false;
      if (_indexCacheOwners.isNotEmpty) {
        final nextOwner = _indexCacheOwners.first;
        ClaudeSessions.indexCacheDir = nextOwner._sessionIndexDir;
        nextOwner._ownsGlobalIndexCacheDir = true;
      } else {
        ClaudeSessions.indexCacheDir = null;
      }
    }
    peer.close();
  }();
}

/// A process the server started for the app: its output as
/// [RemoteProtocol.processOutput], its end as [RemoteProtocol.processExit].
class _ServerProcess {
  _ServerProcess(
    this._peer,
    this.id,
    this._process,
    this._gone, {
    this.role,
    required ResumableChannel? Function() channel,
  }) : _getChannel = channel {
    _process.stdin.done.then<void>((_) {}, onError: (Object _) {});
    // Their ends, known from the start: a stream may close before the
    // exit is seen.
    _outSub = _process.stdout.listen((data) => _send(1, data));
    _errSub = _process.stderr.listen((data) => _send(2, data));
    final out = _outSub.asFuture<void>().catchError((Object _) {});
    final err = _errSub.asFuture<void>().catchError((Object _) {});
    unawaited(() async {
      final code = await _process.exitCode;
      // Its last output first (unless already paused under extreme unlinked
      // backpressure, in which case let the short timeout bound waiting).
      if (_paused && (_getChannel()?.linked ?? true)) maybeResume();
      await Future.wait([out, err])
          .timeout(const Duration(seconds: 2), onTimeout: () => const []);
      _gone();
      _exited.complete();
      final onExit = _muxOnExit;
      final onDetach = _muxOnDetach;
      _muxOnOutput = null;
      _muxOnExit = null;
      _muxOnDetach = null;
      if (onExit != null) {
        onExit(code);
      } else {
        onDetach?.call();
      }
      _peer.notify(RemoteProtocol.processExit, {
        'id': id,
        'code': code,
        if (_stopReason != null) 'reason': _stopReason,
      });
    }());
  }

  /// Backpressure watermarks on [ResumableChannel.unackedLength]:
  /// - while linked: pause stdout/stderr reads above 32 MB so a slow jump host
  ///   cannot accumulate >128 MB unacked and trigger instant overflow on drop;
  /// - while unlinked: let background agents run freely up to 128 MB, then
  ///   pause before hitting the 256 MB [ResumableChannel.maxUnlinked] ceiling.
  static const linkedHighWatermark = 32 << 20;
  static const unlinkedHighWatermark = 128 << 20;
  static const resumeLowWatermark = 16 << 20;

  final RpcPeer _peer;
  final int id;
  final String? role;
  final Process _process;
  final void Function() _gone;
  final ResumableChannel? Function() _getChannel;
  final Completer<void> _exited = Completer();
  late final StreamSubscription<List<int>> _outSub;
  late final StreamSubscription<List<int>> _errSub;
  bool _stdinClosed = false;
  bool _paused = false;
  String? _stopReason;
  void Function(int fd, List<int> data)? _muxOnOutput;
  void Function(int code)? _muxOnExit;
  void Function()? _muxOnDetach;

  void _send(int fd, List<int> data) {
    if (_muxOnOutput case final onOutput?) {
      onOutput(fd, data);
      return;
    }
    _peer.notify(RemoteProtocol.processOutput, {
      'id': id,
      'fd': fd,
      'data': encodeBytes(data),
    });
    _maybePause();
  }

  void _maybePause() {
    if (_paused) return;
    final channel = _getChannel();
    if (channel == null) return;
    final limit = channel.linked ? linkedHighWatermark : unlinkedHighWatermark;
    if (channel.unackedLength >= limit) {
      _paused = true;
      _outSub.pause();
      _errSub.pause();
    }
  }

  void maybeResume() {
    if (!_paused) return;
    final channel = _getChannel();
    if (channel != null &&
        (!channel.linked || channel.unackedLength > resumeLowWatermark)) {
      return;
    }
    _paused = false;
    _outSub.resume();
    _errSub.resume();
  }

  void write(List<int> data) {
    if (_stdinClosed) return;
    try {
      _process.stdin.add(data);
    } on StateError {
      // Closed: its exit follows.
    }
  }

  Future<void> closeStdin() async {
    if (_stdinClosed) return;
    _stdinClosed = true;
    try {
      await _process.stdin.close();
    } on Object {
      // Gone already.
    }
  }

  void kill({bool force = false}) {
    // Snapshot and signal descendants before closing stdin so EOF-triggered
    // self-exit cannot race against child discovery.
    killProcessTree(
      _process.pid,
      force ? ProcessSignal.sigkill : ProcessSignal.sigterm,
    );
    unawaited(closeStdin());
  }

  Future<void> stop({
    Duration timeout = const Duration(seconds: 2),
    String? reason,
  }) async {
    if (_exited.isCompleted) return;
    if (reason != null) _stopReason ??= reason;
    await stopProcessTree(
      _process.pid,
      exited: _exited.future,
      timeout: timeout,
      useIsolate: false,
      onSignaled: () => unawaited(closeStdin()),
    );
  }
}

/// Active raw binary mux attachment to a running process in [RemoteServer].
class ProcMuxAttachment {
  ProcMuxAttachment._(
    this._process, {
    required this._onOutput,
    required this._onExit,
  });

  final _ServerProcess _process;
  final void Function(int fd, List<int> data) _onOutput;
  final void Function(int code) _onExit;
  bool _detached = false;

  void write(List<int> data) => _process.write(data);
  Future<void> closeStdin() => _process.closeStdin();
  void kill({bool force = false}) => _process.kill(force: force);

  /// Detaches this mux stream without killing the underlying process.
  void detach() {
    if (_detached) return;
    _detached = true;
    if (identical(_process._muxOnOutput, _onOutput)) {
      _process._muxOnOutput = null;
    }
    if (identical(_process._muxOnExit, _onExit)) {
      _process._muxOnExit = null;
      _process._muxOnDetach = null;
    }
  }
}
