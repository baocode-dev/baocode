import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:bao_agent/bao_agent.dart'
    show
        AgentPaths,
        ForeignBrief,
        ForeignMcpHost,
        McpManager,
        McpServer,
        SessionStore,
        mcpProtocolVersion,
        newUuid;
import 'package:meta/meta.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../claude/claude_environment.dart';
import '../claude/claude_unavailable.dart';
import 'acp_connection.dart';
import 'acp_to_claude.dart';
import 'agy_context.dart';
import 'agy_runtime.dart';
import 'control_channel.dart';
import 'handoff.dart';
import 'mcp_endpoint.dart';
import 'mcp_http_server.dart';
import 'swarm_model.dart';
import 'swarm_watcher.dart';

/// Pure-Dart options to launch an Antigravity ACP session via
/// [AgyTransportCore], shared between the desktop app and `baocode-server`.
class AgyLaunchOptions {
  const AgyLaunchOptions({
    required this.cwd,
    this.resume,
    this.model,
    this.permissionMode,
    this.effort,
    this.autocompact,
    this.persist = true,
    this.directories = const [],
    this.folderInstructions = true,
    this.instructions,
    this.ownPrompt = false,
    this.approvesAll = false,
    this.strictMcpConfig = false,
    this.sdkServers = const [],
    this.flagSettings = const {},
    this.baseEnvironment,
    this.brainDir,
    this.appendedSystemPrompt,
  });

  factory AgyLaunchOptions.fromJson(Map<String, Object?> json) =>
      AgyLaunchOptions(
        cwd: json['cwd'] as String,
        resume: json['resume'] as String?,
        model: json['model'] as String?,
        permissionMode: json['permissionMode'] as String?,
        effort: json['effort'] as String?,
        autocompact: (json['autocompact'] as num?)?.toInt(),
        persist: json['persist'] as bool? ?? true,
        directories: [
          for (final d in json['directories'] as List? ?? const []) '$d',
        ],
        folderInstructions: json['folderInstructions'] as bool? ?? true,
        instructions: json['instructions'] as String?,
        ownPrompt: json['ownPrompt'] as bool? ?? false,
        approvesAll: json['approvesAll'] as bool? ?? false,
        strictMcpConfig: json['strictMcpConfig'] as bool? ?? false,
        sdkServers: [
          for (final s in json['sdkServers'] as List? ?? const []) '$s',
        ],
        flagSettings: switch (json['flagSettings']) {
          final Map<Object?, Object?> m => m.cast<String, Object?>(),
          _ => const {},
        },
        baseEnvironment: switch (json['baseEnvironment']) {
          final Map<Object?, Object?> m => {
            for (final entry in m.entries) '${entry.key}': '${entry.value}',
          },
          _ => null,
        },
        brainDir: json['brainDir'] as String?,
        appendedSystemPrompt: json['appendedSystemPrompt'] as String?,
      );

  final String cwd;
  final String? resume;
  final String? model;
  final String? permissionMode;
  final String? effort;
  final int? autocompact;
  final bool persist;
  final List<String> directories;
  final bool folderInstructions;
  final String? instructions;
  final bool ownPrompt;
  final bool approvesAll;
  final bool strictMcpConfig;
  final List<String> sdkServers;
  final Map<String, Object?> flagSettings;
  final Map<String, String>? baseEnvironment;
  final String? brainDir;
  final String? appendedSystemPrompt;

  Map<String, Object?> toJson() => {
    'cwd': cwd,
    if (resume != null) 'resume': resume,
    if (model != null) 'model': model,
    if (permissionMode != null) 'permissionMode': permissionMode,
    if (effort != null) 'effort': effort,
    if (autocompact != null) 'autocompact': autocompact,
    'persist': persist,
    if (directories.isNotEmpty) 'directories': directories,
    'folderInstructions': folderInstructions,
    if (instructions != null) 'instructions': instructions,
    if (ownPrompt) 'ownPrompt': true,
    if (approvesAll) 'approvesAll': true,
    if (strictMcpConfig) 'strictMcpConfig': true,
    if (sdkServers.isNotEmpty) 'sdkServers': sdkServers,
    if (flagSettings.isNotEmpty) 'flagSettings': flagSettings,
    if (baseEnvironment != null) 'baseEnvironment': baseEnvironment,
    if (brainDir != null) 'brainDir': brainDir,
    if (appendedSystemPrompt != null)
      'appendedSystemPrompt': appendedSystemPrompt,
  };

  /// Default BaoCode chat formatting/citation prompt appended when
  /// [appendedSystemPrompt] is omitted.
  static const defaultAppendedSystemPrompt =
      '$_citingCode\n\n$_fileLinks\n\n$_formatting';

  static const _citingCode = '''
<citing_code>
You MUST use the following format when citing code regions or blocks:

```12:15:app/components/Todo.tsx
// ... existing code ...
```

This is the ONLY acceptable format for code citations. The format is ```startLine:endLine:filepath where startLine and endLine are line numbers.
</citing_code>''';

  static const _fileLinks = '''
<file_links>
When you mention a specific file or folder in your reply (one you read, changed, created or point the user to), write it as a markdown link so the user can open it with a click:

[display name](/absolute/path/to/file#L42)

- The target is always the file's full absolute path, wherever the file is and whatever folder your shell is in. Never a relative path (not lib/a.dart, ./a.dart or ../a.dart), never ~/, file://, vscode://, http:// or https:// for local files.
- On Windows the path starts with its drive, no slash before it: [Program.cs](C:/Users/me/app/Program.cs#L12).
- That path is the one on the machine your tools run on. For a file on another machine you reach from there over SSH (with ssh, scp or rsync), write ssh://<host>/<its absolute path there>, the host as you reached it: [app.log](ssh://devbox/var/log/app.log#L120).
- Add a line with #L42, or a range with #L42-L58; not :42 in the target.
- If the path contains spaces, wrap the target in angle brackets: [notes.md](</Users/me/My Project/docs/notes.md#L3>).
- The display name is usually the file name, optionally with the line: [chat_screen.dart:42](/Users/me/app/lib/chat/chat_screen.dart#L42).
- Link only paths you have seen exist, spelled exactly; do not guess or shorten them.
- Write each path as a link, not as bare text or in backticks; links do not work inside inline code or code blocks, which keep the format of <citing_code>.
</file_links>''';

  static const _formatting = r'''
<formatting>
The chat renders GitHub-flavored Markdown, and also:
- Math (TeX): inline $E=mc^2$ or \(...\); display $$...$$ or \[...\] on lines of their own. Not in a ```math fence, which shows as code.
- Mermaid: a ```mermaid block is drawn as a diagram (flowchart, sequence, class, state, ER, gantt, pie, mindmap, timeline, gitGraph…). Prefer flowchart LR to TD: the chat is wider than it is tall. Keep it under about 100 nodes and 200 lines, and quote labels with symbols: A["load (cached)"]; a larger or invalid one shows as its source.
- Images: ![alt](path/to/shot.png) shows a local image inline. If the path contains spaces, wrap it in angle brackets: ![alt](</Users/me/My Project/shot.png>).
- Folding: <details><summary>Title</summary> … </details>, the tags on lines of their own, folds long logs or output away.
Use them where they make the answer clearer (a diagram for a flow or a structure, math for a formula), not as decoration. Other HTML shows as text.

Writing style:
- Keep lists flat (at most one level; never nest bullet or numbered lists). To group items, use a heading (###) or a short bold lead-in followed by a flat list—never put sub-bullets under a bullet or use filenames as parent list items.
- Use inline code (backticks) sparingly: only for commands, config keys, or exact identifiers that need to be distinguished, not for every term or full function signatures with parameter lists.
- Summarize changes by user-visible behavior and outcome, not a file-by-file inventory of internal helpers or private symbols. Attach file links naturally at the end of a point, and mention internal function names only when the user asks for implementation details.
</formatting>''';
}

/// Pure-Dart Antigravity ACP session transport: translates between Claude
/// Code's stream-json protocol and `agy acp` (JSON-RPC 2.0 over stdio),
/// persisting conversations in Claude Code's jsonl layout, serving SDK MCP
/// tools over loopback HTTP, and watching native Swarm and subagent
/// transcripts.
class AgyTransportCore {
  AgyTransportCore._(
    this.options,
    this._runtime,
    this._store,
    this._environment, {
    String? brainDir,
  }) : _brainDir = brainDir ?? options.brainDir {
    _mode = options.permissionMode ?? 'default';
    if (_mode != 'plan') _modeBeforePlan = _mode;
    _model = options.model;
    _effort = options.effort;
    _sdkServers = [...options.sdkServers];
    _flagSettings = Map<String, Object?>.of(options.flagSettings);
    if (_syncLine case final line?) {
      _agySession = line.session;
      _synced = line.synced;
      _handedOff = line.handedOff;
      _used = line.used;
      _size = line.size;
    }
    _running[_store.sessionId] = this;
  }

  /// Those open, by the conversation's session id.
  static final Map<String, AgyTransportCore> _running = {};

  /// Deletes what agy keeps of the conversation [sessionId] (Claude Code's
  /// session, kept under [configDir]), its process ended first: each
  /// session of agy's its file notes. The file itself is left to delete.
  static Future<void> forget(
    String sessionId,
    String configDir, {
    required AgyRuntime runtime,
  }) async {
    await _running[sessionId]?._end();
    final ids = <String>{};
    final projects = Directory('$configDir/projects');
    if (projects.existsSync()) {
      for (final project in projects.listSync().whereType<Directory>()) {
        final file = File('${project.path}/$sessionId.jsonl');
        if (!file.existsSync()) continue;
        final List<String> lines;
        try {
          lines = await file.readAsLines(
            encoding: const Utf8Codec(allowMalformed: true),
          );
        } on FileSystemException {
          continue;
        }
        for (final line in lines) {
          if (!line.contains('"$syncType"')) continue;
          try {
            if (jsonDecode(line) case {
              'type': syncType,
              'agySessionId': final String id,
            }) {
              ids.add(id);
            }
          } on FormatException {
            // Cut short: no id in it.
          }
        }
      }
    }
    for (final id in ids) {
      await runtime.deleteSession(id);
    }
  }

  /// Closes it, and waits a while for agy to be gone: its files are let
  /// go of then.
  Future<void> _end() async {
    final gone = _connection?.exited;
    close();
    try {
      await gone?.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      // Deleted all the same: what it holds goes once it ends.
    }
  }

  final AgyLaunchOptions options;
  final AgyRuntime _runtime;
  final SessionStore _store;
  final Map<String, String> _environment;
  final String? _brainDir;
  late final DateTime _usageSince = _floorUtcSecond(DateTime.now());
  SwarmWatcher? _swarmWatcher;
  SwarmSnapshot? _swarm;

  static DateTime _floorUtcSecond(DateTime time) {
    final utc = time.toUtc();
    return DateTime.utc(
      utc.year,
      utc.month,
      utc.day,
      utc.hour,
      utc.minute,
      utc.second,
    );
  }

  String get sessionId => _store.sessionId;

  static Future<AgyTransportCore> start(
    AgyLaunchOptions options, {
    required AgyRuntime runtime,
    String? brainDir,
  }) async {
    if (!Directory(options.cwd).existsSync()) {
      throw ClaudeFolderGone(options.cwd);
    }
    if (await runtime.version() == null) {
      throw const ClaudeUnavailable(
        'Antigravity is not installed',
        detail: 'Install it in Settings → Models → Antigravity.',
      );
    }
    final base = options.baseEnvironment ?? await ClaudeEnvironment.of();
    final environment = {...base, ...ClaudeEnvironment.stateDirectory(base)};
    final id = options.resume ?? newUuid();
    final paths = AgentPaths.from(environment);
    final file =
        (options.resume != null ? paths.findSession(id) : null) ??
        paths.sessionFile(options.cwd, id);
    final store = options.resume != null && File(file).existsSync()
        ? await SessionStore.resumeAsync(
            sessionId: id,
            cwd: options.cwd,
            file: file,
            persist: options.persist,
          )
        : SessionStore(
            sessionId: id,
            cwd: options.cwd,
            file: options.persist ? file : null,
          );
    // Booted while the user writes, for the first message to go at once.
    runtime.warm();
    return AgyTransportCore._(
      options,
      runtime,
      store,
      environment,
      brainDir: brainDir,
    );
  }

  /// What the kernel reads: asynchronous, as a process's output is.
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();

  Stream<Map<String, Object?>> get messages => _out.stream;

  Future<void> get exited => _out.done;

  void _emit(Map<String, Object?> message) {
    if (!_out.isClosed) {
      _out.add({...message, 'session_id': _store.sessionId});
    }
  }

  /// What this asks the kernel: tools' approvals, the edit watch's hooks,
  /// the app's MCP servers.
  late final ControlChannel _kernel = ControlChannel(_emit);

  late String _mode;
  String? _modeBeforePlan;
  String? _currentAcpMode;
  String? _pendingAcpMode;
  Future<void>? _modeSync;
  String? _model;
  String? _effort;
  List<String> _sdkServers = const [];
  late Map<String, Object?> _flagSettings;

  /// The hooks the kernel has called back (`initialize`'s), by event.
  Map<String, Object?> _hooks = const {};

  // --- What the kernel says ------------------------------------------------------

  void write(Map<String, Object?> message) {
    if (_closed) return;
    switch (message['type']) {
      case 'control_request':
        unawaited(
          _control(
            message['request_id'] as String,
            (message['request'] as Map).cast<String, Object?>(),
          ),
        );
      case 'control_response':
        _kernel.receive(message);
      case 'user':
        if (_steer(message)) return;
        _queue.add(message);
        _next();
    }
  }

  void _respond(String id, [Map<String, Object?> payload = const {}]) => _emit({
    'type': 'control_response',
    'response': {'subtype': 'success', 'request_id': id, 'response': payload},
  });

  void _refuse(String id, String error) => _emit({
    'type': 'control_response',
    'response': {'subtype': 'error', 'request_id': id, 'error': error},
  });

  Future<void> _control(String id, Map<String, Object?> request) async {
    switch (request['subtype']) {
      case 'initialize':
        _hooks = (request['hooks'] as Map? ?? const {}).cast<String, Object?>();
        if (request['sdkMcpServers'] case final List<Object?> servers) {
          _sdkServers = [for (final name in servers) '$name'];
        }
        // Start connecting configured MCP servers in the background so
        // `initialize` returns immediately while servers warm up.
        unawaited(_ensureMcpStarted());
        await _ensureBriefAsync(prepareAutoMemory: false);
        if (_closed) return;
        final commands = _commandList;
        _lastCommandsJson = jsonEncode(commands);
        _respond(id, {
          'commands': commands,
          'models': const [],
          'current_permission_mode': _mode,
        });
        _watchSwarm(asyncInit: true);
      case 'set_model':
        _model = switch (request['model']) {
          final String model when model.isNotEmpty && model != 'default' =>
            model,
          _ => _model,
        };
        _respond(id);
        unawaited(_applyOption('model', _model));
      case 'apply_flag_settings':
        final settings = request['settings'] as Map? ?? const {};
        if (settings['effortLevel'] case final String effort) {
          _effort = effort;
          unawaited(_applyOption('thought_level', _effort));
        }
        if (settings.containsKey('permissions')) {
          final next = Map<String, Object?>.of(_flagSettings);
          final permissions = settings['permissions'];
          if (permissions is Map) {
            next['permissions'] = permissions.cast<String, Object?>();
          } else {
            next.remove('permissions');
          }
          _flagSettings = next;
          _mcpHost?.applyFlagSettings(_flagSettings);
          if (_mcpManager != null) {
            await _mcpReady;
            if (!_closed) {
              await _mcpManager?.syncDenied();
              _syncMcpAfterChange();
            }
          } else {
            _syncMcpAfterChange();
          }
          if (!_closed) _emitCommandsIfChanged();
        }
        _respond(id);
      case 'get_settings':
        _respond(id, {
          'applied': {'model': _model, 'effort': _effort},
        });
      case 'set_permission_mode':
        final nextMode = request['mode'] as String? ?? _mode;
        _setLocalMode(nextMode);
        if (_open && _connection != null && _agySession != null) {
          await _applyAcpMode();
        }
        _respond(id, {'mode': _mode});
      case 'interrupt':
        _respond(id);
        _interrupt();
      case 'stop_task':
        final taskId = '${request['task_id'] ?? ''}';
        if (taskId.startsWith('swarm-worker:')) {
          final name = taskId.substring('swarm-worker:'.length);
          final stopped = _stopSwarmWorker(name);
          _respond(id, {'stopped': stopped});
        } else if (_subagentConvIds[taskId] case final convId?) {
          _connection?.notify('session/cancel', {'sessionId': convId});
          _subagentWatches[taskId]?.markStopped();
          _settleSubagentTask(taskId, status: 'stopped');
          _respond(id, {'stopped': true});
        } else {
          _respond(id, {'stopped': false});
        }
      case 'rename_session':
        final title = '${request['title'] ?? ''}'.trim();
        if (title.isEmpty) {
          _refuse(id, 'A title is required');
          return;
        }
        _store.note({'type': 'custom-title', 'customTitle': title});
        _respond(id);
        _emit({
          'type': 'system',
          'subtype': 'session_title_changed',
          'title': title,
        });
      case 'get_context_usage':
        await _ensureBriefAsync(prepareAutoMemory: false);
        if (_closed) return;
        _respond(id, _contextUsage());
      case 'rewind_conversation':
        _respond(id, await _rewind(request));
      case 'mcp_status':
        await _ensureMcpStarted();
        if (_closed) return;
        _respond(
          id,
          _mcpManager?.status() ?? const {'mcpServers': <Object?>[]},
        );
      case 'mcp_toggle':
        await _ensureMcpStarted();
        if (_closed) return;
        try {
          await _mcpManager!.toggle(
            '${request['serverName']}',
            request['enabled'] == true,
          );
          _syncMcpAfterChange();
          _respond(id);
        } on Object catch (error) {
          _refuse(id, '$error');
        }
      case 'mcp_reconnect':
        await _ensureMcpStarted();
        if (_closed) return;
        try {
          await _mcpManager!.reconnect('${request['serverName']}');
          _syncMcpAfterChange();
          _respond(id);
        } on Object catch (error) {
          _refuse(id, '$error');
        }
      case 'mcp_authenticate':
        await _ensureMcpStarted();
        if (_closed) return;
        try {
          final url = await _mcpManager!.authenticate(
            '${request['serverName']}',
          );
          if (url == null) {
            _respond(id);
          } else {
            _respond(id, {
              'authUrl': '$url',
              'requiresUserAction': true,
              'callbackExpected': true,
            });
          }
        } on Object catch (error) {
          _refuse(id, '$error');
        }
      case 'cancel_async_message':
        final uuid = request['message_uuid'];
        final queued = _queue.indexWhere((m) => m['uuid'] == uuid);
        if (queued >= 0) {
          _queue.removeAt(queued);
          _emit({
            'type': 'command_lifecycle',
            'command_uuid': uuid,
            'state': 'cancelled',
          });
        }
        _respond(id, {'cancelled': queued >= 0});
      default:
        _refuse(id, 'Not supported on Antigravity');
    }
  }

  // --- Turns -----------------------------------------------------------------------

  /// Messages waiting for the turn running to end (as the user would have
  /// them, or the turn not yet prompted; see [_steer]).
  final List<Map<String, Object?>> _queue = [];
  _Turn? _turn;

  void _next() {
    if (_turn != null || _queue.isEmpty || _closed) return;
    unawaited(_run(_queue.removeAt(0)));
  }

  static List<Map<String, Object?>> _contentOf(Map<String, Object?> message) =>
      ((message['message'] as Map?)?['content'] as List? ?? [])
          .whereType<Map<Object?, Object?>>()
          .map((block) => block.cast<String, Object?>())
          .toList();

  /// The user's message [uuid] kept, and told as taken up.
  void _takeUp(
    String uuid,
    List<Map<String, Object?>> content, {
    bool localOnly = false,
  }) {
    final entry = _store.append({
      'type': 'user',
      'message': {'role': 'user', 'content': content},
      'uuid': uuid,
      if (localOnly) 'agyLocalOnly': true,
    });
    _emit({
      'type': 'user',
      'message': entry['message'],
      'parent_tool_use_id': null,
      'uuid': uuid,
      'isReplay': true,
      'timestamp': entry['timestamp'],
    });
    _emit({
      'type': 'command_lifecycle',
      'command_uuid': uuid,
      'state': 'started',
    });
  }

  /// Whether any foreground tool call of the main session is still executing
  /// (excluding backgrounded commands and child subagent tool calls).
  bool get _hasRunningForegroundTool => _calls.values.any(
    (c) =>
        c.told &&
        !c.done &&
        c.acp.running &&
        !_bgCommands.containsKey(c.claudeId) &&
        c.parentToolUseId == null,
  );

  /// Folds [message] into the turn running, where the user would have it
  /// so (`priority` next or now, as the CLI folds one in between its tool
  /// calls): agy takes a prompt sent mid-turn in, ending the one before at
  /// once, the turn going on in the new one's. While a foreground tool call
  /// is still running, `priority: next` waits in `_queue` (visible and
  /// editable/cancellable in the QueuePanel) until the tool finishes, then
  /// folds in via [_drainSteerableQueued]; `priority: now` steers at once.
  /// Not while a question or an approval waits on the user.
  bool _steer(Map<String, Object?> message) {
    final turn = _turn;
    final connection = _connection;
    final session = _agySession;
    final priority = message['priority'];
    if (priority != 'next' && priority != 'now') {
      return false;
    }
    if (priority == 'next' && _hasRunningForegroundTool) {
      return false;
    }
    if (turn == null ||
        turn.cancelled ||
        turn.prompt == null ||
        !_open ||
        connection == null ||
        session == null ||
        _asked.isNotEmpty ||
        _notificationDrain != null) {
      return false;
    }
    final uuid = message['uuid'] as String? ?? newUuid();
    final content = _contentOf(message);
    // Never steer `/compact`, `/plan`, or `/swarm` (while in plan mode) into
    // an active turn: they need their own turn so mode switches, compacting
    // status, and boundaries emit cleanly.
    final slashName = _slashCommandIn(content)?.name;
    if (slashName == 'compact' ||
        slashName == 'plan' ||
        (slashName == 'swarm' && _mode == 'plan')) {
      return false;
    }
    _closeOpen();
    _takeUp(uuid, content);
    turn
      ..begun = DateTime.now()
      ..prompt = connection.request('session/prompt', {
        'sessionId': session,
        'prompt': _acpPrompt(content),
      });
    return true;
  }

