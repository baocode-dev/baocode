import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:bao_agent/bao_agent.dart'
    show AgentPaths, ForeignBrief, SessionStore, newUuid;
import 'package:bao_remote/acp.dart'
    show
        ControlChannel,
        McpEndpoint,
        McpHttpServer,
        handoffReminder,
        handoffTranscript;
import 'package:bao_remote/local.dart' show ClaudeEnvironment;
import 'package:path/path.dart' as p;

import '../../chat/chat_models.dart';
import '../agent_kernel.dart';
import '../claude_code/claude_code_transport.dart';
import '../kernel_event.dart';
import '../kernel_types.dart';
import 'plugin_channel.dart' show PluginStoreChainSnapshot;
import 'plugin_kernel.dart';
import 'plugin_manifest.dart' show KernelPluginManifest, PluginInstallException;
import 'plugin_model_ref.dart';

/// Factory creating the underlying [AgentKernel] (typically a [PluginKernel])
/// for a [PluginClaudeTransport] session.
typedef PluginKernelFactory = AgentKernel Function(KernelContext context);

/// Callback fired whenever a live plugin reports updated models or effort
/// levels so `KernelPluginManager` keeps its cache fresh.
typedef PluginModelsCallback = void Function(
  List<KernelOption> models,
  Map<String, List<KernelOption>> efforts,
);

/// Adapts a local [PluginKernel] to [ClaudeCodeTransport] (Claude Code's
/// `stream-json` protocol), sharing the conversation's single [SessionStore]
/// JSONL file with Claude Code, `bao_agent`, and Antigravity ACP.
///
/// Mirrors `AgyTransportCore`'s incremental cross-kernel handoff:
/// - tracks the last synced message UUID and optional remote plugin session id
///   via `type: 'kernel-session'` note entries in the JSONL,
/// - writes a lossless Markdown transcript (`handoffTranscript`) to
///   `<handoffDir>/<sessionId>/handoff-<n>.md` when switching into the plugin
///   with unseen history and attaches `handoffReminder` in `KernelTurn.notes`,
/// - stamps every emitted and persisted `assistant` entry with
///   `'kernelId': pluginId` so `ClaudeTranslator.kernelIdOf` renders
///   `KernelSwitchItem` pills accurately on live switch and history replay.
class PluginClaudeTransport implements ClaudeCodeTransport {
  PluginClaudeTransport._({
    required this.launch,
    required this.pluginId,
    required this.label,
    required this._store,
    required this._createKernel,
    this.protocolMode = KernelPluginManifest.defaultProtocolMode,
    this.legacyKernelIds = const [],
    this.handoffDir,
    this.onModelsChanged,
    this.isRemote = false,
    ForeignBrief? brief,
    this._briefLoader,
    this._environment,
  }) : _mode = launch.permissionMode ?? 'default',
       _model = launch.model == pluginDefaultModelId ? null : launch.model,
       _effort = launch.effort,
       _sdkServers = List<String>.of(launch.sdkServers),
       _injectedBrief = brief {
    _loadSyncState();
  }

  /// Note entry `type` recorded beside the conversation JSONL.
  static const syncType = 'kernel-session';

  /// Legacy Antigravity ACP session sync marker type.
  static const legacyAgySyncType = 'antigravity-session';

  /// Starts a [PluginClaudeTransport] backed by the shared Claude Code session
  /// store for [launch].
  static Future<PluginClaudeTransport> start(
    ClaudeLaunch launch, {
    required String pluginId,
    required String label,
    required PluginKernelFactory createKernel,
    String protocolMode = KernelPluginManifest.defaultProtocolMode,
    List<String> legacyKernelIds = const [],
    String? handoffDir,
    PluginModelsCallback? onModelsChanged,
    SessionStore? store,
    ForeignBrief? brief,
    Future<Map<String, Object?>?> Function()? briefLoader,
    Map<String, String>? environment,
    bool isRemote = false,
  }) async {
    if (store == null && !isRemote && !Directory(launch.cwd).existsSync()) {
      throw ClaudeFolderGone(launch.cwd);
    }
    final resolvedStore =
        store ??
        (isRemote
            ? SessionStore(
                sessionId: launch.resume ?? newUuid(),
                cwd: launch.cwd,
              )
            : await _openStore(launch, environment: environment));
    return PluginClaudeTransport._(
      launch: launch,
      pluginId: pluginId,
      label: label,
      store: resolvedStore,
      createKernel: createKernel,
      protocolMode: protocolMode,
      legacyKernelIds: legacyKernelIds,
      handoffDir: handoffDir,
      onModelsChanged: onModelsChanged,
      isRemote: isRemote,
      brief: brief,
      briefLoader: briefLoader,
      environment: environment,
    );
  }

  static Future<SessionStore> _openStore(
    ClaudeLaunch launch, {
    Map<String, String>? environment,
  }) async {
    final base = environment ?? await ClaudeEnvironment.of();
    final merged = {...base, ...ClaudeEnvironment.stateDirectory(base)};
    final id = launch.resume ?? newUuid();
    final paths = AgentPaths.from(merged);
    final file =
        (launch.resume != null ? paths.findSession(id) : null) ??
        paths.sessionFile(launch.cwd, id);
    if (launch.resume != null && File(file).existsSync()) {
      return SessionStore.resumeAsync(
        sessionId: id,
        cwd: launch.cwd,
        file: file,
        persist: launch.persist,
      );
    }
    return SessionStore(
      sessionId: id,
      cwd: launch.cwd,
      file: launch.persist ? file : null,
    );
  }

  final ClaudeLaunch launch;
  final String pluginId;
  final String label;
  final String protocolMode;
  final List<String> legacyKernelIds;
  final bool isRemote;
  final SessionStore _store;
  final PluginKernelFactory _createKernel;
  final String? handoffDir;
  final PluginModelsCallback? onModelsChanged;
  final ForeignBrief? _injectedBrief;
  final Future<Map<String, Object?>?> Function()? _briefLoader;
  final Map<String, String>? _environment;

  bool get _isClaudeStream =>
      protocolMode == KernelPluginManifest.claudeStreamProtocolMode;

  bool get _acceptsLegacyAgySession =>
      pluginId == 'antigravity' || legacyKernelIds.contains('antigravity-acp');

  bool _matchesKernelId(Object? id) =>
      id == pluginId || (id is String && legacyKernelIds.contains(id));

  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();
  final Set<String> _hostControlIds = {};
  final Map<String, String> _pluginControlIds = {};
  int _pluginControlCounter = 0;
  String? _lastSentControlId;
  late final ControlChannel _controlToHost = ControlChannel((message) {
    if (message['type'] == 'control_request') {
      final reqId = message['request_id'] as String?;
      _lastSentControlId = reqId;
      if (reqId != null) _hostControlIds.add(reqId);
    }
    _emit(message);
  });

  /// Sends a host-originated `control_request` and removes its ID from
  /// [_hostControlIds] once settled (including timeout or close).
  Future<Map<String, Object?>> _requestHostControl(
    String subtype,
    Map<String, Object?> fields,
    Duration timeout,
  ) {
    _lastSentControlId = null;
    final future = _controlToHost.request(subtype, fields, timeout);
    final controlId = _lastSentControlId;
    if (controlId == null) return future;
    return future.whenComplete(() {
      _hostControlIds.remove(controlId);
    });
  }

  final List<Map<String, Object?>> _queue = [];
  final Map<String, _PendingInteraction> _interactions = {};
  final Map<String, _TrackedCall> _calls = {};
  final Set<String> _completedTextItems = {};
  final Map<String, McpEndpoint> _mcpEndpoints = {};
  McpHttpServer? _mcpHttpServer;
  Future<McpHttpServer?>? _openingMcpServer;
  Map<String, Object?>? _cachedBriefPayload;
  Future<void> _rawMessageChain = Future.value();

  List<String> _sdkServers;
  AgentKernel? _plugin;
  StreamSubscription<KernelEvent>? _pluginSub;
  _ActiveTurn? _turn;
  _ActiveBlock? _block;

  String _mode;
  String? _model;
  String? _effort;
  String? _appliedPermissionForMode;
  String? _remoteSessionId;
  String? _syncedUuid;
  Map<String, Object?> _hooks = const {};
  int _contextWindow = 0;
  int _contextUsed = 0;
  double? _costUsd;
  int _messageCounter = 0;
  int _toolCounter = 0;
  bool _streamRunning = false;
  bool _closed = false;

  String get sessionId => _store.sessionId;

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  Future<void> get exited => _out.done;

  void _emit(Map<String, Object?> message) {
    if (!_out.isClosed) {
      _out.add({...message, 'session_id': _store.sessionId});
    }
  }

