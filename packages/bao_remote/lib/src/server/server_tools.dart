import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart'
    show
        AgentPaths,
        BashTool,
        FileRecord,
        FileText,
        FittedImage,
        ImageFitException,
        ProcessOutput,
        ReadFileState,
        ReadTool,
        Shell,
        applyTextReplacement,
        caseFoldedEnvironment,
        changedSnippet,
        decodeText,
        diffLines,
        fitImage,
        killTree,
        looksBinary,
        looksLikePdf,
        numberLines,
        patchJson,
        pdfPageCount,
        randomId,
        readText,
        sniffImageType,
        snippetAround,
        trackManagedChildProcess,
        windowsDrivePath;
import 'package:path/path.dart' as p;

import '../claude/claude_environment.dart';
import '../protocol.dart';
import '../rpc/rpc_peer.dart';
import 'bash_exe.dart';
import 'remote_server.dart' show paramsOf;

/// Session-scoped remote tool execution (`tool/read`, `tool/edit`,
/// `tool/write`, `tool/bash`, `tool/taskStop`, `tool/ensureBash`,
/// `tool/installBash`, `tool/closeSession`).
///
/// Each `sessionId` owns its own isolated [ReadFileState], persistent `cwd`,
/// and running foreground/background command sets; this never shares
/// `RemoteServer`'s IDE `LocalFiles` snapshot cache.
class ServerTools {
  ServerTools(
    RpcPeer peer, {
    required String dataDir,
    ServerBashExe? bashExe,
    Future<Map<String, String>> Function()? environment,
    bool? windows,
    this._tempDir,
  }) : _peer = peer,
       _windows = windows ?? Platform.isWindows,
       _environment = environment ?? ClaudeEnvironment.of,
       bashExe = bashExe ?? ServerBashExe(dataDir: dataDir, windows: windows) {
    peer.handlers[RemoteProtocol.toolRead] = (params, _) =>
        _read(paramsOf(params));
    peer.handlers[RemoteProtocol.toolEdit] = (params, _) =>
        _edit(paramsOf(params));
    peer.handlers[RemoteProtocol.toolWrite] = (params, _) =>
        _write(paramsOf(params));
    peer.handlers[RemoteProtocol.toolBash] = (params, call) =>
        _bash(paramsOf(params), call);
    peer.handlers[RemoteProtocol.toolTaskStop] = (params, _) =>
        _taskStop(paramsOf(params));
    peer.handlers[RemoteProtocol.toolEnsureBash] = (params, _) =>
        _ensureBash(paramsOf(params));
    peer.handlers[RemoteProtocol.toolInstallBash] = (params, _) =>
        this.bashExe.install(paramsOf(params));
    peer.handlers[RemoteProtocol.toolCloseSession] = (params, _) async {
      final sessionId = _asNonEmptyString(paramsOf(params)['sessionId']);
      if (sessionId != null) await closeSession(sessionId);
      return null;
    };
  }

  /// Maximum raw image file size read into memory before decoding (20 MiB).
  static const maxRawImageBytes = 20 * 1024 * 1024;

  /// Minimum clamped `tool/bash` timeout in milliseconds.
  static const minTimeoutMs = 100;

  /// Maximum concurrent running background `tool/bash` tasks per session.
  static const maxBackgroundTasksPerSession = 16;

  static const _maxRetainedBackgroundTasks = 64;
  static const _taskUpdateThrottle = Duration(milliseconds: 250);
  static const _maxTaskUpdateChunkChars = 4096;

  final RpcPeer _peer;
  final bool _windows;
  final Future<Map<String, String>> Function() _environment;
  final String? _tempDir;

  /// Windows `bash-exe` resolver and installer backing `tool/ensureBash`,
  /// `tool/installBash`, and Windows `tool/bash`.
  final ServerBashExe bashExe;

  final Map<String, _ToolSession> _sessions = {};
  int _nextReadId = 0;
  bool _disposed = false;

  String get _cwdTempDir => _tempDir ?? Directory.systemTemp.path;

  _ToolSession? _acquireSession(String sessionId) {
    if (_disposed) return null;
    return _sessions[sessionId] ??= _ToolSession();
  }

  /// Cancels any running `tool/bash` commands in [sessionId], deletes leftover
  /// temporary `cwdFile`s, and drops the session's [ReadFileState].
  Future<void> closeSession(String sessionId) async {
    final session = _sessions.remove(sessionId);
    if (session == null) return;
    await session.close(_windows);
  }

  /// Closes every active session and removes pending `bash-exe` upload files.
  Future<void> dispose() async {
    _disposed = true;
    final sessions = [..._sessions.values];
    _sessions.clear();
    await Future.wait([
      for (final session in sessions) session.close(_windows),
      bashExe.dispose(),
    ]);
  }

  // --- tool/read -------------------------------------------------------------