  /// Steers the next queued `priority: next`/`now` message into the active
  /// turn once no foreground tool call is running.
  void _drainSteerableQueued() {
    if (_queue.isEmpty || _hasRunningForegroundTool) return;
    final next = _queue.first;
    if (_steer(next)) {
      _queue.removeAt(0);
    }
  }

  Future<void> _run(Map<String, Object?> message) async {
    final uuid = message['uuid'] as String? ?? newUuid();
    final turn = _turn = _Turn(uuid);
    _lastUsed = DateTime.now();
    _idleTimer?.cancel();
    final content = _contentOf(message);
    final slash = _slashCommandIn(content);
    final isCompact = slash?.name == 'compact';
    final isPlanSlash = slash?.name == 'plan';
    final isSwarmSlash = slash?.name == 'swarm';
    final hasImages = content.any((block) => block['type'] == 'image');
    final isBarePlan = isPlanSlash && slash!.args.isEmpty && !hasImages;
    turn.compacting = isCompact;
    turn.startedWithPlanSlash = isPlanSlash;
    final enteredPlanBySlash = isPlanSlash && _mode != 'plan';
    final exitedPlanBySwarm = isSwarmSlash && _mode == 'plan';
    if (enteredPlanBySlash) {
      _setLocalMode('plan');
    } else if (exitedPlanBySwarm) {
      _setLocalMode(_modeBeforePlan ?? 'default');
    }
    final preCompactUsed = _used;
    _emit({
      'type': 'system',
      'subtype': 'init',
      'cwd': options.cwd,
      'model': _model,
      'effort': _effort,
      'permissionMode': _mode,
      'tools': const <String>[],
    });
    _emit({
      'type': 'system',
      'subtype': 'session_state_changed',
      'state': 'running',
    });
    // What agy has not seen: the conversation as it was before this,
    // excluding local-only commands (such as bare `/plan`).
    final before = [
      for (final entry in _store.chain)
        if (entry['agyLocalOnly'] != true) entry,
    ];
    if (!isBarePlan) {
      await _syncCredentials(hasHistory: before.isNotEmpty);
    }
    _takeUp(uuid, content, localOnly: isBarePlan);
    if (enteredPlanBySlash || isBarePlan || exitedPlanBySwarm) {
      _emit({'type': 'system', 'subtype': 'status', 'permissionMode': _mode});
    }
    if (isBarePlan) {
      if (_open && _connection != null && _agySession != null) {
        await _applyAcpMode();
      }
      _turn = null;
      final size = _size;
      _emit({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'duration_ms': DateTime.now().difference(turn.begun).inMilliseconds,
        'usage': const {
          'input_tokens': 0,
          'output_tokens': 0,
          'cache_read_input_tokens': 0,
          'cache_creation_input_tokens': 0,
          'reasoning_tokens': 0,
        },
        if (_model case final model?)
          'modelUsage': {
            model: {'contextWindow': ?size},
          },
      });
      _emit({
        'type': 'system',
        'subtype': 'session_state_changed',
        'state': 'idle',
      });
      _idleSoon();
      _next();
      return;
    }
    if (isCompact) {
      _emit({'type': 'system', 'subtype': 'status', 'status': 'compacting'});
    }
    String? error;
    String? stopReason;
    var preCheckpoints = 0;
    var checked = DateTime.now();
    final watchdog = Timer.periodic(checkEvery, (_) {
      final now = DateTime.now();
      // Woken from sleep: the time asleep is not agy's silence.
      final slept = now.difference(checked) > checkEvery + _sleepTolerance;
      checked = now;
      if (slept || _waiting(turn)) {
        turn.heard = now;
        return;
      }
      final limit = _hasActiveBackgroundAgents
          ? backgroundStallAfter
          : stallAfter;
      if (now.difference(turn.heard) < limit) return;
      turn.stalled = true;
      _interrupt();
      _dropConnection();
    });
    try {
      final session = await _session();
      await _applyAcpMode();
      preCheckpoints = (await _readMainCheckpointsAsync()).length;
      if (_closed || _connection == null) {
        throw const AcpError(AcpError.closedCode, 'Antigravity stopped');
      }
      final expandedCommand = slash != null && slash.name.startsWith('mcp__')
          ? await _expandMcpPromptAsync(slash.name, slash.args)
          : null;
      if (_closed || _connection == null) {
        throw const AcpError(AcpError.closedCode, 'Antigravity stopped');
      }
      final transcriptFile = _writeHandoffTranscript(session, before);
      final sessionFile = switch (_store.file) {
        final path? when File(path).existsSync() => path,
        _ => null,
      };
      final handoff = handoffReminder(
        before,
        syncedUuid: _synced,
        transcriptFile: transcriptFile,
        sessionFile: sessionFile,
      );
      if (handoff != null) _handedOff += agyTokens(handoff);
      turn.prompt = _connection!.request('session/prompt', {
        'sessionId': session,
        'prompt': _acpPrompt(
          content,
          handoff: handoff,
          expandedCommand: expandedCommand,
        ),
      });
      // Ended by one the user folded in ([_steer]): on in that one.
      while (true) {
        final prompt = turn.prompt!;
        final response = await prompt;
        _usageOf(response['usage']);
        if (!identical(prompt, turn.prompt)) continue;
        stopReason = response['stopReason'] as String?;
        break;
      }
    } on AgyUnavailable catch (unavailable) {
      error = unavailable.signIn
          ? 'Sign in to Antigravity in Settings → Models → Antigravity.'
          : '$unavailable';
    } on AcpError catch (failure) {
      error = turn.stalled
          ? 'Antigravity stopped answering, and was restarted.'
          : failure.closed && turn.cancelled
          ? null
          : _said(failure.message, failure.data);
      if (failure.closed || (error != null && isAgySignInRequired(error))) {
        _dropConnection();
      }
    } finally {
      watchdog.cancel();
      if (isCompact) {
        _emit({'type': 'system', 'subtype': 'status', 'status': null});
      }
    }
    await _drainNotifications();
    if (_closed) {
      _turn = null;
      return;
    }
    _closeOpen();
    final interrupted = turn.cancelled || stopReason == 'cancelled';
    _settleCalls(interrupted: interrupted || error != null);
    if (interrupted) {
      _appendUser('[Request interrupted by user]');
    }
    var compacted = false;
    if (error == null && !interrupted) {
      await _presentPlan(turn);
      final postCheckpoints = await _readMainCheckpointsAsync();
      if (_closed) {
        _turn = null;
        return;
      }
      final newCheckpoint = postCheckpoints.length > preCheckpoints
          ? postCheckpoints.last
          : null;
      if (newCheckpoint != null ||
          (isCompact && (_brainDir == null || !turn.emittedText))) {
        compacted = true;
        _recordCompaction(
          trigger: isCompact ? 'manual' : 'auto',
          beforeUsed: preCompactUsed ?? turn.compactingPreUsed,
          summary: newCheckpoint,
        );
      }
    }
    if (error == null && _agySession != null) {
      _synced = _store.leaf;
      _store.note({
        'type': syncType,
        'agySessionId': _agySession,
        'syncedUuid': _synced,
        'handedOff': _handedOff,
        'used': ?_used,
        'size': ?_size,
      });
    }
    _swarmWatcher?.checkNow();
    for (final watch in [..._subagentWatches.values]) {
      watch.poll();
    }
    _turn = null;
    final size = _size;
    final compactedOnly = isCompact && compacted && !turn.emittedText;
    _emit({
      'type': 'result',
      'subtype': interrupted || error != null
          ? 'error_during_execution'
          : 'success',
      'is_error': error != null,
      'result': ?error,
      'duration_ms': DateTime.now().difference(turn.begun).inMilliseconds,
      'usage': compactedOnly
          ? const {
              'input_tokens': 0,
              'output_tokens': 0,
              'cache_read_input_tokens': 0,
              'cache_creation_input_tokens': 0,
              'reasoning_tokens': 0,
            }
          : {
              'input_tokens': turn.inputTokens ?? _used ?? 0,
              'output_tokens': turn.outputTokens ?? 0,
              'cache_read_input_tokens': turn.cacheRead,
              'cache_creation_input_tokens': turn.cacheWrite,
              'reasoning_tokens': turn.thought,
            },
      if (_model case final model?)
        'modelUsage': {
          model: {'contextWindow': ?size},
        },
    });
    _emit({
      'type': 'system',
      'subtype': 'session_state_changed',
      'state': 'idle',
    });
    _idleSoon();
    _next();
  }

  static final _slashCommandPattern = RegExp(
    r'^/([A-Za-z0-9][A-Za-z0-9:_-]*)(?:\s+([\s\S]*))?$',
  );

  static bool _isSystemReminderText(String text) =>
      text.trimLeft().startsWith('<system-reminder>');

  /// Parses a leading `/command` from [text] (trimmed left), returning its
  /// lowercase name (without `/`) and trimmed remainder, or null when [text]
  /// is not a slash command (e.g. plain prose or a path like `/Users/a/b`).
  static ({String name, String args})? _parseSlashCommand(String text) {
    final trimmed = text.trimLeft();
    if (!trimmed.startsWith('/')) return null;
    final match = _slashCommandPattern.firstMatch(trimmed);
    if (match == null) return null;
    return (
      name: match.group(1)!.toLowerCase(),
      args: (match.group(2) ?? '').trim(),
    );
  }

  /// Finds the user's leading slash command text block in [content] (always
  /// the last non-reminder text block in Claude Code's content array), or null
  /// when the message is not a slash command.
  static ({int index, String name, String args, String text})? _slashCommandIn(
    List<Map<String, Object?>> content,
  ) {
    for (var i = content.length - 1; i >= 0; i--) {
      final block = content[i];
      if (block['type'] != 'text') continue;
      final text = block['text'];
      if (text is! String) continue;
      final trimmed = text.trim();
      if (trimmed.isEmpty) continue;
      if (_isSystemReminderText(trimmed)) continue;
      final parsed = _parseSlashCommand(trimmed);
      if (parsed == null) return null;
      return (index: i, name: parsed.name, args: parsed.args, text: trimmed);
    }
    return null;
  }

  static Map<String, Object?>? _acpBlock(Map<String, Object?> block) =>
      switch (block) {
        {'type': 'text', 'text': final String text} => {
          'type': 'text',
          'text': text,
        },
        {
          'type': 'image',
          'source': {
            'type': 'base64',
            'media_type': final String type,
            'data': final String data,
          },
        } =>
          {'type': 'image', 'mimeType': type, 'data': data},
        _ => null,
      };

  /// Expands `/mcp__<server>__<prompt> [args]` from a connected external MCP
  /// server into a prompt block for `agy acp`.
  Future<String?> _expandMcpPromptAsync(String lowerName, String args) async {
    await _ensureMcpStarted().timeout(
      const Duration(seconds: 5),
      onTimeout: () {},
    );
    final manager = _mcpManager;
    if (manager == null) return null;
    for (final server in manager.servers.values) {
      if (!server.connected || _isMcpServerDenied(server.name)) continue;
      for (final prompt in server.prompts) {
        final rawPromptName = '${prompt['name'] ?? ''}';
        if (rawPromptName.isEmpty) continue;
        final fullName = 'mcp__${server.name}__$rawPromptName';
        if (fullName.toLowerCase() != lowerName) continue;
        final argNames = [
          for (final arg in prompt['arguments'] as List? ?? const [])
            if (arg is Map && arg['name'] != null) '${arg['name']}',
        ];
        final values = args.isEmpty ? <String>[] : args.split(RegExp(r'\s+'));
        final arguments = <String, String>{
          for (final (i, key) in argNames.indexed)
            if (i < values.length)
              key: i == argNames.length - 1
                  ? values.sublist(i).join(' ')
                  : values[i],
        };
        try {
          final result = await manager.getPrompt(
            server,
            rawPromptName,
            arguments,
          );
          final body = [
            for (final raw in result['messages'] as List? ?? const [])
              if (raw is Map)
                switch (raw['content']) {
                  {'type': 'text', 'text': final String text} => text,
                  final List<Object?> parts => [
                    for (final part in parts)
                      if (part case {'type': 'text', 'text': final String text})
                        text,
                  ].join('\n'),
                  _ => '',
                },
          ].where((text) => text.isNotEmpty).join('\n\n');
          final header = [
            '<command-message>$fullName</command-message>',
            '<command-name>/$fullName</command-name>',
            if (args.isNotEmpty) '<command-args>$args</command-args>',
          ].join('\n');
          return body.isEmpty ? header : '$header\n\n$body';
        } on Object {
          return null;
        }
      }
    }
    return null;
  }

  /// [content] (Claude's blocks) as ACP's, with optional [handoff] reminder
  /// and [expandedCommand] replacement for an expanded MCP prompt.
  ///
  /// Claude Code expects the user's text last (after `<system-reminder>` notes
  /// and `[Image #N]` labels), whereas `agy acp` concatenates text blocks in
  /// order and only triggers a built-in slash command (`/compact`, `/plan`,
  /// `/swarm`, `/goal`, `/grill-me`, …) when `<USER_REQUEST>` starts with
  /// `/<command>`. For matched user skills/commands, [expandedCommand] replaces
  /// the slash command block in place (preserving normal block order, images,
  /// and reminders). For built-in/unexpanded slash commands, the command block
  /// is placed first with `\n`-separated trailing blocks; for `/compact`,
  /// synthetic `<system-reminder>` notes are dropped so `agy` does not treat
  /// them as compaction instructions or run an unwanted follow-up reply.
  static List<Map<String, Object?>> _acpPrompt(
    List<Map<String, Object?>> content, {
    String? handoff,
    String? expandedCommand,
  }) {
    final slash = _slashCommandIn(content);
    if (slash == null) {
      return [
        if (handoff != null) {'type': 'text', 'text': handoff},
        for (final block in content) ?_acpBlock(block),
      ];
    }
    if (expandedCommand != null) {
      return [
        if (handoff != null) {'type': 'text', 'text': handoff},
        for (var i = 0; i < content.length; i++)
          if (i == slash.index)
            {'type': 'text', 'text': expandedCommand}
          else
            ?_acpBlock(content[i]),
      ];
    }

    final out = <Map<String, Object?>>[
      {'type': 'text', 'text': slash.text},
    ];
    void appendText(String text) {
      if (text.isEmpty) return;
      out.add({
        'type': 'text',
        'text': text.startsWith('\n') ? text : '\n$text',
      });
    }

    if (handoff != null) {
      appendText(handoff);
    }
    final isCompact = slash.name == 'compact';
    for (var i = 0; i < content.length; i++) {
      if (i == slash.index) continue;
      final block = content[i];
      if (block['type'] == 'text') {
        final text = block['text'];
        if (text is! String || text.isEmpty) continue;
        if (isCompact && _isSystemReminderText(text)) continue;
        appendText(text);
      } else if (_acpBlock(block) case final mapped?) {
        out.add(mapped);
      }
    }
    return out;
  }

  /// Writes a lossless Markdown transcript of the unseen active-branch history
  /// into `<brainDir>/<agySessionId>/scratch/handoff-<n>.md` so Antigravity
  /// can read any complete tool call input, tool result, or omitted turn on
  /// demand without extra permissions. Returns the written path, or null when
  /// there is nothing to hand off or `_brainDir` is unavailable.
  String? _writeHandoffTranscript(
    String agySessionId,
    List<Map<String, Object?>> before,
  ) {
    final brainDir = _brainDir;
    if (brainDir == null || brainDir.isEmpty) return null;
    final markdown = handoffTranscript(before, syncedUuid: _synced);
    if (markdown == null) return null;
    try {
      final scratch = Directory(p.join(brainDir, agySessionId, 'scratch'));
      scratch.createSync(recursive: true);
      var index = 1;
      while (File(p.join(scratch.path, 'handoff-$index.md')).existsSync()) {
        index++;
      }
      final file = File(p.join(scratch.path, 'handoff-$index.md'));
      file.writeAsStringSync(markdown);
      return file.path;
    } on FileSystemException {
      return null;
    }
  }

  /// Byte delta threshold above which [_readMainCheckpointsAsync] offloads
  /// incremental transcript reading and JSONL decoding to [Isolate.run].
  @visibleForTesting
  static int mainTranscriptIsolateThresholdBytes = 128 * 1024;

  Future<void>? _mainTranscriptSync;

  /// Incrementally synchronizes [_mainTranscript] with the session's local
  /// `transcript.jsonl` without blocking the UI isolate: small deltas use async
  /// file I/O, while deltas at or above [mainTranscriptIsolateThresholdBytes]
  /// offload reading and JSONL decoding to [Isolate.run]. Concurrent callers
  /// serialize behind the active sync so byte offsets never race.
  Future<void> _syncMainTranscriptAsync() {
    final previous = _mainTranscriptSync ?? Future<void>.value();
    late final Future<void> current;
    current = previous
        .catchError((Object _) {})
        .then((_) => _doSyncMainTranscriptAsync())
        .whenComplete(() {
          if (identical(_mainTranscriptSync, current)) {
            _mainTranscriptSync = null;
          }
        });
    return _mainTranscriptSync = current;
  }

  Future<void> _doSyncMainTranscriptAsync() async {
    if (_closed) return;
    final file = _mainTranscriptFile();
    if (file == null) return;
    final FileStat stat;
    try {
      stat = await file.stat();
    } on FileSystemException {
      return;
    }
    if (_closed || _mainTranscriptFile()?.path != file.path) return;
    final pendingBytes = _mainTranscript.pendingBytesForStat(file, stat);
    if (pendingBytes >= mainTranscriptIsolateThresholdBytes) {
      final startPath = _mainTranscript.path;
      final startOffset = _mainTranscript.offset;
      final startSize = _mainTranscript.size;
      final stateCopy = _mainTranscript;
      final filePath = file.path;
      _mainTranscriptIsolateOffloadCount++;
      try {
        final res = await _syncMainTranscriptAsideAsync(filePath, stateCopy);
        if (_closed) return;
        if (_mainTranscript.path == startPath &&
            _mainTranscript.offset == startOffset &&
            _mainTranscript.size == startSize &&
            _mainTranscriptFile()?.path == filePath) {
          _mainTranscript = res.state;
          if (res.wasReset) _claimedTranscriptSteps.clear();
          return;
        }
      } on Object {
        if (_closed) return;
      }
    }
    if (await _mainTranscript.syncFromFileAsync(file, stat: stat)) {
      _claimedTranscriptSteps.clear();
    }
  }

  /// All `CHECKPOINT` compaction summaries written by `agy` in the current
  /// session's local `transcript.jsonl`, read incrementally by byte offset and
  /// offloaded to [Isolate.run] when the unread delta exceeds
  /// [mainTranscriptIsolateThresholdBytes].
  Future<List<String>> _readMainCheckpointsAsync() async {
    await _syncMainTranscriptAsync();
    if (_closed) return const [];
    return _mainTranscript.effectiveCheckpoints();
  }

  /// Emits (and, when [summary] is available, persists) a `compact_boundary`
  /// after `agy` compacts the conversation.
  void _recordCompaction({
    required String trigger,
    required int? beforeUsed,
    String? summary,
  }) {
    final int? afterUsed;
    if (beforeUsed != null && beforeUsed > 0 && summary != null) {
      final breakdown = _contextUsage(used: beforeUsed);
      final categories = breakdown['categories'] as List? ?? const [];
      var base = 0;
      for (final category in categories) {
        if (category
            case {
              'kind': 'used',
              'name': final String name,
              'tokens': final int tokens,
            }
            when name != 'Messages') {
          base += tokens;
        }
      }
      final estimated = base + agyTokens(summary);
      afterUsed = estimated > 0 && estimated < beforeUsed ? estimated : null;
    } else {
      afterUsed = null;
    }
    _handedOff = 0;
    if (afterUsed != null) {
      _used = afterUsed;
    }
    String? boundaryUuid;
    // Only write compact_boundary into SessionStore when we also have the
    // checkpoint summary to follow it; otherwise switching back to Claude
    // Code / bao_agent would resume after the boundary with an empty context.
    if (summary != null) {
      final boundary = _store.append({
        'type': 'system',
        'subtype': 'compact_boundary',
        'content': 'Conversation compacted',
        'isMeta': false,
        'level': 'info',
        'parentUuid': null,
        'logicalParentUuid': _store.leaf,
        'compactMetadata': {
          'trigger': trigger,
          if (beforeUsed != null && beforeUsed > 0) 'preTokens': beforeUsed,
          if (_size != null && _size! > 0) 'contextWindow': _size,
        },
      });
      boundaryUuid = boundary['uuid'] as String?;
      _store.append({
        'type': 'user',
        'message': {'role': 'user', 'content': summary},
        'isCompactSummary': true,
        'isVisibleInTranscriptOnly': true,
      });
    }
    _emit({
      'type': 'system',
      'subtype': 'compact_boundary',
      'compact_metadata': {
        'trigger': trigger,
        if (beforeUsed != null && beforeUsed > 0) 'pre_tokens': beforeUsed,
        'post_tokens': ?afterUsed,
        if (_size != null && _size! > 0) 'context_window': _size,
      },
      'uuid': boundaryUuid ?? newUuid(),
    });
    if (afterUsed != null) {
      _emit({
        'type': 'system',
        'subtype': 'context_usage',
        'usage': _contextUsage(),
      });
    }
  }

  static String _said(String message, Object? data) => switch (data) {
    final String detail when detail.isNotEmpty => '$message: $detail',
    {'details': final String detail} when detail.isNotEmpty =>
      '$message: $detail',
    _ => message,
  };