  void _loadSyncState() {
    bool applyEntry(Map<Object?, Object?> entry) {
      final type = entry['type'];
      if (type == syncType && _matchesKernelId(entry['kernelId'])) {
        final remote = entry['remoteSessionId'];
        if (remote is! String || remote.isEmpty) {
          // Without a resumable remote session id, the next plugin instance
          // starts fresh and must receive full unseen history.
          _remoteSessionId = null;
          _syncedUuid = null;
          return true;
        }
        _remoteSessionId = remote;
        final synced = entry['syncedUuid'];
        _syncedUuid = synced is String && synced.isNotEmpty ? synced : null;
        return true;
      }
      if (_acceptsLegacyAgySession && type == legacyAgySyncType) {
        final remote = entry['agySessionId'];
        if (remote is! String || remote.isEmpty) {
          _remoteSessionId = null;
          _syncedUuid = null;
          return true;
        }
        _remoteSessionId = remote;
        final synced = entry['syncedUuid'];
        _syncedUuid = synced is String && synced.isNotEmpty ? synced : null;
        return true;
      }
      return false;
    }

    for (final entry in _store.extras.reversed) {
      if (applyEntry(entry)) return;
    }
    final path = _store.file;
    if (path == null || !File(path).existsSync()) return;
    try {
      final lines = const LineSplitter().convert(File(path).readAsStringSync());
      final checkLegacy = _acceptsLegacyAgySession;
      for (final line in lines.reversed) {
        if (!line.contains('"$syncType"') &&
            !(checkLegacy && line.contains('"$legacyAgySyncType"'))) {
          continue;
        }
        final decoded = jsonDecode(line);
        if (decoded is Map && applyEntry(decoded)) return;
      }
    } on Object {
      // Ignore unreadable/truncated tail; full history will be handed off.
    }
  }

  // --- Incoming messages from ClaudeCodeKernel -------------------------------