  Future<Map<String, Object?>> _read(Map<String, Object?> args) async {
    final sessionId = _asNonEmptyString(args['sessionId']);
    if (sessionId == null) return _readError('', 'sessionId is required.');
    final rawPath = _asString(args['file_path']);
    if (rawPath == null || rawPath.isEmpty) {
      return _readError('', 'file_path is required.');
    }
    final offset = _asExactInt(args['offset']);
    final limit = _asExactInt(args['limit']);
    if (args['offset'] != null && offset == null) {
      return _readError('', 'offset must be an integer.');
    }
    if (args['limit'] != null && limit == null) {
      return _readError('', 'limit must be an integer.');
    }
    if (offset != null && offset < 0) {
      return _readError('', 'offset must not be negative.');
    }
    if (limit != null && limit <= 0) {
      return _readError('', 'limit must be positive.');
    }
    final pages = _asString(args['pages']);

    final session = _acquireSession(sessionId);
    if (session == null) return _readError('', 'Server is shutting down.');
    final env = await _environment();
    if (_disposed || session.closed) {
      return _readError('', 'Session was closed.');
    }
    final baseCwd = _baseCwd(session, _asString(args['cwd']), env);
    final path = _resolvePath(rawPath, baseCwd, env);

    try {
      final type = FileSystemEntity.typeSync(path);
      if (type == FileSystemEntityType.directory) {
        return _readError(
          path,
          'EISDIR: $path is a directory, not a file. Use `ls` through the '
          'Bash tool to see what is in it.',
        );
      }
      if (type == FileSystemEntityType.notFound) {
        return _readError(path, ReadTool.notFoundMessage(path, baseCwd));
      }

      final file = File(path);
      final extension = p.extension(path).toLowerCase();
      final length = file.lengthSync();

      var mediaType = ReadTool.imageTypes[extension];
      if (mediaType == null &&
          extension != '.pdf' &&
          extension != '.ipynb' &&
          length >= 4) {
        mediaType = sniffImageType(await _peek(file, 12));
      }
      if (mediaType != null) {
        return await _readImage(file, length, mediaType, session);
      }
      if (extension == '.pdf') {
        return await _readPdf(file, length, pages);
      }

      // Unchanged re-read dedup matching ReadTool.
      final modified = file.lastModifiedSync();
      if (session.files[path] case final previous?
          when previous.shownBy != null &&
              previous.offset == offset &&
              previous.limit == limit &&
              modified == previous.modified) {
        return {
          'content': [
            {'type': 'text', 'text': ReadTool.unchanged},
          ],
          'path': path,
          'isError': false,
        };
      }

      final readId = 'r-${++_nextReadId}';
      if (extension == '.ipynb') {
        final out = ReadTool.readNotebook(file, session.files, shownBy: readId);
        return {
          'content': _toMcpBlocks(out.content),
          'path': path,
          'isError': out.isError,
        };
      }

      if (length > ReadTool.maxBytes && offset == null && limit == null) {
        return _readError(
          path,
          'The file is ${(length / 1024).round()}KB, over the '
          '${ReadTool.maxBytes ~/ 1024}KB that can be read at once. Read a '
          'part of it with offset and limit, or find what you need in it with '
          'rg through Bash.',
        );
      }

      final bytes = await file.readAsBytes();
      if (looksBinary(bytes)) {
        return _readError(
          path,
          'The file looks binary (a $extension file), not text, and Read only '
          'gives text, images, PDFs and notebooks. Look into it some other '
          'way, with a tool made for its kind.',
        );
      }

      final text = decodeText(bytes).text;
      final afterModified = file.lastModifiedSync();
      final lines = text.isEmpty ? <String>[] : text.split('\n');
      final total = lines.length;
      final start = offset == null || offset <= 1 ? 0 : offset - 1;
      final count = limit ?? ReadTool.maxLines;

      FileRecord record({String? shownBy}) => FileRecord(
        content: text,
        modified: afterModified,
        offset: offset,
        limit: limit,
        shownBy: shownBy,
      );

      session.files[path] = record();
      void markShown() => session.files[path] = record(shownBy: readId);

      if (text.isEmpty) {
        markShown();
        return {
          'content': [
            {
              'type': 'text',
              'text': '<system-reminder>The file is there, but empty.</system-reminder>',
            },
          ],
          'path': path,
          'isError': false,
        };
      }
      if (start >= total) {
        markShown();
        return {
          'content': [
            {
              'type': 'text',
              'text':
                  '<system-reminder>The file has only $total lines, so nothing '
                  'starts at line ${start + 1}.</system-reminder>',
            },
          ],
          'path': path,
          'isError': false,
        };
      }

      final end = (start + count).clamp(0, total);
      final shown = [
        for (final line in lines.sublist(start, end))
          line.length > ReadTool.maxLineLength
              ? '${line.substring(0, _safePrefixEnd(line, ReadTool.maxLineLength))}… [line truncated]'
              : line,
      ];
      final body = numberLines(shown, start + 1);
      if (body.length ~/ 4 > ReadTool.maxTokens) {
        return _readError(
          path,
          'Those lines come to about ${body.length ~/ 4} tokens, over the '
          '${ReadTool.maxTokens} that can be read at once. Read fewer with '
          'offset and limit, or find what you need with rg through Bash.',
        );
      }
      final note = end < total && limit == null
          ? '\n\n<system-reminder>The file has $total lines; lines '
                '${start + 1}-$end are shown. Use offset and limit to read '
                'the rest.</system-reminder>'
          : '';
      markShown();
      return {
        'content': [
          {'type': 'text', 'text': '$body$note'},
        ],
        'path': path,
        'isError': false,
      };
    } on FileSystemException catch (error) {
      return _readError(path, _fsMessage(error));
    }
  }

  Future<Map<String, Object?>> _readImage(
    File file,
    int length,
    String mediaType,
    _ToolSession session,
  ) async {
    if (length == 0) return _readError(file.path, 'The image file is empty.');
    if (length > maxRawImageBytes) {
      return _readError(
        file.path,
        'Image file is ${_mb(length)}, exceeding the '
        '${maxRawImageBytes ~/ 1024 ~/ 1024}MB maximum before decoding.',
      );
    }
    final bytes = await file.readAsBytes();
    final FittedImage fitted;
    try {
      fitted = await fitImage(bytes, fallbackType: mediaType);
    } on ImageFitException catch (error) {
      return _readError(file.path, error.message);
    }
    session.files[file.path] = FileRecord(
      content: '',
      modified: file.lastModifiedSync(),
      offset: 0,
    );
    return {
      'content': [
        {
          'type': 'image',
          'data': base64Encode(fitted.bytes),
          'mimeType': fitted.mediaType,
        },
        if (fitted.note case final note?) {'type': 'text', 'text': note},
      ],
      'path': file.path,
      'isError': false,
    };
  }