  /// How long a turn goes without a word from agy, nothing waited on,
  /// before it is taken to hang: Google's models take a minute or two at
  /// times, retrying when busy, saying nothing meanwhile.
  @visibleForTesting
  static Duration stallAfter = const Duration(minutes: 15);

  /// How long a turn goes without any ACP or background-agent activity while
  /// background subagents or native swarm workers are active before it is
  /// taken to hang: a subagent with a large context or long output may retry
  /// across transient network drops for 20+ minutes without writing a new
  /// transcript step.
  @visibleForTesting
  static Duration backgroundStallAfter = const Duration(minutes: 45);

  /// How often a turn's silence is checked.
  @visibleForTesting
  static Duration checkEvery = const Duration(minutes: 1);

  /// A check this much later than due: the machine slept in between.
  static const _sleepTolerance = Duration(seconds: 10);

  /// How long agy has to end a turn cancelled, before its process is
  /// ended (a known fault of agy's: a cancel not heard).
  @visibleForTesting
  static Duration cancelGrace = const Duration(seconds: 15);

  /// Whether agy's silence in [turn] is a wait, not a hang: on the user
  /// (an approval), on a tool or non-daemon background command running (a long
  /// command; with no limit, as a build or tests may take long), or on one of
  /// the app's MCP servers.
  bool _waiting(_Turn turn) =>
      _asked.isNotEmpty ||
      _mcpOpen > 0 ||
      _bgCommands.values.any((bg) => !bg.isDaemon) ||
      turn.calls.any((id) {
        final call = _calls[id];
        if (call == null || !call.acp.running) return false;
        return !(_bgCommands[call.claudeId]?.isDaemon ?? false);
      });

  /// Whether background subagents or native swarm workers are still active
  /// while the main turn waits on them.
  bool get _hasActiveBackgroundAgents =>
      _activeSubagentTasks.isNotEmpty || (_swarm?.hasActiveWorkers ?? false);

  void _noteBackgroundActivity() {
    _turn?.heard = DateTime.now();
  }

  void _interrupt() {
    _stopAllActiveSwarmWorkers();
    final turn = _turn;
    if (turn == null || turn.cancelled) return;
    turn.cancelled = true;
    for (final asked in [..._asked.values]) {
      if (!asked.isCompleted) asked.complete(null);
    }
    _asked.clear();
    if (_agySession case final session?) {
      _connection?.notify('session/cancel', {'sessionId': session});
    }
    Timer(cancelGrace, () {
      if (identical(_turn, turn)) _dropConnection();
    });
  }

  /// Conversation ids of non-swarm subagents (`invoke_subagent`) started in
  /// this session, keyed by their Claude tool_use id, for `stop_task`.
  final Map<String, String> _subagentConvIds = {};

  /// Reverse index from subagent conversation id to its parent `Agent`
  /// Claude tool_use id, used to route ACP-forwarded child tool calls into
  /// their subagent card instead of the main chat feed.
  final Map<String, String> _convToSubagentToolUseId = {};

  /// Running background non-swarm subagent tasks whose `task_started` has
  /// been emitted and whose `task_notification` is still pending.
  final Map<String, _SubagentTaskState> _activeSubagentTasks = {};

  /// Running background shell commands (`run_command`) whose `task_started`
  /// has been emitted to drive ActivityStrip. Keyed by Claude `tool_use_id`.
  final Map<String, _BgCommandTask> _bgCommands = {};

  /// Reverse map from Antigravity background task id (`<conv>/task-N`) to the
  /// Claude `tool_use_id` of the originating `run_command` call.
  final Map<String, String> _agyBgTaskIdToCall = {};

  /// How often the main session's `transcript.jsonl` is checked for newly
  /// backgrounded commands while any `Bash` tool call is still running.
  @visibleForTesting
  static Duration bgTaskPollInterval = const Duration(milliseconds: 600);

  /// Idle flush delay for an open text/thinking block while background tasks
  /// keep the current `session/prompt` open without emitting `message_stop`.
  @visibleForTesting
  static Duration bgBlockIdleFlushDelay = const Duration(milliseconds: 1500);

  Timer? _bgPollTimer;
  Timer? _blockIdleTimer;
  int _flushedTextPlannerStep = -1;
  _MainTranscriptState _mainTranscript = _MainTranscriptState();

  bool get _hasBackgroundWork =>
      _bgCommands.isNotEmpty || _activeSubagentTasks.isNotEmpty;

  void _scheduleBgBlockIdleFlush() {
    _blockIdleTimer?.cancel();
    _blockIdleTimer = null;
    if (_closed || _block == null || !_hasBackgroundWork) return;
    _blockIdleTimer = Timer(bgBlockIdleFlushDelay, () {
      _blockIdleTimer = null;
      if (!_closed && _block != null && _hasBackgroundWork) {
        _closeOpen();
      }
    });
  }

  void _flushCompletedPlannerBlock() {
    final block = _block;
    if (block == null || block.kind != _BlockKind.text || !_hasBackgroundWork) {
      return;
    }
    final step = _mainTranscript.completedTextPlannerStep;
    final content = _mainTranscript.completedTextPlannerContent;
    if (step <= _flushedTextPlannerStep || content == null) return;
    final buffered = block.text.toString().trim();
    if (buffered.isEmpty) return;
    if (content.trim() == buffered || content.contains(buffered)) {
      _flushedTextPlannerStep = step;
      _closeOpen();
    }
  }

  final Set<int> _claimedTranscriptSteps = {};
  int _mainTranscriptIsolateOffloadCount = 0;
  int _subagentIsolateOffloadCount = 0;
  int _subagentBytesReadCount = 0;

  /// Cumulative bytes read from the main session's `transcript.jsonl` (for
  /// tests verifying incremental byte-offset reading).
  @visibleForTesting
  int get mainTranscriptBytesReadCount => _mainTranscript.totalBytesRead;

  /// Number of times main transcript reading offloaded to [Isolate.run]
  /// (for tests).
  @visibleForTesting
  int get mainTranscriptIsolateOffloadCount =>
      _mainTranscriptIsolateOffloadCount;

  /// Number of times subagent transcript polling offloaded to [Isolate.run]
  /// (for tests).
  @visibleForTesting
  int get subagentIsolateOffloadCount => _subagentIsolateOffloadCount;

  /// Cumulative bytes read across subagent transcript watchers (for tests).
  @visibleForTesting
  int get subagentBytesReadCount => _subagentBytesReadCount;

  /// How often a non-swarm subagent's `transcript.jsonl` is polled for changes.
  @visibleForTesting
  static Duration subagentPollInterval = const Duration(milliseconds: 1200);

  /// Unread byte delta threshold above which a subagent transcript poll
  /// offloads reading and parsing to [Isolate.run].
  @visibleForTesting
  static int subagentIsolateThresholdBytes = 64 * 1024;

  /// Maximum file size read asynchronously in [_finish] to compute Edit patch
  /// line offsets or capture plan artifact text. Larger files skip the read
  /// and fall back cleanly.
  @visibleForTesting
  static int maxFinishReadBytes = 512 * 1024;

  /// Maximum file size read asynchronously from `.system_generated/steps/<n>/output.txt`
  /// when a `search_web` entry in `transcript.jsonl` was truncated.
  @visibleForTesting
  static int maxSearchStepOutputBytes = 128 * 1024;

  /// Short retry delay when a completed tool's fallback entry has not yet
  /// flushed into an existing `transcript.jsonl`.
  @visibleForTesting
  static Duration fallbackTranscriptRetryDelay = const Duration(
    milliseconds: 40,
  );

  /// Consecutive unchanged polls after a subagent stops working before its
  /// watcher is torn down.
  @visibleForTesting
  static int subagentIdlePollsToStop = 4;

  /// Consecutive polls while a subagent's transcript file does not yet exist
  /// (or has no parsed steps) before giving up so watchers cannot leak.
  @visibleForTesting
  static int subagentMissingPollsToStop = 25;

  /// Active `transcript.jsonl` pollers for non-swarm subagents, keyed by their
  /// Claude `tool_use_id`.
  final Map<String, _SubagentTranscriptWatch> _subagentWatches = {};

  /// Number of active subagent transcript polling watchers (for tests).
  @visibleForTesting
  int get activeSubagentWatchCount => _subagentWatches.length;

  static final _subagentConvIdPattern = RegExp(
    r'conversation_?id["\s:=]+([0-9a-f-]{36})',
    caseSensitive: false,
  );

  static final _childCallConvPrefix = RegExp(
    r'^([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})[:/_]',
  );

  /// Whether [acpCallId] belongs to a child conversation (swarm worker or
  /// subagent) rather than the main coordinator session.
  bool _isChildCallId(String? acpCallId) {
    if (acpCallId == null) return false;
    final match = _childCallConvPrefix.firstMatch(acpCallId);
    if (match == null) return false;
    return match.group(1) != _agySession;
  }

  static final _bgTaskIdPattern = RegExp(
    r'background task with task id:\s*([^\s"]+)',
    caseSensitive: false,
  );

  static final _bgTaskLogPattern = RegExp(
    r'Task logs are available at:\s*(file://[^\s]+)',
    caseSensitive: false,
  );

  static String? _extractSubagentConvIdFromText(String text) {
    if (text.isEmpty) return null;
    return _subagentConvIdPattern.firstMatch(text)?.group(1);
  }

  static String? _extractSubagentConvId(_Call call) {
    if (_extractSubagentConvIdFromText(call.acp.output ?? '') case final id?) {
      return id;
    }
    if (call.acp.rawOutput case final Map raw) {
      for (final key in const ['conversationId', 'conversation_id']) {
        if (raw[key] case final String id when id.trim().isNotEmpty) {
          return id.trim();
        }
      }
    }
    return null;
  }

  static String? _decodeFileUri(String rawUri) {
    try {
      return normalizeAcpPath(Uri.parse(rawUri).toFilePath());
    } on Object {
      return null;
    }
  }

  File? _mainTranscriptFile() {
    final brainDir = _brainDir;
    final session = _agySession;
    if (brainDir == null || session == null) return null;
    return File(
      p.join(
        brainDir,
        session,
        '.system_generated',
        'logs',
        'transcript.jsonl',
      ),
    );
  }

  /// Incrementally refreshes parsed entries from the main session's local
  /// Antigravity `transcript.jsonl`, reading only newly appended bytes from the
  /// last committed byte offset and resetting only on truncation/rewrite.
  List<_MainTranscriptEntry> _readMainTranscript() {
    final file = _mainTranscriptFile();
    if (file == null) return const [];
    if (_mainTranscript.syncFromFile(file)) {
      _claimedTranscriptSteps.clear();
    }
    return _mainTranscript.effectiveEntries();
  }