  @override
  void write(Map<String, Object?> message) {
    if (_closed) return;
    switch (message['type']) {
      case 'control_request':
        final requestId = message['request_id'] as String?;
        final request = (message['request'] as Map?)?.cast<String, Object?>();
        if (requestId != null && request != null) {
          unawaited(_handleControl(requestId, request));
        }
      case 'control_response':
        final response = message['response'] as Map?;
        final reqId = response?['request_id'] as String?;
        if (reqId != null && _hostControlIds.remove(reqId)) {
          _controlToHost.receive(message);
        } else if (_isClaudeStream) {
          if (reqId != null) {
            final originalId = _pluginControlIds.remove(reqId);
            if (originalId != null) {
              _enqueueRawMessage({
                ...message,
                'response': {...response!, 'request_id': originalId},
              });
              break;
            }
            // Drop late responses for timed-out host control requests
            // (`ControlChannel` uses `baocode-<n>`; plugin-originated requests
            // are always rewritten to `plugin-ctl-<n>`).
            if (reqId.startsWith('baocode-')) break;
          }
          _enqueueRawMessage(message);
        } else {
          _controlToHost.receive(message);
        }
      case 'user':
        if (_isClaudeStream) {
          _enqueueRawUserMessage(message);
        } else {
          _queue.add(message);
          _next();
        }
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

  Future<void> _handleControl(String id, Map<String, Object?> request) async {
    final subtype = request['subtype'];
    if (subtype == 'initialize') {
      _hooks = (request['hooks'] as Map? ?? const {}).cast<String, Object?>();
      if (request['sdkMcpServers'] case final List<Object?> servers) {
        _sdkServers = [
          for (final name in servers)
            if (name is String && name.trim().isNotEmpty) name.trim(),
        ];
      }
    }
    if (_isClaudeStream) {
      await _handleRawControl(id, subtype is String ? subtype : '', request);
      return;
    }
    switch (subtype) {
      case 'initialize':
        _respond(id, {
          'commands': _serializedCommands(),
          'models': const <Object?>[],
          'current_permission_mode': _mode,
        });
      case 'interrupt':
        _respond(id);
        _interrupt();
      case 'set_model':
        final raw = request['model'];
        if (raw is String && raw.isNotEmpty && raw != pluginDefaultModelId) {
          _model = raw;
          final plugin = _plugin;
          if (plugin case final SelectsModel s
              when _hasCapability(plugin, KernelCapability.model)) {
            s.model.select(raw);
          }
        } else if (raw == pluginDefaultModelId || raw == null) {
          _model = null;
        }
        _respond(id);
      case 'set_permission_mode':
        final nextMode = request['mode'] as String?;
        if (nextMode != null && nextMode.isNotEmpty) {
          _mode = nextMode;
          _appliedPermissionForMode = null;
          _syncPermissionMode();
        }
        _respond(id, {'mode': _mode});
      case 'set_max_thinking_tokens':
        _respond(id);
      case 'apply_flag_settings':
        final settings = request['settings'] as Map? ?? const {};
        if (settings['effortLevel'] case final String effort
            when effort.isNotEmpty) {
          _effort = effort;
          _syncEffort();
        }
        _respond(id);
      case 'get_settings':
        _respond(id, {
          'applied': {'model': _model, 'effort': _effort},
        });
      case 'get_context_usage':
        final plugin = _plugin;
        if (plugin is PluginKernel) {
          try {
            final usage = await plugin.contextUsage();
            if (_closed) return;
            if (usage != null) {
              _respond(id, usage);
              return;
            }
          } on Object {
            // Fall back to cached context window/used.
          }
        }
        if (_contextWindow > 0) {
          _respond(id, {
            'maxTokens': _contextWindow,
            'totalTokens': _contextUsed,
            'categories': const <Object?>[],
          });
        } else {
          _refuse(id, 'Context usage not reported by $label');
        }
      case 'mcp_status':
        _respond(id, {'mcpServers': _serializedMcpServers()});
      case 'rename_session':
        final title = '${request['title'] ?? ''}'.trim();
        if (title.isEmpty) {
          _refuse(id, 'A title is required');
          return;
        }
        _store.note({'type': 'custom-title', 'customTitle': title});
        final plugin = _plugin;
        if (plugin case final RenamesSession r
            when _hasCapability(plugin, KernelCapability.rename)) {
          r.rename(title);
        }
        _respond(id);
        _emit({
          'type': 'system',
          'subtype': 'session_title_changed',
          'title': title,
        });
      case 'rewind_conversation':
        _respond(id, await _rewind(request));
      case 'rewind_files':
        _respond(id, const {'canRewind': false});
      case 'cancel_async_message':
        final uuid = request['message_uuid'];
        final index = _queue.indexWhere((m) => m['uuid'] == uuid);
        if (index >= 0) {
          _queue.removeAt(index);
          _emit({
            'type': 'command_lifecycle',
            'command_uuid': uuid,
            'state': 'cancelled',
          });
        }
        _respond(id, {'cancelled': index >= 0});
      default:
        _refuse(id, 'Not supported by $label');
    }
  }

  List<Map<String, Object?>> _serializedCommands() {
    final plugin = _plugin;
    if (plugin is! ProvidesCommands ||
        !_hasCapability(plugin, KernelCapability.commands)) {
      return const [];
    }
    return [
      for (final cmd in (plugin as ProvidesCommands).commands)
        {
          'name': cmd.name,
          'description': cmd.description,
          if (cmd.argumentHint.isNotEmpty) 'argumentHint': cmd.argumentHint,
        },
    ];
  }

  List<Map<String, Object?>> _serializedMcpServers() {
    final plugin = _plugin;
    if (plugin is! ManagesMcpServers ||
        !_hasCapability(plugin, KernelCapability.mcp)) {
      return const [];
    }
    return [
      for (final server
          in (plugin as ManagesMcpServers).mcpServers ?? const <McpServer>[])
        {
          'name': server.name,
          'status': server.status.name,
          if (server.error != null) 'error': server.error,
          if (server.scope != null) 'scope': server.scope,
          if (server.version != null) 'version': server.version,
          'tools': server.tools,
        },
    ];
  }

  Future<Map<String, Object?>> _rewind(Map<String, Object?> request) async {
    final target = request['target_message_uuid'] as String?;
    if (target == null) return const {'rewound': false, 'error': 'No message'};
    if (_turn case final turn?) {
      if (request['interrupt_if_running'] != true) {
        return const {'rewound': false, 'error': 'A turn is running'};
      }
      _interrupt();
      await turn.done.future;
    }
    if (!_store.rewindTo(target)) {
      return {'rewound': false, 'error': 'Message not found: $target'};
    }
    if (_syncedUuid != null &&
        !_store.chain.any((entry) => entry['uuid'] == _syncedUuid)) {
      _syncedUuid = null;
      _remoteSessionId = null;
      _disposePlugin();
    }
    return const {'rewound': true};
  }

  void _interrupt() {
    final turn = _turn;
    if (turn != null) turn.cancelled = true;
    _cancelAllInteractions();
    _plugin?.cancel();
  }

  // --- Turn execution --------------------------------------------------------

  void _next() {
    if (_turn != null || _queue.isEmpty || _closed) return;
    unawaited(_runTurn(_queue.removeAt(0)));
  }

  static List<Map<String, Object?>> _contentOf(Map<String, Object?> message) {
    final raw = (message['message'] as Map?)?['content'];
    if (raw is String) {
      return [
        {'type': 'text', 'text': raw},
      ];
    }
    if (raw is List) {
      return [
        for (final block in raw)
          if (block is Map) block.cast<String, Object?>(),
      ];
    }
    return const [];
  }

  void _takeUp(String uuid, List<Map<String, Object?>> content) {
    final entry = _store.append({
      'type': 'user',
      'message': {'role': 'user', 'content': content},
      'uuid': uuid,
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

  Future<void> _runTurn(Map<String, Object?> message) async {
    final uuid = message['uuid'] as String? ?? newUuid();
    final content = _contentOf(message);
    final turn = _turn = _ActiveTurn(uuid);
    _calls.clear();
    _completedTextItems.clear();

    _emit({
      'type': 'system',
      'subtype': 'init',
      'cwd': launch.cwd,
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

    final before = List<Map<String, Object?>>.of(_store.chain);
    _takeUp(uuid, content);

    final transcriptFile = _writeHandoffTranscript(before);
    final sessionFile = switch (_store.file) {
      final path? when !isRemote && File(path).existsSync() => path,
      _ => null,
    };
    final handoff = handoffReminder(
      before,
      syncedUuid: _syncedUuid,
      transcriptFile: transcriptFile,
      sessionFile: sessionFile,
    );

    TurnEnded? ended;
    try {
      final plugin = _ensurePlugin();
      final kernelTurn = _buildKernelTurn(
        uuid,
        content,
        plugin: plugin,
        handoff: handoff,
      );
      plugin.send(kernelTurn);
      ended = await turn.done.future;
    } on Object catch (error) {
      turn.error ??= _cleanError(error);
    }

    if (_closed) {
      _turn = null;
      return;
    }

    _closeOpen(stopReason: 'end_turn');
    _cancelAllInteractions();
    final interrupted = turn.cancelled || (ended?.interrupted ?? false);
    final error = turn.error;
    _settleCalls(interrupted: interrupted || error != null);
    if (interrupted) {
      _store.append({
        'type': 'user',
        'message': {
          'role': 'user',
          'content': const [
            {'type': 'text', 'text': '[Request interrupted by user]'},
          ],
        },
      });
    }

    if (error == null && !interrupted) {
      final sid = _plugin?.sessionId;
      if (sid != null && sid.isNotEmpty) _remoteSessionId = sid;
      _syncedUuid = _store.leaf;
      if (_remoteSessionId != null) {
        _store.note({
          'type': syncType,
          'kernelId': pluginId,
          'remoteSessionId': _remoteSessionId,
          'syncedUuid': _syncedUuid,
        });
      }
    }

    _turn = null;
    final usage = ended?.usage;
    final durationMs =
        ended?.worked?.inMilliseconds ??
        DateTime.now().difference(turn.startedAt).inMilliseconds;
    _emit({
      'type': 'result',
      'subtype': interrupted || error != null
          ? 'error_during_execution'
          : 'success',
      'is_error': error != null,
      'result': ?error,
      'duration_ms': durationMs,
      'total_cost_usd': ?(usage?.costUsd ?? _costUsd),
      'usage': {
        'input_tokens': usage?.inputTokens ?? 0,
        'output_tokens': usage?.outputTokens ?? 0,
        'cache_read_input_tokens': 0,
        'cache_creation_input_tokens': 0,
      },
      if (_model case final model?)
        'modelUsage': {
          model: {if (_contextWindow > 0) 'contextWindow': _contextWindow},
        },
    });
    _emit({
      'type': 'system',
      'subtype': 'session_state_changed',
      'state': 'idle',
    });
    _next();
  }

  String? _writeHandoffTranscript(List<Map<String, Object?>> before) {
    if (isRemote) return null;
    final root = handoffDir;
    if (root == null || root.isEmpty) return null;
    final markdown = handoffTranscript(before, syncedUuid: _syncedUuid);
    if (markdown == null) return null;
    try {
      final dir = Directory(p.join(root, _store.sessionId));
      dir.createSync(recursive: true);
      var index = 1;
      while (File(p.join(dir.path, 'handoff-$index.md')).existsSync()) {
        index++;
      }
      final file = File(p.join(dir.path, 'handoff-$index.md'));
      file.writeAsStringSync(markdown);
      return file.path;
    } on FileSystemException {
      return null;
    }
  }

  KernelTurn _buildKernelTurn(
    String id,
    List<Map<String, Object?>> content, {
    required AgentKernel plugin,
    String? handoff,
  }) {
    final supportsImages = _hasCapability(plugin, KernelCapability.images);
    final texts = <String>[];
    final notes = <String>[?handoff];
    final images = <ImageAttachment>[];
    int? pendingImageNumber;

    for (final block in content) {
      switch (block['type']) {
        case 'text':
          final text = block['text'];
          if (text is! String || text.isEmpty) continue;
          final trimmed = text.trimLeft();
          if (trimmed.startsWith('<system-reminder>')) {
            notes.add(text);
            continue;
          }
          final imageRef = _imageRefPattern.firstMatch(text.trim());
          if (imageRef != null) {
            pendingImageNumber = int.tryParse(imageRef.group(1)!);
            if (!supportsImages) texts.add(text);
            continue;
          }
          texts.add(text);
        case 'image':
          final number = pendingImageNumber;
          pendingImageNumber = null;
          if (!supportsImages) continue;
          final source = block['source'];
          if (source is! Map || source['type'] != 'base64') continue;
          final data = source['data'];
          final mediaType = source['media_type'];
          if (data is! String || data.isEmpty || mediaType is! String) continue;
          try {
            images.add(
              ImageAttachment(
                bytes: Uint8List.fromList(base64Decode(data)),
                mediaType: mediaType,
                number: number,
              ),
            );
          } on FormatException {
            // Skip malformed image payload.
          }
      }
    }

    return KernelTurn(
      id: id,
      text: texts.join('\n\n'),
      notes: notes,
      images: images,
    );
  }

  static final _imageRefPattern = RegExp(r'^\[Image #(\d+)\]$');

  // --- Plugin lifecycle & option syncing -------------------------------------

  AgentKernel _ensurePlugin() {
    if (_plugin case final existing?) return existing;
    final resume = _remoteSessionId == null
        ? null
        : SessionRecord(
            id: _remoteSessionId!,
            title: '',
            updatedAt: DateTime.now(),
            cwd: launch.cwd,
          );
    final settings = <String, String>{
      if (_model case final m? when m.isNotEmpty) 'model': m,
      if (_effort case final e? when e.isNotEmpty) 'effort': e,
    };
    final workspace = KernelWorkspace(
      folders: launch.folderInstructions ? launch.directories : const [],
      reaches: launch.folderInstructions ? const [] : launch.directories,
      instructions: launch.instructions ?? '',
      ownPrompt: launch.ownPrompt,
      tools: launch.tools,
      userServers: launch.userServers,
      allowedTools: launch.allowed,
      approvesAll: launch.approvesAll,
    );
    final plugin = _createKernel(
      KernelContext(
        cwd: launch.cwd,
        resume: resume,
        settings: settings,
        workspace: () => workspace,
      ),
    );
    if (plugin is WatchesEdits) {
      (plugin as WatchesEdits).editWatch = _EditWatchBridge(_notifyEditHook);
    }
    if (plugin is PluginKernel) {
      plugin
        ..sharedSessionId = _store.sessionId
        ..handoffDir = isRemote ? null : handoffDir
        ..mcpServersProvider = _ensureMcpServers
        ..sdkServersProvider = (() => List<String>.unmodifiable(_sdkServers))
        ..briefProvider = _ensureBriefPayload
        ..launchOptions = _buildLaunchOptions()
        ..onMcpCall = _handleMcpCall
        ..onStoreNote = _handleStoreNote
        ..onReadStoreChain = _readStoreChain
        ..onProtocolEvent = _handleProtocolEvent
        ..onStream = _isClaudeStream ? _handleStreamMessage : null;
    }
    _plugin = plugin;
    _appliedPermissionForMode = null;
    _pluginSub = plugin.events.listen(_handlePluginEvent);
    _onPluginInfoChanged();
    return plugin;
  }

  void _disposePlugin() {
    unawaited(_pluginSub?.cancel());
    _pluginSub = null;
    final plugin = _plugin;
    _plugin = null;
    _pluginControlIds.clear();
    if (_remoteSessionId == null) _syncedUuid = null;
    if (plugin is WatchesEdits) (plugin as WatchesEdits).editWatch = null;
    plugin?.dispose();
  }

  Future<void> _notifyEditHook(String eventName, String filePath) async {
    final hooks = _hooks[eventName];
    if (hooks is! List || hooks.isEmpty || _closed) return;
    for (final raw in hooks) {
      if (raw is! Map) continue;
      final ids = raw['hookCallbackIds'];
      if (ids is! List) continue;
      for (final callbackId in ids) {
        if (callbackId is! String || callbackId.isEmpty) continue;
        try {
          await _requestHostControl('hook_callback', {
            'callback_id': callbackId,
            'input': {
              'hook_event_name': eventName,
              'tool_name': 'Edit',
              'tool_input': {'file_path': filePath},
            },
          }, const Duration(seconds: 5));
        } on Object {
          // Never block plugin edits on hook errors.
        }
      }
    }
  }

  void _onPluginInfoChanged() {
    final plugin = _plugin;
    if (plugin == null || _closed) return;
    if (plugin.sessionId case final sid? when sid.isNotEmpty) {
      _remoteSessionId = sid;
    }
    if (plugin case final ReportsContext c when c.contextWindow > 0) {
      _contextWindow = c.contextWindow;
    }
    if (plugin case final SelectsModel s) {
      final models = s.model.options;
      final efforts = _extractEfforts(plugin);
      if (models.isNotEmpty || efforts.isNotEmpty) {
        onModelsChanged?.call(models, efforts);
      }
    }
    _syncPermissionMode();
    if (_turn case final turn?
        when plugin.health.status == KernelHealthStatus.failed) {
      final msg = plugin.health.message;
      if (msg != null && msg.isNotEmpty) {
        turn.error ??= _sanitizeErrorText(msg);
      }
    } else if (_isClaudeStream &&
        _streamRunning &&
        plugin.health.status == KernelHealthStatus.failed) {
      _streamRunning = false;
      final msg = plugin.health.message;
      _emit({
        'type': 'result',
        'subtype': 'error_during_execution',
        'is_error': true,
        'result': (msg != null && msg.isNotEmpty)
            ? _sanitizeErrorText(msg)
            : 'Plugin stopped unexpectedly.',
      });
      _emit({
        'type': 'system',
        'subtype': 'session_state_changed',
        'state': 'idle',
      });
    }
  }

  static Map<String, List<KernelOption>> _extractEfforts(AgentKernel plugin) {
    if (plugin is PluginKernel) return plugin.effortOptionsByModel;
    if (plugin is! SelectsEffort) return const {};
    final effortSource = (plugin as SelectsEffort).effort;
    final out = <String, List<KernelOption>>{};
    final defaultOptions = effortSource.optionsFor('');
    if (defaultOptions.isNotEmpty) out['*'] = defaultOptions;
    if (plugin case final SelectsModel s) {
      for (final model in s.model.options) {
        final opts = effortSource.optionsFor(model.id);
        if (opts.isNotEmpty) out[model.id] = opts;
      }
    }
    return out;
  }

  void _syncEffort() {
    final plugin = _plugin;
    final effort = _effort;
    if (plugin == null || effort == null || effort.isEmpty) return;
    if (plugin case final SelectsEffort e
        when _hasCapability(plugin, KernelCapability.effort)) {
      final selectedModel = plugin is SelectsModel
          ? (plugin as SelectsModel).model.selected
          : null;
      final targetModel = _model ?? selectedModel ?? '';
      e.effort.select(targetModel, effort);
    }
  }

  void _syncPermissionMode() {
    final plugin = _plugin;
    if (plugin == null || _appliedPermissionForMode == _mode) return;
    var applied = false;
    if (_hasCapability(plugin, KernelCapability.mode) &&
        plugin is SelectsMode) {
      final modeSource = (plugin as SelectsMode).mode;
      if (_mode == 'plan') {
        final planOpt = _matchOption(modeSource.options, const ['plan']);
        if (planOpt != null) {
          if (modeSource.selected != planOpt) modeSource.select(planOpt);
          applied = true;
        }
      } else if (modeSource.selected == 'plan') {
        final agentOpt = _matchOption(modeSource.options, const [
          'agent',
          'code',
          'default',
          'build',
        ]);
        if (agentOpt != null) modeSource.select(agentOpt);
      }
    }

    if (_hasCapability(plugin, KernelCapability.permission) &&
        plugin is SelectsPermission) {
      final permSource = (plugin as SelectsPermission).permission;
      final options = permSource.options;
      if (options.isNotEmpty) {
        final matched = _matchPermissionOption(_mode, options);
        if (matched != null && permSource.selected != matched) {
          permSource.select(matched);
        }
        applied = true;
      }
    }
    if (applied) _appliedPermissionForMode = _mode;
  }

  static String? _matchPermissionOption(
    String claudeMode,
    List<KernelOption> options,
  ) {
    final candidates = switch (claudeMode) {
      'bypassPermissions' => const [
        'bypasspermissions',
        'danger-full-access',
        'yolo',
        'skip',
        'unsafe',
        'allowall',
        'allow-all',
        'allow_all',
        'full',
      ],
      'acceptEdits' => const [
        'acceptedits',
        'accept-edits',
        'auto-edit',
        'autoedit',
        'medium',
        'edit',
      ],
      'dontAsk' => const [
        'dontask',
        'dont-ask',
        'never',
        'readonly',
        'read-only',
      ],
      _ => const ['default', 'ask', 'on-request', 'prompt'],
    };
    return _matchOption(options, candidates);
  }

  static String? _matchOption(
    List<KernelOption> options,
    List<String> keywords,
  ) {
    for (final keyword in keywords) {
      for (final option in options) {
        if (option.id.toLowerCase() == keyword) return option.id;
      }
    }
    for (final keyword in keywords) {
      for (final option in options) {
        final id = option.id.toLowerCase();
        final label = option.label.toLowerCase();
        if (id.contains(keyword) || label.contains(keyword)) return option.id;
      }
    }
    return null;
  }

  static bool _hasCapability(AgentKernel? plugin, KernelCapability cap) {
    if (plugin == null) return false;
    if (plugin case final DynamicCapabilities dyn) {
      return dyn.capabilities.contains(cap);
    }
    return switch (cap) {
      KernelCapability.model => plugin is SelectsModel,
      KernelCapability.mode => plugin is SelectsMode,
      KernelCapability.permission => plugin is SelectsPermission,
      KernelCapability.effort => plugin is SelectsEffort,
      KernelCapability.images => plugin is AcceptsImages,
      KernelCapability.commands => plugin is ProvidesCommands,
      KernelCapability.rename => plugin is RenamesSession,
      KernelCapability.mcp => plugin is ManagesMcpServers,
      _ => false,
    };
  }

  // --- Plugin event -> stream-json translation -------------------------------

  void _handlePluginEvent(KernelEvent event) {
    if (_closed) return;
    switch (event) {
      case KernelInfoChanged():
        _onPluginInfoChanged();
      case TurnStarted():
        _emit({'type': 'system', 'subtype': 'status', 'status': 'requesting'});
      case ActivityReported(:final activity):
        final status = switch (activity?.kind) {
          KernelActivityKind.compacting => 'compacting',
          KernelActivityKind.waiting => 'requesting',
          null => null,
        };
        _emit({'type': 'system', 'subtype': 'status', 'status': status});
      case ItemUpserted(:final id, :final item, :final streaming):
        _handleItem(id, item, streaming: streaming, completed: false);
      case TextDelta(:final id, :final offset, :final text):
        _handleTextDelta(id, offset, text);
      case ItemCompleted(:final id, :final item):
        if (item != null) {
          _handleItem(id, item, streaming: false, completed: true);
        } else if (_block?.itemId == id) {
          _closeOpen();
          _completedTextItems.add(id);
        } else if (_calls[id] case final call? when !call.done) {
          _finishCall(call, output: call.lastOutput, isError: false);
        }
      case InteractionRequested(:final request):
        _closeOpen();
        _handleInteractionRequest(request);
      case InteractionResolved(:final requestId):
        _cancelInteraction(requestId);
      case SessionRenamed(:final title, :final automatic):
        if (!automatic) {
          _store.note({'type': 'custom-title', 'customTitle': title});
        }
        _emit({
          'type': 'system',
          'subtype': 'session_title_changed',
          'title': title,
        });
      case UsageReported(:final usage):
        if (usage.window > 0) _contextWindow = usage.window;
        _contextUsed = usage.used;
      case StatsReported(:final stats):
        if (stats.costUsd case final cost?) _costUsd = cost;
      case TurnEnded():
        final turn = _turn;
        if (turn != null && turn.id == event.turnId && !turn.done.isCompleted) {
          turn.done.complete(event);
        }
      case SwarmReported(:final swarm):
        if (swarm != null) {
          _emit({
            'type': 'system',
            'subtype': 'swarm_update',
            'swarm': swarm.toJson(),
          });
        }
      case ItemRemoved() ||
          HistoryPrepended() ||
          QueueReordered() ||
          FileEdited() ||
          PlanWritten() ||
          ChangesReverted() ||
          Rewound() ||
          OutputReported() ||
          TasksReported() ||
          GoalReported():
        break;
    }
  }

  void _handleItem(
    String id,
    ChatItem item, {
    required bool streaming,
    required bool completed,
  }) {
    switch (item) {
      case UserMessageItem() || LiveStatusItem() || KernelSwitchItem():
        return;
      case AssistantTextItem(:final raw):
        _handleTextItem(
          id,
          _BlockKind.text,
          raw,
          streaming: streaming,
          completed: completed,
        );
      case ThinkingItem(:final text):
        _handleTextItem(
          id,
          _BlockKind.thinking,
          text,
          streaming: streaming,
          completed: completed,
        );
      case ToolCallItem():
        _closeOpen();
        _handleToolCallItem(id, item, completed: completed);
      case TerminalItem():
        _closeOpen();
        _handleTerminalItem(id, item, completed: completed);
      case CodeDiffItem():
        _closeOpen();
        _handleCodeDiffItem(id, item);
      case AgentItem():
        _closeOpen();
        _handleAgentItem(id, item, completed: completed);
      case NoticeItem(:final kind, :final text):
        if (text.isEmpty) return;
        if (kind == NoticeKind.error) {
          _turn?.error ??= _sanitizeErrorText(text);
        } else {
          _emit({
            'type': 'assistant',
            'kernelId': pluginId,
            'message': {
              'id': _nextMessageId(),
              'type': 'message',
              'role': 'assistant',
              'model': '<synthetic>',
              'content': [
                {'type': 'text', 'text': text},
              ],
            },
            'parent_tool_use_id': null,
            'uuid': newUuid(),
          });
        }
      case PlanItem():
        return;
    }
  }

  void _handleTextItem(
    String id,
    _BlockKind kind,
    String text, {
    required bool streaming,
    required bool completed,
  }) {
    if (_completedTextItems.contains(id)) return;
    if (_block case final block? when block.itemId == id) {
      final current = block.text.toString();
      if (text.startsWith(current) && text.length > current.length) {
        _appendChunk(id, kind, text.substring(current.length));
      } else if (text.isNotEmpty && text != current) {
        block.text
          ..clear()
          ..write(text);
      }
      if (!streaming || completed) {
        _closeOpen();
        _completedTextItems.add(id);
      }
      return;
    }
    _closeOpen();
    if (streaming && !completed) {
      _block = _ActiveBlock(id, kind, _nextMessageId());
      if (text.isNotEmpty) _appendChunk(id, kind, text);
      return;
    }
    if (text.isNotEmpty) {
      _appendChunk(id, kind, text);
      _closeOpen();
    }
    _completedTextItems.add(id);
  }

  void _handleTextDelta(String id, int offset, String text) {
    if (text.isEmpty || _completedTextItems.contains(id)) return;
    var block = _block;
    if (block == null || block.itemId != id) {
      _closeOpen();
      block = _block = _ActiveBlock(id, _BlockKind.text, _nextMessageId());
    }
    final currentLen = block.text.length;
    final String slice;
    if (offset >= currentLen) {
      slice = text;
    } else if (offset + text.length > currentLen) {
      slice = text.substring(currentLen - offset);
    } else {
      return;
    }
    if (slice.isEmpty) return;
    _appendChunk(id, block.kind, slice);
  }

  void _appendChunk(String itemId, _BlockKind kind, String text) {
    if (text.isEmpty) return;
    var block = _block;
    if (block == null || block.itemId != itemId || block.kind != kind) {
      _closeOpen();
      block = _block = _ActiveBlock(itemId, kind, _nextMessageId());
    }
    if (!block.started) {
      block.started = true;
      _emitStreamEvent({
        'type': 'message_start',
        'message': {
          'id': block.messageId,
          'role': 'assistant',
          'model': _model ?? pluginId,
        },
      });
      _emitStreamEvent({
        'type': 'content_block_start',
        'index': 0,
        'content_block': kind == _BlockKind.text
            ? const {'type': 'text', 'text': ''}
            : const {'type': 'thinking', 'thinking': ''},
      });
    }
    block.text.write(text);
    _emitStreamEvent({
      'type': 'content_block_delta',
      'index': 0,
      'delta': kind == _BlockKind.text
          ? {'type': 'text_delta', 'text': text}
          : {'type': 'thinking_delta', 'thinking': text, 'timed': true},
    });
  }

  void _closeOpen({String? stopReason}) {
    final block = _block;
    if (block == null) return;
    _block = null;
    if (!block.started) return;
    _emitStreamEvent({'type': 'content_block_stop', 'index': 0});
    _emitStreamEvent({
      'type': 'message_delta',
      'delta': {'stop_reason': stopReason, 'stop_sequence': null},
      'usage': const {'output_tokens': 0},
    });
    _emitStreamEvent({'type': 'message_stop'});
    final text = block.text.toString();
    if (block.kind == _BlockKind.thinking) {
      // Omit unsigned thinking from SessionStore so Anthropic does not reject
      // the session if handed back to Claude Code.
      _emit({
        'type': 'assistant',
        'kernelId': pluginId,
        'message': _assistantMessage(block.messageId, [
          {'type': 'thinking', 'thinking': text, 'signature': ''},
        ]),
        'parent_tool_use_id': null,
        'uuid': newUuid(),
      });
      return;
    }
    _emitAssistant(block.messageId, [
      {'type': 'text', 'text': text},
    ]);
  }

  void _emitStreamEvent(Map<String, Object?> event) => _emit({
    'type': 'stream_event',
    'event': event,
    'parent_tool_use_id': null,
  });

  Map<String, Object?> _assistantMessage(
    String id,
    List<Map<String, Object?>> content,
  ) => {
    'id': id,
    'type': 'message',
    'role': 'assistant',
    'model': _model ?? pluginId,
    'content': content,
    'stop_reason': null,
    'stop_sequence': null,
    'usage': const {'input_tokens': 0, 'output_tokens': 0},
  };

  void _emitAssistant(String id, List<Map<String, Object?>> content) {
    final message = _assistantMessage(id, content);
    final entry = _store.append({
      'type': 'assistant',
      'kernelId': pluginId,
      'message': message,
    });
    _emit({
      'type': 'assistant',
      'kernelId': pluginId,
      'message': entry['message'],
      'parent_tool_use_id': null,
      'uuid': entry['uuid'],
    });
  }

  void _handleToolCallItem(
    String itemId,
    ToolCallItem item, {
    required bool completed,
  }) {
    final (:name, :input) = _claudeToolFor(item);
    final call = _calls.putIfAbsent(
      itemId,
      () => _TrackedCall(
        claudeId: _makeToolId(item.callId ?? itemId),
        name: name,
      ),
    );
    if (!call.told) {
      call.told = true;
      _emitAssistant(_nextMessageId(), [
        {'type': 'tool_use', 'id': call.claudeId, 'name': name, 'input': input},
      ]);
    }
    if (item.output != null) call.lastOutput = item.output;
    final isDone = completed || item.status != ToolStatus.running;
    if (isDone && !call.done) {
      final isError =
          item.status == ToolStatus.failed || item.status == ToolStatus.denied;
      final output =
          item.output ??
          (item.results.isNotEmpty ? item.results.join('\n') : '');
      _finishCall(call, output: output, isError: isError);
    }
  }

  void _handleTerminalItem(
    String itemId,
    TerminalItem item, {
    required bool completed,
  }) {
    final call = _calls.putIfAbsent(
      itemId,
      () => _TrackedCall(claudeId: _makeToolId(itemId), name: 'Bash'),
    );
    if (!call.told) {
      call.told = true;
      _emitAssistant(_nextMessageId(), [
        {
          'type': 'tool_use',
          'id': call.claudeId,
          'name': 'Bash',
          'input': {
            'command': item.command,
            if (item.description != null) 'description': item.description,
          },
        },
      ]);
    }
    call.lastOutput = item.output;
    final isDone = completed || item.status != CommandStatus.running;
    if (isDone && !call.done) {
      final isError = item.status == CommandStatus.failed;
      _finishCall(
        call,
        output: item.output,
        isError: isError,
        structured: {'stdout': item.output, 'stderr': '', 'interrupted': false},
      );
    }
  }

  void _handleCodeDiffItem(String itemId, CodeDiffItem item) {
    if (_calls.containsKey(itemId)) return;
    final call = _calls[itemId] = _TrackedCall(
      claudeId: _makeToolId(itemId),
      name: 'Edit',
      told: true,
    );
    final oldLines = [
      for (final line in item.lines)
        if (line.type == DiffLineType.removed) line.text,
    ].join('\n');
    final newLines = [
      for (final line in item.lines)
        if (line.type == DiffLineType.added) line.text,
    ].join('\n');
    _emitAssistant(_nextMessageId(), [
      {
        'type': 'tool_use',
        'id': call.claudeId,
        'name': 'Edit',
        'input': {
          'file_path': item.path,
          'old_string': oldLines,
          'new_string': newLines,
        },
      },
    ]);
    _finishCall(
      call,
      output: 'Updated ${item.path} (+${item.added} -${item.removed}).',
      isError: false,
      structured: {
        'filePath': item.path,
        'oldString': oldLines,
        'newString': newLines,
      },
    );
  }

  void _handleAgentItem(
    String itemId,
    AgentItem item, {
    required bool completed,
  }) {
    final call = _calls.putIfAbsent(
      itemId,
      () =>
          _TrackedCall(claudeId: _makeToolId(item.id ?? itemId), name: 'Agent'),
    );
    if (!call.told) {
      call.told = true;
      _emitAssistant(_nextMessageId(), [
        {
          'type': 'tool_use',
          'id': call.claudeId,
          'name': 'Agent',
          'input': {
            'description': item.description,
            'prompt': item.prompt ?? '',
            if (item.agentType != null) 'subagent_type': item.agentType,
          },
        },
      ]);
    }
    if (item.result != null) call.lastOutput = item.result;
    final isDone = completed || item.status != CommandStatus.running;
    if (isDone && !call.done) {
      _finishCall(
        call,
        output: item.result ?? '',
        isError: item.status == CommandStatus.failed,
      );
    }
  }

  void _finishCall(
    _TrackedCall call, {
    String? output,
    required bool isError,
    Map<String, Object?>? structured,
  }) {
    if (call.done) return;
    call.done = true;
    final text = output ?? '';
    final content = text.isEmpty && isError ? '(no output)' : text;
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

  void _settleCalls({required bool interrupted}) {
    for (final call in _calls.values) {
      if (call.told && !call.done) {
        _finishCall(
          call,
          output: interrupted
              ? '[Tool call interrupted: no result]'
              : (call.lastOutput ?? '(no output)'),
          isError: interrupted,
        );
      }
    }
  }

  static ({String name, Map<String, Object?> input}) _claudeToolFor(
    ToolCallItem item,
  ) {
    final base = Map<String, Object?>.of(item.input);
    final filePath = item.path ?? item.target;
    return switch (item.kind) {
      ToolKind.read => (name: 'Read', input: {'file_path': filePath, ...base}),
      ToolKind.edit => (
        name: item.tool == 'Write' ? 'Write' : 'Edit',
        input: {if (filePath.isNotEmpty) 'file_path': filePath, ...base},
      ),
      ToolKind.command => (
        name: 'Bash',
        input: {'command': item.target, ...base},
      ),
      ToolKind.grep => (name: 'Grep', input: {'pattern': item.target, ...base}),
      ToolKind.search => (
        name: 'Glob',
        input: {'pattern': item.target, ...base},
      ),
      ToolKind.listDir => (
        name: 'LS',
        input: {'path': filePath.isEmpty ? '.' : filePath, ...base},
      ),
      ToolKind.web => (
        name: item.tool == 'WebFetch' ? 'WebFetch' : 'WebSearch',
        input: {
          if (item.tool == 'WebFetch')
            'url': item.target
          else
            'query': item.target,
          ...base,
        },
      ),
      ToolKind.todo => (name: 'TodoWrite', input: base),
      ToolKind.agent => (
        name: 'Agent',
        input: {'description': item.target, ...base},
      ),
      _ => (
        name: (item.tool != null && item.tool!.isNotEmpty)
            ? item.tool!
            : (item.label != null && item.label!.isNotEmpty
                  ? item.label!
                  : 'Tool'),
        input: base.isEmpty && item.target.isNotEmpty
            ? {'target': item.target}
            : base,
      ),
    };
  }

  // --- Interactions (ApprovalRequest & QuestionRequest) ----------------------

  void _handleInteractionRequest(InteractionRequest request) {
    switch (request) {
      case ApprovalRequest():
        unawaited(_askApproval(request));
      case QuestionRequest():
        unawaited(_askQuestion(request));
    }
  }

  Future<void> _askApproval(ApprovalRequest request) async {
    final (:toolName, :input) = _approvalToolPayload(request);
    final suggestions = request.alwaysAllowLabel == null
        ? const <Object?>[]
        : [
            {
              'type': 'addRules',
              'rules': [
                {'toolName': toolName},
              ],
            },
          ];
    final response = await _sendCanUseTool(request.id, {
      'tool_name': toolName,
      'input': input,
      'tool_use_id': _makeToolId('perm_${request.id}'),
      if (request.title.isNotEmpty) 'display_name': request.title,
      if (request.reason != null && request.reason!.isNotEmpty)
        'decision_reason': request.reason,
      'permission_suggestions': suggestions,
    });
    if (_closed || _plugin == null || response == null) return;
    if (response['behavior'] == 'allow') {
      final updated = response['updatedPermissions'];
      final decision = updated is List && updated.isNotEmpty
          ? ApprovalDecision.allowAlways
          : ApprovalDecision.allowOnce;
      _plugin!.answer(request.id, ApprovalAnswer(decision));
    } else {
      final message = response['message'] as String?;
      _plugin!.answer(
        request.id,
        ApprovalAnswer(ApprovalDecision.deny, message: message),
      );
    }
  }

  static ({String toolName, Map<String, Object?> input}) _approvalToolPayload(
    ApprovalRequest request,
  ) {
    switch (request.preview) {
      case CommandPreview(:final command, :final description):
        return (
          toolName: 'Bash',
          input: {'command': command, 'description': ?description},
        );
      case DiffPreview(:final path, :final lines):
        final oldText = [
          for (final line in lines)
            if (line.type == DiffLineType.removed) line.text,
        ].join('\n');
        final newText = [
          for (final line in lines)
            if (line.type == DiffLineType.added) line.text,
        ].join('\n');
        return (
          toolName: 'Edit',
          input: {
            'file_path': path,
            'old_string': oldText,
            'new_string': newText,
          },
        );
      case TextPreview(:final text):
        return (
          toolName: request.toolName.isEmpty ? 'Tool' : request.toolName,
          input: {'text': text},
        );
      case null:
        return (
          toolName: request.toolName.isEmpty ? 'Tool' : request.toolName,
          input: const {},
        );
    }
  }

  Future<void> _askQuestion(QuestionRequest request) async {
    final questions = [
      for (final q in request.questions)
        {
          'question': q.prompt,
          'header': q.header,
          'multiSelect': q.allowMultiple,
          'options': [
            for (final opt in q.options)
              {
                'label': opt.label,
                'description': opt.description,
                'preview': ?opt.preview,
              },
          ],
        },
    ];
    final response = await _sendCanUseTool(request.id, {
      'tool_name': 'AskUserQuestion',
      'input': {'questions': questions},
      'tool_use_id': _makeToolId('ask_${request.id}'),
      'permission_suggestions': const <Object?>[],
    });
    if (_closed || _plugin == null || response == null) return;
    if (response['behavior'] != 'allow') {
      _plugin!.answer(request.id, const QuestionAnswer([], skipped: true));
      return;
    }
    final answersMap = switch (response['updatedInput']) {
      {'answers': final Map<Object?, Object?> answers} => answers,
      _ => const <Object?, Object?>{},
    };
    final picks = <List<String>>[];
    for (final q in request.questions) {
      final raw = answersMap[q.prompt];
      if (raw is! String || raw.isEmpty) {
        picks.add(const []);
      } else if (q.allowMultiple) {
        picks.add([
          for (final part in raw.split(', '))
            if (part.isNotEmpty) part,
        ]);
      } else {
        picks.add([raw]);
      }
    }
    _plugin!.answer(request.id, QuestionAnswer(picks));
  }

  Future<Map<String, Object?>?> _sendCanUseTool(
    String pluginRequestId,
    Map<String, Object?> payload,
  ) {
    final completer = Completer<Map<String, Object?>?>();
    final future = _requestHostControl(
      'can_use_tool',
      payload,
      const Duration(days: 1),
    );
    final controlId = _lastSentControlId;
    _interactions[pluginRequestId] = _PendingInteraction(controlId, completer);
    future.then(
      (answer) {
        _interactions.remove(pluginRequestId);
        if (!completer.isCompleted) completer.complete(answer);
      },
      onError: (Object _) {
        _interactions.remove(pluginRequestId);
        if (!completer.isCompleted) completer.complete(null);
      },
    );
    return completer.future;
  }

  void _cancelInteraction(String pluginRequestId) {
    final pending = _interactions.remove(pluginRequestId);
    if (pending == null) return;
    if (pending.controlId case final controlId?) {
      _emit({'type': 'control_cancel_request', 'request_id': controlId});
    }
    if (!pending.completer.isCompleted) pending.completer.complete(null);
  }

  void _cancelAllInteractions() {
    for (final pending in [..._interactions.values]) {
      if (pending.controlId case final controlId?) {
        _emit({'type': 'control_cancel_request', 'request_id': controlId});
      }
      if (!pending.completer.isCompleted) pending.completer.complete(null);
    }
    _interactions.clear();
  }

  // --- Helpers & teardown ----------------------------------------------------

  String _nextMessageId() {
    final prefix = _store.sessionId.length >= 8
        ? _store.sessionId.substring(0, 8)
        : _store.sessionId;
    return 'msg_plg_${_sanitizeId(pluginId)}_${prefix}_'
        '${DateTime.now().microsecondsSinceEpoch}_${++_messageCounter}';
  }

  String _makeToolId(String raw) {
    final suffix = '_${++_toolCounter}';
    final candidate =
        'toolu_plg_${_sanitizeId(pluginId)}_${_sanitizeId(raw)}$suffix';
    if (candidate.length <= 64) return candidate;
    return '${candidate.substring(0, 64 - suffix.length)}$suffix';
  }

  static String _sanitizeId(String value) =>
      value.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  static String _cleanError(Object error) {
    if (error is PluginInstallException) {
      return _sanitizeErrorText(error.message);
    }
    if (error is StateError) return _sanitizeErrorText(error.message);
    return _sanitizeErrorText('$error');
  }

  static final _bunWordPattern = RegExp(
    r'(?:^|[^a-z0-9])(?:bunx?(?:$|[^a-z0-9])|--ignore-scripts(?:$|[^a-z0-9-]))',
    caseSensitive: false,
  );

  // --- Wire Protocol v2 bridges (MCP, ForeignBrief, claude-stream, events) ---

  Map<String, Object?> _buildLaunchOptions() => {
    'switches': launch.switches.toSettings(),
    'persist': launch.persist,
    'approvesAll': launch.approvesAll,
    'autocompact': ?launch.autocompact,
    'permissionMode': _mode,
    'effort': ?_effort,
    'thinking': ?launch.thinking,
    'model': ?_model,
  };

  Future<McpHttpServer?> _openMcpServer() {
    if (_mcpHttpServer case final existing?) return Future.value(existing);
    if (_closed) return Future.value(null);
    return _openingMcpServer ??= McpHttpServer.open().then(
      (server) async {
        _openingMcpServer = null;
        if (_closed) {
          await server.close().catchError((Object _) {});
          return null;
        }
        _mcpHttpServer = server;
        return server;
      },
      onError: (Object error, StackTrace st) {
        _openingMcpServer = null;
        Error.throwWithStackTrace(error, st);
      },
    );
  }

  Future<List<Map<String, Object?>>> _ensureMcpServers() async {
    // Never advertise a desktop loopback URL to a remote plugin; remote
    // plugins receive `sdkServers` and bridge them via their own local server
    // plus `host/mcpCall`.
    if (isRemote || _sdkServers.isEmpty || _closed) return const [];
    final server = await _openMcpServer();
    if (server == null || _closed) return const [];
    for (final name in _sdkServers) {
      _mcpEndpoints.putIfAbsent(
        name,
        () => server.serve(
          Uri.encodeComponent(name),
          (message) => _handleMcpCall(name, message),
        ),
      );
    }
    return [
      for (final name in _sdkServers)
        if (_mcpEndpoints[name] case final endpoint?)
          {
            'name': name,
            'type': 'http',
            'url': '${endpoint.url}',
            'headers': Map<String, String>.of(endpoint.headers),
          },
    ];
  }

  Future<Map<String, Object?>?> _handleMcpCall(
    String server,
    Map<String, Object?> message,
  ) async {
    if (_closed) return null;
    final response = await _requestHostControl('mcp_message', {
      'server_name': server,
      'message': message,
    }, const Duration(hours: 1));
    if (!message.containsKey('id')) return null;
    return (response['mcp_response'] as Map?)?.cast<String, Object?>();
  }

  Future<Map<String, Object?>?> _ensureBriefPayload() async {
    if (_cachedBriefPayload case final cached?) return cached;
    if (_briefLoader case final loader?) {
      return _cachedBriefPayload = await loader();
    }
    final ForeignBrief brief;
    if (launch.ownPrompt) {
      brief = const ForeignBrief();
    } else if (_injectedBrief case final injected?) {
      brief = injected;
    } else if (isRemote) {
      brief = const ForeignBrief();
    } else {
      final base = _environment ?? await ClaudeEnvironment.of();
      final merged = {...base, ...ClaudeEnvironment.stateDirectory(base)};
      final cwd = launch.cwd;
      final additional = List<String>.of(launch.directories);
      final readAdditional = launch.folderInstructions;
      final flagSettings = Map<String, Object?>.of(launch.settings);
      brief = await Isolate.run(() {
        try {
          return ForeignBrief.of(
            environment: merged,
            cwd: cwd,
            additional: additional,
            readAdditional: readAdditional,
            flagSettings: flagSettings,
            prepareAutoMemory: false,
          );
        } on Object {
          return const ForeignBrief();
        }
      });
    }
    return _cachedBriefPayload = encodeForeignBrief(launch, brief);
  }

  /// Encodes [brief] alongside [launch] prompt/workspace metadata in Wire
  /// Protocol v2's `ForeignBrief` JSON shape.
  static Map<String, Object?> encodeForeignBrief(
    ClaudeLaunch launch,
    ForeignBrief brief,
  ) => {
    'systemPrompt': launch.systemPrompt,
    'instructions': ?launch.instructions,
    'ownPrompt': launch.ownPrompt,
    if (!launch.ownPrompt)
      'appendedSystemPrompt': ClaudeLaunch.appendedSystemPrompt,
    'text': ?brief.text,
    'autoMemoryDir': ?brief.autoMemoryDir,
    'files': [
      for (final file in brief.files)
        {'path': file.path, 'type': file.type, 'text': file.text},
    ],
    'skills': [for (final skill in brief.skills) _encodeBriefSkill(skill)],
    'skillsDirectory': ?launch.skillsDirectory,
    'directories': launch.directories,
    'readable': launch.readable,
    'folderInstructions': launch.folderInstructions,
  };

  static Map<String, Object?> _encodeBriefSkill(
    ({String name, String text}) skill,
  ) {
    final text = skill.text;
    String? path;
    String? description;
    final trimmed = text.trim();
    if (trimmed.endsWith(')')) {
      final open = trimmed.lastIndexOf(' (');
      if (open > 0) {
        final candidate = trimmed.substring(open + 2, trimmed.length - 1);
        if (candidate.isNotEmpty) path = candidate;
        final beforePath = trimmed.substring(0, open);
        final prefix = '- ${skill.name}: ';
        if (beforePath.startsWith(prefix)) {
          description = beforePath.substring(prefix.length).trim();
        }
      }
    }
    return {
      'name': skill.name,
      if (description != null && description.isNotEmpty)
        'description': description,
      'text': text,
      'path': ?path,
    };
  }

  Future<PluginStoreChainSnapshot> _readStoreChain() async => (
    chain: List<Map<String, Object?>>.of(_store.chain),
    file: _store.file,
    sessionId: _store.sessionId,
    leaf: _store.leaf,
  );

  void _handleStoreNote(String op, Map<String, Object?> entry) {
    if (op == 'rewindTo') {
      final uuid = entry['uuid'];
      if (uuid is String && uuid.isNotEmpty) {
        _store.rewindTo(uuid);
        if (_syncedUuid != null &&
            !_store.chain.any((item) => item['uuid'] == _syncedUuid)) {
          _syncedUuid = null;
          _remoteSessionId = null;
        }
      }
      return;
    }
    if (op == 'append') {
      final toWrite =
          entry['type'] == 'assistant' && !entry.containsKey('kernelId')
          ? {...entry, 'kernelId': pluginId}
          : entry;
      _store.append(toWrite);
      return;
    }
    _store.note(entry);
    final type = entry['type'];
    if (type == syncType && _matchesKernelId(entry['kernelId'])) {
      final remote = entry['remoteSessionId'];
      if (remote is String && remote.isNotEmpty) {
        _remoteSessionId = remote;
        final synced = entry['syncedUuid'];
        _syncedUuid = synced is String && synced.isNotEmpty ? synced : null;
      }
    } else if (_acceptsLegacyAgySession && type == legacyAgySyncType) {
      final remote = entry['agySessionId'];
      if (remote is String && remote.isNotEmpty) {
        _remoteSessionId = remote;
        final synced = entry['syncedUuid'];
        _syncedUuid = synced is String && synced.isNotEmpty ? synced : null;
      }
    }
  }

  void _handleStreamMessage(Map<String, Object?> message) {
    if (_closed) return;
    final persist = message['_persist'] == true;
    final out = message.containsKey('_persist')
        ? <String, Object?>{
            for (final MapEntry(:key, :value) in message.entries)
              if (key != '_persist') key: value,
          }
        : Map<String, Object?>.of(message);
    if (out['type'] == 'control_request') {
      final originalId = out['request_id'];
      if (originalId is String && originalId.isNotEmpty) {
        final wireId = 'plugin-ctl-${++_pluginControlCounter}';
        _pluginControlIds[wireId] = originalId;
        out['request_id'] = wireId;
      }
    }
    if (out['type'] == 'assistant' && !out.containsKey('kernelId')) {
      out['kernelId'] = pluginId;
    }
    if (persist) {
      final entry = _store.append(out);
      if (!out.containsKey('uuid') && entry['uuid'] is String) {
        out['uuid'] = entry['uuid'];
      }
    }
    if (out['type'] == 'system' && out['subtype'] == 'session_state_changed') {
      _streamRunning = out['state'] == 'running';
    } else if (out['type'] == 'result') {
      _streamRunning = false;
    }
    _emit(out);
  }

  Future<void> _handleRawControl(
    String id,
    String subtype,
    Map<String, Object?> request,
  ) async {
    try {
      final plugin = _ensurePlugin();
      if (plugin is! PluginKernel) {
        _refuse(id, 'Not supported by $label');
        return;
      }
      final response = await plugin.rawControl(subtype, request, requestId: id);
      if (_closed) return;
      if (response == null) {
        _respond(id);
      } else if (response['type'] == 'control_response') {
        _emit(response);
      } else {
        _respond(id, response);
      }
    } on Object catch (error) {
      if (!_closed) _refuse(id, _cleanError(error));
    }
  }

  void _enqueueRawUserMessage(Map<String, Object?> message) {
    _rawMessageChain = _rawMessageChain.then((_) async {
      if (_closed) return;
      final before = List<Map<String, Object?>>.of(_store.chain);
      final transcriptFile = _writeHandoffTranscript(before);
      final sessionFile = switch (_store.file) {
        final path? when !isRemote && File(path).existsSync() => path,
        _ => null,
      };
      final reminder = handoffReminder(
        before,
        syncedUuid: _syncedUuid,
        transcriptFile: transcriptFile,
        sessionFile: sessionFile,
      );
      final forwarded = <String, Object?>{
        ...message,
        '_handoff': {
          'syncedUuid': ?_syncedUuid,
          'remoteSessionId': ?_remoteSessionId,
          'reminder': ?reminder,
          'transcriptFile': ?transcriptFile,
          'sessionFile': ?sessionFile,
        },
      };
      await _sendRawMessage(forwarded);
    });
  }

  void _enqueueRawMessage(Map<String, Object?> message) {
    _rawMessageChain = _rawMessageChain.then((_) => _sendRawMessage(message));
  }

  Future<void> _sendRawMessage(Map<String, Object?> message) async {
    if (_closed) return;
    try {
      final plugin = _ensurePlugin();
      if (plugin is! PluginKernel) {
        throw StateError('Not supported by $label');
      }
      await plugin.rawMessage(message);
    } on Object catch (error) {
      if (_closed) return;
      if (message['type'] == 'user') {
        _emit({
          'type': 'result',
          'subtype': 'error_during_execution',
          'is_error': true,
          'result': _cleanError(error),
        });
        _emit({
          'type': 'system',
          'subtype': 'session_state_changed',
          'state': 'idle',
        });
      }
    }
  }

  void _handleProtocolEvent(Map<String, Object?> event) {
    if (_closed) return;
    switch (event['type']) {
      case 'accountSwitched':
        final account =
            event['account'] is String &&
                (event['account']! as String).trim().isNotEmpty
            ? (event['account']! as String).trim()
            : null;
        final fromAccount =
            event['fromAccount'] is String &&
                (event['fromAccount']! as String).trim().isNotEmpty
            ? (event['fromAccount']! as String).trim()
            : null;
        final name =
            event['name'] is String &&
                (event['name']! as String).trim().isNotEmpty
            ? (event['name']! as String).trim()
            : null;
        final entry = _store.append({
          'type': 'system',
          'subtype': 'account_switch',
          'kernel': pluginId,
          'kernel_name': name ?? label,
          'account': ?account,
          'from_account': ?fromAccount,
        });
        _emit({
          'type': 'system',
          'subtype': 'account_switch',
          'kernel': pluginId,
          'kernel_name': name ?? label,
          'account': ?account,
          'from_account': ?fromAccount,
          'uuid': entry['uuid'] as String? ?? newUuid(),
        });
      case 'compactionRecorded':
        final trigger = event['trigger'] == 'auto' ? 'auto' : 'manual';
        final beforeUsed = event['beforeUsed'] is num
            ? (event['beforeUsed']! as num).toInt()
            : null;
        final summary =
            event['summary'] is String &&
                (event['summary']! as String).isNotEmpty
            ? event['summary']! as String
            : null;
        String? boundaryUuid;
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
              if (_contextWindow > 0) 'contextWindow': _contextWindow,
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
            if (_contextWindow > 0) 'context_window': _contextWindow,
          },
          'uuid': boundaryUuid ?? newUuid(),
        });
    }
  }

  static String _sanitizeErrorText(String raw) {
    final trimmed = raw
        .replaceFirst(RegExp(r'^Bad state:\s*'), '')
        .replaceFirst(RegExp(r'^PluginInstallException:\s*'), '')
        .trim();
    if (_bunWordPattern.hasMatch(trimmed)) {
      return 'Could not prepare the plugin runtime.';
    }
    return trimmed.isEmpty ? 'Plugin request failed.' : trimmed;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _queue.clear();
    _hostControlIds.clear();
    _pluginControlIds.clear();
    _cancelAllInteractions();
    _controlToHost.failAll('Plugin stopped');
    final endpoints = List.of(_mcpEndpoints.values);
    _mcpEndpoints.clear();
    for (final endpoint in endpoints) {
      unawaited(endpoint.close().catchError((Object _) {}));
    }
    final mcpServer = _mcpHttpServer;
    _mcpHttpServer = null;
    if (mcpServer != null) {
      unawaited(mcpServer.close().catchError((Object _) {}));
    }
    final turn = _turn;
    if (turn != null && !turn.done.isCompleted) {
      turn.done.complete(null);
    }
    _disposePlugin();
    if (!_out.isClosed) {
      _out
        ..add(ClaudeExit.message(0, ''))
        ..close();
    }
  }
}

class _ActiveTurn {
  _ActiveTurn(this.id);

  final String id;
  final DateTime startedAt = DateTime.now();
  final Completer<TurnEnded?> done = Completer<TurnEnded?>();
  bool cancelled = false;
  String? error;
}

enum _BlockKind { text, thinking }

class _ActiveBlock {
  _ActiveBlock(this.itemId, this.kind, this.messageId);

  final String itemId;
  final _BlockKind kind;
  final String messageId;
  final StringBuffer text = StringBuffer();
  bool started = false;
}

class _TrackedCall {
  _TrackedCall({required this.claudeId, required this.name, this.told = false});

  final String claudeId;
  final String name;
  bool told;
  bool done = false;
  String? lastOutput;
}

class _PendingInteraction {
  const _PendingInteraction(this.controlId, this.completer);

  final String? controlId;
  final Completer<Map<String, Object?>?> completer;
}

class _EditWatchBridge implements EditWatch {
  const _EditWatchBridge(this._notify);

  final Future<void> Function(String eventName, String path) _notify;

  @override
  Future<void> beforeEdit(String path) => _notify('PreToolUse', path);

  @override
  Future<void> afterEdit(String path) => _notify('PostToolUse', path);
}