  Future<Map<String, Object?>> _readPdf(
    File file,
    int length,
    String? pages,
  ) async {
    if (length == 0) return _readError(file.path, 'The PDF is empty.');
    if (pages != null) {
      final out = await ReadTool.readPdfPages(file, pages);
      return {
        'content': _toMcpBlocks(out.content),
        'path': file.path,
        'isError': out.isError,
      };
    }
    if (length > ReadTool.pdfMaxBytes) {
      return _readError(
        file.path,
        'PDF file exceeds maximum allowed size of '
        '${ReadTool.pdfMaxBytes ~/ 1024 ~/ 1024}MB. Pass the pages parameter '
        'to read specific page ranges (e.g., pages: "1-5").',
      );
    }
    final bytes = await file.readAsBytes();
    if (!looksLikePdf(bytes)) {
      return _readError(
        file.path,
        'File is not a valid PDF (missing %PDF- header)',
      );
    }
    final count = pdfPageCount(bytes, path: file.path);
    if (count != null && count > ReadTool.pdfPagesWhole) {
      return _readError(
        file.path,
        'This PDF has $count pages, which is too many to read at once. Pass '
        'the pages parameter to read specific page ranges (e.g., pages: '
        '"1-5"). Maximum ${ReadTool.pdfPagesAtOnce} pages per request.',
      );
    }
    if (count == null || count < 1) {
      return _readError(
        file.path,
        'Could not determine the page count of this PDF. Pass the pages '
        'parameter to read specific page ranges (e.g., pages: "1-5"). '
        'Maximum ${ReadTool.pdfPagesAtOnce} pages per request.',
      );
    }
    final out = await ReadTool.readPdfPages(file, '1-$count');
    return {
      'content': _toMcpBlocks(out.content),
      'path': file.path,
      'isError': out.isError,
    };
  }

  static Map<String, Object?> _readError(String path, String message) => {
    'content': [
      {'type': 'text', 'text': message},
    ],
    'path': path,
    'isError': true,
  };

  static List<Map<String, Object?>> _toMcpBlocks(Object content) {
    if (content is String) {
      return [
        {'type': 'text', 'text': content},
      ];
    }
    if (content is List) {
      final out = <Map<String, Object?>>[];
      for (final raw in content) {
        if (raw is! Map) continue;
        final type = raw['type'];
        if (type == 'image') {
          final source = raw['source'];
          if (source is Map && source['type'] == 'base64') {
            out.add({
              'type': 'image',
              'data': source['data'],
              'mimeType': source['media_type'],
            });
          } else if (raw['data'] is String && raw['mimeType'] is String) {
            out.add({
              'type': 'image',
              'data': raw['data'],
              'mimeType': raw['mimeType'],
            });
          }
        } else if (type == 'text') {
          out.add({'type': 'text', 'text': '${raw['text'] ?? ''}'});
        }
      }
      return out;
    }
    return [
      {'type': 'text', 'text': '$content'},
    ];
  }

  // --- tool/edit -------------------------------------------------------------

  Future<Map<String, Object?>> _edit(Map<String, Object?> args) async {
    final sessionId = _asNonEmptyString(args['sessionId']);
    if (sessionId == null) return _editError('', 'sessionId is required.');
    final rawPath = _asString(args['file_path']);
    if (rawPath == null || rawPath.isEmpty) {
      return _editError('', 'file_path is required.');
    }
    final oldString = _asString(args['old_string']);
    final newString = _asString(args['new_string']);
    if (oldString == null || newString == null) {
      return _editError('', 'old_string and new_string are required.');
    }
    final replaceAll = args['replace_all'] == true;

    final session = _acquireSession(sessionId);
    if (session == null) return _editError('', 'Server is shutting down.');
    final env = await _environment();
    if (_disposed || session.closed) {
      return _editError('', 'Session was closed.');
    }
    final baseCwd = _baseCwd(session, _asString(args['cwd']), env);
    final path = _resolvePath(rawPath, baseCwd, env);

    if (oldString == newString) {
      return _editError(
        path,
        'Nothing would change: old_string and new_string are the same.',
      );
    }

    try {
      if (FileSystemEntity.isDirectorySync(path)) {
        return _editError(path, '$path is a folder, not a file.');
      }
      final file = File(path);
      final existed = file.existsSync();
      FileText? before;
      String updated;
      if (!existed) {
        if (oldString.isNotEmpty) {
          return _editError(
            path,
            'No file is there. To make one, give an empty old_string.',
          );
        }
        updated = newString;
      } else if (oldString.isEmpty) {
        before = readText(file);
        if (before.text.trim().isNotEmpty) {
          return _editError(
            path,
            'The file is already there, and not empty: an empty old_string '
            'only makes a new file.',
          );
        }
        updated = newString;
      } else {
        final stale = session.files.staleness(path);
        if (stale != null) return _editError(path, stale);
        before = readText(file);
        final (result, error) = applyTextReplacement(
          before.text,
          oldString: oldString,
          newString: newString,
          replaceAll: replaceAll,
        );
        if (error != null) return _editError(path, error);
        updated = result!;
      }

      file.parent.createSync(recursive: true);
      final encoded = (before ?? const FileText('')).encode(updated);
      file.writeAsBytesSync(encoded, flush: true);
      session.files[path] = FileRecord(
        content: updated,
        modified: file.lastModifiedSync(),
      );

      final original = before?.text ?? '';
      final hunks = diffLines(original, updated);
      final created = !existed;
      final useChangedSnippet =
          replaceAll ||
          (hunks.isNotEmpty &&
              (newString.isEmpty || !updated.contains(newString)));
      final snippet = useChangedSnippet
          ? changedSnippet(updated, hunks)
          : snippetAround(updated, newString);
      final message = created
          ? (updated.isEmpty
                ? 'Made the file $path.'
                : 'Created $path. The contents, as Read numbers it:\n$snippet')
          : 'Changed $path. The part around the change, as Read numbers it:\n'
                '$snippet';
      return {
        'content': [
          {'type': 'text', 'text': message},
        ],
        'path': path,
        'isError': false,
        'created': created,
        'originalFile': before?.text,
        'structuredPatch': patchJson(hunks),
      };
    } on FileSystemException catch (error) {
      return _editError(path, _fsMessage(error));
    }
  }

  static Map<String, Object?> _editError(String path, String message) => {
    'content': [
      {'type': 'text', 'text': message},
    ],
    'path': path,
    'isError': true,
    'created': false,
    'originalFile': null,
    'structuredPatch': const <Object?>[],
  };

  // --- tool/write ------------------------------------------------------------