  static Object? _decodeTranscriptArg(Object? value) {
    if (value is! String) return value;
    final trimmed = value.trim();
    if (trimmed.isEmpty) return value;
    if ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
        (trimmed.startsWith('{') && trimmed.endsWith('}')) ||
        (trimmed.startsWith('[') && trimmed.endsWith(']')) ||
        trimmed == 'true' ||
        trimmed == 'false') {
      try {
        return jsonDecode(trimmed);
      } on FormatException {
        return value;
      }
    }
    return value;
  }

  static final _timestampHeaderLine = RegExp(
    r'^(?:Created|Completed) At:\s*\d{4}-\d{2}-\d{2}T.*$',
  );

  static String _stripTranscriptTimestamps(String raw) {
    final lines = const LineSplitter().convert(raw);
    var start = 0;
    while (start < lines.length &&
        (lines[start].trim().isEmpty ||
            _timestampHeaderLine.hasMatch(lines[start].trim()))) {
      start++;
    }
    return lines.sublist(start).join('\n').trim();
  }

  static final _searchWebSummaryHeaderPattern = RegExp(
    r'^The search for "(.+)" returned the following summary:',
  );

  static String? _searchWebQueryFromContent(String cleanContent) {
    final nl = cleanContent.indexOf('\n');
    final firstLine = nl >= 0 ? cleanContent.substring(0, nl) : cleanContent;
    return _searchWebSummaryHeaderPattern
        .firstMatch(firstLine.trim())
        ?.group(1)
        ?.trim();
  }

  static bool _entryMatchesCall(_MainTranscriptEntry entry, _Call call) {
    final acpName = call.acp.name ?? '';
    if (acpName.isEmpty || entry.toolName != acpName) return false;
    switch (acpName) {
      case 'search_web':
        final expected =
            '${call.acp.input['query'] ?? call.acp.input['Query'] ?? ''}'
                .trim();
        final actual =
            _searchWebQueryFromContent(entry.cleanContent) ??
            '${entry.args['query'] ?? entry.args['Query'] ?? ''}'.trim();
        if (expected.isNotEmpty && actual.isNotEmpty) {
          return expected == actual;
        }
        return true;
      case 'run_command':
        final expected =
            '${call.acp.input['CommandLine'] ?? call.acp.input['command'] ?? ''}'
                .trim();
        final actual =
            '${entry.args['CommandLine'] ?? entry.args['command'] ?? ''}'
                .trim();
        if (expected.isNotEmpty && actual.isNotEmpty) {
          return expected == actual;
        }
        return true;
      case 'manage_task':
        final action = '${call.acp.input['Action'] ?? ''}'.trim();
        final entryAction = '${entry.args['Action'] ?? ''}'.trim();
        if (action.isNotEmpty &&
            entryAction.isNotEmpty &&
            action != entryAction) {
          return false;
        }
        final taskId = '${call.acp.input['TaskId'] ?? ''}'.trim();
        final entryTaskId = '${entry.args['TaskId'] ?? ''}'.trim();
        if (taskId.isNotEmpty &&
            entryTaskId.isNotEmpty &&
            taskId != entryTaskId) {
          return false;
        }
        return true;
      case 'manage_subagents':
        final action = '${call.acp.input['Action'] ?? ''}'.trim();
        final entryAction = '${entry.args['Action'] ?? ''}'.trim();
        return action.isEmpty || entryAction.isEmpty || action == entryAction;
      case 'invoke_subagent' || 'start_subagent':
        final role = '${call.acp.input['Role'] ?? ''}'.trim();
        final entryRole = '${entry.args['Role'] ?? ''}'.trim();
        return role.isEmpty || entryRole.isEmpty || role == entryRole;
      case 'define_subagent':
        final name = '${call.acp.input['Name'] ?? ''}'.trim();
        final entryName = '${entry.args['Name'] ?? ''}'.trim();
        return name.isEmpty || entryName.isEmpty || name == entryName;
      default:
        return true;
    }
  }

  static const _mainTranscriptFallbackTools = {
    'search_web',
    'manage_task',
    'manage_subagents',
    'define_subagent',
    'schedule',
    'invoke_subagent',
    'start_subagent',
    'list_resources',
    'read_resource',
  };

  bool _needsMainTranscriptFallback(_Call call) =>
      call.parentToolUseId == null &&
      (call.acp.output ?? '').isEmpty &&
      _mainTranscriptFallbackTools.contains(call.acp.name ?? '') &&
      _mainTranscriptFile() != null;

  _MainTranscriptEntry? _claimMainTranscriptEntryFrom(
    List<_MainTranscriptEntry> entries,
    _Call call, {
    bool requireNonEmpty = true,
  }) {
    for (var i = entries.length - 1; i >= 0; i--) {
      final entry = entries[i];
      if (entry.stepIndex >= 0 &&
          _claimedTranscriptSteps.contains(entry.stepIndex)) {
        continue;
      }
      if (!_entryMatchesCall(entry, call)) continue;
      if (requireNonEmpty && entry.cleanContent.isEmpty) continue;
      if (entry.stepIndex >= 0) _claimedTranscriptSteps.add(entry.stepIndex);
      return entry;
    }
    return null;
  }

  File? _stepOutputFile(int stepIndex) {
    final brainDir = _brainDir;
    final session = _agySession;
    if (brainDir == null || session == null || stepIndex < 0) return null;
    return File(
      p.join(
        brainDir,
        session,
        '.system_generated',
        'steps',
        '$stepIndex',
        'output.txt',
      ),
    );
  }

  Future<String?> _readSearchStepOutputAsync(int stepIndex) async {
    final file = _stepOutputFile(stepIndex);
    if (file == null) return null;
    try {
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file ||
          stat.size == 0 ||
          stat.size > maxSearchStepOutputBytes) {
        return null;
      }
      final raw = await file.readAsString();
      final cleaned = _stripTranscriptTimestamps(raw);
      return cleaned.isEmpty ? null : cleaned;
    } on Object {
      return null;
    }
  }

  Future<String?> _fallbackOutputFromMainTranscriptAsync(
    _Call call,
    AcpConnection? connection, {
    _MainTranscriptEntry? preClaimed,
  }) async {
    var entry = preClaimed;
    if (entry == null) {
      if (!_needsMainTranscriptFallback(call)) return null;
      await _syncMainTranscriptAsync();
      if (_closed || !identical(_connection, connection)) return null;
      entry = _claimMainTranscriptEntryFrom(
        _mainTranscript.effectiveEntries(),
        call,
      );
      if (entry == null &&
          _mainTranscript.size >= 0 &&
          fallbackTranscriptRetryDelay > Duration.zero &&
          _turn?.cancelled != true) {
        await Future<void>.delayed(fallbackTranscriptRetryDelay);
        if (_closed || !identical(_connection, connection)) return null;
        await _syncMainTranscriptAsync();
        if (_closed || !identical(_connection, connection)) return null;
        entry = _claimMainTranscriptEntryFrom(
          _mainTranscript.effectiveEntries(),
          call,
        );
      }
    }
    if (entry == null) return null;
    if (call.acp.name == 'search_web' &&
        entry.truncated &&
        entry.stepIndex >= 0) {
      final full = await _readSearchStepOutputAsync(entry.stepIndex);
      if (_closed || !identical(_connection, connection)) return null;
      if (full != null) return full;
    }
    return entry.cleanContent;
  }

  Future<String?> _readFinishFileAsync(String readPath) async {
    try {
      final file = File(readPath);
      final stat = await file.stat();
      if (stat.type == FileSystemEntityType.file &&
          stat.size <= maxFinishReadBytes) {
        return await file.readAsString();
      }
    } on Object {
      // Gone, oversized, or not text: the patch numbered from its start.
    }
    return null;
  }

  /// Resolves the parent subagent / swarm worker `tool_use_id` for an
  /// ACP-forwarded child tool call whose id is prefixed with `<convId>[:/_]`.
  String? _parentToolUseIdFor(String acpCallId) {
    final match = _childCallConvPrefix.firstMatch(acpCallId);
    if (match == null) return null;
    final convId = match.group(1)!;
    if (convId == _agySession) return null;
    if (_convToSubagentToolUseId[convId] case final parent?) return parent;
    String? swarmParent() {
      if (_swarm case final swarm?) {
        for (final member in swarm.members) {
          if (member.conversationId == convId) {
            return 'swarm-worker:${member.name}';
          }
        }
      }
      return null;
    }

    if (swarmParent() case final parent?) return parent;
    // Race guard: a newly spawned swarm worker may run its first tool before
    // the periodic SwarmWatcher poll reads members.json. Refresh synchronously.
    _swarmWatcher?.checkNow();
    if (swarmParent() case final parent?) return parent;
    // Race guard: child call may arrive just before invoke_subagent finishes
    // or before its transcript line is claimed. Refresh from main transcript
    // first, else bind if there is a single unbound invoke_subagent call.
    final entries = _readMainTranscript();
    for (final entry in entries) {
      if (entry.toolName != 'invoke_subagent' &&
          entry.toolName != 'start_subagent') {
        continue;
      }
      if (_extractSubagentConvIdFromText(entry.cleanContent) == convId) {
        for (final candidate in _calls.values) {
          if ((candidate.acp.name == 'invoke_subagent' ||
                  candidate.acp.name == 'start_subagent') &&
              !_subagentConvIds.containsKey(candidate.claudeId) &&
              _entryMatchesCall(entry, candidate)) {
            _bindSubagentConv(candidate, convId);
            return candidate.claudeId;
          }
        }
      }
    }
    final unbound = [
      for (final c in _calls.values)
        if ((c.acp.name == 'invoke_subagent' ||
                c.acp.name == 'start_subagent') &&
            c.told &&
            !_subagentConvIds.containsKey(c.claudeId))
          c,
    ];
    if (unbound.length == 1) {
      _bindSubagentConv(unbound.single, convId);
      return unbound.single.claudeId;
    }
    // Never leak a foreign-conversation child tool call onto the main timeline
    // with parent_tool_use_id == null (e.g. a worker-spawned helper or a
    // freshly spawned worker before members.json flushes).
    return 'subagent:$convId';
  }

  void _bindSubagentConv(_Call call, String convId) {
    if (convId.isEmpty) return;
    _subagentConvIds[call.claudeId] = convId;
    _convToSubagentToolUseId[convId] = call.claudeId;
    if (!call.acp.failed && !_activeSubagentTasks.containsKey(call.claudeId)) {
      final desc =
          '${call.input['description'] ?? call.acp.summary ?? 'Subagent'}';
      final agentType = switch (call.input['subagent_type']) {
        final String s when s.trim().isNotEmpty => s.trim(),
        _ => desc,
      };
      final prompt = switch (call.input['prompt']) {
        final String s when s.trim().isNotEmpty => s.trim(),
        _ => desc,
      };
      _activeSubagentTasks[call.claudeId] = _SubagentTaskState(
        toolUseId: call.claudeId,
        convId: convId,
        description: desc,
        agentType: agentType,
        task: prompt,
      );
      _noteBackgroundActivity();
      _emit({
        'type': 'system',
        'subtype': 'task_started',
        'task_id': call.claudeId,
        'tool_use_id': call.claudeId,
        'task_type': 'local_agent',
        'description': desc,
        'is_backgrounded': true,
      });
    }
    _watchSubagentTranscript(call.claudeId, convId);
    _scheduleBgBlockIdleFlush();
  }

  void _settleSubagentTask(
    String toolUseId, {
    required String status,
    String? summary,
  }) {
    final state = _activeSubagentTasks.remove(toolUseId);
    if (state == null) return;
    _noteBackgroundActivity();
    final text = (summary != null && summary.isNotEmpty)
        ? summary
        : state.lastReply;
    _emit({
      'type': 'system',
      'subtype': 'task_notification',
      'task_id': toolUseId,
      'tool_use_id': toolUseId,
      'status': status,
      if (text != null && text.isNotEmpty) 'summary': text,
      if (state.tokens > 0 || state.toolUses > 0)
        'usage': {
          if (state.tokens > 0) 'total_tokens': state.tokens,
          if (state.toolUses > 0) 'tool_uses': state.toolUses,
        },
    });
  }

  void _ensureBgCommandPolling() {
    final hasRunningBash = _calls.values.any(
      (c) => c.told && !c.done && c.parentToolUseId == null && c.name == 'Bash',
    );
    if (!hasRunningBash && _bgCommands.isEmpty) {
      _bgPollTimer?.cancel();
      _bgPollTimer = null;
      return;
    }
    if (_bgPollTimer != null || _closed) return;
    _bgPollTimer = Timer.periodic(bgTaskPollInterval, (_) {
      _syncBackgroundCommands();
    });
  }

  void _syncBackgroundCommands() {
    if (_closed) {
      _bgPollTimer?.cancel();
      _bgPollTimer = null;
      return;
    }
    final runningBash = [
      for (final c in _calls.values)
        if (c.told && !c.done && c.parentToolUseId == null && c.name == 'Bash')
          c,
    ];
    if (runningBash.isEmpty) {
      _bgPollTimer?.cancel();
      _bgPollTimer = null;
      return;
    }
    final entries = _readMainTranscript();
    for (final call in runningBash) {
      String? agyTaskId;
      String? logPath;
      final directOut = call.acp.output ?? '';
      if (_bgTaskIdPattern.firstMatch(directOut) case final m?) {
        agyTaskId = m.group(1);
      }
      if (_bgTaskLogPattern.firstMatch(directOut) case final m?) {
        logPath = _decodeFileUri(m.group(1)!);
      }
      if (agyTaskId == null || logPath == null) {
        for (var i = entries.length - 1; i >= 0; i--) {
          final entry = entries[i];
          if (!_entryMatchesCall(entry, call)) continue;
          final tid = _bgTaskIdPattern.firstMatch(entry.cleanContent)?.group(1);
          if (tid == null) continue;
          agyTaskId ??= tid;
          final rawLog = _bgTaskLogPattern
              .firstMatch(entry.cleanContent)
              ?.group(1);
          if (rawLog != null) logPath ??= _decodeFileUri(rawLog);
          break;
        }
      }
      final isDaemon = call.acp.input['IsDaemon'] == true;
      if (agyTaskId == null && !isDaemon) continue;
      _registerBgCommand(call, agyTaskId: agyTaskId, logPath: logPath);
    }
    _flushCompletedPlannerBlock();
  }

  void _registerBgCommand(_Call call, {String? agyTaskId, String? logPath}) {
    final existing = _bgCommands[call.claudeId];
    if (existing != null) {
      if (agyTaskId != null && existing.agyTaskId == null) {
        existing.agyTaskId = agyTaskId;
        _agyBgTaskIdToCall[agyTaskId] = call.claudeId;
      }
      if (logPath != null && existing.outputFile != logPath) {
        existing.outputFile = logPath;
        _emit({
          'type': 'system',
          'subtype': 'task_updated',
          'task_id': existing.taskId,
          'patch': {'output_file': logPath},
        });
      }
      return;
    }
    final taskId = agyTaskId ?? call.claudeId;
    final desc =
        call.acp.summary ??
        '${call.input['description'] ?? call.input['command'] ?? 'Background command'}';
    final bg = _BgCommandTask(
      taskId: taskId,
      toolUseId: call.claudeId,
      description: desc,
      agyTaskId: agyTaskId,
      outputFile: logPath,
      isDaemon: call.acp.input['IsDaemon'] == true,
    );
    _bgCommands[call.claudeId] = bg;
    _noteBackgroundActivity();
    if (agyTaskId != null) _agyBgTaskIdToCall[agyTaskId] = call.claudeId;
    if (!call.done && !call.bgResultSent) {
      call
        ..bgResultSent = true
        ..bgTaskId = taskId;
      final bgContent = logPath != null
          ? 'Command running in background with ID: $taskId. '
                'Output is being written to: $logPath'
          : 'Command running in background with ID: $taskId.';
      _result(
        call,
        bgContent,
        structured: {'backgroundTaskId': taskId, 'outputFile': ?logPath},
      );
    }
    _emit({
      'type': 'system',
      'subtype': 'task_started',
      'task_id': taskId,
      'tool_use_id': call.claudeId,
      'task_type': 'local_bash',
      'description': desc,
      'is_backgrounded': true,
      'stoppable': false,
      'output_file': ?logPath,
    });
    _scheduleBgBlockIdleFlush();
    _drainSteerableQueued();
  }

  void _persistBgTaskNotification({
    required String taskId,
    required String toolUseId,
    required String status,
    String? summary,
  }) {
    final safeResult = (summary ?? '').replaceAll('</result>', '<\\/result>');
    final buf = StringBuffer()
      ..writeln('<task-notification>')
      ..writeln('<task-id>$taskId</task-id>')
      ..writeln('<tool-use-id>$toolUseId</tool-use-id>')
      ..writeln('<status>$status</status>');
    if (safeResult.isNotEmpty) {
      buf.writeln('<result>$safeResult</result>');
    }
    buf.write('</task-notification>');
    _appendUser(buf.toString());
  }

  void _settleBgCommand(
    String toolUseId, {
    required String status,
    String? summary,
  }) {
    final bg = _bgCommands.remove(toolUseId);
    if (bg == null) return;
    _noteBackgroundActivity();
    if (bg.agyTaskId != null) _agyBgTaskIdToCall.remove(bg.agyTaskId);
    _emit({
      'type': 'system',
      'subtype': 'task_notification',
      'task_id': bg.taskId,
      'tool_use_id': toolUseId,
      'status': status,
      if (summary != null && summary.isNotEmpty) 'summary': summary,
      if (bg.outputFile != null) 'output_file': bg.outputFile,
    });
    _ensureBgCommandPolling();
  }

  void _settleAllBgTasks({required String status}) {
    _bgPollTimer?.cancel();
    _bgPollTimer = null;
    for (final toolUseId in [..._bgCommands.keys]) {
      _settleBgCommand(toolUseId, status: status);
    }
    for (final toolUseId in [..._activeSubagentTasks.keys]) {
      _settleSubagentTask(toolUseId, status: status);
    }
  }

  /// Starts (or refreshes) lightweight polling of
  /// `<brainDir>/<convId>/.system_generated/logs/transcript.jsonl` for a
  /// non-swarm subagent (`invoke_subagent` / `start_subagent`), emitting
  /// `subagent_transcript` system events whenever the file changes.
  void _watchSubagentTranscript(String toolUseId, String convId) {
    final brainDir = _brainDir;
    if (_closed || brainDir == null || convId.isEmpty) return;
    final existing = _subagentWatches[toolUseId];
    if (existing != null) {
      if (existing.convId == convId) {
        existing.poll();
        return;
      }
      existing.dispose();
      _subagentWatches.remove(toolUseId);
    }
    late final _SubagentTranscriptWatch watch;
    watch = _SubagentTranscriptWatch(
      toolUseId: toolUseId,
      convId: convId,
      file: File(
        p.join(
          brainDir,
          convId,
          '.system_generated',
          'logs',
          'transcript.jsonl',
        ),
      ),
      pollInterval: subagentPollInterval,
      idlePollsToStop: subagentIdlePollsToStop,
      missingPollsToStop: subagentMissingPollsToStop,
      isolateThresholdBytes: subagentIsolateThresholdBytes,
      onIsolateOffload: () => _subagentIsolateOffloadCount++,
      onBytesRead: (bytes) {
        _subagentBytesReadCount += bytes;
        if (bytes > 0) _noteBackgroundActivity();
      },
      onUsage: (entries) {
        if (_closed) return;
        if (entries.isNotEmpty) _noteBackgroundActivity();
        final state = _activeSubagentTasks[toolUseId];
        for (final entry in entries) {
          _emitSubagentUsage(
            source: 'subagent',
            convId: convId,
            agentId: toolUseId,
            agentType: state?.agentType,
            task: state?.task ?? state?.description,
            usage: entry,
          );
        }
      },
      onSteps: (steps, totalTokens, isWorking) {
        if (_closed) return;
        _noteBackgroundActivity();
        _emit({
          'type': 'system',
          'subtype': 'subagent_transcript',
          'tool_use_id': toolUseId,
          'steps': [for (final s in steps) s.toJson()],
        });
        if (_activeSubagentTasks[toolUseId] case final state?) {
          var toolUses = 0;
          String? lastReply;
          for (final s in steps) {
            if (s.kind == 'tool') toolUses++;
            if (s.kind == 'reply') {
              final text = (s.detail ?? s.title).trim();
              if (text.isNotEmpty) lastReply = text;
            }
          }
          state
            ..toolUses = toolUses
            ..tokens = totalTokens
            ..lastReply = lastReply ?? state.lastReply;
          if (isWorking) {
            final last = steps.last;
            _emit({
              'type': 'system',
              'subtype': 'task_progress',
              'task_id': toolUseId,
              'tool_use_id': toolUseId,
              'description': last.title,
              'last_tool_name': ?last.toolName,
              'usage': {'total_tokens': totalTokens, 'tool_uses': toolUses},
            });
          } else {
            final failed = steps.isNotEmpty && steps.last.kind == 'error';
            _settleSubagentTask(
              toolUseId,
              status: failed ? 'failed' : 'completed',
              summary: lastReply,
            );
          }
        }
      },
      onDone: (forcedStopped) {
        if (identical(_subagentWatches[toolUseId], watch)) {
          _subagentWatches.remove(toolUseId);
        }
        if (!_closed && _activeSubagentTasks.containsKey(toolUseId)) {
          _settleSubagentTask(
            toolUseId,
            status: forcedStopped ? 'stopped' : 'completed',
          );
        }
      },
    );
    _subagentWatches[toolUseId] = watch;
    watch.start();
  }

  void _stopAllSubagentWatches() {
    for (final watch in [..._subagentWatches.values]) {
      watch.dispose();
    }
    _subagentWatches.clear();
  }

  /// Cancels a single swarm worker by roster [name] and settles its live state.
  bool _stopSwarmWorker(String name) {
    final swarm = _swarm;
    if (swarm == null) return false;
    final member = swarm.members.where((m) => m.name == name).firstOrNull;
    if (member == null) return false;
    if (member.conversationId.isNotEmpty) {
      _connection?.notify('session/cancel', {
        'sessionId': member.conversationId,
      });
    }
    _swarmWatcher?.markStopped(name);
    _swarmWatcher?.checkNow();
    return true;
  }

  /// Cancels all currently running non-coordinator swarm workers (e.g. on
  /// main conversation interrupt or session close).
  void _stopAllActiveSwarmWorkers() {
    final swarm = _swarm;
    if (swarm == null) return;
    var any = false;
    for (final m in swarm.members) {
      if (m.role == SwarmMemberRole.coordinator || !m.isWorking) continue;
      if (m.conversationId.isNotEmpty) {
        _connection?.notify('session/cancel', {'sessionId': m.conversationId});
      }
      _swarmWatcher?.markStopped(m.name);
      any = true;
    }
    if (any) _swarmWatcher?.checkNow();
  }

  Future<Map<String, Object?>> _rewind(Map<String, Object?> request) async {
    final target = request['target_message_uuid'] as String?;
    if (target == null) return {'rewound': false, 'error': 'No message given'};
    if (_turn case final turn?) {
      if (request['interrupt_if_running'] != true) {
        return {'rewound': false, 'error': 'A turn is running'};
      }
      _interrupt();
      while (identical(_turn, turn)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
    if (!_store.rewindTo(target)) {
      return {'rewound': false, 'error': 'Message not found: $target'};
    }
    // agy saw what is rewound: it starts over, told the rest.
    if (_synced != null && !_onChain(_synced!)) {
      _synced = null;
      _agySession = null;
      _handedOff = 0;
      _used = null;
    }
    return {'rewound': true};
  }

  bool _onChain(String uuid) => _store.chain.any((e) => e['uuid'] == uuid);

  // --- agy -------------------------------------------------------------------------

  /// How the session is noted beside the conversation.
  static const syncType = 'antigravity-session';

  /// The last note of agy's session in the conversation's file.
  ({String session, String? synced, int handedOff, int? used, int? size})?
  get _syncLine {
    for (final entry in _store.extras.reversed) {
      if (entry case {'type': syncType, 'agySessionId': final String id}) {
        return (
          session: id,
          synced: entry['syncedUuid'] as String?,
          handedOff: (entry['handedOff'] as num?)?.toInt() ?? 0,
          used: (entry['used'] as num?)?.toInt(),
          size: (entry['size'] as num?)?.toInt(),
        );
      }
    }
    return null;
  }

  AcpConnection? _connection;
  Future<String>? _starting;

  /// agy's session; the last message of the conversation it saw.
  String? _agySession;
  String? _synced;

  /// What its session was told of turns on other models, in tokens as
  /// estimated ([agyTokens]): for what fills its context to be told.
  int _handedOff = 0;

  /// The instructions and skills its session was told as it started; the
  /// user's as they are now, for one resumed.
  ForeignBrief? _toldBrief;

  /// Whether [_agySession] is open on [_connection].
  bool _open = false;

  McpHttpServer? _mcpHttpServer;
  final Map<String, McpEndpoint> _sdkEndpoints = {};
  final Map<String, McpEndpoint> _externalEndpoints = {};
  ForeignMcpHost? _mcpHost;
  McpManager? _mcpManager;
  Future<void>? _mcpReady;
  String? _exposedMcpSignature;
  bool _mcpDirty = false;
  String? _lastCommandsJson;

  /// Last credential fingerprint observed by this conversation, so multiple
  /// open conversations sharing a singleton [AgyRuntime] each detect account
  /// switches independently.
  String? _credentialFingerprint;

  /// Syncs external or local credentials before a turn starts. When the
  /// active account switches mid-conversation, drops the live ACP connection,
  /// clears the previous account's session state so the next turn hands off
  /// cleanly via `session/new`, and records a masked `account_switch` divider
  /// before the new prompt.
  Future<void> _syncCredentials({required bool hasHistory}) async {
    if (_runtime case final AgyCredentialSync sync) {
      final AgyCredentialSyncResult result;
      try {
        result = await sync.syncCredentials();
      } on Object {
        return;
      }
      final prevFingerprint = _credentialFingerprint;
      final nextFingerprint = result.fingerprint;
      if (nextFingerprint != null) _credentialFingerprint = nextFingerprint;
      final fingerprintSwitched =
          prevFingerprint != null &&
          nextFingerprint != null &&
          nextFingerprint != prevFingerprint;
      final changed = result.changed || fingerprintSwitched;
      final switched = result.switched || fingerprintSwitched;
      if (!changed) return;
      if (_hasActiveConnection) _dropConnection();
      if (!switched) return;
      _agySession = null;
      _synced = null;
      if (!hasHistory) return;
      final account = result.account?.trim();
      final masked = (account == null || account.isEmpty)
          ? null
          : maskEmail(account);
      final entry = _store.append({
        'type': 'system',
        'subtype': 'account_switch',
        'kernel': 'antigravity-acp',
        'account': ?masked,
      });
      _emit({
        'type': 'system',
        'subtype': 'account_switch',
        'kernel': 'antigravity-acp',
        'account': ?masked,
        'uuid': entry['uuid'] as String? ?? newUuid(),
      });
    }
  }

  /// agy's session, on an agy started (or resumed) for it.
  Future<String> _session() {
    if (_mcpDirty) {
      _mcpDirty = false;
      if (_open) _dropConnection();
    }
    if (_open && _connection?.done == false && _agySession != null) {
      return Future.value(_agySession);
    }
    return _starting ??= _startSession().whenComplete(() => _starting = null);
  }

  /// When the current `agy acp` process was started (to avoid treating stale
  /// worker transcripts from a previous dead process as still working).
  DateTime _processBornAt = DateTime.now();

  /// Last time this session started or handled a turn, used for LRU eviction
  /// when live `agy acp` processes reach [maxLiveProcesses].
  DateTime _lastUsed = DateTime.now();

  bool get _hasActiveConnection => _connection != null && !_connection!.done;

  bool get _idleEvictable =>
      _hasActiveConnection &&
      _turn == null &&
      _starting == null &&
      !_calls.values.any((c) => c.acp.running) &&
      !(_swarm?.hasActiveWorkers ?? false);

  void _evictIfNeeded() {
    final limit = maxLiveProcesses;
    if (limit <= 0) return;
    final others = [
      for (final other in _running.values)
        if (!identical(other, this) && other._hasActiveConnection) other,
    ];
    if (others.length < limit) return;
    final evictable = [
      for (final other in others)
        if (other._idleEvictable) other,
    ]..sort((a, b) => a._lastUsed.compareTo(b._lastUsed));
    var liveCount = others.length;
    for (final victim in evictable) {
      if (liveCount < limit) break;
      victim._idleTimer?.cancel();
      victim._dropConnection();
      liveCount--;
    }
  }

  Future<String> _startSession() async {
    _dropConnection();
    _lastUsed = DateTime.now();
    _evictIfNeeded();
    _processBornAt = DateTime.now();
    final transport = await _runtime.start(options.cwd);
    late final AcpConnection connection;
    connection = _connection = AcpConnection(
      transport,
      onRequest: _agentRequest,
      onNotification: (method, params) =>
          _notification(connection, method, params),
    );
    unawaited(
      connection.exited.then((_) {
        if (identical(_connection, connection)) _dropConnection();
      }),
    );
    await connection.request('initialize', agyHello);
    await _ensureMcpStarted().timeout(
      const Duration(seconds: 5),
      onTimeout: () {},
    );
    final base = <String, Object?>{
      'cwd': options.cwd,
      'mcpServers': await _mcpServers(),
      if (options.directories.isNotEmpty)
        'additionalDirectories': options.directories,
    };
    var resumed = false;
    Map<String, Object?>? sessionInfo;
    if ((_agySession, _synced) case (final id?, final synced?)
        when _onChain(synced)) {
      try {
        final resumedInfo = await connection.request('session/resume', {
          ...base,
          'sessionId': id,
        });
        sessionInfo = resumedInfo;
        _updateCommands(resumedInfo);
        resumed = true;
      } on AcpError catch (error) {
        if (error.closed ||
            isAgySignInRequired(_said(error.message, error.data))) {
          rethrow;
        }
        // Gone (deleted, another account's): a new one, told all of it.
      }
    }
    if (!resumed) {
      final started = await connection.request('session/new', {
        ...base,
        '_meta': {
          'antigravity': {
            'systemPrompt': {'append': _appendedPrompt()},
          },
        },
      });
      sessionInfo = started;
      _agySession = started['sessionId'] as String?;
      _synced = null;
      _handedOff = 0;
      _used = null;
      _updateCommands(started);
      if (_agySession == null) {
        throw const AcpError(-32603, 'Antigravity started no session');
      }
    }
    _currentAcpMode =
        _acpModeFromSession(sessionInfo) ?? _currentAcpMode ?? 'default';
    _open = true;
    _watchSwarm();
    await _applyOption('model', _model);
    await _applyOption('thought_level', _effort);
    await _applyAcpMode();
    return _agySession!;
  }

  /// Watches `<brainDir>/<agySessionId>/.system_generated/swarm/` and pushes
  /// live snapshots to the kernel whenever the swarm roster, board, plan, or
  /// worker transcripts change.
  void _watchSwarm({bool asyncInit = false}) {
    final brainDir = _brainDir;
    final session = _agySession;
    if (_closed || brainDir == null || session == null) return;
    if (_swarmWatcher case final current? when current.swarmId == session) {
      current.updateActiveSince(_processBornAt);
      current.checkNow();
      return;
    }
    _swarmWatcher?.dispose();
    final watcher = SwarmWatcher(
      brainDir: brainDir,
      swarmId: session,
      activeSince: _processBornAt,
      recordUsageSince: options.resume != null ? _usageSince : null,
      onSnapshot: (snapshot) {
        if (_closed) return;
        final hadSwarm = _swarm != null;
        _swarm = snapshot;
        if (hadSwarm || snapshot.hasActiveWorkers) {
          _noteBackgroundActivity();
        }
        _emit({
          'type': 'system',
          'subtype': 'swarm_update',
          'swarm': snapshot.toJson(),
        });
      },
      onWorkerUsage: (events) {
        if (_closed) return;
        if (events.isNotEmpty) _noteBackgroundActivity();
        for (final event in events) {
          _emitSubagentUsage(
            source: 'swarm',
            convId: event.conversationId,
            agentId: 'swarm-worker:${event.memberName}',
            agentType: event.memberName,
            task: event.brief,
            fallbackModel: event.memberModel,
            usage: event.usage,
          );
        }
      },
    );
    _swarmWatcher = watcher;
    if (asyncInit) {
      watcher.startAsync();
    } else {
      watcher.start();
    }
  }

  void _emitSubagentUsage({
    required String source,
    required String convId,
    required String agentId,
    required String? agentType,
    String? task,
    String? fallbackModel,
    required WorkerUsageEntry usage,
  }) {
    if (_closed || usage.totalTokens <= 0) return;
    final model = (usage.model != null && usage.model!.isNotEmpty)
        ? usage.model!
        : (fallbackModel != null && fallbackModel.isNotEmpty)
        ? fallbackModel
        : (_model ?? 'antigravity');
    _emit({
      'type': 'system',
      'subtype': 'agy_subagent_usage',
      'source': source,
      'conv_id': convId,
      'agent_id': agentId,
      if (agentType != null && agentType.isNotEmpty) 'agent_type': agentType,
      if (task != null && task.isNotEmpty) 'task': task,
      'step_index': usage.stepIndex,
      if (usage.time != null && usage.time!.isNotEmpty) 'at': usage.time,
      'model': model,
      'input_tokens': usage.inputTokens,
      'cache_read_tokens': usage.cacheReadTokens,
      'cache_write_tokens': usage.cacheWriteTokens,
      'output_tokens': usage.outputTokens,
      'reasoning_tokens': usage.reasoningTokens,
    });
  }

  /// Short-TTL process-wide cache of [ForeignBrief] so switching conversations
  /// does not re-scan every CLAUDE.md, rule, plugin, and SKILL.md YAML file on
  /// the UI isolate.
  static const _briefTtl = Duration(seconds: 10);
  static const _maxCachedBriefs = 16;
  static final Map<String, ({DateTime at, ForeignBrief brief})> _briefCache =
      {};
  static final Map<String, Future<ForeignBrief>> _briefInFlight = {};

  @visibleForTesting
  static void resetCachedBriefs() {
    _briefCache.clear();
    _briefInFlight.clear();
  }

  String _briefCacheKey() => jsonEncode([
    _environment['CLAUDE_CONFIG_DIR'] ?? '',
    _environment['HOME'] ?? _environment['USERPROFILE'] ?? '',
    options.cwd,
    options.directories,
    options.folderInstructions,
    options.flagSettings,
  ]);

  static ForeignBrief? _cachedBrief(String key) {
    final hit = _briefCache[key];
    if (hit == null) return null;
    if (DateTime.now().difference(hit.at) > _briefTtl) {
      _briefCache.remove(key);
      return null;
    }
    return hit.brief;
  }

  static void _putCachedBrief(String key, ForeignBrief brief) {
    _briefCache.remove(key);
    _briefCache[key] = (at: DateTime.now(), brief: brief);
    while (_briefCache.length > _maxCachedBriefs) {
      _briefCache.remove(_briefCache.keys.first);
    }
  }

  static ForeignBrief _computeForeignBrief({
    required Map<String, String> environment,
    required String cwd,
    required List<String> additional,
    required bool readAdditional,
    required Map<String, Object?> flagSettings,
    required bool prepareAutoMemory,
  }) {
    try {
      return ForeignBrief.of(
        environment: environment,
        cwd: cwd,
        additional: additional,
        readAdditional: readAdditional,
        flagSettings: flagSettings,
        prepareAutoMemory: prepareAutoMemory,
      );
    } on Object {
      return const ForeignBrief();
    }
  }

  static Future<ForeignBrief> _computeForeignBriefAside({
    required Map<String, String> environment,
    required String cwd,
    required List<String> additional,
    required bool readAdditional,
    required Map<String, Object?> flagSettings,
    required bool prepareAutoMemory,
  }) => Isolate.run(
    () => _computeForeignBrief(
      environment: environment,
      cwd: cwd,
      additional: additional,
      readAdditional: readAdditional,
      flagSettings: flagSettings,
      prepareAutoMemory: prepareAutoMemory,
    ),
  );

  /// Ensures [_toldBrief] is populated without blocking the caller's isolate:
  /// returns the short-TTL cached brief immediately when fresh, else runs
  /// [ForeignBrief.of] inside [Isolate.run] (deduplicating concurrent calls).
  Future<ForeignBrief> _ensureBriefAsync({
    bool prepareAutoMemory = true,
  }) async {
    if (options.ownPrompt) return _toldBrief = const ForeignBrief();
    if (!prepareAutoMemory && _toldBrief != null) return _toldBrief!;
    final key = _briefCacheKey();
    if (!prepareAutoMemory) {
      if (_cachedBrief(key) case final cached?) {
        return _toldBrief = cached;
      }
    }
    final env = Map<String, String>.of(_environment);
    final cwd = options.cwd;
    final dirs = List<String>.of(options.directories);
    final readAdditional = options.folderInstructions;
    final flags = Map<String, Object?>.of(options.flagSettings);
    if (!prepareAutoMemory) {
      final inFlight = _briefInFlight[key];
      if (inFlight != null) {
        final brief = await inFlight;
        return _toldBrief = brief;
      }
    }
    final future = _computeForeignBriefAside(
      environment: env,
      cwd: cwd,
      additional: dirs,
      readAdditional: readAdditional,
      flagSettings: flags,
      prepareAutoMemory: prepareAutoMemory,
    );
    if (!prepareAutoMemory) _briefInFlight[key] = future;
    try {
      final brief = await future;
      _putCachedBrief(key, brief);
      return _toldBrief = brief;
    } finally {
      if (identical(_briefInFlight[key], future)) {
        _briefInFlight.remove(key);
      }
    }
  }

  /// What agy is told past its own prompt, as the session starts: how the
  /// chat cites code and draws Markdown, the workspace's instructions, and
  /// the user's rules, auto memory, and skills as Claude Code has them.
  ///
  /// When [AgyLaunchOptions.ownPrompt] is set (e.g. a bot), keeps ACP's
  /// `systemPrompt.append` mechanism but omits coding-agent formatting rules
  /// and project CLAUDE.md/skills briefs so the bot's own instructions lead.
  String _appendedPrompt() {
    if (options.ownPrompt) {
      _toldBrief = const ForeignBrief();
      return [
        if (options.instructions case final text? when text.isNotEmpty) text,
        'Notes from BaoCode, the app you run in, come in <system-reminder> '
            'tags in the user\'s messages: take them in, without mentioning '
            'them to the user. One may tell you what was said and done in this '
            'conversation with another model while you were not in it.',
      ].join('\n\n');
    }
    return [
      options.appendedSystemPrompt ??
          AgyLaunchOptions.defaultAppendedSystemPrompt,
      if (options.instructions case final text? when text.isNotEmpty) text,
      ?(_toldBrief = _brief()).text,
      'Notes from BaoCode, the app you run in, come in <system-reminder> '
          'tags in the user\'s messages: take them in, without mentioning '
          'them to the user. One may tell you what was said and done in this '
          'conversation with another model while you were not in it. '
          'Follow BaoCode\'s <citing_code>, <file_links>, and <formatting> '
          'rules over any conflicting link or image path rules above (in '
          'particular: use absolute paths without file://, and always wrap '
          'link or image paths containing spaces in angle brackets <...>).',
    ].join('\n\n');
  }

  ForeignBrief _brief({bool prepareAutoMemory = true}) {
    if (options.ownPrompt) return const ForeignBrief();
    final key = _briefCacheKey();
    if (!prepareAutoMemory) {
      if (_cachedBrief(key) case final cached?) return cached;
    }
    final brief = _computeForeignBrief(
      environment: _environment,
      cwd: options.cwd,
      additional: options.directories,
      readAdditional: options.folderInstructions,
      flagSettings: options.flagSettings,
      prepareAutoMemory: prepareAutoMemory,
    );
    _putCachedBrief(key, brief);
    return brief;
  }

  static String _acpModeFor(String claudeMode) =>
      claudeMode == 'plan' ? 'plan' : 'default';

  static String? _acpModeFromSession(Map<String, Object?>? info) =>
      switch (info) {
        {'modes': {'currentModeId': final String modeId}}
            when modeId.isNotEmpty =>
          modeId,
        _ => null,
      };

  void _setLocalMode(String nextMode) {
    if (nextMode == 'plan') {
      if (_mode != 'plan') _modeBeforePlan = _mode;
    } else {
      _modeBeforePlan = nextMode;
    }
    _mode = nextMode;
  }

  Future<void> _applyAcpMode() {
    final previous = _modeSync ?? Future<void>.value();
    late final Future<void> current;
    current = previous.then((_) => _syncAcpMode()).whenComplete(() {
      if (identical(_modeSync, current)) _modeSync = null;
    });
    return _modeSync = current;
  }

  Future<void> _syncAcpMode() async {
    final connection = _connection;
    final session = _agySession;
    if (connection == null || session == null || !_open) return;
    final target = _acpModeFor(_mode);
    if (target == _currentAcpMode) return;
    _pendingAcpMode = target;
    try {
      await connection.request('session/set_mode', {
        'sessionId': session,
        'modeId': target,
      });
      if (identical(_connection, connection) && _agySession == session) {
        _currentAcpMode = target;
      }
    } on AcpError {
      // Older agy builds or unsupported mode: keep local mode without failing.
    } finally {
      if (_pendingAcpMode == target) _pendingAcpMode = null;
    }
  }

  void _handleModeUpdate(String modeId) {
    _currentAcpMode = modeId;
    if (!_open || _pendingAcpMode == modeId) return;
    if (modeId == 'plan' && _mode != 'plan') {
      _modeBeforePlan = _mode;
      _mode = 'plan';
      _emit({'type': 'system', 'subtype': 'status', 'permissionMode': 'plan'});
    } else if (modeId != 'plan' && _mode == 'plan') {
      _mode = _modeBeforePlan ?? 'default';
      _emit({'type': 'system', 'subtype': 'status', 'permissionMode': _mode});
    }
  }

  Future<void> _applyOption(String id, String? value) async {
    final connection = _connection;
    final session = _agySession;
    if (value == null || connection == null || session == null || !_open) {
      return;
    }
    try {
      await connection.request('session/set_config_option', {
        'sessionId': session,
        'configId': id,
        'value': value,
      });
    } on AcpError {
      // Not one agy has (a level the model lacks): its own stays.
    }
  }

  ForeignMcpHost _ensureMcpHost() => _mcpHost ??= ForeignMcpHost(
    environment: _environment,
    cwd: options.cwd,
    additional: options.directories,
    flagSettings: _flagSettings,
    strictMcpConfig: options.strictMcpConfig || options.ownPrompt,
    hostRequest: (subtype, fields) =>
        _kernel.request(subtype, fields, const Duration(days: 1)),
  );

  bool _isMcpServerDenied(String server) =>
      _ensureMcpHost().isMcpServerDenied(server);

  bool _isMcpToolDenied(String server, String tool) =>
      _ensureMcpHost().isMcpToolDenied(server, tool);

  List<String> get _allMcpServerNames => [
    ..._sdkServers,
    if (_mcpManager case final manager?)
      for (final name in manager.servers.keys)
        if (!_sdkServers.contains(name)) name,
  ];

  /// Starts the standalone [McpManager] once for user/project/plugin/flag MCP
  /// servers (matching Claude Code's config discovery), respecting disabled
  /// lists and Customize `permissions.deny` switches.
  Future<void> _ensureMcpStarted() {
    if (_mcpReady case final ready?) return ready;
    final future = _startMcp();
    _mcpReady = future;
    return future;
  }

  Future<void> _startMcp() async {
    try {
      final host = _ensureMcpHost();
      final manager = _mcpManager ??= McpManager(
        host,
        isDenied: host.isMcpServerDenied,
      )..onToolsChanged = _syncMcpAfterChange;
      await manager.start();
      if (_closed) {
        await manager.close();
        return;
      }
      _syncMcpAfterChange();
    } on Object {
      // Never block an Antigravity session on malformed external MCP config.
    }
  }

  /// Computes a deterministic fingerprint of the MCP servers and non-denied
  /// tools currently exposed to `agy acp`, so changes (toggle, reconnect,
  /// OAuth, Customize deny rules) trigger a clean `session/resume` on the next
  /// turn.
  String _currentMcpSignature() {
    final parts = <String>[];
    for (final name in _sdkServers) {
      if (_isMcpServerDenied(name)) continue;
      final denied = _ensureMcpHost().deniedMcpToolsFor(name);
      parts.add('sdk:$name:${denied.join(',')}');
    }
    if (_mcpManager case final manager?) {
      final names = manager.servers.keys.toList()..sort();
      for (final name in names) {
        if (_sdkServers.contains(name)) continue;
        final server = manager.servers[name]!;
        if (!server.connected || _isMcpServerDenied(name)) continue;
        final tools = [
          for (final tool in server.tools)
            if (tool['name'] case final String toolName
                when !_isMcpToolDenied(name, toolName))
              toolName,
        ]..sort();
        parts.add('ext:$name:${tools.join(',')}');
      }
    }
    return parts.join('|');
  }

  void _syncMcpAfterChange() {
    if (_closed) return;
    _emitCommandsIfChanged();
    if (_exposedMcpSignature != null &&
        _exposedMcpSignature != _currentMcpSignature()) {
      if (_open && _turn == null && !_calls.values.any((c) => c.acp.running)) {
        _mcpDirty = false;
        _dropConnection();
      } else {
        _mcpDirty = true;
      }
    }
  }

  static Map<String, Object?> _acpHttpServer(
    String name,
    McpEndpoint endpoint,
  ) => {
    'type': 'http',
    'name': name,
    'url': '${endpoint.url}',
    'headers': [
      for (final MapEntry(:key, :value) in endpoint.headers.entries)
        {'name': key, 'value': value},
    ],
  };

  /// The app's own SDK MCP servers plus connected user/project/plugin MCP
  /// servers, served to `agy acp` over loopback Streamable HTTP so stdio,
  /// Streamable HTTP, legacy SSE, OAuth, and Customize deny switches all work
  /// uniformly.
  Future<List<Map<String, Object?>>> _mcpServers() async {
    final manager = _mcpManager;
    final sdk = [
      for (final name in _sdkServers)
        if (!_isMcpServerDenied(name)) name,
    ];
    final external = [
      if (manager != null)
        for (final server in manager.servers.values)
          if (server.connected &&
              !_sdkServers.contains(server.name) &&
              !_isMcpServerDenied(server.name))
            server,
    ];
    _exposedMcpSignature = _currentMcpSignature();
    if (sdk.isEmpty && external.isEmpty) return const [];
    final http = _mcpHttpServer ??= await McpHttpServer.open();
    final out = <Map<String, Object?>>[];
    for (final name in sdk) {
      final endpoint = _sdkEndpoints[name] ??= http.serve(
        'sdk_${_sdkEndpoints.length}',
        (message) => _mcp(name, message),
      );
      out.add(_acpHttpServer(name, endpoint));
    }
    for (final server in external) {
      final name = server.name;
      final endpoint = _externalEndpoints[name] ??= http.serve(
        'ext_${_externalEndpoints.length}',
        (message) => _proxyExternalMcp(name, message),
      );
      out.add(_acpHttpServer(name, endpoint));
    }
    return out;
  }

  Future<Map<String, Object?>?> _mcp(
    String server,
    Map<String, Object?> message,
  ) async {
    final id = message['id'];
    final method = message['method'];
    final params = (message['params'] as Map?)?.cast<String, Object?>() ?? {};
    if (method == 'tools/call') {
      final toolName = '${params['name'] ?? ''}';
      if (_isMcpServerDenied(server) || _isMcpToolDenied(server, toolName)) {
        return {
          'jsonrpc': '2.0',
          'id': id ?? 0,
          'result': {
            'content': [
              {
                'type': 'text',
                'text': 'Tool $toolName is disabled by settings.',
              },
            ],
            'isError': true,
          },
        };
      }
    }
    _mcpOpen++;
    try {
      final response = await _kernel.request('mcp_message', {
        'server_name': server,
        'message': message,
      }, const Duration(hours: 1));
      if (!message.containsKey('id')) return null;
      var answer = (response['mcp_response'] as Map?)?.cast<String, Object?>();
      if (method == 'tools/list' && answer != null) {
        answer = _filterToolsListAnswer(server, answer);
      }
      _noteMcpResult(server, message, answer);
      return answer;
    } finally {
      _mcpOpen--;
    }
  }

  Map<String, Object?> _filterToolsListAnswer(
    String server,
    Map<String, Object?> answer,
  ) {
    final result = answer['result'];
    if (result is! Map) return answer;
    final tools = result['tools'];
    if (tools is! List) return answer;
    final serverDenied = _isMcpServerDenied(server);
    final filtered = [
      if (!serverDenied)
        for (final tool in tools)
          if (tool is Map &&
              tool['name'] is String &&
              !_isMcpToolDenied(server, tool['name'] as String))
            tool,
    ];
    return {
      ...answer,
      'result': {...result.cast<String, Object?>(), 'tools': filtered},
    };
  }

  /// Proxies a Streamable HTTP MCP request from `agy acp` to the external
  /// [McpServer] managed by [_mcpManager], enforcing `permissions.deny` rules
  /// and capturing tool results for the chat UI.
  Future<Map<String, Object?>?> _proxyExternalMcp(
    String serverName,
    Map<String, Object?> message,
  ) async {
    final id = message['id'];
    final method = message['method'];
    final params = (message['params'] as Map?)?.cast<String, Object?>() ?? {};
    if (method is String && method.startsWith('notifications/')) {
      return null;
    }
    Map<String, Object?> ok(Map<String, Object?> result) => {
      'jsonrpc': '2.0',
      'id': id ?? 0,
      'result': result,
    };
    Map<String, Object?> fail(int code, String msg) => {
      'jsonrpc': '2.0',
      'id': id ?? 0,
      'error': {'code': code, 'message': msg},
    };

    final server = _mcpManager?.servers[serverName];
    final denied = _isMcpServerDenied(serverName);

    switch (method) {
      case 'initialize':
        final caps = server?.capabilities ?? const <String, Object?>{};
        final info = server?.serverInfo ?? const <String, Object?>{};
        return ok({
          'protocolVersion': params['protocolVersion'] ?? mcpProtocolVersion,
          'capabilities': {
            'tools': <String, Object?>{},
            if (caps.containsKey('resources')) 'resources': <String, Object?>{},
            if (caps.containsKey('prompts')) 'prompts': <String, Object?>{},
          },
          'serverInfo': info.isNotEmpty
              ? info
              : {'name': serverName, 'version': '1.0.0'},
          if (server?.instructions case final inst? when inst.isNotEmpty)
            'instructions': inst,
        });
      case 'ping':
        return ok(const {});
      case 'tools/list':
        if (server == null || !server.connected || denied) {
          return ok(const {'tools': <Object?>[]});
        }
        return ok({
          'tools': [
            for (final tool in server.tools)
              if (tool['name'] case final String toolName
                  when !_isMcpToolDenied(serverName, toolName))
                tool,
          ],
        });
      case 'tools/call':
        final toolName = '${params['name'] ?? ''}';
        if (denied || _isMcpToolDenied(serverName, toolName)) {
          return ok({
            'content': [
              {
                'type': 'text',
                'text': 'Tool $toolName is disabled by settings.',
              },
            ],
            'isError': true,
          });
        }
        if (server == null || !server.connected) {
          return ok({
            'content': [
              {
                'type': 'text',
                'text': 'MCP server "$serverName" is not connected.',
              },
            ],
            'isError': true,
          });
        }
        final arguments =
            (params['arguments'] as Map?)?.cast<String, Object?>() ?? const {};
        final toolUseId = switch (params['_meta']) {
          {'claudecode/toolUseId': final String value} => value,
          _ => null,
        };
        _mcpOpen++;
        try {
          final result = await _mcpManager!.callTool(
            server,
            toolName,
            arguments,
            toolUseId: toolUseId,
          );
          final answer = ok(result);
          _noteMcpResult(serverName, message, answer);
          return answer;
        } on Object catch (error) {
          final answer = ok({
            'content': [
              {'type': 'text', 'text': '$error'},
            ],
            'isError': true,
          });
          _noteMcpResult(serverName, message, answer);
          return answer;
        } finally {
          _mcpOpen--;
        }
      case 'resources/list':
        if (server == null || !server.connected || denied) {
          return ok(const {'resources': <Object?>[]});
        }
        return ok({'resources': server.resources});
      case 'resources/read':
        if (server == null || !server.connected || denied) {
          return fail(-32000, 'MCP server "$serverName" is unavailable');
        }
        final uri = '${params['uri'] ?? ''}';
        _mcpOpen++;
        try {
          return ok(await _mcpManager!.readResource(server, uri));
        } on Object catch (error) {
          return fail(-32000, '$error');
        } finally {
          _mcpOpen--;
        }
      case 'prompts/list':
        if (server == null || !server.connected || denied) {
          return ok(const {'prompts': <Object?>[]});
        }
        return ok({'prompts': server.prompts});
      case 'prompts/get':
        if (server == null || !server.connected || denied) {
          return fail(-32000, 'MCP server "$serverName" is unavailable');
        }
        final promptName = '${params['name'] ?? ''}';
        final rawArgs = params['arguments'] as Map? ?? const {};
        final args = {
          for (final entry in rawArgs.entries) '${entry.key}': '${entry.value}',
        };
        _mcpOpen++;
        try {
          return ok(await _mcpManager!.getPrompt(server, promptName, args));
        } on Object catch (error) {
          return fail(-32000, '$error');
        } finally {
          _mcpOpen--;
        }
      default:
        return fail(-32601, 'Method not found: $method');
    }
  }

  /// Messages to the app's MCP servers not answered yet.
  int _mcpOpen = 0;

  /// What a tool of [server]'s answered, kept for its call to show: agy
  /// tells none of it. Its message names no call, so the first of that
  /// tool's not answered yet takes it; not one of a subagent's (another
  /// conversation of agy's), whose calls are not this session's.
  void _noteMcpResult(
    String server,
    Map<String, Object?> message,
    Map<String, Object?>? answer,
  ) {
    if (message['method'] != 'tools/call') return;
    if (answer?['result'] case final Map<Object?, Object?> result) {
      final params = message['params'] as Map? ?? const {};
      final meta = params['_meta'] as Map? ?? const {};
      final conversation = meta['antigravity.google/conversation_id'];
      if (conversation != null && conversation != _agySession) return;
      final name = 'mcp__${server}__${params['name']}';
      final call = _calls.values
          .where(
            (c) =>
                c.told &&
                !c.done &&
                c.parentToolUseId == null &&
                c.mcpResult == null,
          )
          .where((c) => c.name == name)
          .firstOrNull;
      call?.mcpResult = result.cast();
    }
  }

  /// Ends agy's process: the session stays agy's, resumed on the next.
  void _dropConnection() {
    final connection = _connection;
    _connection = null;
    _open = false;
    _currentAcpMode = null;
    _pendingAcpMode = null;
    _pendingNotifications.clear();
    _bgPollTimer?.cancel();
    _bgPollTimer = null;
    for (final watch in _subagentWatches.values) {
      watch.markStopped();
    }
    connection?.close();
  }

  // --- Ended when idle -------------------------------------------------------------

  Timer? _idleTimer;

  /// How long agy is kept once a turn is over: its process is big.
  static const idleFor = Duration(minutes: 10);

  /// Shorter idle timeout for unattended bots so multi-bot group chats do not
  /// keep many ~210MB `agy acp` processes resident at once.
  @visibleForTesting
  static Duration botIdleFor = const Duration(minutes: 3);

  /// Maximum number of live `agy acp` processes across open sessions before
  /// the least-recently-used idle connection is dropped (resumed automatically
  /// on its next turn).
  @visibleForTesting
  static int maxLiveProcesses = 4;

  void _idleSoon() {
    _lastUsed = DateTime.now();
    _idleTimer?.cancel();
    _idleTimer = Timer(options.approvesAll ? botIdleFor : idleFor, () {
      // Commands or swarm workers it left running in the background keep it.
      if (_turn != null ||
          _calls.values.any((c) => c.acp.running) ||
          (_swarm?.hasActiveWorkers ?? false)) {
        _idleSoon();
        return;
      }
      _dropConnection();
    });
  }

  // --- What agy asks ---------------------------------------------------------------

  final Map<String, Completer<Map<String, Object?>?>> _asked = {};

  /// Rules the user gave to allow a tool from now on ("always allow").
  final List<({String tool, String? content})> _allowed = [];

  Future<Object?> _agentRequest(
    String method,
    Map<String, Object?> params,
  ) async {
    if (method == 'elicitation/create') return _elicit(params);
    if (method != 'session/request_permission') {
      throw AcpError(-32601, 'Method not found: $method');
    }
    final options = [
      for (final option in params['options'] as List? ?? const [])
        if (option is Map) option.cast<String, Object?>(),
    ];
    String? optionOf(String kind) => options
        .where((option) => option['kind'] == kind)
        .map((option) => option['optionId'] as String?)
        .firstOrNull;
    final allow = optionOf('allow_once') ?? optionOf('allow_always');
    final reject = optionOf('reject_once') ?? optionOf('reject_always');
    Map<String, Object?> selected(String? id) => id == null
        ? const {
            'outcome': {'outcome': 'cancelled'},
          }
        : {
            'outcome': {'outcome': 'selected', 'optionId': id},
          };
    await _drainNotifications();
    final update = (params['toolCall'] as Map?)?.cast<String, Object?>();
    // Not a tool to approve: a question (a subagent's), its options the
    // answers.
    if (update?['toolCallId'] case final String id
        when id.startsWith('interaction_')) {
      if (_turn?.cancelled != false) return selected(null);
      // Unattended bots cannot wait for desktop UI clicks: pick the first
      // offered option so the subagent proceeds immediately.
      if (this.options.approvesAll) {
        final firstId = options
            .map((option) => option['optionId'] as String?)
            .whereType<String>()
            .firstOrNull;
        return selected(firstId);
      }
      final labels = {
        for (final option in options)
          if (option['optionId'] case final String id)
            '${option['name'] ?? id}': id,
      };
      final question = '${update!['title'] ?? 'Choose an option.'}';
      _closeOpen();
      final answer = await _canUseTool({
        'tool_name': 'AskUserQuestion',
        'input': {
          'questions': [
            {
              'question': question,
              'header': '',
              'options': [
                for (final label in labels.keys)
                  {'label': label, 'description': ''},
              ],
              'multiSelect': false,
            },
          ],
        },
        'tool_use_id': claudeToolId(id),
        'permission_suggestions': const [],
      });
      final picked = switch (answer?['updatedInput']) {
        {'answers': final Map<Object?, Object?> answers} => answers[question],
        _ => null,
      };
      return selected(labels[picked]);
    }
    final call = update == null ? null : _toolCall(update);
    if (call == null) return selected(null);
    final isChild = _isChildCallId(call.acp.id);
    // Background swarm workers and subagents keep running after the coordinator
    // turn finishes (`_turn == null`): only cancel their permissions when the
    // transport is closed or the user actively cancelled the turn.
    if (_closed ||
        (isChild ? _turn?.cancelled == true : _turn?.cancelled != false)) {
      return selected(null);
    }
    // Child calls (swarm workers / subagents) run concurrently with the
    // coordinator and must not split its currently streaming text block.
    if (!isChild) _closeOpen();
    _tell(call);
    final allowed = await _allows(call);
    if (!allowed) return selected(reject);
    // An edit allowed: the edit watch told before it lands (skipping brain
    // artifact files, which are not workspace edits).
    if (call.edits && !call.preHooked && !_isBrainArtifact(call)) {
      call.preHooked = true;
      await _hook('PreToolUse', call);
    }
    return selected(allow);
  }

  /// Whether [call] may go ahead: as the mode says, else as the user does.
  Future<bool> _allows(_Call call) async {
    final input = call.input;
    if (call.edits && _isBrainArtifact(call)) return true;
    if (call.edits && _isAutoMemory(call)) return true;
    if (options.approvesAll) return true;
    if (_mode == 'bypassPermissions') return true;
    if (call.edits && (_mode == 'acceptEdits' || _mode == 'auto')) {
      return true;
    }
    if (call.acp.kind case 'read' || 'search' || 'fetch' || 'think') {
      return true;
    }
    final command = input['command'] as String?;
    for (final rule in _allowed) {
      if (rule.tool != call.name) continue;
      final content = rule.content;
      if (content == null) return true;
      if (command == null) continue;
      if (content == command) return true;
      if (content.endsWith(':*') &&
          command.startsWith(content.substring(0, content.length - 2))) {
        return true;
      }
    }
    final answer = await _canUseTool({
      'tool_name': call.name,
      'input': input,
      'tool_use_id': call.claudeId,
      'permission_suggestions': [
        if (call.name == 'Bash' && command != null)
          {
            'type': 'addRules',
            'rules': [
              {'toolName': 'Bash', 'ruleContent': command},
            ],
            'behavior': 'allow',
            'destination': 'session',
          }
        else if (call.edits)
          {'type': 'setMode', 'mode': 'acceptEdits', 'destination': 'session'},
      ],
    });
    if (answer == null || answer['behavior'] != 'allow') {
      _emit({
        'type': 'system',
        'subtype': 'permission_denied',
        'tool_use_id': call.claudeId,
        'tool_name': call.name,
      });
      if (call.edits && !_isBrainArtifact(call)) {
        await _hook('PermissionDenied', call);
      }
      return false;
    }
    for (final raw in answer['updatedPermissions'] as List? ?? const []) {
      if (raw is! Map) continue;
      switch (raw['type']) {
        case 'setMode':
          if (raw['mode'] case final String mode) {
            final changed = mode != _mode;
            _setLocalMode(mode);
            if (changed) {
              _emit({
                'type': 'system',
                'subtype': 'status',
                'permissionMode': _mode,
              });
            }
            unawaited(_applyAcpMode());
          }
        case 'addRules' || 'replaceRules' when raw['behavior'] == 'allow':
          for (final rule in raw['rules'] as List? ?? const []) {
            if (rule case {'toolName': final String tool}) {
              _allowed.add((
                tool: tool,
                content: rule['ruleContent'] as String?,
              ));
            }
          }
      }
    }
    return true;
  }

  static final _brainArtifactPattern = RegExp(
    r'[/\\]antigravity-cli[/\\]brain[/\\]([^/\\]+)[/\\](.+)$',
  );

  String? _targetPathOf(_Call call) {
    final raw =
        call.input['file_path'] as String? ??
        call.acp.diff?.path ??
        call.acp.path;
    if (raw == null || raw.isEmpty) return null;
    final cleaned = normalizeAcpPath(raw);
    return p.normalize(
      p.isAbsolute(cleaned) ? cleaned : p.join(options.cwd, cleaned),
    );
  }

  /// Relative path of [normalizedPath] inside the active session's brain
  /// directory (or a matching `antigravity-cli/brain/<id>/` directory), or
  /// null if [normalizedPath] is outside.
  String? _brainRelativePath(String? normalizedPath) {
    if (normalizedPath == null || normalizedPath.isEmpty) return null;
    final brainDir = _brainDir;
    final session = _agySession;
    if (brainDir != null &&
        brainDir.isNotEmpty &&
        session != null &&
        session.isNotEmpty) {
      final sessionDir = p.normalize(p.join(brainDir, session));
      if (p.isWithin(sessionDir, normalizedPath)) {
        return p.relative(normalizedPath, from: sessionDir);
      }
      final realSessionDir = _realPath(sessionDir);
      final realTarget = _realPath(normalizedPath);
      if (p.isWithin(realSessionDir, realTarget)) {
        return p.relative(realTarget, from: realSessionDir);
      }
    }
    final match = _brainArtifactPattern.firstMatch(normalizedPath);
    if (match != null) return match.group(2);
    return null;
  }

  bool _isBrainArtifactPath(String? normalizedPath) =>
      _brainRelativePath(normalizedPath) != null;

  bool _isBrainArtifact(_Call call) =>
      _isBrainArtifactPath(_targetPathOf(call));

  bool _isPlanArtifactPath(String? normalizedPath) {
    final rel = _brainRelativePath(normalizedPath);
    if (rel == null || rel.isEmpty) return false;
    if (rel.contains('/') || rel.contains('\\')) return false;
    final lower = rel.toLowerCase();
    if (lower.length <= 3 || !lower.endsWith('.md')) return false;
    if (lower == 'walkthrough.md' || lower == 'task.md') return false;
    return true;
  }

  static bool _requestsFeedback(AcpToolCall call) =>
      switch (call.input['ArtifactMetadata']) {
        {'RequestFeedback': true} => true,
        _ => false,
      };

  static String? _nonEmptyString(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  /// Whether [call] writes inside the project's auto memory folder, which
  /// the agent may always update without prompting.
  bool _isAutoMemory(_Call call) {
    final dir = (_toldBrief ??= _brief(prepareAutoMemory: false)).autoMemoryDir;
    if (dir == null) return false;
    final normalizedTarget = _targetPathOf(call);
    if (normalizedTarget == null) return false;
    final normalizedDir = p.normalize(dir);
    if (p.isWithin(normalizedDir, normalizedTarget)) return true;
    return p.isWithin(_realPath(normalizedDir), _realPath(normalizedTarget));
  }

  static String _realPath(String path) {
    try {
      return File(path).resolveSymbolicLinksSync();
    } on FileSystemException {
      try {
        final parent = Directory(p.dirname(path)).resolveSymbolicLinksSync();
        return p.join(parent, p.basename(path));
      } on FileSystemException {
        return path;
      }
    }
  }

  int _requests = 0;

  /// Asks the kernel `can_use_tool` [request], as the CLI does: its answer
  /// (`behavior`, `updatedInput`, …), null for the turn cancelled first.
  Future<Map<String, Object?>?> _canUseTool(
    Map<String, Object?> request,
  ) async {
    final requestId = 'agy-perm-${++_requests}';
    final asked = _asked[requestId] = Completer();
    unawaited(
      _kernel
          .request('can_use_tool', request, const Duration(days: 1))
          .then<void>(
            (answer) {
              if (!asked.isCompleted) asked.complete(answer);
            },
            onError: (Object _) {
              if (!asked.isCompleted) asked.complete(null);
            },
          ),
    );
    final answer = await asked.future;
    _asked.remove(requestId);
    return answer;
  }

  /// A form agy asks the user to fill in (its ask_question's), put to them
  /// as Claude Code's AskUserQuestion; what they picked given back as the
  /// form has it.
  Future<Map<String, Object?>> _elicit(Map<String, Object?> params) async {
    await _drainNotifications();
    final schema = params['requestedSchema'];
    final form = AgyQuestionForm.of(schema);
    if (_turn?.cancelled != false) return const {'action': 'cancel'};
    final toolCallId = params['toolCallId'] as String?;
    final call = toolCallId == null ? null : _calls[toolCallId];
    // Unattended bots (approvesAll): automatically pick the first option (or
    // fill free-text fields with '你来决定') so elicitation never stalls waiting
    // for a user at the desktop.
    if (options.approvesAll) {
      if (form != null) {
        final answers = form.autoAnswers();
        call?.answers = answers;
        return {'action': 'accept', 'content': form.content(answers)};
      }
      final fallback = autoElicitContent(schema);
      if (fallback != null) {
        return {'action': 'accept', 'content': fallback};
      }
      return const {'action': 'decline'};
    }
    if (form == null) return const {'action': 'decline'};
    if (!_isChildCallId(toolCallId)) _closeOpen();
    if (call != null) _tell(call);
    final answer = await _canUseTool({
      'tool_name': 'AskUserQuestion',
      'input': {'questions': form.questions},
      'tool_use_id': call?.claudeId ?? claudeToolId('ask_${_requests + 1}'),
      'permission_suggestions': const [],
    });
    if (answer == null) return const {'action': 'cancel'};
    if (answer['behavior'] != 'allow') return const {'action': 'decline'};
    final given = switch (answer['updatedInput']) {
      {'answers': final Map<Object?, Object?> answers} => answers,
      _ => const <Object?, Object?>{},
    };
    final answers = {
      for (final MapEntry(:key, :value) in given.entries) '$key': '$value',
    };
    call?.answers = answers;
    return {'action': 'accept', 'content': form.content(answers)};
  }

  /// Calls back the kernel's hooks of [event] for [call], as Claude Code
  /// does, each once the one before is answered.
  Future<void> _hook(String event, _Call call) async {
    for (final raw in _hooks[event] as List? ?? const []) {
      final matcher = (raw as Map).cast<String, Object?>();
      final pattern = matcher['matcher'] as String? ?? '';
      if (pattern.isNotEmpty &&
          !RegExp('^(?:$pattern)\$').hasMatch(call.name)) {
        continue;
      }
      for (final callback in matcher['hookCallbackIds'] as List? ?? const []) {
        try {
          await _kernel.request('hook_callback', {
            'callback_id': callback,
            'input': {
              'hook_event_name': event,
              'tool_name': call.name,
              'tool_input': call.input,
              'tool_use_id': call.claudeId,
            },
            'tool_use_id': call.claudeId,
          }, const Duration(seconds: 15));
        } on ControlError {
          // The edit goes on all the same.
        }
      }
    }
  }

  // --- What agy tells ---------------------------------------------------------------

  final List<
    ({AcpConnection connection, String method, Map<String, Object?> params})
  >
  _pendingNotifications = [];
  Future<void>? _notificationDrain;

  Future<void> _drainNotifications() async {
    while (_notificationDrain != null) {
      await _notificationDrain;
    }
  }

  void _notification(
    AcpConnection connection,
    String method,
    Map<String, Object?> params,
  ) {
    if (_closed || !identical(_connection, connection)) return;
    if (_notificationDrain != null) {
      _pendingNotifications.add((
        connection: connection,
        method: method,
        params: params,
      ));
      return;
    }
    final pending = _handleNotification(connection, method, params);
    if (pending != null) {
      _notificationDrain = _drainNotificationsLoop(pending);
    }
  }

  Future<void> _drainNotificationsLoop(Future<void> first) async {
    try {
      await first;
      while (!_closed && _pendingNotifications.isNotEmpty) {
        final next = _pendingNotifications.removeAt(0);
        if (!identical(_connection, next.connection)) continue;
        final pending = _handleNotification(
          next.connection,
          next.method,
          next.params,
        );
        if (pending != null) await pending;
      }
    } finally {
      _notificationDrain = null;
      if (_closed) {
        _pendingNotifications.clear();
      } else {
        _drainSteerableQueued();
      }
    }
  }

  Future<void>? _handleNotification(
    AcpConnection connection,
    String method,
    Map<String, Object?> params,
  ) {
    if (method != 'session/update') return null;
    final update = (params['update'] as Map?)?.cast<String, Object?>();
    if (update == null) return null;
    // agy sends `available_commands_update` while `session/new` is still
    // completing, before `_agySession` is populated on this side: accept it
    // when no session id is bound yet, or when it matches our session.
    if (update['sessionUpdate'] == 'available_commands_update') {
      if (_agySession != null && params['sessionId'] != _agySession) {
        return null;
      }
      _updateCommands(update);
      return null;
    }
    if (params['sessionId'] != _agySession) return null;
    _turn?.heard = DateTime.now();
    switch (update['sessionUpdate']) {
      case 'agent_message_chunk':
        _chunk(_BlockKind.text, _text(update['content']));
      case 'agent_thought_chunk':
        _chunk(_BlockKind.thinking, _text(update['content']));
      case 'tool_call' || 'tool_call_update':
        if (!_isChildCallId(update['toolCallId'] as String?)) _closeOpen();
        final call = _toolCall(update);
        if (call != null) return _progress(call, connection);
      case 'plan':
        _closeOpen();
        _todos(update);
      case 'current_mode_update':
        final modeId = (update['currentModeId'] ?? update['modeId']) as String?;
        if (modeId != null && modeId.isNotEmpty) {
          _handleModeUpdate(modeId);
        }
      case 'usage_update':
        _usageOf(update);
      case 'session_info_update':
        if (update['title'] case final String said) {
          final title = withoutReminders(said);
          // agy does not learn of renames, so it keeps sending its own title
          // on resume: only name an untitled session (matching bao_agent).
          if (title.isNotEmpty && _store.title == null) {
            _store.note({'type': 'ai-title', 'aiTitle': title});
            _emit({
              'type': 'system',
              'subtype': 'session_title_changed',
              'title': title,
              'automatic': true,
            });
          }
        }
    }
    return null;
  }

  static String _text(Object? content) => switch (content) {
    {'type': 'text', 'text': final String text} => text,
    _ => '',
  };

  int? _used;
  int? _size;

  (int, int, int, int, String?, ForeignBrief)? _cachedUsageKey;
  Map<String, Object?>? _cachedUsage;

  Map<String, Object?> _contextUsage({int? used}) {
    final effectiveUsed = used ?? _used ?? 0;
    final effectiveSize = _size ?? options.autocompact ?? 0;
    final brief = _toldBrief ??= _brief(prepareAutoMemory: false);
    final key = (
      effectiveUsed,
      effectiveSize,
      _handedOff,
      _store.chain.length,
      _store.leaf,
      brief,
    );
    if (_cachedUsage != null && _cachedUsageKey == key) {
      return _cachedUsage!;
    }
    final result = agyContextUsage(
      used: effectiveUsed,
      size: effectiveSize,
      brief: brief,
      chain: _store.chain,
      handedOff: _handedOff,
    );
    _cachedUsageKey = key;
    return _cachedUsage = result;
  }

  void _usageOf(Object? usage) {
    if (usage is! Map) return;
    final beforeUsed = _used;
    final beforeSize = _size;
    final compacting = _turn?.compacting == true;
    if (usage['used'] case final num used when used > 0 || _used == null) {
      final value = used.toInt();
      if (compacting) {
        // During `/compact`, agy's usage_update reflects the compaction prompt
        // itself (pre-compaction context + prompt), never the compacted size.
        // Keep it only as a fallback pre-compaction count when `_used` was
        // unknown (e.g. right after restart), without overwriting `_used`.
        if (value > 0) _turn!.compactingPreUsed = value;
      } else {
        _used = value;
      }
    }
    if (usage['size'] case final num size when size > 0) {
      _size = size.toInt();
    }
    if (_used != beforeUsed || _size != beforeSize) {
      _emit({
        'type': 'system',
        'subtype': 'context_usage',
        'usage': _contextUsage(),
      });
    }
    // A prompt's, added up: a turn the user folded a message into is
    // told in two prompts or more (see [_steer]).
    final turn = _turn;
    if (turn == null) return;
    if (usage['inputTokens'] case final num input) {
      turn.inputTokens = (turn.inputTokens ?? 0) + input.toInt();
    }
    if (usage['outputTokens'] case final num output) {
      turn.outputTokens = (turn.outputTokens ?? 0) + output.toInt();
    }
    if (usage['cachedReadTokens'] case final num read) {
      turn.cacheRead += read.toInt();
    }
    if (usage['cachedWriteTokens'] case final num written) {
      turn.cacheWrite += written.toInt();
    }
    if (usage['thoughtTokens'] case final num thought) {
      turn.thought += thought.toInt();
    }
  }

  /// Last command catalog reported by any Antigravity ACP session in this
  /// process, used so newly opened sessions show slash commands immediately
  /// before their lazy ACP process starts.
  static List<Map<String, Object?>> _cachedCommands = const [];

  @visibleForTesting
  static void resetCachedCommands() => _cachedCommands = const [];

  /// Fallback built-in Antigravity slash commands shown before the first ACP
  /// session in this process reports its live `availableCommands` catalog.
  static const List<Map<String, Object?>> _defaultBuiltinCommands = [
    {
      'name': 'swarm',
      'description': 'Coordinate a swarm of parallel agents on a shared board',
    },
    {
      'name': 'plan',
      'description': 'Create a step-by-step plan before implementing',
    },
    {
      'name': 'goal',
      'description': 'Run autonomously until the stated goal is verified',
    },
    {
      'name': 'compact',
      'description': 'Summarize conversation history to free context window',
    },
    {
      'name': 'schedule',
      'description': 'Run a recurring cron task or one-shot timer',
    },
    {
      'name': 'browser',
      'description': 'Browse the web or interact with shared browser tabs',
    },
    {
      'name': 'grill-me',
      'description': 'Align on design decisions through a short interview',
    },
    {
      'name': 'teamwork',
      'description': 'Run a coordinated team of subagents on a larger task',
    },
    {
      'name': 'learn',
      'description': 'Save a correction or workflow pattern for future tasks',
    },
    {
      'name': 'boost',
      'description':
          'Deep planning, multiple perspectives, and rigorous checks',
    },
  ];

  List<Map<String, Object?>> _commands = const [];

  List<Map<String, Object?>> get _commandList {
    final base = _commands.isNotEmpty
        ? _commands
        : (_cachedCommands.isNotEmpty
              ? _cachedCommands
              : _defaultBuiltinCommands);
    final seen = <String>{};
    final out = <Map<String, Object?>>[];
    for (final command in base) {
      final rawName = '${command['name'] ?? ''}'.trim();
      final name = rawName.startsWith('/') ? rawName.substring(1) : rawName;
      if (name.isEmpty || !seen.add(name)) continue;
      out.add({
        'name': name,
        'description': '${command['description'] ?? ''}',
        'builtin': true,
        'argumentHint': switch (command['input']) {
          {'hint': final String hint} => hint,
          _ => '${command['argumentHint'] ?? ''}',
        },
      });
    }
    final brief = _toldBrief ??= _brief(prepareAutoMemory: false);
    for (final skill in brief.skills) {
      final name = skill.name.trim();
      if (name.isEmpty || !seen.add(name)) continue;
      out.add({
        'name': name,
        'description': _skillDescription(skill.name, skill.text),
        'builtin': false,
        'argumentHint': '',
      });
    }
    if (_mcpManager case final manager?) {
      for (final server in manager.servers.values) {
        if (!server.connected || _isMcpServerDenied(server.name)) continue;
        for (final prompt in server.prompts) {
          final rawName = '${prompt['name'] ?? ''}'.trim();
          if (rawName.isEmpty) continue;
          final name = 'mcp__${server.name}__$rawName';
          if (!seen.add(name)) continue;
          out.add({
            'name': name,
            'description': '${prompt['description'] ?? ''}',
            'builtin': false,
            'argumentHint': [
              for (final arg in prompt['arguments'] as List? ?? const [])
                if (arg is Map && arg['name'] != null) '<${arg['name']}>',
            ].join(' '),
          });
        }
      }
    }
    return out;
  }

  static String _skillDescription(String name, String line) {
    var desc = line.trim();
    final prefix = '- $name:';
    if (desc.startsWith(prefix)) {
      desc = desc.substring(prefix.length).trim();
    }
    // Strip trailing "(path/to/SKILL.md)" suffix used in the prompt brief.
    final pathIdx = desc.lastIndexOf(' (');
    if (pathIdx > 0 && desc.endsWith(')')) {
      desc = desc.substring(0, pathIdx).trim();
    }
    return desc;
  }

  void _emitCommandsIfChanged() {
    final after = _commandList;
    final encoded = jsonEncode(after);
    if (encoded == _lastCommandsJson) return;
    _lastCommandsJson = encoded;
    _emit({'type': 'system', 'subtype': 'commands_changed', 'commands': after});
  }

  void _updateCommands(Map<String, Object?> said) {
    final raw = said['availableCommands'];
    if (raw is! List<Object?>) return;
    final parsed = [
      for (final command in raw)
        if (command case {'name': final String _})
          command.cast<String, Object?>(),
    ];
    if (parsed.isEmpty) return;
    final before = _lastCommandsJson ?? jsonEncode(_commandList);
    _commands = parsed;
    _cachedCommands = parsed;
    final after = _commandList;
    final encoded = jsonEncode(after);
    if (encoded == before) return;
    _lastCommandsJson = encoded;
    _emit({'type': 'system', 'subtype': 'commands_changed', 'commands': after});
  }

  // --- Text and thoughts ----------------------------------------------------------

  _Block? _block;
  int _messages = 0;

  String _messageId() =>
      'msg_agy_${_store.sessionId.substring(0, 8)}_'
      '${DateTime.now().microsecondsSinceEpoch}_${++_messages}';

  void _event(Map<String, Object?> event) => _emit({
    'type': 'stream_event',
    'event': event,
    'parent_tool_use_id': null,
  });

  void _chunk(_BlockKind kind, String text) {
    if (text.isEmpty) return;
    if (kind == _BlockKind.text) _turn?.emittedText = true;
    var block = _block;
    if (block == null || block.kind != kind) {
      _closeOpen();
      block = _block = _Block(kind, _messageId());
      _emit({'type': 'system', 'subtype': 'status', 'status': 'requesting'});
      _event({
        'type': 'message_start',
        'message': {'id': block.id, 'role': 'assistant', 'model': _model},
      });
      _event({
        'type': 'content_block_start',
        'index': 0,
        'content_block': kind == _BlockKind.text
            ? const {'type': 'text', 'text': ''}
            : const {'type': 'thinking', 'thinking': ''},
      });
    }
    block.text.write(text);
    _event({
      'type': 'content_block_delta',
      'index': 0,
      'delta': kind == _BlockKind.text
          ? {'type': 'text_delta', 'text': text}
          : {'type': 'thinking_delta', 'thinking': text, 'timed': true},
    });
    if (_hasBackgroundWork) _scheduleBgBlockIdleFlush();
  }

  /// Ends the text or thought being written: the text kept, the thought
  /// shown only (unsigned, a thought would be turned away by Anthropic's
  /// API as the conversation goes on there).
  void _closeOpen() {
    _blockIdleTimer?.cancel();
    _blockIdleTimer = null;
    final block = _block;
    if (block == null) return;
    _block = null;
    _event({'type': 'content_block_stop', 'index': 0});
    _event({'type': 'message_stop'});
    final text = '${block.text}';
    if (block.kind == _BlockKind.thinking) {
      _emit({
        'type': 'assistant',
        'message': _message(block.id, [
          {'type': 'thinking', 'thinking': text, 'signature': ''},
        ]),
        'parent_tool_use_id': null,
        'uuid': newUuid(),
      });
      return;
    }
    _assistant(block.id, [
      {'type': 'text', 'text': text},
    ]);
  }

  Map<String, Object?> _message(
    String id,
    List<Map<String, Object?>> content,
  ) => {
    'id': id,
    'type': 'message',
    'role': 'assistant',
    'model': _model ?? 'antigravity',
    'content': content,
    'stop_reason': null,
    'stop_sequence': null,
    'usage': const {'input_tokens': 0, 'output_tokens': 0},
  };

  /// An answer's block, kept and told.
  void _assistant(
    String id,
    List<Map<String, Object?>> content, {
    String? parentToolUseId,
    bool? planArtifact,
  }) {
    final message = _message(id, content);
    if (parentToolUseId != null) {
      // Child conversation tool calls (swarm workers / subagents) are
      // persisted in their own Antigravity transcripts; keep them off the
      // main SessionStore branch so replay and cross-kernel handoff stay clean.
      _emit({
        'type': 'assistant',
        'message': message,
        'parent_tool_use_id': parentToolUseId,
        'uuid': newUuid(),
        'planArtifact': ?planArtifact,
      });
      return;
    }
    final entry = _store.append({
      'type': 'assistant',
      'message': message,
      'planArtifact': ?planArtifact,
    });
    _emit({
      'type': 'assistant',
      'message': entry['message'],
      'parent_tool_use_id': null,
      'uuid': entry['uuid'],
      'planArtifact': ?planArtifact,
    });
  }

  void _appendUser(String text) => _store.append({
    'type': 'user',
    'message': {
      'role': 'user',
      'content': [
        {'type': 'text', 'text': text},
      ],
    },
  });

  // --- Tool calls -----------------------------------------------------------------

  final Map<String, _Call> _calls = {};

  _Call? _toolCall(Map<String, Object?> update) {
    final id = update['toolCallId'];
    if (id is! String) return null;
    _turn?.calls.add(id);
    final call = _calls.putIfAbsent(id, () => _Call(AcpToolCall(id)));
    call.acp.merge(update);
    if (_requestsFeedback(call.acp)) call.requestsFeedback = true;
    return call;
  }

  /// [call] as it goes: told once it is known what it does (an edit once
  /// its change is), its result once done. Returns a future only when finishing
  /// [call] needs asynchronous disk I/O (transcript fallback or file read).
  Future<void>? _progress(_Call call, AcpConnection connection) {
    if (!call.told &&
        (!call.edits || call.acp.diff != null || !call.acp.running)) {
      _tell(call);
    }
    if (call.parentToolUseId == null &&
        (call.acp.name == 'invoke_subagent' ||
            call.acp.name == 'start_subagent')) {
      final convId = _extractSubagentConvId(call);
      if (convId != null) _bindSubagentConv(call, convId);
    }
    if (call.told &&
        !call.done &&
        call.parentToolUseId == null &&
        call.name == 'Bash') {
      _syncBackgroundCommands();
      _ensureBgCommandPolling();
    }
    Future<void>? pending;
    if (call.told && !call.acp.running && !call.done) {
      pending = _finish(call, connection);
    }
    if (call.acp.name
        case 'swarm' || 'post_message' || 'read_board' || 'swarm_wait') {
      _swarmWatcher?.checkNow();
    }
    return pending;
  }

  void _tell(_Call call) {
    if (call.told) return;
    final use = claudeToolUse(call.acp, servers: _allMcpServerNames);
    final parentToolUseId = _parentToolUseIdFor(call.acp.id);
    call
      ..told = true
      ..name = use.name
      ..input = use.input
      ..parentToolUseId = parentToolUseId;
    // Count main-session tool call JSON tokens in live turn output without
    // skewing live streaming speed with non-streamed tool-call arrival latency.
    if (parentToolUseId == null && use.input.isNotEmpty) {
      _event({
        'type': 'content_block_delta',
        'index': -1,
        'delta': {
          'type': 'input_json_delta',
          'partial_json': jsonEncode(use.input),
          'timed': false,
        },
      });
    }
    final suppressedPlanArtifact =
        call.edits &&
        parentToolUseId == null &&
        _isPlanArtifactPath(_targetPathOf(call)) &&
        !_shouldPresentPlan(call);
    _assistant(
      _messageId(),
      [
        {
          'type': 'tool_use',
          'id': call.claudeId,
          'name': use.name,
          'input': use.input,
        },
      ],
      parentToolUseId: parentToolUseId,
      planArtifact: suppressedPlanArtifact ? false : null,
    );
  }

  Future<void>? _finish(_Call call, AcpConnection connection) {
    call.done = true;
    final targetPath = _targetPathOf(call);
    final isBrainArtifact = _isBrainArtifactPath(targetPath);
    final isPlanArtifact = _isPlanArtifactPath(targetPath);
    final diff = call.edits ? call.acp.diff : null;
    final needPlanText =
        call.edits &&
        !call.acp.failed &&
        call.parentToolUseId == null &&
        isPlanArtifact &&
        targetPath != null;
    final needEditOffsetText =
        diff != null && !call.acp.failed && (diff.oldText ?? '').isNotEmpty;
    final readPath = needPlanText
        ? targetPath
        : (needEditOffsetText ? diff.path : null);
    final needsFallback = _needsMainTranscriptFallback(call);
    _MainTranscriptEntry? cachedEntry;
    if (needsFallback) {
      cachedEntry = _claimMainTranscriptEntryFrom(
        _mainTranscript.effectiveEntries(),
        call,
      );
    }
    final needsStepOutput =
        cachedEntry != null &&
        call.acp.name == 'search_web' &&
        cachedEntry.truncated &&
        cachedEntry.stepIndex >= 0;
    final needsAsyncFallback =
        needsFallback && (cachedEntry == null || needsStepOutput);
    if (readPath == null && !needsAsyncFallback) {
      _completeFinish(
        call,
        targetPath: targetPath,
        isBrainArtifact: isBrainArtifact,
        isPlanArtifact: isPlanArtifact,
        fallbackOutput: cachedEntry?.cleanContent,
      );
      return null;
    }
    return _finishAsync(
      call,
      connection: connection,
      targetPath: targetPath,
      isBrainArtifact: isBrainArtifact,
      isPlanArtifact: isPlanArtifact,
      readPath: readPath,
      needsFallback: needsFallback,
      preClaimed: cachedEntry,
    );
  }

  Future<void> _finishAsync(
    _Call call, {
    required AcpConnection connection,
    required String? targetPath,
    required bool isBrainArtifact,
    required bool isPlanArtifact,
    required String? readPath,
    required bool needsFallback,
    _MainTranscriptEntry? preClaimed,
  }) async {
    String? fileText;
    if (readPath != null) {
      fileText = await _readFinishFileAsync(readPath);
      if (_closed || !identical(_connection, connection)) return;
    }
    String? fallbackOutput;
    if (needsFallback) {
      fallbackOutput = await _fallbackOutputFromMainTranscriptAsync(
        call,
        connection,
        preClaimed: preClaimed,
      );
      if (_closed || !identical(_connection, connection)) return;
    }
    _completeFinish(
      call,
      targetPath: targetPath,
      isBrainArtifact: isBrainArtifact,
      isPlanArtifact: isPlanArtifact,
      fileText: fileText,
      fallbackOutput: fallbackOutput,
    );
  }

  void _completeFinish(
    _Call call, {
    required String? targetPath,
    required bool isBrainArtifact,
    required bool isPlanArtifact,
    String? fileText,
    String? fallbackOutput,
  }) {
    final isMain = call.parentToolUseId == null;
    if (isMain &&
        (call.acp.name == 'invoke_subagent' ||
            call.acp.name == 'start_subagent')) {
      final convId =
          _subagentConvIds[call.claudeId] ??
          _extractSubagentConvId(call) ??
          _extractSubagentConvIdFromText(fallbackOutput ?? '');
      if (convId != null) _bindSubagentConv(call, convId);
    }
    final result = claudeToolResult(
      call.acp,
      call.name,
      fileText: fileText,
      answers: call.answers,
      mcpResult: call.mcpResult,
      fallbackOutput: fallbackOutput,
    );
    var structured = result.structured;
    if (isMain &&
        (call.acp.name == 'invoke_subagent' ||
            call.acp.name == 'start_subagent') &&
        !result.isError) {
      if (_subagentConvIds[call.claudeId] case final convId?) {
        structured = {
          ...?structured,
          'status': 'async_launched',
          'agentId': convId,
          if (call.input['prompt'] case final String prompt) 'prompt': prompt,
        };
      }
    }
    final bgSummary = result.content is String
        ? result.content as String
        : null;
    if (call.bgResultSent) {
      if (isMain && call.name == 'Bash') {
        final status = result.isError ? 'failed' : 'completed';
        _persistBgTaskNotification(
          taskId: call.bgTaskId ?? call.claudeId,
          toolUseId: call.claudeId,
          status: status,
          summary: bgSummary,
        );
        _settleBgCommand(call.claudeId, status: status, summary: bgSummary);
        _ensureBgCommandPolling();
      }
    } else {
      _result(
        call,
        result.content,
        isError: result.isError,
        structured: structured,
      );
      if (isMain && call.name == 'Bash') {
        _settleBgCommand(
          call.claudeId,
          status: result.isError ? 'failed' : 'completed',
          summary: bgSummary,
        );
        _ensureBgCommandPolling();
      }
    }
    if (isMain &&
        call.acp.name == 'manage_task' &&
        call.acp.input['Action'] == 'kill') {
      final killedId = '${call.acp.input['TaskId'] ?? ''}'.trim();
      if (_agyBgTaskIdToCall[killedId] case final targetToolUseId?) {
        _settleBgCommand(targetToolUseId, status: 'stopped');
      }
    } else if (isMain && call.acp.name == 'manage_subagents') {
      final action = '${call.acp.input['Action'] ?? ''}';
      if (action == 'kill_all') {
        for (final toolUseId in [..._activeSubagentTasks.keys]) {
          _subagentWatches[toolUseId]?.markStopped();
          _settleSubagentTask(toolUseId, status: 'stopped');
        }
      } else if (action == 'kill' &&
          call.acp.input['ConversationIds'] is List) {
        for (final rawId in call.acp.input['ConversationIds'] as List) {
          final convId = '$rawId'.trim();
          if (_convToSubagentToolUseId[convId] case final toolUseId?) {
            _subagentWatches[toolUseId]?.markStopped();
            _settleSubagentTask(toolUseId, status: 'stopped');
          }
        }
      }
    }
    if (call.edits && !isBrainArtifact) {
      unawaited(
        _hook(call.acp.failed ? 'PostToolUseFailure' : 'PostToolUse', call),
      );
    }
    if (call.edits &&
        !call.acp.failed &&
        call.parentToolUseId == null &&
        isPlanArtifact &&
        targetPath != null) {
      _notePlanArtifact(call, targetPath, fileText);
    }
    _drainSteerableQueued();
  }

  bool _shouldPresentPlan(_Call call) {
    final turn = _turn;
    return call.requestsFeedback ||
        _requestsFeedback(call.acp) ||
        _mode == 'plan' ||
        (turn?.startedWithPlanSlash ?? false);
  }

  void _notePlanArtifact(_Call call, String path, String? fileText) {
    final turn = _turn;
    if (turn == null || !_shouldPresentPlan(call)) return;
    turn.planPath = path;
    var content =
        _nonEmptyString(fileText) ??
        _nonEmptyString(call.acp.input['Content']) ??
        _nonEmptyString(call.acp.input['CodeContent']) ??
        _nonEmptyString(call.acp.diff?.newText);
    if (content == null && turn.planContent != null) {
      final oldText =
          _nonEmptyString(call.acp.input['Target']) ??
          _nonEmptyString(call.acp.input['TargetContent']);
      if (oldText != null && turn.planContent!.contains(oldText)) {
        final replacement =
            '${call.acp.input['Replacement'] ?? call.acp.input['ReplacementContent'] ?? ''}';
        content = turn.planContent!.replaceFirst(oldText, replacement);
      }
    }
    if (content != null) {
      turn.planContent = content;
    }
  }

  static const _planPresentedFallback =
      'Your plan is now shown to the user, who will start it or say what '
      'should change in their next message. End your turn here without '
      'repeating the plan: do not start implementing it, and do not call '
      'ExitPlanMode again. Approval does not go through this tool: the user '
      'starts the plan in the app, and their message then tells you plan '
      'mode is over.';

  int _exitPlans = 0;

  Future<void> _presentPlan(_Turn turn) async {
    final planPath = turn.planPath;
    if (planPath == null) return;
    final planContent = turn.planContent;
    final input = <String, Object?>{
      'planFilePath': planPath,
      if (planContent != null && planContent.isNotEmpty) 'plan': planContent,
    };
    final call = _Call(AcpToolCall('exit_plan_${++_exitPlans}'))
      ..told = true
      ..done = true
      ..name = 'ExitPlanMode'
      ..input = input;
    _assistant(_messageId(), [
      {
        'type': 'tool_use',
        'id': call.claudeId,
        'name': 'ExitPlanMode',
        'input': input,
      },
    ]);
    final reply = await _canUseTool({
      'tool_name': 'ExitPlanMode',
      'input': input,
      'tool_use_id': call.claudeId,
      'permission_suggestions': const [],
    });
    final message = switch (reply?['message']) {
      final String text when text.trim().isNotEmpty => text,
      _ => _planPresentedFallback,
    };
    _result(call, message, isError: true);
  }

  /// [content] is text, or Claude's blocks (an MCP tool's image).
  void _result(
    _Call call,
    Object content, {
    bool isError = false,
    Map<String, Object?>? structured,
  }) {
    final parentToolUseId = call.parentToolUseId;
    final message = {
      'role': 'user',
      'content': [
        {
          'type': 'tool_result',
          'tool_use_id': call.claudeId,
          'content': content,
          if (isError) 'is_error': true,
        },
      ],
    };
    if (parentToolUseId != null) {
      _emit({
        'type': 'user',
        'message': message,
        'parent_tool_use_id': parentToolUseId,
        'uuid': newUuid(),
        'tool_use_result': ?structured,
      });
      return;
    }
    final entry = _store.append({
      'type': 'user',
      'message': message,
      'toolUseResult': ?structured,
    });
    _emit({
      'type': 'user',
      'message': entry['message'],
      'parent_tool_use_id': null,
      'uuid': entry['uuid'],
      'tool_use_result': ?structured,
    });
  }

  /// The turn is over: the calls told and not done are answered, for the
  /// conversation to stay whole (each call its result); [interrupted], as
  /// stopped.
  void _settleCalls({required bool interrupted}) {
    for (final call in _calls.values) {
      if (!call.told || call.done) continue;
      if (!interrupted && call.acp.running) continue;
      call.done = true;
      final content = interrupted
          ? 'The user interrupted this tool call.'
          : call.acp.output ?? '(no output)';
      final status = interrupted ? 'stopped' : 'completed';
      if (call.bgResultSent) {
        if (call.parentToolUseId == null && call.name == 'Bash') {
          _persistBgTaskNotification(
            taskId: call.bgTaskId ?? call.claudeId,
            toolUseId: call.claudeId,
            status: status,
            summary: content,
          );
          _settleBgCommand(call.claudeId, status: status, summary: content);
        }
      } else {
        _result(call, content, isError: interrupted);
        if (call.parentToolUseId == null && call.name == 'Bash') {
          _settleBgCommand(call.claudeId, status: status, summary: content);
        }
      }
    }
    if (interrupted) {
      _settleAllBgTasks(status: 'stopped');
      _calls.clear();
    }
  }

  int _plans = 0;

  void _todos(Map<String, Object?> update) {
    final call = _Call(AcpToolCall('plan_${++_plans}'))
      ..told = true
      ..done = true
      ..name = 'TodoWrite'
      ..input = claudeTodos(update);
    _assistant(_messageId(), [
      {
        'type': 'tool_use',
        'id': call.claudeId,
        'name': call.name,
        'input': call.input,
      },
    ]);
    _result(
      call,
      'Todos have been modified successfully.',
      structured: {'newTodos': call.input['todos']},
    );
  }

  // --- Closing --------------------------------------------------------------------

  bool _closed = false;

  void close() {
    if (_closed) return;
    _closed = true;
    if (identical(_running[_store.sessionId], this)) {
      _running.remove(_store.sessionId);
    }
    _idleTimer?.cancel();
    _swarmWatcher?.dispose();
    _swarmWatcher = null;
    _bgPollTimer?.cancel();
    _bgPollTimer = null;
    _blockIdleTimer?.cancel();
    _blockIdleTimer = null;
    _stopAllSubagentWatches();
    _interrupt();
    _dropConnection();
    _kernel.failAll('Antigravity stopped');
    final mcpManager = _mcpManager;
    _mcpManager = null;
    if (mcpManager != null) unawaited(mcpManager.close());
    final httpServer = _mcpHttpServer;
    _mcpHttpServer = null;
    _sdkEndpoints.clear();
    _externalEndpoints.clear();
    if (httpServer != null) unawaited(httpServer.close());
    if (_out.isClosed) return;
    _out
      ..add(const {'type': 'transport_exit', 'code': 0, 'stderr': ''})
      ..close();
  }
}

class _Turn {
  _Turn(this.uuid);

  final String uuid;

  /// When its last message was taken up (one folded in, see
  /// AgyTransportCore._steer): the kernel's turn from there.
  DateTime begun = DateTime.now();
  DateTime heard = DateTime.now();
  bool cancelled = false;
  bool stalled = false;
  bool compacting = false;
  int? compactingPreUsed;
  bool emittedText = false;
  bool startedWithPlanSlash = false;
  String? planPath;
  String? planContent;

  /// The prompt it waits on: the last sent.
  Future<Map<String, Object?>>? prompt;

  /// The tool calls agy made in it, by id.
  final Set<String> calls = {};
  int? inputTokens;
  int? outputTokens;
  int cacheRead = 0;
  int cacheWrite = 0;
  int thought = 0;
}

enum _BlockKind { text, thinking }

class _Block {
  _Block(this.kind, this.id);

  final _BlockKind kind;
  final String id;
  final StringBuffer text = StringBuffer();
}

/// A tool call of agy's, and what it was told as.
class _Call {
  _Call(this.acp) : claudeId = claudeToolId(acp.id);

  final AcpToolCall acp;
  final String claudeId;

  /// Told as a tool_use; answered with its result.
  bool told = false;
  bool done = false;
  bool bgResultSent = false;
  String? bgTaskId;
  bool preHooked = false;
  bool requestsFeedback = false;
  String name = '';
  Map<String, Object?> input = const {};
  String? parentToolUseId;

  /// For a question asked: what the user answered, by the question.
  Map<String, String>? answers;

  /// For a tool of the app's MCP servers: what it answered (`result`).
  Map<String, Object?>? mcpResult;

  /// Whether it changes a file.
  bool get edits => acp.kind == 'edit' || name == 'Edit' || name == 'Write';
}

class _MainTranscriptEntry {
  const _MainTranscriptEntry({
    required this.stepIndex,
    required this.status,
    required this.toolName,
    required this.args,
    required this.cleanContent,
    this.truncated = false,
  });

  final int stepIndex;
  final String status;
  final String toolName;
  final Map<String, Object?> args;
  final String cleanContent;
  final bool truncated;
}

/// Incremental byte-offset reader and parser state for the main session's
/// append-only `transcript.jsonl`, keeping parsed tool-result entries, the
/// pending `PLANNER_RESPONSE` tool-call queue, and `CHECKPOINT` summaries so
/// steady-state reads only decode newly appended bytes.
class _MainTranscriptState {
  String? path;
  DateTime? mtime;
  int size = -1;
  int offset = 0;
  String? trailingLine;
  int totalBytesRead = 0;
  final List<_MainTranscriptEntry> entries = [];
  final List<({String name, Map<String, Object?> args})> pending = [];
  final List<String> checkpoints = [];
  int completedTextPlannerStep = -1;
  String? completedTextPlannerContent;

  void reset({String? newPath}) {
    path = newPath;
    mtime = null;
    size = -1;
    offset = 0;
    trailingLine = null;
    entries.clear();
    pending.clear();
    checkpoints.clear();
    completedTextPlannerStep = -1;
    completedTextPlannerContent = null;
  }

  /// Estimates how many bytes a sync against [file] with [stat] would read.
  int pendingBytesForStat(File file, FileStat stat) {
    if (stat.type == FileSystemEntityType.notFound) return 0;
    if (path != file.path) return stat.size;
    if (mtime == stat.modified && size == stat.size) return 0;
    if (stat.size < offset || (stat.size == offset && trailingLine == null)) {
      return stat.size;
    }
    return stat.size > offset ? stat.size - offset : 0;
  }

  /// Estimates how many bytes [syncFromFile] would read from disk.
  int pendingBytesFor(File file) {
    final FileStat stat;
    try {
      stat = file.statSync();
    } on FileSystemException {
      return 0;
    }
    return pendingBytesForStat(file, stat);
  }

  void _ingestBytes(List<int> bytes) {
    totalBytesRead += bytes.length;
    var lastNl = -1;
    for (var i = bytes.length - 1; i >= 0; i--) {
      if (bytes[i] == 0x0A) {
        lastNl = i;
        break;
      }
    }
    if (lastNl >= 0) {
      final committed = utf8.decode(
        bytes.sublist(0, lastNl + 1),
        allowMalformed: true,
      );
      offset += lastNl + 1;
      for (final rawLine in const LineSplitter().convert(committed)) {
        _ingestLine(rawLine);
      }
    }
    final tailStart = lastNl + 1;
    if (tailStart < bytes.length) {
      try {
        trailingLine = utf8.decode(bytes.sublist(tailStart));
      } on FormatException {
        // Incomplete multi-byte UTF-8 sequence at EOF; retry next read.
        trailingLine = null;
      }
    } else {
      trailingLine = null;
    }
  }

  /// Synchronizes with [file] incrementally from [offset], resetting only if
  /// the file path changed, disappeared, was truncated, or was rewritten in
  /// place. Returns `true` when state was reset.
  bool syncFromFile(File file) {
    var wasReset = false;
    if (path != file.path) {
      reset(newPath: file.path);
      wasReset = true;
    }
    final FileStat stat;
    try {
      stat = file.statSync();
    } on FileSystemException {
      return wasReset;
    }
    if (stat.type == FileSystemEntityType.notFound) {
      if (size >= 0 ||
          offset > 0 ||
          entries.isNotEmpty ||
          checkpoints.isNotEmpty) {
        reset(newPath: file.path);
        wasReset = true;
      }
      return wasReset;
    }
    if (mtime == stat.modified && size == stat.size) {
      return wasReset;
    }
    // Truncated or overwritten in place with identical byte length.
    if (stat.size < offset || (stat.size == offset && trailingLine == null)) {
      reset(newPath: file.path);
      wasReset = true;
    }
    if (stat.size > offset) {
      final RandomAccessFile raf;
      try {
        raf = file.openSync(mode: FileMode.read);
      } on FileSystemException {
        return wasReset;
      }
      try {
        raf.setPositionSync(offset);
        _ingestBytes(raf.readSync(stat.size - offset));
      } on FileSystemException {
        return wasReset;
      } finally {
        raf.closeSync();
      }
    } else {
      trailingLine = null;
    }
    mtime = stat.modified;
    size = stat.size;
    return wasReset;
  }

  /// Asynchronous counterpart of [syncFromFile] so small deltas never block
  /// the UI isolate with synchronous disk I/O.
  Future<bool> syncFromFileAsync(File file, {FileStat? stat}) async {
    var wasReset = false;
    if (path != file.path) {
      reset(newPath: file.path);
      wasReset = true;
    }
    final FileStat resolved;
    if (stat != null) {
      resolved = stat;
    } else {
      try {
        resolved = await file.stat();
      } on FileSystemException {
        return wasReset;
      }
    }
    if (resolved.type == FileSystemEntityType.notFound) {
      if (size >= 0 ||
          offset > 0 ||
          entries.isNotEmpty ||
          checkpoints.isNotEmpty) {
        reset(newPath: file.path);
        wasReset = true;
      }
      return wasReset;
    }
    if (mtime == resolved.modified && size == resolved.size) {
      return wasReset;
    }
    if (resolved.size < offset ||
        (resolved.size == offset && trailingLine == null)) {
      reset(newPath: file.path);
      wasReset = true;
    }
    if (resolved.size > offset) {
      final RandomAccessFile raf;
      try {
        raf = await file.open(mode: FileMode.read);
      } on FileSystemException {
        return wasReset;
      }
      try {
        await raf.setPosition(offset);
        _ingestBytes(await raf.read(resolved.size - offset));
      } on FileSystemException {
        return wasReset;
      } finally {
        await raf.close();
      }
    } else {
      trailingLine = null;
    }
    mtime = resolved.modified;
    size = resolved.size;
    return wasReset;
  }

  static bool _isContentTruncated(Map<Object?, Object?> decoded) =>
      switch (decoded['truncated_fields']) {
        final List<Object?> fields => fields.contains('content'),
        _ => false,
      };

  void _ingestLine(String rawLine) {
    final line = rawLine.trim();
    if (line.isEmpty) return;
    if (!line.contains('"PLANNER_RESPONSE"') &&
        !line.contains('"GENERIC"') &&
        !line.contains('"CHECKPOINT"')) {
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      return;
    }
    if (decoded is! Map<Object?, Object?>) return;
    final type = decoded['type'] as String? ?? '';
    if (type == 'PLANNER_RESPONSE') {
      final calls = decoded['tool_calls'];
      if (calls is List && calls.isNotEmpty) {
        for (final rawCall in calls) {
          if (rawCall is! Map<Object?, Object?>) continue;
          final name = rawCall['name'] as String? ?? '';
          final rawArgs = rawCall['args'];
          final args = <String, Object?>{};
          if (rawArgs is Map<Object?, Object?>) {
            for (final e in rawArgs.entries) {
              args['${e.key}'] = AgyTransportCore._decodeTranscriptArg(e.value);
            }
          }
          pending.add((name: name, args: args));
        }
      } else if (decoded['status'] == 'DONE') {
        final content = decoded['content'];
        final step = (decoded['step_index'] as num?)?.toInt() ?? -1;
        if (content is String &&
            content.trim().isNotEmpty &&
            step > completedTextPlannerStep) {
          completedTextPlannerStep = step;
          completedTextPlannerContent = content;
        }
      }
    } else if (type == 'GENERIC') {
      final paired = pending.isNotEmpty ? pending.removeAt(0) : null;
      final stepIndex = (decoded['step_index'] as num?)?.toInt() ?? -1;
      final status = decoded['status'] as String? ?? '';
      final rawText = decoded['content'] as String? ?? '';
      entries.add(
        _MainTranscriptEntry(
          stepIndex: stepIndex,
          status: status,
          toolName: paired?.name ?? '',
          args: paired?.args ?? const {},
          cleanContent: AgyTransportCore._stripTranscriptTimestamps(rawText),
          truncated: _isContentTruncated(decoded),
        ),
      );
    } else if (type == 'CHECKPOINT') {
      if (decoded['content'] case final String text
          when text.trim().isNotEmpty) {
        checkpoints.add(text);
      }
    }
  }

  List<_MainTranscriptEntry> effectiveEntries() {
    final tail = trailingLine?.trim();
    if (tail == null || tail.isEmpty || !tail.contains('"GENERIC"')) {
      return entries;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(tail);
    } on FormatException {
      return entries;
    }
    if (decoded is! Map<Object?, Object?> || decoded['type'] != 'GENERIC') {
      return entries;
    }
    final paired = pending.isNotEmpty ? pending.first : null;
    final stepIndex = (decoded['step_index'] as num?)?.toInt() ?? -1;
    final status = decoded['status'] as String? ?? '';
    final rawText = decoded['content'] as String? ?? '';
    return [
      ...entries,
      _MainTranscriptEntry(
        stepIndex: stepIndex,
        status: status,
        toolName: paired?.name ?? '',
        args: paired?.args ?? const {},
        cleanContent: AgyTransportCore._stripTranscriptTimestamps(rawText),
        truncated: _isContentTruncated(decoded),
      ),
    ];
  }

  List<String> effectiveCheckpoints() {
    final tail = trailingLine?.trim();
    if (tail == null || tail.isEmpty || !tail.contains('"CHECKPOINT"')) {
      return checkpoints;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(tail);
    } on FormatException {
      return checkpoints;
    }
    if (decoded case {'type': 'CHECKPOINT', 'content': final String text}
        when text.trim().isNotEmpty) {
      return [...checkpoints, text];
    }
    return checkpoints;
  }
}

/// Top-level helper for [Isolate.run] to sync [_MainTranscriptState] off the
/// UI isolate without capturing [AgyTransportCore] instance state.
Future<({_MainTranscriptState state, bool wasReset})>
_syncMainTranscriptAsideAsync(String filePath, _MainTranscriptState state) =>
    Isolate.run(() => _syncMainTranscriptAside(filePath, state));

({_MainTranscriptState state, bool wasReset}) _syncMainTranscriptAside(
  String filePath,
  _MainTranscriptState state,
) {
  final wasReset = state.syncFromFile(File(filePath));
  return (state: state, wasReset: wasReset);
}

class _BgCommandTask {
  _BgCommandTask({
    required this.taskId,
    required this.toolUseId,
    required this.description,
    this.agyTaskId,
    this.outputFile,
    this.isDaemon = false,
  });

  final String taskId;
  final String toolUseId;
  final String description;
  String? agyTaskId;
  String? outputFile;
  final bool isDaemon;
}

class _SubagentTaskState {
  _SubagentTaskState({
    required this.toolUseId,
    required this.convId,
    required this.description,
    this.agentType,
    this.task,
  });

  final String toolUseId;
  final String convId;
  final String description;
  final String? agentType;
  final String? task;
  int toolUses = 0;
  int tokens = 0;
  String? lastReply;
}

class _SubagentTranscriptState {
  int offset = 0;
  String? trailingLine;
  final WorkerTranscriptAccumulator accumulator = WorkerTranscriptAccumulator();

  void reset() {
    offset = 0;
    trailingLine = null;
    accumulator.reset();
  }
}

typedef _SubagentReadResult = ({
  _SubagentTranscriptState state,
  MemberTranscriptSummary summary,
  DateTime modified,
  int size,
  int bytesRead,
});

_SubagentReadResult? _readSubagentTranscriptIncremental(
  String path,
  _SubagentTranscriptState state,
) {
  final file = File(path);
  final FileStat stat;
  try {
    stat = file.statSync();
  } on FileSystemException {
    return null;
  }
  if (stat.type == FileSystemEntityType.notFound) return null;

  // Truncated or overwritten in place with identical byte length.
  if (stat.size < state.offset ||
      (stat.size == state.offset && state.trailingLine == null)) {
    state.reset();
  }

  var bytesRead = 0;
  if (stat.size > state.offset) {
    final RandomAccessFile raf;
    try {
      raf = file.openSync(mode: FileMode.read);
    } on FileSystemException {
      return null;
    }
    try {
      raf.setPositionSync(state.offset);
      final bytes = raf.readSync(stat.size - state.offset);
      bytesRead = bytes.length;
      var lastNl = -1;
      for (var i = bytes.length - 1; i >= 0; i--) {
        if (bytes[i] == 0x0A) {
          lastNl = i;
          break;
        }
      }
      if (lastNl >= 0) {
        final committed = utf8.decode(
          bytes.sublist(0, lastNl + 1),
          allowMalformed: true,
        );
        state.offset += lastNl + 1;
        state.accumulator.addContent(committed);
      }
      final tailStart = lastNl + 1;
      if (tailStart < bytes.length) {
        try {
          state.trailingLine = utf8.decode(bytes.sublist(tailStart));
        } on FormatException {
          // Incomplete multi-byte UTF-8 sequence at EOF; retry next poll.
          state.trailingLine = null;
        }
      } else {
        state.trailingLine = null;
      }
    } on FileSystemException {
      return null;
    } finally {
      raf.closeSync();
    }
  } else {
    state.trailingLine = null;
  }

  final summary = state.accumulator.buildSummary(
    trailingLine: state.trailingLine,
  );
  return (
    state: state,
    summary: summary,
    modified: stat.modified,
    size: stat.size,
    bytesRead: bytesRead,
  );
}

/// Top-level helper for [Isolate.run] to read and summarize a subagent's
/// `transcript.jsonl` delta off the UI isolate without capturing
/// [_SubagentTranscriptWatch] instance state.
Future<_SubagentReadResult?> _readSubagentTranscriptAsideAsync(
  String path,
  _SubagentTranscriptState state,
) => Isolate.run(() => _readSubagentTranscriptIncremental(path, state));

/// Lightweight incremental byte-offset poller for a single non-swarm subagent's
/// `transcript.jsonl`, automatically offloading large unread deltas to
/// [Isolate.run] and disposing itself once the subagent finishes and stops
/// changing for [idlePollsToStop] consecutive polls (or never produces parsed
/// steps within [missingPollsToStop] polls).
class _SubagentTranscriptWatch {
  _SubagentTranscriptWatch({
    required this.toolUseId,
    required this.convId,
    required this.file,
    required this.pollInterval,
    required this.idlePollsToStop,
    required this.missingPollsToStop,
    required this.isolateThresholdBytes,
    required this.onSteps,
    required this.onDone,
    this.onUsage,
    this.onIsolateOffload,
    this.onBytesRead,
  });

  final String toolUseId;
  final String convId;
  final File file;
  final Duration pollInterval;
  final int idlePollsToStop;
  final int missingPollsToStop;
  final int isolateThresholdBytes;
  final void Function(
    List<SwarmWorkerStep> steps,
    int totalTokens,
    bool isWorking,
  )
  onSteps;
  final void Function(bool forcedStopped) onDone;
  final void Function(List<WorkerUsageEntry> entries)? onUsage;
  final void Function()? onIsolateOffload;
  final void Function(int bytes)? onBytesRead;

  Timer? _timer;
  DateTime? _lastMtime;
  int? _lastSize;
  _SubagentTranscriptState _state = _SubagentTranscriptState();
  int _reportedUsageCount = 0;
  final Set<int> _reportedSteps = {};
  bool _inFlight = false;
  bool _pendingPoll = false;
  bool _working = true;
  bool _forcedStopped = false;
  int _unchangedPolls = 0;
  int _missingPolls = 0;
  bool _disposed = false;

  void start() {
    if (_disposed || _timer != null) return;
    poll();
    if (_disposed) return;
    _timer = Timer.periodic(pollInterval, (_) => poll());
  }

  /// Marks the subagent as cancelled/disconnected so the watcher settles after
  /// [idlePollsToStop] unchanged polls even if the last written line was
  /// mid-turn.
  void markStopped() {
    _forcedStopped = true;
    _working = false;
  }

  void poll() {
    if (_disposed) return;
    if (_inFlight) {
      _pendingPoll = true;
      return;
    }
    final FileStat stat;
    try {
      stat = file.statSync();
    } on FileSystemException {
      return;
    }
    if (stat.type == FileSystemEntityType.notFound) {
      if (_lastSize != null || _state.offset > 0) {
        _state.reset();
        _lastMtime = null;
        _lastSize = null;
      }
      _missingPolls++;
      if (_forcedStopped || _missingPolls >= missingPollsToStop) {
        _finish();
      }
      return;
    }
    if (_lastMtime == stat.modified && _lastSize == stat.size) {
      if (!_working) {
        _unchangedPolls++;
        if (_unchangedPolls >= idlePollsToStop) {
          _finish();
        }
      } else if (_missingPolls > 0) {
        // File exists but has not produced any parsed steps yet.
        _missingPolls++;
        if (_missingPolls >= missingPollsToStop) {
          _finish();
        }
      }
      return;
    }

    final pendingBytes =
        stat.size < _state.offset ||
            (stat.size == _state.offset && _state.trailingLine == null)
        ? stat.size
        : (stat.size > _state.offset ? stat.size - _state.offset : 0);

    if (pendingBytes >= isolateThresholdBytes) {
      _inFlight = true;
      onIsolateOffload?.call();
      final filePath = file.path;
      final stateCopy = _state;
      unawaited(
        _readSubagentTranscriptAsideAsync(filePath, stateCopy).then(
          (res) {
            _inFlight = false;
            if (_disposed) return;
            if (res != null) {
              _applyReadResult(res);
            }
            if (!_disposed && _pendingPoll) {
              _pendingPoll = false;
              poll();
            }
          },
          onError: (Object _) {
            _inFlight = false;
            if (_disposed) return;
            if (_pendingPoll) {
              _pendingPoll = false;
              poll();
            }
          },
        ),
      );
      return;
    }

    final res = _readSubagentTranscriptIncremental(file.path, _state);
    if (res == null) return;
    _applyReadResult(res);
  }

  void _applyReadResult(_SubagentReadResult res) {
    _state = res.state;
    _lastMtime = res.modified;
    _lastSize = res.size;
    _unchangedPolls = 0;
    if (res.bytesRead > 0) {
      onBytesRead?.call(res.bytesRead);
    }

    _flushUsage();

    final summary = res.summary;
    if (!summary.hasTranscript || summary.steps.isEmpty) {
      _missingPolls++;
      if (_forcedStopped || _missingPolls >= missingPollsToStop) {
        _finish();
      }
      return;
    }
    _missingPolls = 0;
    _working = !_forcedStopped && summary.isWorking;
    onSteps(summary.steps, summary.totalTokens, _working);
  }

  void _flushUsage() {
    final callback = onUsage;
    if (callback == null || _disposed) return;
    final committed = _state.accumulator.usageEntries;
    if (_reportedUsageCount > committed.length) {
      _reportedUsageCount = 0;
    }
    final pending = <WorkerUsageEntry>[
      for (var i = _reportedUsageCount; i < committed.length; i++) committed[i],
    ];
    _reportedUsageCount = committed.length;
    final trailing = _state.trailingLine;
    if (trailing != null && trailing.trim().isNotEmpty) {
      final probe = WorkerTranscriptAccumulator()..addLine(trailing);
      if (probe.usageEntries.isNotEmpty) {
        pending.addAll(probe.usageEntries);
      }
    }
    if (pending.isEmpty) return;
    final fresh = <WorkerUsageEntry>[
      for (final entry in pending)
        if (_reportedSteps.add(entry.stepIndex)) entry,
    ];
    if (fresh.isNotEmpty) {
      callback(fresh);
    }
  }

  void _finish() {
    if (_disposed) return;
    dispose();
    onDone(_forcedStopped);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _pendingPoll = false;
    _timer?.cancel();
    _timer = null;
  }
}
