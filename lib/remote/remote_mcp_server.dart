import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:bao_agent/bao_agent.dart'
    show BashTool, checkBashAutoAllow, windowsDrivePath;
import 'package:bao_remote/acp.dart' show McpHandler;
import 'package:bao_remote/client.dart'
    show
        BaoBashRelease,
        RemoteBashInfo,
        RemoteClient,
        RemoteException,
        RemoteTaskUpdate,
        RpcCancelled,
        RpcClosed,
        RpcError;
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;

import '../kernel/plugins/plugin_claude_transport.dart'
    show
        RemoteMcpCallResult,
        RemoteMcpCallStart,
        RemotePermissionDecision,
        RemoteWorkspaceHostCallbacks;
import '../network/network_proxy_io.dart';
import 'port_forwards.dart';
import 'remote_command_proxy.dart';
import 'remote_location.dart';

/// Builds the system-prompt instructions injected into a locally running
/// desktop plugin whose project lives on a remote SSH/WSL host.
String remoteWorkspaceInstructions({
  required String host,
  required String remoteCwd,
  String? os,
  String? arch,
  String? shellNote,
  List<String> extraDirectories = const [],
  bool localToolsEnabled = false,
  String? dropsFolder,
}) {
  final hostLabel = RemoteLocation.hostName(host);
  final transport = RemoteLocation.reachedBy(host);
  final platform = switch ((os?.trim(), arch?.trim())) {
    (final o?, final a?) when o.isNotEmpty && a.isNotEmpty => ' ($o/$a)',
    (final o?, _) when o.isNotEmpty => ' ($o)',
    _ => '',
  };
  final isWin = os == 'win';
  final drops =
      dropsFolder ??
      (isWin
          ? r'%USERPROFILE%\AppData\Local\Temp\baocode-drops'
          : '/tmp/baocode-drops');
  final exampleSep = isWin && !remoteCwd.contains('/') ? r'\' : '/';
  final exampleBase = remoteCwd.endsWith('/') || remoteCwd.endsWith(r'\')
      ? remoteCwd
      : '$remoteCwd$exampleSep';

  final lines = <String>[
    '# Remote Workspace',
    'This project lives on $hostLabel$platform over $transport at `$remoteCwd`.',
    'Your local plugin working directory is an empty isolated scratch folder '
        'on the user\'s desktop. NEVER use built-in local file, shell, or '
        'search tools on this project.',
    'Always use the `${RemoteMcpServer.serverName}` MCP server tools '
        '(`Read`, `Edit`, `Write`, `Bash`, `TaskStop`) for every operation on '
        '$hostLabel — including reading `SKILL.md` files listed under '
        '`# Skills`, uploaded files in `$drops` (RemoteDrops), and handoff '
        'transcripts.',
    'For long-running commands or dev servers, call `Bash` with '
        '`run_in_background: true`: it returns a `task_id` and `output_file` '
        'immediately. Inspect `output_file` with `Read` to check output and '
        'call `TaskStop` to stop it (MCP does not automatically notify you '
        'when a background task exits).',
    'When citing files in replies, use their remote paths (for example '
        '`${exampleBase}path/to/file`) so clickable links open over $transport.',
  ];
  if (isWin) {
    lines.add(
      'The remote host runs Windows: use Windows paths (such as `C:/...` or '
      r'`C:\...`) when addressing files there.',
    );
  }
  final trimmedNote = shellNote?.trim();
  if (trimmedNote != null && trimmedNote.isNotEmpty) {
    lines.add(trimmedNote);
  }
  final cleanedExtras = [
    for (final dir in extraDirectories)
      if (dir.trim().isNotEmpty) dir.trim(),
  ];
  if (cleanedExtras.isNotEmpty) {
    lines.add(
      'Additional remote workspace directories (NOT passed as local '
      'additional directories — access them via the '
      '`${RemoteMcpServer.serverName}` MCP tools):\n'
      '${cleanedExtras.map((d) => '- `$d`').join('\n')}',
    );
  }
  if (localToolsEnabled && !RemoteLocation.isWsl(host)) {
    lines.add(
      'The `local_run`, `local_push`, `local_pull`, and `port_forward` tools '
      'act on the user\'s local desktop, NOT on $hostLabel.',
    );
  }
  return lines.join('\n\n');
}

/// Desktop in-process internal MCP server (`remote`) exposing `Read`, `Edit`,
/// `Write`, `Bash` (with `run_in_background`), and `TaskStop` over an existing
/// [RemoteClient] session, aligned with `bao_agent`'s built-in toolset.
///
/// Mounted on the desktop `McpHttpServer` only for locally executed agent
/// plugins operating on a remote SSH/WSL workspace; never exposed to remote
/// Claude Code CLI or built-in `bao_agent` sessions.
class RemoteMcpServer {
  RemoteMcpServer({
    required this.host,
    required this.remoteCwd,
    required this.sessionId,
    required this.client,
    this.extraDirectories = const [],
    this.localToolsEnabled = false,
    this.commandProxy,
    this._shellNote,
    this.dropsFolder,
    this.onShellNoteChanged,
    this._portForwards,
    HttpClient Function()? httpClientFactory,
    this.manifestUrl,
    this.allowInsecureHttp = false,
    this.bashUploadChunkBytes = 256 * 1024,
    this.downloadTimeout = const Duration(seconds: 60),
    this.maxBashDownloadBytes = 64 * 1024 * 1024,
    this._callbacks,
  }) : _trackedCwd = remoteCwd,
       _httpClientFactory = httpClientFactory ?? _defaultHttpClient {
    _taskUpdateSub = client.toolTaskUpdates.listen(
      _onTaskUpdate,
      onError: (Object _) {},
    );
  }

  static const serverName = 'remote';
  static const serverInfoName = 'baocode-remote';
  static const serverVersion = '1.0.0';
  static const defaultProtocolVersion = '2024-11-05';
  static const defaultBashTimeoutMs = 120000;
  static const maxBashTimeoutMs = 600000;
  static const defaultReadLimit = 2000;
  static const _maxManifestBytes = 1024 * 1024;
  static const _maxErrorChars = 1000;

  static int get defaultBackgroundTimeoutMs =>
      BashTool.defaultBackgroundTimeout.inMilliseconds;
  static int get maxBackgroundTimeoutMs =>
      BashTool.maxBackgroundTimeout.inMilliseconds;

  static const _planEditBlockedMessage =
      'Plan mode is active; remote file edits are blocked. '
      'Switch permission mode to edit files.';

  final String host;
  final String remoteCwd;
  final String sessionId;
  final RemoteClient client;
  final List<String> extraDirectories;
  final bool localToolsEnabled;
  final RemoteCommandProxy? commandProxy;
  final String? dropsFolder;
  final void Function(String? note)? onShellNoteChanged;
  final PortForwards? _portForwards;
  final HttpClient Function() _httpClientFactory;
  final Uri? manifestUrl;
  final bool allowInsecureHttp;
  final int bashUploadChunkBytes;
  final Duration downloadTimeout;
  final int maxBashDownloadBytes;

  RemoteWorkspaceHostCallbacks? _callbacks;
  String _trackedCwd;
  String? _shellNote;
  RemoteBashInfo? _bashInfo;
  bool _bashEnsured = false;
  Future<void>? _ensuringBash;
  bool _closed = false;
  Future<void>? _closing;
  final Completer<void> _closedCompleter = Completer<void>();
  StreamSubscription<RemoteTaskUpdate>? _taskUpdateSub;

  final Set<String> _alwaysAllowed = {};
  final Set<Completer<void>> _activeCancels = {};
  final Map<Object, Completer<void>> _cancelsById = {};
  int _callCounter = 0;

  static HttpClient _defaultHttpClient() => HttpClient()
    ..userAgent = 'baocode-ide'
    ..findProxy = NetworkProxy.instance.findProxy;

  String get _hostLabel => RemoteLocation.hostName(host);
  bool get _isWindows => client.hello?.platform.os == 'win';

  /// Latest shell note reported by the remote host (e.g. `Shell.baoBashNote`).
  String? get shellNote => _shellNote;

  /// Latest shell info returned by `tool/ensureBash` or `tool/installBash`.
  RemoteBashInfo? get bashInfo => _bashInfo;

  /// Whether [close] has been invoked.
  bool get isClosed => _closed;

  /// MCP `initialize.result.instructions` describing the remote workspace.
  String get serverInstructions => remoteWorkspaceInstructions(
    host: host,
    remoteCwd: remoteCwd,
    os: client.hello?.platform.os,
    arch: client.hello?.platform.arch,
    shellNote: _shellNote,
    extraDirectories: extraDirectories,
    localToolsEnabled: localToolsEnabled,
    dropsFolder: dropsFolder,
  );

  /// Binds [callbacks] from `PluginClaudeTransport` and returns the
  /// [McpHandler] entry point.
  McpHandler attach(RemoteWorkspaceHostCallbacks callbacks) {
    _callbacks = callbacks;
    return handle;
  }

  void _onTaskUpdate(RemoteTaskUpdate update) {
    if (_closed || update.sessionId != sessionId) return;
    final chunk = update.outputChunk;
    if (chunk != null && chunk.isNotEmpty) {
      _noticePorts(chunk);
    }
  }

  void _noticePorts(String text) {
    if (text.isEmpty || RemoteLocation.isWsl(host)) return;
    try {
      (_portForwards ?? PortForwards.instance).notice(host, text);
    } on Object catch (error) {
      debugPrint(
        'PortForwards.notice failed for $host: ${_sanitizeError(error)}',
      );
    }
  }

  /// Ensures BaoCode Bash is prepared on Windows remote hosts, falling back to
  /// desktop download + SHA-256 verification + `tool/installBash` upload when
  /// the remote host cannot reach `dl.baocode.dev`.
  ///
  /// No-op on POSIX hosts. Concurrent calls share a single in-flight future.
  Future<void> ensureRemoteBash() {
    if (!_isWindows || _bashEnsured || _closed) return Future.value();
    return _ensuringBash ??= _runEnsureBash().whenComplete(() {
      _ensuringBash = null;
    });
  }

  Future<void> _runEnsureBash() async {
    try {
      final info = await client.toolEnsureBash(
        allowDownload: true,
        manifestUrl: manifestUrl?.toString(),
        cancel: _closedCompleter.future,
      );
      if (info == null) return;
      _applyBashInfo(info);
      if (info.needsUpload && !_closed) {
        final arch = info.arch ?? client.hello?.platform.arch;
        if (arch != null && (arch == 'x64' || arch == 'arm64')) {
          await _downloadAndInstallBash(arch);
        }
      }
    } on Object catch (error) {
      debugPrint('Remote ensureBash failed on $host: ${_sanitizeError(error)}');
    } finally {
      _bashEnsured = true;
    }
  }

  void _applyBashInfo(RemoteBashInfo info) {
    _bashInfo = info;
    if (info.note != _shellNote) {
      _shellNote = info.note;
      onShellNoteChanged?.call(info.note);
    }
  }

  Future<void> _downloadAndInstallBash(String arch) async {
    final indexUri = manifestUrl ?? BaoBashRelease.latestUrl;
    if (!_isAllowedDownloadUrl(indexUri)) return;
    final Object? manifestJson;
    try {
      final raw = await _downloadBytes(indexUri, maxBytes: _maxManifestBytes);
      manifestJson = jsonDecode(utf8.decode(raw));
    } on Object catch (error) {
      debugPrint(
        'Desktop bash-exe manifest fetch failed for $host: '
        '${_sanitizeError(error)}',
      );
      return;
    }
    if (_closed) return;
    final release = BaoBashRelease.parse(manifestJson, arch);
    if (release == null ||
        !BaoBashRelease.isSafeVersion(release.version) ||
        !_isAllowedDownloadUrl(release.url) ||
        release.size <= 0 ||
        release.size > maxBashDownloadBytes) {
      return;
    }
    final Uint8List gzipped;
    try {
      gzipped = await _downloadBytes(release.url, maxBytes: release.size);
    } on Object catch (error) {
      debugPrint(
        'Desktop bash-exe download failed for $host: ${_sanitizeError(error)}',
      );
      return;
    }
    if (_closed || gzipped.length != release.size) return;
    final expectedSha = release.sha256.toLowerCase();
    final actualSha = await Isolate.run(
      () => crypto.sha256.convert(gzipped).toString(),
    );
    if (_closed || actualSha != expectedSha) {
      debugPrint('Desktop bash-exe SHA-256 mismatch for $host.');
      return;
    }
    try {
      final installed = await client.toolInstallBash(
        version: release.version,
        sha256: expectedSha,
        gzippedBytes: gzipped,
        unpackedSize: release.unpacked,
        chunkSize: bashUploadChunkBytes,
        cancel: _closedCompleter.future,
      );
      if (installed != null) {
        _applyBashInfo(installed);
      }
    } on Object catch (error) {
      debugPrint(
        'Remote bash-exe upload failed for $host: ${_sanitizeError(error)}',
      );
    }
  }

  bool _isAllowedDownloadUrl(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    final schemeOk =
        scheme == 'https' || (allowInsecureHttp && scheme == 'http');
    return schemeOk && uri.host.isNotEmpty && uri.userInfo.isEmpty;
  }

  Future<Uint8List> _downloadBytes(Uri uri, {required int maxBytes}) async {
    if (_closed) throw const RpcCancelled();
    final http = _httpClientFactory()..connectionTimeout = downloadTimeout;
    var done = false;
    unawaited(
      _closedCompleter.future.then((_) {
        if (!done) http.close(force: true);
      }),
    );
    try {
      var current = uri;
      for (var hops = 0; hops < 5; hops++) {
        final request = await http.getUrl(current).timeout(downloadTimeout);
        request.followRedirects = false;
        final response = await request.close().timeout(downloadTimeout);
        if (response.isRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>().catchError((Object _) {});
          if (location == null || location.isEmpty) {
            throw HttpException('Redirect missing Location', uri: current);
          }
          current = current.resolve(location);
          if (!_isAllowedDownloadUrl(current)) {
            throw const FormatException('Redirect URL is not permitted.');
          }
          continue;
        }
        if (response.statusCode != HttpStatus.ok) {
          await response.drain<void>().catchError((Object _) {});
          throw HttpException('HTTP ${response.statusCode}', uri: current);
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk in response.timeout(downloadTimeout)) {
          if (_closed) throw const RpcCancelled();
          if (builder.length + chunk.length > maxBytes) {
            throw StateError('Download exceeded $maxBytes byte limit.');
          }
          builder.add(chunk);
        }
        return builder.takeBytes();
      }
      throw HttpException('Too many redirects', uri: uri);
    } finally {
      done = true;
      http.close(force: true);
    }
  }

  /// Cancels all in-flight foreground remote tool calls (e.g. on turn
  /// interrupt). Detached `Bash(run_in_background: true)` tasks are unaffected.
  void cancelActive() {
    for (final cancel in List<Completer<void>>.of(_activeCancels)) {
      if (!cancel.isCompleted) cancel.complete();
    }
  }

  /// Idempotently cancels active calls, unsubscribes from background task
  /// updates, and closes the remote tool session (killing background tasks).
  Future<void> close() => _closing ??= () async {
    _closed = true;
    if (!_closedCompleter.isCompleted) _closedCompleter.complete();
    cancelActive();
    final sub = _taskUpdateSub;
    _taskUpdateSub = null;
    if (sub != null) {
      await sub.cancel().catchError((Object _) {});
    }
    if (client.peer.isClosed) return;
    try {
      await client.toolCloseSession(sessionId);
    } on Object catch (error) {
      debugPrint(
        'Remote toolCloseSession failed for $sessionId: '
        '${_sanitizeError(error)}',
      );
    }
  }();

  /// Handles one MCP JSON-RPC message; never throws uncaught.
  Future<Map<String, Object?>?> handle(Map<String, Object?> message) async {
    final hasId = message.containsKey('id');
    final id = message['id'];
    try {
      final method = message['method'];
      final rawParams = message['params'];
      if (method == 'notifications/cancelled') {
        if (rawParams is Map) {
          final requestId = rawParams['requestId'];
          final cancel = requestId == null ? null : _cancelsById[requestId];
          if (cancel != null && !cancel.isCompleted) cancel.complete();
        }
        return null;
      }
      if (!hasId || (method is String && method.startsWith('notifications/'))) {
        return null;
      }
      if (method is! String) {
        return _rpcError(
          id,
          -32600,
          'Invalid Request: method must be a string.',
        );
      }
      if (rawParams != null && rawParams is! Map) {
        return _rpcError(
          id,
          RpcError.invalidParams,
          'Invalid params: expected an object.',
        );
      }
      final params = rawParams == null
          ? const <String, Object?>{}
          : (rawParams as Map).cast<String, Object?>();

      switch (method) {
        case 'initialize':
          return _ok(id, {
            'protocolVersion': params['protocolVersion'] is String
                ? params['protocolVersion']
                : defaultProtocolVersion,
            'capabilities': const {'tools': <String, Object?>{}},
            'serverInfo': const {
              'name': serverInfoName,
              'version': serverVersion,
            },
            'instructions': serverInstructions,
          });
        case 'ping':
          return _ok(id, const <String, Object?>{});
        case 'tools/list':
          return _ok(id, {'tools': _toolDefinitions()});
        case 'tools/call':
          return await _handleToolCall(id, params);
        default:
          return _rpcError(
            id,
            RpcError.methodNotFound,
            'Method not found: $method',
          );
      }
    } on Object catch (error) {
      if (!hasId) return null;
      return _rpcError(id, RpcError.internalError, _sanitizeError(error));
    }
  }

  List<Map<String, Object?>> _toolDefinitions() {
    final hostLabel = _hostLabel;
    final noteSuffix = switch (_shellNote?.trim()) {
      final note? when note.isNotEmpty => ' $note',
      _ => '',
    };
    final bgDefault = defaultBackgroundTimeoutMs;
    final bgMax = maxBackgroundTimeoutMs;
    return [
      {
        'name': 'Read',
        'description':
            'Read a file on the remote host `$hostLabel`. Relative paths '
            'resolve against `$remoteCwd` (`~` expands to the remote home '
            'directory). Returns 1-based line-numbered text (default limit '
            '$defaultReadLimit lines; what follows the tab is the file\'s '
            'text). Supports images (PNG, JPEG, GIF, WebP), PDF files (pass '
            '`pages`, e.g. `"1-5"`), and Jupyter notebooks (`.ipynb`).',
        'annotations': const {
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': const {
          'type': 'object',
          'properties': {
            'file_path': {
              'type': 'string',
              'description':
                  'Path to the file on the remote host (absolute, `~`-prefixed, '
                  'or relative to the remote working directory).',
            },
            'offset': {
              'type': 'integer',
              'description': '1-based starting line number.',
            },
            'limit': {
              'type': 'integer',
              'description':
                  'Maximum number of lines to return '
                  '(default $defaultReadLimit).',
            },
            'pages': {
              'type': 'string',
              'description': 'PDF page range to read (e.g. `"1-5"`).',
            },
          },
          'required': ['file_path'],
        },
      },
      {
        'name': 'Edit',
        'description':
            'Changes a file on the remote host `$hostLabel` by swapping one '
            'exact piece of its text for another. Relative paths resolve '
            'against `$remoteCwd` (`~` expands to the remote home directory). '
            'Read the file first with `Read` in this session: editing an '
            'unread or externally modified file is refused. `old_string` must '
            'match the file exactly (excluding the line number and tab from '
            '`Read`) and occur once unless `replace_all` is true. Preserves '
            'line endings and encoding. Prefer `Write` for creating new files '
            'or rewriting a file whole.',
        'annotations': const {
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': false,
          'openWorldHint': false,
        },
        'inputSchema': const {
          'type': 'object',
          'properties': {
            'file_path': {
              'type': 'string',
              'description':
                  'Path to the file on the remote host (absolute, `~`-prefixed, '
                  'or relative to the remote working directory).',
            },
            'old_string': {
              'type': 'string',
              'description': 'The text there now, exactly.',
            },
            'new_string': {
              'type': 'string',
              'description': 'The text to put in its place (must differ from `old_string`).',
            },
            'replace_all': {
              'type': 'boolean',
              'default': false,
              'description':
                  'Change every place `old_string` is found, not just one.',
            },
          },
          'required': ['file_path', 'old_string', 'new_string'],
        },
      },
      {
        'name': 'Write',
        'description':
            'Writes a whole file on the remote host `$hostLabel`: creates it '
            '(including missing parent directories), or replaces all of an '
            'existing file\'s content. Relative paths resolve against '
            '`$remoteCwd` (`~` expands to the remote home directory). An '
            'existing file must have been read with `Read` first in this '
            'session (refused if unread or modified externally); preserves '
            'line endings and encoding on overwrite. Use `Edit` to change part '
            'of a file; `Write` is for new files or full rewrites.',
        'annotations': const {
          'readOnlyHint': false,
          'destructiveHint': true,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': const {
          'type': 'object',
          'properties': {
            'file_path': {
              'type': 'string',
              'description':
                  'Path to the file on the remote host (absolute, `~`-prefixed, '
                  'or relative to the remote working directory).',
            },
            'content': {
              'type': 'string',
              'description': 'All that the file is to hold.',
            },
          },
          'required': ['file_path', 'content'],
        },
      },
      {
        'name': 'Bash',
        'description':
            'Runs a shell command on the remote host `$hostLabel` (initial '
            'working directory `$remoteCwd`) and returns what it printed. '
            'Foreground calls persist the working directory across calls '
            'unless `cwd` is passed for a one-off override. `timeout` is in '
            'milliseconds ($defaultBashTimeoutMs default, max '
            '$maxBashTimeoutMs in the foreground). Set '
            '`run_in_background: true` to start a command detached across '
            'turns (does not change persistent `cwd`; `timeout` defaults to '
            '$bgDefault ms, max $bgMax ms): it returns immediately with '
            '`task_id` and `output_file`. Read `output_file` with `Read` to '
            'inspect output and stop it with `TaskStop` — MCP does not '
            'automatically notify you when a background task ends. On Windows '
            'hosts, BaoCode Bash (with built-in Unix tools such as `rg`, '
            '`grep`, `sed`, `awk`, `find`, `jq`, `tar`, `diff`, and coreutils) '
            'is provisioned automatically when available. Output is truncated '
            'to 30,000 characters per stream.$noteSuffix',
        'annotations': const {
          'readOnlyHint': false,
          'destructiveHint': true,
          'idempotentHint': false,
          'openWorldHint': true,
        },
        'inputSchema': {
          'type': 'object',
          'properties': {
            'command': const {
              'type': 'string',
              'description': 'The command to run on the remote host.',
            },
            'description': const {
              'type': 'string',
              'description':
                  'What the command does, in 5 to 10 words: shown to the user.',
            },
            'timeout': {
              'type': 'integer',
              'description':
                  'Timeout in milliseconds (default $defaultBashTimeoutMs, max '
                  '$maxBashTimeoutMs foreground; default $bgDefault, max '
                  '$bgMax when `run_in_background` is true).',
            },
            'run_in_background': {
              'type': 'boolean',
              'description':
                  'Start detached and return immediately with `task_id` and '
                  '`output_file`. Read `output_file` with `Read` and stop with '
                  '`TaskStop` (MCP does not automatically notify you on exit). '
                  '`timeout` defaults to $bgDefault ms (max $bgMax ms).',
            },
            'cwd': const {
              'type': 'string',
              'description':
                  'Optional one-off working directory on the remote host '
                  '(does not change the session\'s persistent cwd).',
            },
          },
          'required': const ['command'],
        },
      },
      {
        'name': 'TaskStop',
        'description':
            'Stops a running background `Bash` task on the remote host '
            '`$hostLabel` by its `task_id` (or alias `shell_id`) and says '
            'whether it was stopped.',
        'annotations': const {
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': const {
          'type': 'object',
          'properties': {
            'task_id': {
              'type': 'string',
              'description': 'The ID of the task to stop.',
            },
            'shell_id': {
              'type': 'string',
              'description': 'Older alias of `task_id`.',
            },
          },
        },
      },
    ];
  }

  Future<Map<String, Object?>> _handleToolCall(
    Object? id,
    Map<String, Object?> params,
  ) async {
    final name = params['name'];
    if (name is! String || name.isEmpty) {
      return _toolError(id, 'Missing required tool name.');
    }
    final rawArgs = params['arguments'];
    if (rawArgs != null && rawArgs is! Map) {
      return _toolError(id, 'Tool arguments must be an object.');
    }
    final args = rawArgs == null
        ? const <String, Object?>{}
        : (rawArgs as Map).cast<String, Object?>();

    if (!const {'Read', 'Edit', 'Write', 'Bash', 'TaskStop'}.contains(name)) {
      return _toolError(id, 'Unknown remote tool: $name.');
    }
    if (_closed) {
      return _toolError(id, 'Remote session is closed.');
    }

    final meta = params['_meta'];
    final callId = switch (meta) {
      {'claudecode/toolUseId': final String s} when s.isNotEmpty => s,
      {'toolUseId': final String s} when s.isNotEmpty => s,
      _ => 'remote-${++_callCounter}',
    };

    switch (name) {
      case 'Read':
        return _callRead(id, callId, args);
      case 'Edit':
        return _callEdit(id, callId, args);
      case 'Write':
        return _callWrite(id, callId, args);
      case 'Bash':
        return _callBash(id, callId, args);
      case 'TaskStop':
        return _callTaskStop(id, callId, args);
      default:
        return _toolError(id, 'Unknown remote tool: $name.');
    }
  }

  Future<Map<String, Object?>> _callBash(
    Object? id,
    String callId,
    Map<String, Object?> args,
  ) async {
    final rawCommand = args['command'];
    if (rawCommand is! String || rawCommand.trim().isEmpty) {
      return _toolError(id, 'Missing required parameter `command`.');
    }
    final rawDescription = args['description'];
    if (rawDescription != null && rawDescription is! String) {
      return _toolError(id, 'Parameter `description` must be a string.');
    }
    final rawRunInBackground = args['run_in_background'];
    if (rawRunInBackground != null && rawRunInBackground is! bool) {
      return _toolError(id, 'Parameter `run_in_background` must be a boolean.');
    }
    final runInBackground = (rawRunInBackground as bool?) ?? false;
    final defaultTimeout = runInBackground
        ? defaultBackgroundTimeoutMs
        : defaultBashTimeoutMs;
    final maxTimeout = runInBackground
        ? maxBackgroundTimeoutMs
        : maxBashTimeoutMs;

    final rawTimeout = args['timeout'];
    int? timeoutMs;
    if (rawTimeout != null) {
      if (rawTimeout is! num || rawTimeout.isNaN || rawTimeout <= 0) {
        return _toolError(
          id,
          'Parameter `timeout` must be a positive number of milliseconds.',
        );
      }
      timeoutMs = rawTimeout.isInfinite
          ? maxTimeout
          : rawTimeout.round().clamp(1, maxTimeout);
    }
    final rawCwd = args['cwd'];
    if (rawCwd != null && rawCwd is! String) {
      return _toolError(id, 'Parameter `cwd` must be a string.');
    }
    final explicitCwd = (rawCwd as String?)?.trim();
    final workdir = explicitCwd != null && explicitCwd.isNotEmpty
        ? explicitCwd
        : null;
    final description = rawDescription as String?;

    // Omit default `run_in_background: false` so canonical input matches plugin
    // tool events that omit the optional parameter.
    final input = <String, Object?>{
      'command': rawCommand,
      'description': ?description,
      'timeout': ?timeoutMs,
      if (runInBackground) 'run_in_background': true,
      'cwd': ?workdir,
    };
    final promptDescription = switch ((description, workdir)) {
      (final d?, final w?) when d.trim().isNotEmpty => '${d.trim()} (cwd: $w)',
      (_, final w?) => 'cwd: $w',
      (final d?, null) => d,
      (null, null) => null,
    };
    final promptInput = <String, Object?>{
      'command': rawCommand,
      'description': ?promptDescription,
      if (runInBackground) 'run_in_background': true,
      'cwd': ?workdir,
    };

    return _runTracked(
      id: id,
      callId: callId,
      toolName: 'Bash',
      input: input,
      body: (cancel) async {
        final denial = await _authorizeBash(
          command: rawCommand,
          workdir: workdir,
          promptInput: promptInput,
          callId: callId,
          cancel: cancel,
        );
        if (cancel.isCompleted || _closed) {
          return _cancelledResult(
            callId: callId,
            toolName: 'Bash',
            input: input,
          );
        }
        if (denial != null) {
          return _errorResult(
            callId: callId,
            toolName: 'Bash',
            input: input,
            message: denial,
          );
        }

        if (_isWindows && !_bashEnsured) {
          await Future.any<void>([
            ensureRemoteBash(),
            runInBackground ? _closedCompleter.future : cancel.future,
          ]);
          if (_closed || (!runInBackground && cancel.isCompleted)) {
            return _cancelledResult(
              callId: callId,
              toolName: 'Bash',
              input: input,
            );
          }
        }

        // Detached background tasks do not bind to foreground turn
        // `cancelActive()`; they stay alive across turns until `TaskStop`,
        // timeout, or `close()` (`_closedCompleter` + `toolCloseSession`).
        final stopped = runInBackground
            ? _closedCompleter.future
            : cancel.future;
        var command = rawCommand;
        if (commandProxy case final proxy?) {
          command = await proxy.rewrite(
            rawCommand,
            workdir == null ? _trackedCwd : _resolveRemotePath(workdir),
            stopped,
          );
          if (_closed || (!runInBackground && cancel.isCompleted)) {
            return _cancelledResult(
              callId: callId,
              toolName: 'Bash',
              input: input,
            );
          }
        }
        final result = await client.toolBash(
          sessionId: sessionId,
          command: command,
          cwd: remoteCwd,
          workdir: workdir,
          timeout: timeoutMs ?? defaultTimeout,
          description: description,
          runInBackground: runInBackground,
          cancel: stopped,
        );
        if (result == null) {
          return _errorResult(
            callId: callId,
            toolName: 'Bash',
            input: input,
            message:
                'The remote server on $_hostLabel does not support `Bash` '
                'yet. Reconnect to update baocode-server.',
          );
        }
        if (!runInBackground && workdir == null && result.cwd.isNotEmpty) {
          _trackedCwd = result.cwd;
        }
        final fallbackText = runInBackground && !result.isError
            ? 'Started background task ${result.taskId ?? ''} '
                  '(output file: ${result.outputFile ?? ''}). '
                  'Read it with `Read` to inspect output and stop it with '
                  '`TaskStop` (MCP does not automatically notify you when it '
                  'exits).'
            : (result.output.isNotEmpty
                  ? result.output
                  : '(Bash completed with no output)');
        final content = result.content.isNotEmpty
            ? result.content
            : <Map<String, Object?>>[
                {'type': 'text', 'text': fallbackText},
              ];
        if (!runInBackground) {
          final noticed = [
            if (result.output.isNotEmpty) result.output,
            if (result.output.isEmpty && result.stdout.isNotEmpty)
              result.stdout,
            if (result.output.isEmpty && result.stderr.isNotEmpty)
              result.stderr,
          ].join('\n');
          _noticePorts(noticed);
        }
        return RemoteMcpCallResult(
          callId: callId,
          toolName: 'Bash',
          claudeToolName: 'Bash',
          input: input,
          content: content,
          isError: result.isError,
          output: result.output.isNotEmpty
              ? result.output
              : (runInBackground && !result.isError
                    ? fallbackText
                    : result.output),
          stdout: result.stdout,
          stderr: result.stderr,
          exitCode: result.exitCode,
          interrupted: result.interrupted,
          taskId: result.taskId,
          outputFile: result.outputFile,
        );
      },
    );
  }

  Future<Map<String, Object?>> _callTaskStop(
    Object? id,
    String callId,
    Map<String, Object?> args,
  ) async {
    final rawTaskId = args['task_id'];
    if (rawTaskId != null && rawTaskId is! String) {
      return _toolError(id, 'Parameter `task_id` must be a string.');
    }
    final rawShellId = args['shell_id'];
    if (rawShellId != null && rawShellId is! String) {
      return _toolError(id, 'Parameter `shell_id` must be a string.');
    }
    final trimmedTaskId = (rawTaskId as String?)?.trim();
    final trimmedShellId = (rawShellId as String?)?.trim();
    final taskId = trimmedTaskId != null && trimmedTaskId.isNotEmpty
        ? trimmedTaskId
        : null;
    final shellId = trimmedShellId != null && trimmedShellId.isNotEmpty
        ? trimmedShellId
        : null;
    if (taskId == null && shellId == null) {
      return _toolError(id, 'task_id is required');
    }

    final input = <String, Object?>{'task_id': ?taskId, 'shell_id': ?shellId};

    return _runTracked(
      id: id,
      callId: callId,
      toolName: 'TaskStop',
      input: input,
      body: (cancel) async {
        // TaskStop is always auto-allowed (matches bao_agent TaskStopTool).
        final result = await client.toolTaskStop(
          sessionId: sessionId,
          taskId: taskId,
          shellId: shellId,
          cancel: cancel.future,
        );
        if (result == null) {
          return _errorResult(
            callId: callId,
            toolName: 'TaskStop',
            input: input,
            message:
                'The remote server on $_hostLabel does not support `TaskStop` '
                'yet. Reconnect to update baocode-server.',
          );
        }
        final resolvedId = result.taskId.isNotEmpty
            ? result.taskId
            : (taskId ?? shellId);
        final content = result.content.isNotEmpty
            ? result.content
            : <Map<String, Object?>>[
                {
                  'type': 'text',
                  'text': result.message.isNotEmpty
                      ? result.message
                      : (result.isError
                            ? 'Failed to stop task.'
                            : 'Successfully stopped task: $resolvedId'),
                },
              ];
        return RemoteMcpCallResult(
          callId: callId,
          toolName: 'TaskStop',
          claudeToolName: 'TaskStop',
          input: input,
          content: content,
          isError: result.isError,
          taskId: resolvedId,
        );
      },
    );
  }

  Future<Map<String, Object?>> _callEdit(
    Object? id,
    String callId,
    Map<String, Object?> args,
  ) async {
    final rawPath = args['file_path'];
    if (rawPath is! String || rawPath.trim().isEmpty) {
      return _toolError(id, 'Missing required parameter `file_path`.');
    }
    final oldString = args['old_string'];
    if (oldString is! String) {
      return _toolError(id, 'Missing required parameter `old_string`.');
    }
    final newString = args['new_string'];
    if (newString is! String) {
      return _toolError(id, 'Missing required parameter `new_string`.');
    }
    final rawReplaceAll = args['replace_all'];
    if (rawReplaceAll != null && rawReplaceAll is! bool) {
      return _toolError(id, 'Parameter `replace_all` must be a boolean.');
    }
    final replaceAll = (rawReplaceAll as bool?) ?? false;

    // Omit default `replace_all: false` so canonical input matches plugin tool
    // events that omit the optional parameter.
    final input = <String, Object?>{
      'file_path': rawPath,
      'old_string': oldString,
      'new_string': newString,
      if (replaceAll) 'replace_all': true,
    };
    final promptInput = <String, Object?>{
      'file_path': rawPath,
      'old_string': oldString,
      'new_string': newString,
      'replace_all': replaceAll,
    };

    return _runFileMutation(
      id: id,
      callId: callId,
      toolName: 'Edit',
      rawPath: rawPath,
      input: input,
      promptInput: promptInput,
      createdContent: newString,
      invoke: (cancel) => client.toolEdit(
        sessionId: sessionId,
        filePath: rawPath,
        oldString: oldString,
        newString: newString,
        cwd: remoteCwd,
        replaceAll: replaceAll,
        cancel: cancel,
      ),
    );
  }

  Future<Map<String, Object?>> _callWrite(
    Object? id,
    String callId,
    Map<String, Object?> args,
  ) async {
    final rawPath = args['file_path'];
    if (rawPath is! String || rawPath.trim().isEmpty) {
      return _toolError(id, 'Missing required parameter `file_path`.');
    }
    final content = args['content'];
    if (content is! String) {
      return _toolError(id, 'Missing required parameter `content`.');
    }

    final input = <String, Object?>{'file_path': rawPath, 'content': content};

    return _runFileMutation(
      id: id,
      callId: callId,
      toolName: 'Write',
      rawPath: rawPath,
      input: input,
      promptInput: input,
      createdContent: content,
      invoke: (cancel) => client.toolWrite(
        sessionId: sessionId,
        filePath: rawPath,
        content: content,
        cwd: remoteCwd,
        cancel: cancel,
      ),
    );
  }

  Future<Map<String, Object?>> _runFileMutation({
    required Object? id,
    required String callId,
    required String toolName,
    required String rawPath,
    required Map<String, Object?> input,
    required Map<String, Object?> promptInput,
    required String createdContent,
    required Future<
      ({
        List<Map<String, Object?>> content,
        String path,
        bool isError,
        bool created,
        String? originalFile,
        List<Map<String, Object?>> structuredPatch,
      })?
    >
    Function(Future<void> cancel)
    invoke,
  }) => _runTracked(
    id: id,
    callId: callId,
    toolName: toolName,
    input: input,
    body: (cancel) async {
      final denial = await _authorizeFileMutation(
        toolName: toolName,
        promptInput: promptInput,
        callId: callId,
        cancel: cancel,
      );
      if (cancel.isCompleted || _closed) {
        return _cancelledResult(
          callId: callId,
          toolName: toolName,
          input: input,
        );
      }
      if (denial != null) {
        return _errorResult(
          callId: callId,
          toolName: toolName,
          input: input,
          message: denial,
        );
      }

      final editPath = _resolveRemotePath(rawPath);
      final callbacks = _callbacks;
      if (callbacks != null) {
        try {
          await callbacks.beforeEdit(editPath);
        } on Object catch (error) {
          debugPrint(
            'Remote beforeEdit hook failed for $editPath: '
            '${_sanitizeError(error)}',
          );
        }
      }
      if (cancel.isCompleted || _closed) {
        return _cancelledResult(
          callId: callId,
          toolName: toolName,
          input: input,
        );
      }

      var succeeded = false;
      var afterPath = editPath;
      try {
        final result = await invoke(cancel.future);
        if (result == null) {
          return _errorResult(
            callId: callId,
            toolName: toolName,
            input: input,
            message:
                'The remote server on $_hostLabel does not support '
                '`$toolName` yet. Reconnect to update baocode-server.',
          );
        }
        succeeded = !result.isError;
        final resolved = result.path.isNotEmpty ? result.path : editPath;
        afterPath = resolved;
        final contentBlocks = result.content.isNotEmpty
            ? result.content
            : <Map<String, Object?>>[
                {
                  'type': 'text',
                  'text': succeeded
                      ? 'Updated $resolved.'
                      : 'Failed to update $resolved.',
                },
              ];
        return RemoteMcpCallResult(
          callId: callId,
          toolName: toolName,
          claudeToolName: toolName,
          input: input,
          content: contentBlocks,
          isError: result.isError,
          resolvedPath: resolved,
          structuredPatch: result.isError ? null : result.structuredPatch,
          originalFile: result.originalFile,
          created: result.created,
          createdContent: result.created ? createdContent : null,
        );
      } finally {
        if (succeeded && callbacks != null) {
          try {
            await callbacks.afterEdit(afterPath);
          } on Object catch (error) {
            debugPrint(
              'Remote afterEdit hook failed for $afterPath: '
              '${_sanitizeError(error)}',
            );
          }
        }
      }
    },
  );

  Future<Map<String, Object?>> _callRead(
    Object? id,
    String callId,
    Map<String, Object?> args,
  ) async {
    final rawPath = args['file_path'];
    if (rawPath is! String || rawPath.trim().isEmpty) {
      return _toolError(id, 'Missing required parameter `file_path`.');
    }
    final rawOffset = args['offset'];
    int? offset;
    if (rawOffset != null) {
      if (rawOffset is! num || rawOffset.isNaN || rawOffset.isInfinite) {
        return _toolError(id, 'Parameter `offset` must be an integer.');
      }
      offset = rawOffset.toInt();
    }
    final rawLimit = args['limit'];
    int? limit;
    if (rawLimit != null) {
      if (rawLimit is! num || rawLimit.isNaN || rawLimit.isInfinite) {
        return _toolError(id, 'Parameter `limit` must be an integer.');
      }
      limit = rawLimit.toInt();
    }
    final rawPages = args['pages'];
    if (rawPages != null && rawPages is! String) {
      return _toolError(id, 'Parameter `pages` must be a string.');
    }
    final pages = rawPages as String?;

    final input = <String, Object?>{
      'file_path': rawPath,
      'offset': ?offset,
      'limit': ?limit,
      'pages': ?pages,
    };

    return _runTracked(
      id: id,
      callId: callId,
      toolName: 'Read',
      input: input,
      body: (cancel) async {
        final result = await client.toolRead(
          sessionId: sessionId,
          filePath: rawPath,
          cwd: remoteCwd,
          offset: offset,
          limit: limit,
          pages: pages,
          cancel: cancel.future,
        );
        if (result == null) {
          return _errorResult(
            callId: callId,
            toolName: 'Read',
            input: input,
            message:
                'The remote server on $_hostLabel does not support `Read` '
                'yet. Reconnect to update baocode-server.',
          );
        }
        final resolved = result.path.isNotEmpty
            ? result.path
            : _resolveRemotePath(rawPath);
        final content = result.content.isNotEmpty
            ? result.content
            : <Map<String, Object?>>[
                {
                  'type': 'text',
                  'text': result.isError ? 'Failed to read $resolved.' : '',
                },
              ];
        return RemoteMcpCallResult(
          callId: callId,
          toolName: 'Read',
          claudeToolName: 'Read',
          input: input,
          content: content,
          isError: result.isError,
          resolvedPath: resolved,
        );
      },
    );
  }

  Future<Map<String, Object?>> _runTracked({
    required Object? id,
    required String callId,
    required String toolName,
    required Map<String, Object?> input,
    required Future<RemoteMcpCallResult> Function(Completer<void> cancel) body,
  }) async {
    final cancel = Completer<void>();
    _activeCancels.add(cancel);
    if (id != null) _cancelsById[id] = cancel;
    try {
      _callbacks?.onCallStarted(
        RemoteMcpCallStart(
          callId: callId,
          toolName: toolName,
          claudeToolName: toolName,
          input: input,
        ),
      );
    } on Object catch (error) {
      debugPrint('Remote onCallStarted failed: ${_sanitizeError(error)}');
    }

    RemoteMcpCallResult callResult;
    try {
      callResult = await body(cancel);
    } on RpcCancelled {
      callResult = _cancelledResult(
        callId: callId,
        toolName: toolName,
        input: input,
      );
    } on RpcClosed {
      callResult = _errorResult(
        callId: callId,
        toolName: toolName,
        input: input,
        message: 'Connection to $_hostLabel was closed.',
      );
    } on Object catch (error) {
      callResult = _errorResult(
        callId: callId,
        toolName: toolName,
        input: input,
        message: _sanitizeError(error),
      );
    } finally {
      _activeCancels.remove(cancel);
      if (id != null && identical(_cancelsById[id], cancel)) {
        _cancelsById.remove(id);
      }
    }

    try {
      _callbacks?.onCallFinished(callResult);
    } on Object catch (error) {
      debugPrint('Remote onCallFinished failed: ${_sanitizeError(error)}');
    }

    return _ok(id, {
      'content': callResult.content,
      if (callResult.isError) 'isError': true,
    });
  }

  /// Returns `null` when allowed, or a user-facing denial reason when blocked.
  Future<String?> _authorizeFileMutation({
    required String toolName,
    required Map<String, Object?> promptInput,
    required String callId,
    required Completer<void> cancel,
  }) async {
    final callbacks = _callbacks;
    if (callbacks?.approvesAll == true) return null;
    final mode = callbacks?.permissionMode() ?? 'default';
    if (mode == 'bypassPermissions') return null;
    if (mode == 'plan') return _planEditBlockedMessage;
    if (mode == 'acceptEdits') return null;
    if (_alwaysAllowed.contains(toolName)) return null;
    if (mode == 'dontAsk') {
      return 'Permission mode is dontAsk; remote $toolName requires '
          'prior approval.';
    }
    return _promptPermission(
      callbacks: callbacks,
      toolName: toolName,
      promptInput: promptInput,
      callId: callId,
      alwaysAllow: true,
      cancel: cancel,
    );
  }

  /// Returns `null` when allowed, or a user-facing denial reason when blocked.
  Future<String?> _authorizeBash({
    required String command,
    required String? workdir,
    required Map<String, Object?> promptInput,
    required String callId,
    required Completer<void> cancel,
  }) async {
    final callbacks = _callbacks;
    if (callbacks?.approvesAll == true) return null;
    final mode = callbacks?.permissionMode() ?? 'default';
    if (mode == 'bypassPermissions') return null;

    final workingDirs = <String>[
      _resolveRemotePath(remoteCwd, base: remoteCwd),
      for (final dir in extraDirectories)
        if (dir.trim().isNotEmpty) _resolveRemotePath(dir, base: remoteCwd),
    ];
    final effectiveCwd = workdir != null
        ? _resolveRemotePath(workdir)
        : _resolveRemotePath(_trackedCwd, base: remoteCwd);
    final home = client.hello?.home ?? '';
    final check = checkBashAutoAllow(
      command,
      cwd: effectiveCwd,
      home: home,
      mode: mode,
      workingDirectories: workingDirs,
      windows: _isWindows,
    );
    final cwdInside = _isInsideWorkingDirectories(effectiveCwd, workingDirs);
    // `checkBashAutoAllow` uses POSIX shell tokenization (stripping unquoted
    // `\`), so only auto-allow when the remote shell is confirmed POSIX/bash.
    // On Windows before resolution or with PowerShell/cmd, conservatively
    // prompt (still enforcing `check.dangerous` below).
    final isPosixShell =
        !_isWindows || _bashInfo?.kind == 'bash' || _bashInfo?.kind == 'posix';
    if (isPosixShell && !check.dangerous && cwdInside && check.allowed) {
      return null;
    }
    if (!check.dangerous && mode != 'plan' && _alwaysAllowed.contains('Bash')) {
      return null;
    }
    if (mode == 'dontAsk') {
      return 'Permission mode is dontAsk; remote Bash requires '
          'prior approval.';
    }
    return _promptPermission(
      callbacks: callbacks,
      toolName: 'Bash',
      promptInput: promptInput,
      callId: callId,
      alwaysAllow: mode != 'plan' && !check.dangerous,
      cancel: cancel,
    );
  }

  Future<String?> _promptPermission({
    required RemoteWorkspaceHostCallbacks? callbacks,
    required String toolName,
    required Map<String, Object?> promptInput,
    required String callId,
    required bool alwaysAllow,
    required Completer<void> cancel,
  }) async {
    if (callbacks == null) {
      return 'Permission denied: no approval handler is attached.';
    }
    final askFuture = callbacks.askPermission(
      toolName,
      promptInput,
      callId: callId,
      alwaysAllow: alwaysAllow,
    );
    // Avoid an unhandled async error if cancellation resolves the race first.
    unawaited(askFuture.then<void>((_) {}, onError: (Object _) {}));
    final decision = await Future.any<RemotePermissionDecision?>([
      askFuture,
      cancel.future.then((_) => null),
    ]);
    if (decision == null || cancel.isCompleted || _closed) {
      throw const RpcCancelled();
    }
    if (decision.allowed) {
      if (decision.allowAlways && alwaysAllow) {
        _alwaysAllowed.add(toolName);
      }
      return null;
    }
    final reason = decision.message?.trim();
    if (reason != null && reason.isNotEmpty) return reason;
    return 'Permission denied for remote $toolName.';
  }

  String _resolveRemotePath(String raw, {String? base}) {
    final trimmed = raw.trim();
    final isWin = _isWindows;
    final anchor = base ?? _trackedCwd;
    final paths = isWin ? p.windows : RemoteLocation.pathsFor(anchor);
    final home = client.hello?.home;
    var expanded = trimmed;
    if (home != null && home.isNotEmpty) {
      if (trimmed == '~') {
        expanded = home;
      } else if (trimmed.startsWith('~/') ||
          (isWin && trimmed.startsWith(r'~\'))) {
        expanded = paths.join(home, trimmed.substring(2));
      }
    }
    if (isWin) expanded = windowsDrivePath(expanded);
    if (paths.isAbsolute(expanded)) return paths.normalize(expanded);
    return paths.normalize(paths.join(anchor, expanded));
  }

  bool _isInsideWorkingDirectories(String path, List<String> dirs) {
    final paths = _isWindows ? p.windows : RemoteLocation.pathsFor(remoteCwd);
    final normalized = paths.normalize(path);
    return dirs.any((dir) {
      final root = paths.normalize(dir);
      return paths.equals(root, normalized) || paths.isWithin(root, normalized);
    });
  }

  static RemoteMcpCallResult _cancelledResult({
    required String callId,
    required String toolName,
    required Map<String, Object?> input,
  }) => RemoteMcpCallResult(
    callId: callId,
    toolName: toolName,
    claudeToolName: toolName,
    input: input,
    content: const [
      {'type': 'text', 'text': 'Tool call cancelled.'},
    ],
    isError: true,
    output: toolName == 'Bash' ? 'Tool call cancelled.' : null,
    interrupted: true,
  );

  static RemoteMcpCallResult _errorResult({
    required String callId,
    required String toolName,
    required Map<String, Object?> input,
    required String message,
  }) => RemoteMcpCallResult(
    callId: callId,
    toolName: toolName,
    claudeToolName: toolName,
    input: input,
    content: [
      {'type': 'text', 'text': message},
    ],
    isError: true,
    output: toolName == 'Bash' ? message : null,
  );

  static Map<String, Object?> _ok(Object? id, Map<String, Object?> result) => {
    'jsonrpc': '2.0',
    'id': id,
    'result': result,
  };

  static Map<String, Object?> _rpcError(Object? id, int code, String message) =>
      {
        'jsonrpc': '2.0',
        'id': id,
        'error': {'code': code, 'message': message},
      };

  static Map<String, Object?> _toolError(Object? id, String message) =>
      _ok(id, {
        'content': [
          {'type': 'text', 'text': message},
        ],
        'isError': true,
      });

  static final _stackFrame = RegExp(r'\n#\d+\s+[\s\S]*$');
  static final _urlQuery = RegExp(
    r'(https?://[^\s?#,\)>"]+)\?[^\s,\]\)>"]+',
    caseSensitive: false,
  );
  static final _urlCredentials = RegExp(
    r'(https?://)([^/\s@]+)@',
    caseSensitive: false,
  );
  static final _secretPatterns = [
    RegExp(r'\bBearer\s+[A-Za-z0-9._~+/=-]+', caseSensitive: false),
    RegExp(r'\bsk-[A-Za-z0-9_-]{12,}'),
    RegExp(r'\bAIza[0-9A-Za-z_-]{20,}'),
    RegExp(r'\bgh[pousr]_[A-Za-z0-9]{20,}'),
    RegExp(r'\bxox[baprs]-[A-Za-z0-9-]{10,}'),
  ];

  static String _sanitizeError(Object error) {
    var text = switch (error) {
      RemoteException(:final message) => message,
      RpcError(:final message) => message,
      FormatException(:final message) => message,
      StateError(:final message) => message,
      _ => '$error',
    };
    text = text.replaceFirst(_stackFrame, '').trim();
    text = text.replaceAllMapped(_urlQuery, (match) => match.group(1)!);
    text = text.replaceAllMapped(
      _urlCredentials,
      (match) => '${match.group(1)}[REDACTED]@',
    );
    for (final pattern in _secretPatterns) {
      text = text.replaceAll(pattern, '[REDACTED]');
    }
    if (text.isEmpty) return 'Remote tool call failed.';
    if (text.length > _maxErrorChars) {
      return '${text.substring(0, _maxErrorChars)}…';
    }
    return text;
  }
}