  Future<Map<String, Object?>> _write(Map<String, Object?> args) async {
    final sessionId = _asNonEmptyString(args['sessionId']);
    if (sessionId == null) return _editError('', 'sessionId is required.');
    final rawPath = _asString(args['file_path']);
    if (rawPath == null || rawPath.isEmpty) {
      return _editError('', 'file_path is required.');
    }
    final content = _asString(args['content']);
    if (content == null) return _editError('', 'content is required.');

    final session = _acquireSession(sessionId);
    if (session == null) return _editError('', 'Server is shutting down.');
    final env = await _environment();
    if (_disposed || session.closed) {
      return _editError('', 'Session was closed.');
    }
    final baseCwd = _baseCwd(session, _asString(args['cwd']), env);
    final path = _resolvePath(rawPath, baseCwd, env);

    try {
      if (FileSystemEntity.isDirectorySync(path)) {
        return _editError(path, '$path is a folder, not a file.');
      }
      final file = File(path);
      final existed = file.existsSync();
      FileText? before;
      if (existed) {
        final stale = session.files.staleness(path);
        if (stale != null) return _editError(path, stale);
        before = readText(file);
      }
      file.parent.createSync(recursive: true);
      final encoded = (before ?? const FileText('')).encode(content);
      file.writeAsBytesSync(encoded, flush: true);
      session.files[path] = FileRecord(
        content: content,
        modified: file.lastModifiedSync(),
      );
      if (before == null) {
        return {
          'content': [
            {'type': 'text', 'text': 'Made the file $path.'},
          ],
          'path': path,
          'isError': false,
          'created': true,
          'originalFile': null,
          'structuredPatch': const <Object?>[],
        };
      }
      final hunks = diffLines(before.text, content);
      return {
        'content': [
          {
            'type': 'text',
            'text':
                'Wrote $path. The changed part, as Read numbers it:\n'
                '${changedSnippet(content, hunks)}',
          },
        ],
        'path': path,
        'isError': false,
        'created': false,
        'originalFile': before.text,
        'structuredPatch': patchJson(hunks),
      };
    } on FileSystemException catch (error) {
      return _editError(path, _fsMessage(error));
    }
  }

  // --- tool/bash -------------------------------------------------------------

  Future<Map<String, Object?>> _bash(
    Map<String, Object?> args,
    RpcCall call,
  ) async {
    final sessionId = _asNonEmptyString(args['sessionId']);
    if (sessionId == null) {
      return _bashError('', '', 'sessionId is required.');
    }
    final command = _asString(args['command']);
    if (command == null || command.trim().isEmpty) {
      return _bashError('', '', 'command must not be empty.');
    }

    if (call.isCancelled) {
      return _bashInterrupted('', const Shell('/bin/sh'));
    }
    final session = _acquireSession(sessionId);
    if (session == null) {
      return _bashInterrupted('', const Shell('/bin/sh'));
    }
    final env = await _environment();
    if (_disposed || session.closed || call.isCancelled) {
      return _bashInterrupted(session.cwd ?? '', bashExe.resolvedShell(env));
    }
    final cwdParam = _asNonEmptyString(args['cwd']);
    final workdirParam = _asNonEmptyString(args['workdir']);
    final overrideCwd = args['overrideCwd'] == true;

    if (session.cwd == null && cwdParam != null && !overrideCwd) {
      final resolvedInitial = _resolvePath(
        cwdParam,
        Directory.current.path,
        env,
      );
      if (Directory(resolvedInitial).existsSync()) {
        session.initialCwd = resolvedInitial;
        session.cwd = resolvedInitial;
      } else if (workdirParam == null) {
        return _bashError(
          resolvedInitial,
          '',
          'Working directory does not exist: $resolvedInitial',
        );
      }
    }

    final String? explicitRaw = workdirParam ?? (overrideCwd ? cwdParam : null);
    final bool isExplicit = explicitRaw != null;
    final String runCwd;
    if (explicitRaw != null) {
      final anchor =
          session.cwd ??
          (cwdParam != null
              ? _resolvePath(cwdParam, Directory.current.path, env)
              : Directory.current.path);
      final resolved = _resolvePath(explicitRaw, anchor, env);
      if (!Directory(resolved).existsSync()) {
        return _bashError(
          resolved,
          '',
          'Working directory does not exist: $resolved',
        );
      }
      runCwd = resolved;
    } else if (session.cwd case final tracked?) {
      if (Directory(tracked).existsSync()) {
        runCwd = tracked;
      } else if (session.initialCwd case final initial?
          when Directory(initial).existsSync()) {
        session.cwd = initial;
        runCwd = initial;
      } else {
        return _bashError(
          tracked,
          '',
          'Working directory does not exist: $tracked',
        );
      }
    } else {
      return _bashError('', '', 'cwd is required.');
    }

    final runInBackground = args['run_in_background'] == true;
    final maxMs =
        (runInBackground ? BashTool.maxBackgroundTimeout : BashTool.maxTimeout)
            .inMilliseconds;
    final defaultMs =
        (runInBackground
                ? BashTool.defaultBackgroundTimeout
                : BashTool.defaultTimeout)
            .inMilliseconds;
    final askedTimeout = _asInt(args['timeout']);
    final timeoutMs = (askedTimeout ?? defaultMs).clamp(minTimeoutMs, maxMs);
    final timeout = Duration(milliseconds: timeoutMs);

    final shell = bashExe.resolvedShell(env);
    final processEnv = caseFoldedEnvironment({
      ...env,
      'CLAUDECODE': '1',
      'CLAUDE_CODE_ENTRYPOINT': 'baocode-dart',
      'GIT_EDITOR': 'true',
      if (_windows && shell.baoBash) Shell.baoBashVariable: shell.executable,
    }, windows: _windows);

    if (call.isCancelled || session.closed || _disposed) {
      return _bashInterrupted(runCwd, shell);
    }

    if (runInBackground) {
      return _startBackgroundBash(
        sessionId: sessionId,
        session: session,
        command: command,
        rawDescription: _asString(args['description']),
        runCwd: runCwd,
        shell: shell,
        processEnv: processEnv,
        timeout: timeout,
        call: call,
      );
    }

    final cwdFile = p.join(_cwdTempDir, 'bao-cwd-${randomId(12)}');
    final Process process;
    try {
      process = await Process.start(
        shell.executable,
        shell.arguments(command, cwdFile),
        workingDirectory: runCwd,
        environment: processEnv,
        includeParentEnvironment: false,
      );
    } on ProcessException catch (error) {
      return _bashError(
        runCwd,
        shell.kind.name,
        'Could not start ${shell.executable}: ${error.message}',
      );
    } on FileSystemException catch (error) {
      return _bashError(runCwd, shell.kind.name, _fsMessage(error));
    }

    session.cwdFiles.add(cwdFile);
    trackManagedChildProcess(process.pid);
    process.stdin.done.then<void>((_) {}, onError: (Object _) {});
    unawaited(process.stdin.close().catchError((Object _) {}));

    final maxOutput =
        (int.tryParse((env['BASH_MAX_OUTPUT_LENGTH'] ?? '').trim()) ??
                BashTool.defaultMaxOutput)
            .clamp(1000, 1024 * 1024);
    final stdoutBuf = _BoundedStreamBuffer(maxOutput);
    final stderrBuf = _BoundedStreamBuffer(maxOutput);
    final output = ProcessOutput(
      process,
      stdoutBuf.addBytes,
      stderrBuf.addBytes,
    );

    final ended = Completer<String>();
    final commandDone = Completer<void>();
    final running = _RunningCommand(
      process: process,
      cancel: () {
        if (!ended.isCompleted) ended.complete('cancel');
      },
      done: commandDone.future,
    );
    session.active.add(running);

    if (_disposed || session.closed || call.isCancelled) {
      if (!ended.isCompleted) ended.complete('cancel');
    }

    unawaited(
      process.exitCode.then((_) {
        if (!ended.isCompleted) ended.complete('exit');
      }),
    );
    final timer = Timer(timeout, () {
      if (!ended.isCompleted) ended.complete('timeout');
    });
    unawaited(
      call.cancelled.then((_) {
        if (!ended.isCompleted) ended.complete('cancel');
      }),
    );

    var timedOut = false;
    var interrupted = false;
    late final int code;
    try {
      final how = await ended.future;
      timer.cancel();
      switch (how) {
        case 'timeout':
          timedOut = true;
          await killTree(
            process.pid,
            windows: _windows,
            exited: process.exitCode.then<void>((_) {}),
          );
        case 'cancel':
          interrupted = true;
          await killTree(
            process.pid,
            windows: _windows,
            exited: process.exitCode.then<void>((_) {}),
          );
      }
      code = await process.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () async {
          await killTree(
            process.pid,
            force: true,
            windows: _windows,
            exited: process.exitCode.then<void>((_) {}),
          );
          return -9;
        },
      );
      await output.ended();
    } finally {
      timer.cancel();
      session.active.remove(running);
      if (!commandDone.isCompleted) commandDone.complete();
    }

    final activeCwd = _consumeCwdFile(
      cwdFile: cwdFile,
      session: session,
      runCwd: runCwd,
      isExplicit: isExplicit,
    );

    final stdout = stdoutBuf.finish();
    final stderr = stderrBuf.finish();
    final parts = <String>[
      if (stdout.isNotEmpty) stdout,
      if (stderr.isNotEmpty) stderr,
    ];
    var text = parts.join('\n');
    if (timedOut) {
      text = [
        if (text.isNotEmpty) text,
        'Command timed out after ${BashTool.formatDuration(timeout)}',
      ].join('\n');
    } else if (interrupted) {
      text = [if (text.isNotEmpty) text, 'Command was interrupted'].join('\n');
    } else if (code != 0) {
      text = ['Exit code $code', if (text.isNotEmpty) text].join('\n');
    }
    final formatted = text.isEmpty ? '(Bash completed with no output)' : text;
    final isError = timedOut || interrupted || code != 0;
    return {
      'content': [
        {'type': 'text', 'text': formatted},
      ],
      'output': formatted,
      'stdout': stdout,
      'stderr': stderr,
      'exitCode': code,
      'timedOut': timedOut,
      'interrupted': interrupted,
      'cwd': activeCwd,
      'shellKind': shell.kind.name,
      'isError': isError,
    };
  }

  String _consumeCwdFile({
    required String cwdFile,
    required _ToolSession session,
    required String runCwd,
    required bool isExplicit,
  }) {
    session.cwdFiles.remove(cwdFile);
    final file = File(cwdFile);
    String? ended;
    try {
      if (file.existsSync()) ended = file.readAsStringSync().trim();
    } on FileSystemException {
      ended = null;
    }
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // Best-effort cleanup.
    }
    if (ended == null || ended.isEmpty) {
      return isExplicit ? runCwd : (session.cwd ?? runCwd);
    }
    if (_windows) ended = windowsDrivePath(ended);
    if (!Directory(ended).existsSync()) {
      return isExplicit ? runCwd : (session.cwd ?? runCwd);
    }
    if (isExplicit) return ended;
    // Apply only when this command actually moved directories so an overlapping
    // call that stayed in the old directory does not revert a concurrent `cd`.
    if (!session.closed && !_sameDirectory(ended, runCwd)) {
      session.cwd = ended;
    }
    return session.cwd ?? runCwd;
  }

  static bool _sameDirectory(String a, String b) {
    if (p.equals(a, b)) return true;
    try {
      return Directory(a).resolveSymbolicLinksSync() ==
          Directory(b).resolveSymbolicLinksSync();
    } on FileSystemException {
      return false;
    }
  }

  static Map<String, Object?> _bashError(
    String cwd,
    String shellKind,
    String message,
  ) => {
    'content': [
      {'type': 'text', 'text': message},
    ],
    'output': message,
    'stdout': '',
    'stderr': '',
    'exitCode': -1,
    'timedOut': false,
    'interrupted': false,
    'cwd': cwd,
    'shellKind': shellKind,
    'isError': true,
  };

  static Map<String, Object?> _bashInterrupted(String cwd, Shell shell) => {
    'content': [
      {'type': 'text', 'text': 'Command was interrupted'},
    ],
    'output': 'Command was interrupted',
    'stdout': '',
    'stderr': '',
    'exitCode': -1,
    'timedOut': false,
    'interrupted': true,
    'cwd': cwd,
    'shellKind': shell.kind.name,
    'isError': true,
  };

  Future<Map<String, Object?>> _startBackgroundBash({
    required String sessionId,
    required _ToolSession session,
    required String command,
    required String? rawDescription,
    required String runCwd,
    required Shell shell,
    required Map<String, String> processEnv,
    required Duration timeout,
    required RpcCall call,
  }) async {
    final runningCount =
        session.pendingBackgroundStarts +
        session.backgroundTasks.values.where((task) => task.isRunning).length;
    if (runningCount >= maxBackgroundTasksPerSession) {
      return _bashError(
        runCwd,
        shell.kind.name,
        'Too many concurrent background tasks ($maxBackgroundTasksPerSession '
        'running in this session). Stop one with TaskStop before starting '
        'another.',
      );
    }
    session.pendingBackgroundStarts++;
    try {
      return await _spawnBackgroundBash(
        sessionId: sessionId,
        session: session,
        command: command,
        rawDescription: rawDescription,
        runCwd: runCwd,
        shell: shell,
        processEnv: processEnv,
        timeout: timeout,
        call: call,
      );
    } finally {
      session.pendingBackgroundStarts--;
    }
  }

  Future<Map<String, Object?>> _spawnBackgroundBash({
    required String sessionId,
    required _ToolSession session,
    required String command,
    required String? rawDescription,
    required String runCwd,
    required Shell shell,
    required Map<String, String> processEnv,
    required Duration timeout,
    required RpcCall call,
  }) async {
    final trimmedDesc = rawDescription?.trim();
    final description = (trimmedDesc != null && trimmedDesc.isNotEmpty)
        ? trimmedDesc
        : (command.length > 60
              ? '${command.substring(0, _safePrefixEnd(command, 60))}…'
              : command);
    final taskId = randomId(12);
    final outputFile = p.join(_cwdTempDir, 'bao-task-$taskId.log');

    final IOSink sink;
    try {
      await Directory(_cwdTempDir).create(recursive: true);
      sink = File(outputFile).openWrite(mode: FileMode.append);
      sink.done.then<void>((_) {}, onError: (Object _) {});
    } on FileSystemException catch (error) {
      return _bashError(runCwd, shell.kind.name, _fsMessage(error));
    }

    if (call.isCancelled || session.closed || _disposed) {
      await _closeSinkQuietly(sink);
      _deleteFileQuietly(outputFile);
      return _bashInterrupted(runCwd, shell);
    }

    final Process process;
    try {
      process = await Process.start(
        shell.executable,
        shell.run(command),
        workingDirectory: runCwd,
        environment: processEnv,
        includeParentEnvironment: false,
      );
    } on ProcessException catch (error) {
      await _closeSinkQuietly(sink);
      _deleteFileQuietly(outputFile);
      return _bashError(
        runCwd,
        shell.kind.name,
        'Could not start ${shell.executable}: ${error.message}',
      );
    } on FileSystemException catch (error) {
      await _closeSinkQuietly(sink);
      _deleteFileQuietly(outputFile);
      return _bashError(runCwd, shell.kind.name, _fsMessage(error));
    }

    trackManagedChildProcess(process.pid);
    if (session.closed || _disposed || call.isCancelled) {
      await killTree(
        process.pid,
        windows: _windows,
        exited: process.exitCode.then<void>((_) {}),
      );
      await _closeSinkQuietly(sink);
      _deleteFileQuietly(outputFile);
      return _bashInterrupted(runCwd, shell);
    }

    process.stdin.done.then<void>((_) {}, onError: (Object _) {});
    unawaited(process.stdin.close().catchError((Object _) {}));

    session.taskOutputFiles.add(outputFile);
    final task = _BackgroundTask(
      id: taskId,
      sessionId: sessionId,
      command: command,
      description: description,
      outputFile: outputFile,
      process: process,
      sink: sink,
      timeout: timeout,
      windows: _windows,
      throttle: _taskUpdateThrottle,
      maxChunkChars: _maxTaskUpdateChunkChars,
      onUpdate: _notifyTaskUpdate,
    );
    session.backgroundTasks[taskId] = task;
    _pruneFinishedTasks(session);
    _notifyTaskUpdate(task);

    final message =
        'Command running in background (task_id: $taskId, pid: ${process.pid}). '
        'Output is being written to: $outputFile. Use Read on that file to '
        'inspect progress or results, and TaskStop with task_id "$taskId" to '
        'stop it. Background tasks do not wake you up automatically when they '
        'finish.';
    return {
      'content': [
        {'type': 'text', 'text': message},
      ],
      'output': message,
      'stdout': '',
      'stderr': '',
      'exitCode': null,
      'timedOut': false,
      'interrupted': false,
      'cwd': runCwd,
      'shellKind': shell.kind.name,
      'isError': false,
      'task_id': taskId,
      'output_file': outputFile,
      'status': 'running',
      'pid': process.pid,
    };
  }

  void _pruneFinishedTasks(_ToolSession session) {
    if (session.backgroundTasks.length <= _maxRetainedBackgroundTasks) return;
    final removable = [
      for (final entry in session.backgroundTasks.entries)
        if (!entry.value.isRunning) entry.key,
    ];
    for (final key in removable) {
      if (session.backgroundTasks.length <= _maxRetainedBackgroundTasks) break;
      session.backgroundTasks.remove(key);
    }
  }

  void _notifyTaskUpdate(_BackgroundTask task, {String? outputChunk}) {
    if (_disposed || _peer.isClosed) return;
    _peer.notify(RemoteProtocol.toolTaskUpdate, {
      'sessionId': task.sessionId,
      'task_id': task.id,
      'status': task.status,
      'command': task.command,
      'description': task.description,
      'output_file': task.outputFile,
      'exitCode': ?task.exitCode,
      if (outputChunk != null && outputChunk.isNotEmpty)
        'outputChunk': outputChunk,
    });
  }

  // --- tool/taskStop ---------------------------------------------------------

  Future<Map<String, Object?>> _taskStop(Map<String, Object?> args) async {
    final sessionId = _asNonEmptyString(args['sessionId']);
    if (sessionId == null) {
      return _taskStopError('', '', 'sessionId is required.');
    }
    final rawId =
        _asString(args['task_id'])?.trim() ??
        _asString(args['shell_id'])?.trim();
    final id = (rawId != null && rawId.isNotEmpty)
        ? rawId
        : _asString(args['shell_id'])?.trim();
    if (id == null || id.isEmpty) {
      return _taskStopError('', '', 'task_id is required');
    }
    final session = _sessions[sessionId];
    final task = session?.backgroundTasks[id];
    if (task == null) {
      return _taskStopError(id, '', 'No task found with ID: $id');
    }
    if (!task.isRunning) {
      return _taskStopError(
        id,
        task.command,
        'Task $id is not running (it is ${task.status}).',
      );
    }
    await task.stop(markKilled: true, windows: _windows);
    return {
      'content': [
        {
          'type': 'text',
          'text': 'Successfully stopped task: $id (${task.description})',
        },
      ],
      'isError': false,
      'message': 'Successfully stopped task: $id',
      'task_id': id,
      'task_type': 'local_bash',
      'command': task.command,
    };
  }

  static Map<String, Object?> _taskStopError(
    String taskId,
    String command,
    String message,
  ) => {
    'content': [
      {'type': 'text', 'text': message},
    ],
    'isError': true,
    'message': message,
    'task_id': taskId,
    'task_type': 'local_bash',
    'command': command,
  };

  // --- tool/ensureBash -------------------------------------------------------

  Future<Map<String, Object?>> _ensureBash(Map<String, Object?> args) async {
    final env = await _environment();
    return bashExe.ensure(
      env,
      allowDownload: args['allowDownload'] != false,
      manifestUrl: _asNonEmptyString(args['manifestUrl']),
    );
  }

  // --- Helpers ---------------------------------------------------------------

  String _baseCwd(
    _ToolSession session,
    String? cwdParam,
    Map<String, String> env,
  ) {
    if (session.cwd case final tracked?) return tracked;
    if (cwdParam != null && cwdParam.isNotEmpty) {
      return _resolvePath(cwdParam, Directory.current.path, env);
    }
    return Directory.current.path;
  }

  String _resolvePath(String raw, String baseCwd, Map<String, String> env) {
    var expanded = AgentPaths.from(env).expandHome(raw);
    if (_windows) expanded = windowsDrivePath(expanded);
    return p.normalize(
      p.isAbsolute(expanded) ? expanded : p.join(baseCwd, expanded),
    );
  }

  static Future<List<int>> _peek(File file, int count) async {
    final out = <int>[];
    await for (final chunk in file.openRead(0, count)) {
      out.addAll(chunk);
      if (out.length >= count) break;
    }
    return out;
  }

  static String _fsMessage(FileSystemException error) {
    final detail = error.osError?.message;
    if (detail != null && detail.isNotEmpty) return '${error.message}: $detail';
    return error.message;
  }

  static String _mb(int bytes) =>
      '${(bytes / 1024 / 1024).toStringAsFixed(1)}MB';

  static String? _asString(Object? value) => value is String ? value : null;

  static String? _asNonEmptyString(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  static int? _asExactInt(Object? value) => switch (value) {
    final int n => n,
    final double d when d.isFinite && d == d.roundToDouble() => d.toInt(),
    _ => null,
  };

  static int? _asInt(Object? value) => switch (value) {
    final int n => n,
    final double d when d.isFinite => d.toInt(),
    _ => null,
  };
}

class _ToolSession {
  final ReadFileState files = ReadFileState();
  final Set<_RunningCommand> active = {};
  final Map<String, _BackgroundTask> backgroundTasks = {};
  final Set<String> cwdFiles = {};
  final Set<String> taskOutputFiles = {};
  int pendingBackgroundStarts = 0;
  String? initialCwd;
  String? cwd;
  bool closed = false;

  Future<void> close(bool windows) async {
    closed = true;
    final commands = [...active];
    for (final command in commands) {
      command.cancel();
    }
    final tasks = [...backgroundTasks.values];
    await Future.wait([
      for (final command in commands)
        command.done.timeout(
          const Duration(seconds: 6),
          onTimeout: () => killTree(
            command.process.pid,
            force: true,
            windows: windows,
            exited: command.process.exitCode.then<void>((_) {}),
          ),
        ),
      for (final task in tasks)
        if (task.isRunning)
          task.stop(markKilled: true, windows: windows)
        else
          task.done.timeout(const Duration(seconds: 2), onTimeout: () {}),
    ]);
    for (final path in [...cwdFiles]) {
      _deleteFileQuietly(path);
    }
    for (final path in [...taskOutputFiles]) {
      _deleteFileQuietly(path);
    }
    cwdFiles.clear();
    taskOutputFiles.clear();
    backgroundTasks.clear();
    files.clear();
  }
}

class _BackgroundTask {
  _BackgroundTask({
    required this.id,
    required this.sessionId,
    required this.command,
    required this.description,
    required this.outputFile,
    required this.process,
    required this._sink,
    required Duration timeout,
    required bool windows,
    required this._throttle,
    required this._maxChunkChars,
    required this._onUpdate,
  }) {
    _stdoutDecoder = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(_StringCallbackSink(_onDecoded));
    _stderrDecoder = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(_StringCallbackSink(_onDecoded));
    _output = ProcessOutput(
      process,
      (bytes) => _onBytes(bytes, _stdoutDecoder),
      (bytes) => _onBytes(bytes, _stderrDecoder),
    );
    _timeoutTimer = Timer(timeout, () {
      if (!isRunning) return;
      timedOut = true;
      unawaited(stop(markKilled: false, windows: windows));
    });
    unawaited(_watch());
  }

  final String id;
  final String sessionId;
  final String command;
  final String description;
  final String outputFile;
  final Process process;
  final IOSink _sink;
  final Duration _throttle;
  final int _maxChunkChars;
  final void Function(_BackgroundTask task, {String? outputChunk}) _onUpdate;

  late final ByteConversionSink _stdoutDecoder;
  late final ByteConversionSink _stderrDecoder;
  late final ProcessOutput _output;
  Timer? _timeoutTimer;
  Timer? _throttleTimer;

  String status = 'running';
  int? exitCode;
  bool timedOut = false;
  bool _killed = false;
  bool _sinkClosed = false;
  String _pendingChunk = '';
  Future<void>? _stopping;
  final Completer<void> _done = Completer<void>();

  bool get isRunning => status == 'running';
  Future<void> get done => _done.future;

  void _onBytes(List<int> bytes, ByteConversionSink decoder) {
    if (!_sinkClosed) {
      try {
        _sink.add(bytes);
      } on Object {
        _sinkClosed = true;
      }
    }
    decoder.add(bytes);
  }

  void _onDecoded(String chunk) {
    if (chunk.isEmpty) return;
    _pendingChunk = '$_pendingChunk$chunk';
    final cap = _maxChunkChars * 2;
    if (_pendingChunk.length > cap) {
      final cut = _safeSuffixStart(
        _pendingChunk,
        _pendingChunk.length - _maxChunkChars,
      );
      _pendingChunk = _pendingChunk.substring(cut);
    }
    _throttleTimer ??= Timer(_throttle, _flushChunk);
  }

  void _flushChunk() {
    _throttleTimer?.cancel();
    _throttleTimer = null;
    if (_pendingChunk.isEmpty || _done.isCompleted) return;
    final chunk = _takePendingChunk();
    if (chunk.isNotEmpty) _onUpdate(this, outputChunk: chunk);
  }

  String _takePendingChunk() {
    if (_pendingChunk.isEmpty) return '';
    final raw = _pendingChunk;
    _pendingChunk = '';
    if (raw.length <= _maxChunkChars) return raw;
    final cut = _safeSuffixStart(raw, raw.length - _maxChunkChars);
    return raw.substring(cut);
  }

  Future<void> _watch() async {
    int code;
    try {
      code = await process.exitCode;
    } on Object {
      code = -1;
    }
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
    _throttleTimer?.cancel();
    _throttleTimer = null;
    await _output.ended();
    for (final decoder in [_stdoutDecoder, _stderrDecoder]) {
      try {
        decoder.close();
      } on Object {
        // Ignore trailing decoder close issues.
      }
    }
    _throttleTimer?.cancel();
    _throttleTimer = null;
    _sinkClosed = true;
    await _closeSinkQuietly(_sink);
    exitCode = code;
    status = _killed
        ? 'killed'
        : (code == 0 && !timedOut)
        ? 'completed'
        : 'failed';
    final tail = _takePendingChunk();
    _onUpdate(this, outputChunk: tail.isEmpty ? null : tail);
    if (!_done.isCompleted) _done.complete();
  }

  Future<void> stop({required bool markKilled, required bool windows}) {
    if (markKilled && isRunning) {
      _killed = true;
      status = 'killed';
    }
    return _stopping ??= () async {
      _timeoutTimer?.cancel();
      _timeoutTimer = null;
      await killTree(
        process.pid,
        windows: windows,
        exited: process.exitCode.then<void>((_) {}),
      );
      await process.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () async {
          await killTree(
            process.pid,
            force: true,
            windows: windows,
            exited: process.exitCode.then<void>((_) {}),
          );
          return -9;
        },
      );
      await _done.future.timeout(const Duration(seconds: 2), onTimeout: () {});
    }();
  }
}

Future<void> _closeSinkQuietly(IOSink sink) async {
  try {
    await sink.flush();
  } on Object {
    // Best-effort flush.
  }
  try {
    await sink.close();
  } on Object {
    // Best-effort close.
  }
}

void _deleteFileQuietly(String path) {
  try {
    final file = File(path);
    if (file.existsSync()) file.deleteSync();
  } on FileSystemException {
    // Best-effort cleanup.
  }
}

class _RunningCommand {
  const _RunningCommand({
    required this.process,
    required this.cancel,
    required this.done,
  });

  final Process process;
  final void Function() cancel;
  final Future<void> done;
}

/// Decodes a UTF-8 byte stream while bounding memory to O([maxChars]) and
/// producing middle-truncated output matching [BashTool.truncateOutput].
class _BoundedStreamBuffer {
  _BoundedStreamBuffer(this.maxChars) : _spillThreshold = maxChars * 4 {
    _decoder = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(_StringCallbackSink(_append));
  }

  final int maxChars;
  final int _spillThreshold;
  late final ByteConversionSink _decoder;

  final StringBuffer _full = StringBuffer();
  bool _overflowed = false;
  String _head = '';
  String _tail = '';
  int _droppedNewlines = 0;

  void addBytes(List<int> bytes) => _decoder.add(bytes);

  void _append(String chunk) {
    if (chunk.isEmpty) return;
    if (!_overflowed) {
      _full.write(chunk);
      if (_full.length > _spillThreshold) {
        final all = _full.toString();
        _full.clear();
        final headEnd = _safePrefixEnd(all, maxChars ~/ 2);
        _head = all.substring(0, headEnd);
        _overflowed = true;
        _appendTail(all.substring(_safeSuffixStart(all, headEnd)));
      }
      return;
    }
    _appendTail(chunk);
  }

  void _appendTail(String chunk) {
    _tail = '$_tail$chunk';
    final keep = maxChars;
    if (_tail.length > keep * 2) {
      final cut = _safeSuffixStart(_tail, _tail.length - keep);
      _droppedNewlines += '\n'.allMatches(_tail.substring(0, cut)).length;
      _tail = _tail.substring(cut);
    }
  }

  String finish() {
    _decoder.close();
    if (!_overflowed) {
      final trimmed = _full.toString().replaceFirst(RegExp(r'\s+$'), '');
      return BashTool.truncateOutput(trimmed, maxChars);
    }
    final trimmedTail = _tail.replaceFirst(RegExp(r'\s+$'), '');
    final half = maxChars ~/ 2;
    String tail;
    if (trimmedTail.length > half) {
      final cut = _safeSuffixStart(trimmedTail, trimmedTail.length - half);
      _droppedNewlines += '\n'.allMatches(trimmedTail.substring(0, cut)).length;
      tail = trimmedTail.substring(cut);
    } else {
      tail = trimmedTail;
    }
    return '$_head\n\n... [$_droppedNewlines lines truncated] ...\n\n$tail';
  }
}

int _safePrefixEnd(String text, int end) {
  final clamped = end.clamp(0, text.length);
  if (clamped > 0 && clamped < text.length) {
    final prev = text.codeUnitAt(clamped - 1);
    if (prev >= 0xD800 && prev <= 0xDBFF) return clamped - 1;
  }
  return clamped;
}

int _safeSuffixStart(String text, int start) {
  final clamped = start.clamp(0, text.length);
  if (clamped > 0 && clamped < text.length) {
    final unit = text.codeUnitAt(clamped);
    if (unit >= 0xDC00 && unit <= 0xDFFF) return clamped + 1;
  }
  return clamped;
}

class _StringCallbackSink extends StringConversionSinkBase {
  _StringCallbackSink(this._onChunk);

  final void Function(String chunk) _onChunk;

  @override
  void addSlice(String str, int start, int end, bool isLast) {
    if (end > start) _onChunk(str.substring(start, end));
  }

  @override
  void close() {}
}
