import 'dart:async';

import '../agent_kernel.dart';
import '../kernel_event.dart';
import '../kernel_types.dart';
import '../../chat/chat_models.dart';
import 'plugin_channel.dart';
import 'plugin_event_codec.dart';
import 'plugin_process.dart';

/// Dynamic-capability [AgentKernel] proxy backed by a shared [PluginProcess].
class PluginKernel
    with KernelEventSource
    implements
        AgentKernel,
        DynamicCapabilities,
        SelectsModel,
        SelectsMode,
        SelectsPermission,
        SelectsEffort,
        SelectsContextSize,
        SelectsFast,
        ProvidesCommands,
        SuggestsFiles,
        ReportsContext,
        ReportsUsage,
        ReportsUsageLimit,
        RunsBackgroundTasks,
        QueuesMessages,
        RevertsChanges,
        WatchesEdits,
        RewindsConversation,
        ForksConversation,
        RenamesSession,
        AcceptsImages,
        LoadsHistory,
        ManagesMcpServers,
        ExposesSdkTools,
        ConfirmsModelSwitch,
        ReportsModelFallback,
        StartsPlans {
  PluginKernel({
    required this.descriptor,
    required this.context,
    required this.process,
    Set<KernelCapability> initialCapabilities = const {},
    String? instanceId,
  }) : _capabilities = Set.of(initialCapabilities),
       _baseInstanceId =
           instanceId ??
           'pk-${++_nextInstance}-${DateTime.now().microsecondsSinceEpoch}',
       _sessionId = context.resume?.id;

  static int _nextInstance = 0;

  @override
  final KernelDescriptor descriptor;
  final KernelContext context;
  final PluginProcess process;
  final String _baseInstanceId;

  /// Active host-side session instance identifier for the current generation.
  ///
  /// Generation 0 uses [_baseInstanceId] unchanged; each forced release bumps
  /// [_createGeneration] so a recreated session gets an isolated host id and
  /// late responses/errors from a cancelled `session/create` can only clean up
  /// their own generation.
  String get instanceId => _instanceIdFor(_createGeneration);

  String _instanceIdFor(int gen) =>
      gen == 0 ? _baseInstanceId : '$_baseInstanceId#$gen';

  final Map<String, String> _pendingSettings = {};
  final Map<String, ({String id, String? model, int seq})> _pendingSelects = {};
  int _selectSeq = 0;
  Future<void>? _selectChain;
  final Set<String> _sentTurnIds = {};
  final Set<String> _activeTurnIds = {};
  final Completer<void> _stopped = Completer<void>();

  /// Shared BaoCode `SessionStore` session id sent in `session/create` (v2).
  String? sharedSessionId;

  /// Optional cross-kernel handoff transcript directory sent in `session/create`.
  String? handoffDir;

  /// Lazily supplies loopback HTTP MCP server entries for `session/create`.
  FutureOr<List<Map<String, Object?>>> Function()? mcpServersProvider;

  /// Supplies SDK MCP server names for `session/create`.
  List<String> Function()? sdkServersProvider;

  /// Lazily supplies the serialized `ForeignBrief` payload for `session/create`.
  FutureOr<Map<String, Object?>?> Function()? briefProvider;

  /// Additional session creation options (`switches`, `persist`, `approvesAll`,
  /// `autocompact`, `permissionMode`, `effort`, `thinking`, `model`).
  Map<String, Object?>? launchOptions;

  /// Dynamic provider for session creation options; when set, called on every
  /// `session/create` so recreated/reconnected sessions never carry stale
  /// snapshots (such as an outdated `permissionMode: 'plan'`).
  Map<String, Object?> Function()? launchOptionsProvider;

  /// Dynamic provider for base `settings` passed to `session/create` (merged
  /// over [context.settings] and underneath explicit [_pendingSettings]).
  Map<String, String> Function()? settingsProvider;

  /// Handler for `session/stream` notifications in `claude-stream` mode.
  void Function(Map<String, Object?> message)? onStream;

  /// Handler for `host/mcpCall` requests scoped to this session.
  Future<Map<String, Object?>?> Function(
    String server,
    Map<String, Object?> message,
  )?
  onMcpCall;

  @override
  bool get exposesSdkTools => onMcpCall != null;

  /// Handler for `host/storeNote` notifications scoped to this session.
  void Function(String op, Map<String, Object?> entry)? onStoreNote;

  /// Handler for `host/readStoreChain` requests scoped to this session.
  Future<PluginStoreChainSnapshot> Function()? onReadStoreChain;

  /// Handler for v2 protocol events that do not map to a `KernelEvent` subclass
  /// (such as `accountSwitched` and `compactionRecorded`).
  void Function(Map<String, Object?> event)? onProtocolEvent;

  Set<KernelCapability> _capabilities;
  KernelHealth _health = KernelHealth.idle;
  String? _sessionId;
  bool _created = false;
  bool _disposed = false;
  bool _releaseWanted = false;
  bool _suppressReplayHistory = false;
  bool _replayingSuppressedHistory = false;
  int _createGeneration = 0;
  Future<bool>? _creating;
  Future<void>? _releasing;
  String? _gracefulReleasingInstanceId;
  bool _wasCreated = false;

  List<KernelCommand> _commands = const [];
  int _contextWindow = 0;
  List<RateLimitWindow> _accountLimits = const [];
  String? _usageAccount;
  DateTime? _usageLimitResetsAt;
  bool _usageLimitApplies = false;
  EditWatch? _editWatch;
  bool _canFork = false;
  bool _loadingHistory = false;
  bool _hasEarlierHistory = false;
  bool _loadingEarlier = false;
  List<McpServer>? _mcpServers;
  String? _fallbackModel;
  Set<String> _restartModels = const {};
  bool _switchRestartsAll = false;

  late final LocalChoice _model = LocalChoice(
    const [],
    selected: context.settings['model'],
    onChanged: (id) => _select('model', id),
  );
  late final LocalChoice _mode = LocalChoice(
    const [],
    selected: context.settings['mode'],
    onChanged: (id) => _select('mode', id),
  );
  late final LocalChoice _permission = LocalChoice(
    const [],
    selected: context.settings['permission'],
    onChanged: (id) => _select('permission', id),
  );
  late final _PluginModelSetting _effort = _PluginModelSetting(
    kind: 'effort',
    currentModel: () => _model.selected,
    initialSelected: context.settings['effort'],
    onSelect: _selectForModel,
  );
  late final _PluginModelSetting _contextSize = _PluginModelSetting(
    kind: 'context',
    currentModel: () => _model.selected,
    initialSelected: context.settings['context'],
    onSelect: _selectForModel,
  );
  late final _PluginModelSetting _fast = _PluginModelSetting(
    kind: 'fast',
    currentModel: () => _model.selected,
    initialSelected: context.settings['fast'],
    initialToggle: true,
    onSelect: _selectForModel,
  );

  // --- AgentKernel & DynamicCapabilities -------------------------------------

  @override
  Set<KernelCapability> get capabilities => Set.unmodifiable(_capabilities);

  @override
  KernelHealth get health => _health;

  @override
  String? get sessionId => _sessionId;

  @override
  Future<void> get stopped => _stopped.future;

  @override
  void prepare() {
    if (_disposed) return;
    _releaseWanted = false;
    unawaited(_prepareAsync());
  }

  Future<void> _prepareAsync() async {
    final gen = _createGeneration;
    final targetInstanceId = instanceId;
    if (!await _ensureCreated() || _disposed) return;
    if (!_created ||
        _releaseWanted ||
        _createGeneration != gen ||
        instanceId != targetInstanceId) {
      return;
    }
    try {
      final result = await process.request('session/prepare', {
        'instanceId': targetInstanceId,
      });
      if (_disposed || _createGeneration != gen) return;
      if (result is Map) _applyStateRaw(result['state'] ?? result);
    } on Object catch (error) {
      if (_disposed || _createGeneration != gen) return;
      _setFailed('Failed to prepare session: $error');
    }
  }

  @override
  void send(KernelTurn turn) {
    if (_disposed || !_sentTurnIds.add(turn.id)) return;
    _releaseWanted = false;
    _activeTurnIds.add(turn.id);
    unawaited(_sendAsync(turn));
  }

  Future<void> _sendAsync(KernelTurn turn) async {
    if (!await _ensureCreated() || _disposed) {
      if (_activeTurnIds.remove(turn.id) && !_disposed) {
        emit(TurnEnded(nextSeq, turn.id, interrupted: true));
      }
      _maybeRunDeferredRelease();
      return;
    }
    final gen = _createGeneration;
    final activeInstanceId = instanceId;
    await flushPendingSelects();
    if (_disposed ||
        !_created ||
        _createGeneration != gen ||
        !_activeTurnIds.contains(turn.id)) {
      if (_activeTurnIds.remove(turn.id) && !_disposed) {
        emit(TurnEnded(nextSeq, turn.id, interrupted: true));
      }
      _maybeRunDeferredRelease();
      return;
    }
    try {
      await process.request('session/send', {
        'instanceId': activeInstanceId,
        'turn': PluginEventCodec.encodeTurn(turn),
      });
    } on Object catch (error) {
      if (_disposed || _createGeneration != gen) return;
      if (_activeTurnIds.remove(turn.id)) {
        emit(
          ItemUpserted(
            nextSeq,
            '${turn.id}:error',
            NoticeItem(NoticeKind.error, '$error'),
          ),
        );
        emit(TurnEnded(nextSeq, turn.id, interrupted: true));
        _maybeRunDeferredRelease();
      }
    }
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {
    if (_disposed || !_created) return;
    unawaited(
      _fireAndIgnore(
        process.request('session/answer', {
          'instanceId': instanceId,
          'requestId': requestId,
          'answer': PluginEventCodec.encodeAnswer(answer),
        }),
      ),
    );
  }

  @override
  void cancel() {
    if (_disposed || !_created) return;
    unawaited(
      _fireAndIgnore(
        process.request('session/cancel', {'instanceId': instanceId}),
      ),
    );
  }

  @override
  void restart() {
    if (_disposed) return;
    unawaited(_restartAsync());
  }

  Future<void> _restartAsync() async {
    if (_created) {
      try {
        await process.request('session/restart', {'instanceId': instanceId});
        if (!_disposed && _health.status == KernelHealthStatus.failed) {
          _health = KernelHealth.ready;
          emitInfoChanged();
        }
        return;
      } on Object {
        // Fall through to recreating the session cleanly.
      }
    }
    _created = false;
    process.detachSession(instanceId);
    _health = KernelHealth.idle;
    emitInfoChanged();
    await _prepareAsync();
  }

  @override
  void release({bool force = false}) {
    if (_disposed) return;
    if (!force && _releasing != null) {
      if (_created || _creating != null) _releaseWanted = true;
      return;
    }
    if (force) {
      final oldInstanceId = instanceId;
      final targetId = _created ? oldInstanceId : _gracefulReleasingInstanceId;
      final hadHostSession = targetId != null;
      _created = false;
      _releaseWanted = false;
      _suppressReplayHistory = false;
      _replayingSuppressedHistory = false;
      _createGeneration++;
      _creating = null;
      _releasing = null;
      _gracefulReleasingInstanceId = null;
      // Detach immediately so late events from `oldInstanceId` never bleed
      // into a newly recreated generation.
      process.detachSession(oldInstanceId);
      if (_activeTurnIds.isNotEmpty) {
        final active = List<String>.of(_activeTurnIds);
        _activeTurnIds.clear();
        for (final turnId in active) {
          emit(TurnEnded(nextSeq, turnId, interrupted: true));
        }
      }
      if (_health.status == KernelHealthStatus.starting ||
          _health.status == KernelHealthStatus.ready) {
        _health = KernelHealth.idle;
        emitInfoChanged();
      }
      // Dispose the old host entry (`sessions.delete` + `session.dispose()`)
      // so plugins without a `release()` hook (such as Antigravity) actually
      // reclaim their runtime/subprocesses, while Dart retains `_sessionId`
      // and `sharedSessionId` to seamlessly resume on the next generation.
      if (hadHostSession && process.isRunning) {
        unawaited(
          _fireAndIgnore(
            process.request('session/dispose', {
              'instanceId': targetId,
            }, const Duration(seconds: 3)),
          ),
        );
      }
      return;
    }
    // Defer graceful release while a turn is active, session/create is in
    // flight, or suppressed ACP history replay is still draining so tab
    // switches or background eviction never kill active work or detach hooks
    // prematurely.
    if (_activeTurnIds.isNotEmpty ||
        _creating != null ||
        _replayingSuppressedHistory) {
      _releaseWanted = true;
      return;
    }
    _releaseWanted = false;
    final activeInstanceId = instanceId;
    final wasCreated = _created;
    _created = false;
    _suppressReplayHistory = false;
    _replayingSuppressedHistory = false;
    // Advance generation and detach synchronously BEFORE issuing host
    // teardown so late events during the release window can never flip health
    // back to `ready` or bleed into a recreated session.
    _createGeneration++;
    process.detachSession(activeInstanceId);
    if (_health.status != KernelHealthStatus.idle &&
        _health.status != KernelHealthStatus.failed) {
      _health = KernelHealth.idle;
      emitInfoChanged();
    }
    if (wasCreated && process.isRunning) {
      _gracefulReleasingInstanceId = activeInstanceId;
      late final Future<void> pending;
      pending =
          _fireAndIgnore(
                process.request('session/release', {
                  'instanceId': activeInstanceId,
                }, const Duration(seconds: 5)),
              )
              .then(
                (_) => _fireAndIgnore(
                  // Dispose the host entry unconditionally after `release` so
                  // plugins lacking a `release()` hook (e.g. Antigravity)
                  // actually reclaim their subprocesses and plugins with one
                  // (e.g. Codex/ACP) do not leak host map entries or config
                  // listeners. Dart retains `_sessionId` and re-creates on the
                  // next send/prepare.
                  process.request('session/dispose', {
                    'instanceId': activeInstanceId,
                  }, const Duration(seconds: 3)),
                ),
              )
              .whenComplete(() {
                if (identical(_releasing, pending)) _releasing = null;
                if (_gracefulReleasingInstanceId == activeInstanceId) {
                  _gracefulReleasingInstanceId = null;
                }
                _maybeRunDeferredRelease();
              });
      _releasing = pending;
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    final activeInstanceId = instanceId;
    final targetId = _created ? activeInstanceId : _gracefulReleasingInstanceId;
    final hadHostSession = targetId != null;
    _disposed = true;
    _created = false;
    _createGeneration++;
    _creating = null;
    _releasing = null;
    _gracefulReleasingInstanceId = null;
    _editWatch = null;
    onStream = null;
    onMcpCall = null;
    onStoreNote = null;
    onReadStoreChain = null;
    onProtocolEvent = null;
    closeEvents();
    process.detachSession(activeInstanceId);
    if (hadHostSession && process.isRunning) {
      unawaited(
        _fireAndIgnore(
          process.request('session/dispose', {
            'instanceId': targetId,
          }, const Duration(seconds: 3)),
        ).whenComplete(() {
          if (!_stopped.isCompleted) _stopped.complete();
        }),
      );
    } else {
      if (!_stopped.isCompleted) _stopped.complete();
    }
  }

  // --- Choices & ModelSettings -----------------------------------------------

  @override
  KernelChoiceSource get model => _model;

  @override
  KernelChoiceSource get mode => _mode;

  @override
  KernelChoiceSource get permission => _permission;

  @override
  ModelSetting get effort => _effort;

  /// All effort options reported by this plugin, keyed by model id or `'*'`
  /// for the default list shared across models.
  Map<String, List<KernelOption>> get effortOptionsByModel =>
      _effort.allOptionsByModel;

  @override
  ModelSetting get contextSize => _contextSize;

  /// All context-size options reported by this plugin, keyed by model id or
  /// `'*'` for the default list shared across models.
  Map<String, List<KernelOption>> get contextOptionsByModel =>
      _contextSize.allOptionsByModel;

  @override
  ModelSetting get fast => _fast;

  /// All fast-mode options reported by this plugin, keyed by model id or `'*'`
  /// for the default list shared across models (explicit empty lists are kept
  /// so individual models can opt out of `'*'`).
  Map<String, List<KernelOption>> get fastOptionsByModel =>
      _fast.allOptionsByModelIncludingEmpty;

  /// Sets [model]'s fast-mode value directly (idempotent; does not toggle).
  void setFast(String model, String id) => _fast.selectValue(model, id);

  /// Waits for any in-flight `session/create` and serialized `session/select`
  /// RPCs to settle before responding to control requests or sending turns.
  Future<void> flushPendingSelects() async {
    if (_disposed) return;
    if (_creating case final creating?) {
      await creating;
    }
    while (!_disposed) {
      final pending = _selectChain;
      if (pending == null) break;
      await pending;
    }
  }

  Future<void> _enqueueSelect(Map<String, Object?> payload) {
    final previous = _selectChain;
    final Future<void> next;
    if (previous == null) {
      next = _fireAndIgnore(process.request('session/select', payload));
    } else {
      next = previous.then((_) {
        if (_disposed || !_created) return Future<void>.value();
        return _fireAndIgnore(process.request('session/select', payload));
      });
    }
    late final Future<void> tracked;
    tracked = next.whenComplete(() {
      if (identical(_selectChain, tracked)) _selectChain = null;
    });
    _selectChain = tracked;
    return tracked;
  }

  void _select(String kind, String id) {
    _pendingSettings[kind] = id;
    _pendingSelects[kind] = (id: id, model: null, seq: ++_selectSeq);
    if (!_disposed && _created) {
      unawaited(
        _enqueueSelect({'instanceId': instanceId, 'kind': kind, 'id': id}),
      );
    }
    emitInfoChanged();
  }

  void _selectForModel(String kind, String modelId, String id) {
    _pendingSettings[kind] = id;
    _pendingSelects[kind] = (id: id, model: modelId, seq: ++_selectSeq);
    if (!_disposed && _created) {
      unawaited(
        _enqueueSelect({
          'instanceId': instanceId,
          'kind': kind,
          'model': modelId,
          'id': id,
        }),
      );
    }
    emitInfoChanged();
  }

  // --- Capabilities ----------------------------------------------------------

  @override
  List<KernelCommand> get commands => _commands;

  @override
  Future<List<FileSuggestion>> suggestFiles(String query) async {
    if (_disposed || !_created) return const [];
    try {
      final result = await process.request('session/suggestFiles', {
        'instanceId': instanceId,
        'query': query,
      });
      final list = switch (result) {
        final List items => items,
        {'files': final List items} => items,
        {'suggestions': final List items} => items,
        _ => const <Object?>[],
      };
      return [
        for (final entry in list)
          if (entry is String && entry.isNotEmpty)
            FileSuggestion(entry)
          else if (entry case {'path': final String path} when path.isNotEmpty)
            FileSuggestion(path),
      ];
    } on Object {
      return const [];
    }
  }

  @override
  int get contextWindow => _contextWindow;

  @override
  List<RateLimitWindow> get accountLimits => _accountLimits;

  @override
  String? get usageAccount => _usageAccount;

  @override
  Future<void> refreshUsage({bool force = false}) async {
    if (_disposed || !_created) return;
    try {
      await process.request('session/refreshUsage', {
        'instanceId': instanceId,
        'force': force,
      });
    } on Object {
      // Ignore refresh failures; last reported limits stay shown.
    }
  }

  @override
  DateTime? get usageLimitResetsAt => _usageLimitResetsAt;

  @override
  bool get usageLimitApplies => _usageLimitApplies;

  @override
  bool usageLimitAppliesTo(String model) => _usageLimitApplies;

  @override
  void stopTask(String taskId) {
    if (_disposed || !_created) return;
    unawaited(
      _fireAndIgnore(
        process.request('session/stopTask', {
          'instanceId': instanceId,
          'taskId': taskId,
        }),
      ),
    );
  }

  @override
  void moveToBackground(String toolUseId) {
    if (_disposed || !_created) return;
    unawaited(
      _fireAndIgnore(
        process.request('session/moveToBackground', {
          'instanceId': instanceId,
          'toolUseId': toolUseId,
        }),
      ),
    );
  }

  @override
  bool get interruptStopsBackgroundTasks => true;

  @override
  bool get holdsQueuedOnError => false;

  @override
  Future<bool> cancelQueued(String turnId) async {
    if (_disposed || !_created) return false;
    try {
      final result = await process.request('session/cancelQueued', {
        'instanceId': instanceId,
        'turnId': turnId,
      });
      return switch (result) {
        final bool ok => ok,
        {'cancelled': final bool ok} => ok,
        _ => false,
      };
    } on Object {
      return false;
    }
  }

  @override
  void sendQueuedNow(String turnId) {
    if (_disposed || !_created) return;
    unawaited(
      _fireAndIgnore(
        process.request('session/sendQueuedNow', {
          'instanceId': instanceId,
          'turnId': turnId,
        }),
      ),
    );
  }

  @override
  void moveQueued(String turnId, int index) {
    if (_disposed || !_created) return;
    unawaited(
      _fireAndIgnore(
        process.request('session/moveQueued', {
          'instanceId': instanceId,
          'turnId': turnId,
          'index': index,
        }),
      ),
    );
  }

  @override
  void revertChanges({required String sinceTurn}) {
    if (_disposed || !_created) return;
    unawaited(
      _fireAndIgnore(
        process.request('session/revertChanges', {
          'instanceId': instanceId,
          'sinceTurn': sinceTurn,
        }),
      ),
    );
  }

  @override
  set editWatch(EditWatch? watch) => _editWatch = watch;

  @override
  Future<bool> rewind({
    required String itemId,
    required int index,
    required int turns,
    String? lastSeen,
  }) async {
    if (_disposed || !_created) return false;
    try {
      final result = await process.request('session/rewind', {
        'instanceId': instanceId,
        'itemId': itemId,
        'index': index,
        'turns': turns,
        'lastSeen': ?lastSeen,
      });
      return switch (result) {
        final bool ok => ok,
        {'rewound': final bool ok} => ok,
        _ => false,
      };
    } on Object {
      return false;
    }
  }

  @override
  bool get canFork => _canFork;

  @override
  Future<SessionRecord?> fork({String? before, required String title}) async {
    if (_disposed || !_created) return null;
    try {
      final result = await process.request('session/fork', {
        'instanceId': instanceId,
        'before': ?before,
        'title': title,
      });
      return PluginEventCodec.decodeSessionRecord(
        result is Map ? (result['session'] ?? result) : null,
      );
    } on Object {
      return null;
    }
  }

  @override
  void rename(String title) {
    if (_disposed || !_created) return;
    unawaited(
      _fireAndIgnore(
        process.request('session/rename', {
          'instanceId': instanceId,
          'title': title,
        }),
      ),
    );
  }

  @override
  bool get loadingHistory => _loadingHistory;

  @override
  bool get hasEarlierHistory => _hasEarlierHistory;

  @override
  bool get loadingEarlier => _loadingEarlier;

  @override
  Future<void> loadEarlier() async {
    if (_disposed || !_created || _loadingEarlier) return;
    _loadingEarlier = true;
    emitInfoChanged();
    try {
      await process.request('session/loadEarlier', {'instanceId': instanceId});
    } on Object {
      // Leave current history intact.
    } finally {
      if (!_disposed && _loadingEarlier) {
        _loadingEarlier = false;
        emitInfoChanged();
      }
    }
  }

  @override
  Future<List<({String promptUuid, int occurrences})>> searchEarlier(
    RegExp pattern,
  ) async => const [];

  @override
  Future<void> loadUntil(String promptUuid) async {}

  @override
  List<McpServer>? get mcpServers => _mcpServers;

  @override
  void refreshMcpServers() {
    if (_disposed || !_created) return;
    unawaited(_mcpRequest({'action': 'refresh'}));
  }

  @override
  void setMcpServerEnabled(String name, bool enabled) {
    if (_disposed || !_created) return;
    unawaited(
      _mcpRequest({'action': 'setEnabled', 'name': name, 'enabled': enabled}),
    );
  }

  @override
  void reconnectMcpServer(String name) {
    if (_disposed || !_created) return;
    unawaited(_mcpRequest({'action': 'reconnect', 'name': name}));
  }

  @override
  Future<Uri?> authenticateMcpServer(String name) async {
    if (_disposed || !_created) return null;
    try {
      final result = await process.request('session/mcp', {
        'instanceId': instanceId,
        'action': 'authenticate',
        'name': name,
      });
      final rawUrl = switch (result) {
        final String url => url,
        {'url': final String url} => url,
        _ => null,
      };
      if (rawUrl == null || rawUrl.isEmpty) return null;
      final uri = Uri.tryParse(rawUrl);
      if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
        return null;
      }
      return uri;
    } on Object {
      return null;
    }
  }

  Future<void> _mcpRequest(Map<String, Object?> payload) async {
    try {
      final result = await process.request('session/mcp', {
        'instanceId': instanceId,
        ...payload,
      });
      if (_disposed) return;
      if (result case {'servers': final Object? rawServers}) {
        _mcpServers = PluginEventCodec.decodeMcpServers(rawServers);
        emitInfoChanged();
      } else if (result is List) {
        _mcpServers = PluginEventCodec.decodeMcpServers(result);
        emitInfoChanged();
      }
    } on Object {
      // Ignore transient MCP action errors.
    }
  }

  @override
  bool switchRestarts(String model) =>
      _capabilities.contains(KernelCapability.confirmModelSwitch) &&
      (_switchRestartsAll || _restartModels.contains(model));

  @override
  String? get fallbackModel => _fallbackModel;

  @override
  void endFallback() {
    if (_disposed) return;
    _fallbackModel = null;
    emitInfoChanged();
    if (!_created) return;
    unawaited(
      _fireAndIgnore(
        process.request('session/select', {
          'instanceId': instanceId,
          'kind': 'endFallback',
          'id': _model.selected ?? '',
        }),
      ),
    );
  }

  @override
  void startBuilding() {
    if (_disposed || !_created) return;
    unawaited(
      _fireAndIgnore(
        process.request('session/startBuilding', {'instanceId': instanceId}),
      ),
    );
  }

  /// Ensures the remote plugin session has been created.
  Future<bool> ensureCreated() => _ensureCreated();

  /// Queries `session/contextUsage` on the plugin session (v2).
  Future<Map<String, Object?>?> contextUsage() async {
    if (_disposed || !_created) return null;
    return process.contextUsage(instanceId);
  }

  /// Forwards a Claude Code `control_request` via `session/rawControl`
  /// (`claude-stream` mode).
  Future<Map<String, Object?>?> rawControl(
    String subtype,
    Map<String, Object?> request, {
    String? requestId,
  }) async {
    if (_disposed) return null;
    if (!await _ensureCreated()) {
      throw StateError(_health.message ?? 'Plugin session failed to start.');
    }
    if (_disposed) return null;
    return process.rawControl(
      instanceId,
      subtype,
      request,
      requestId: requestId,
    );
  }

  /// Forwards a Claude Code `user` or `control_response` message via
  /// `session/rawMessage` (`claude-stream` mode).
  Future<void> rawMessage(Map<String, Object?> message) async {
    if (_disposed) return;
    if (!await _ensureCreated()) {
      throw StateError(_health.message ?? 'Plugin session failed to start.');
    }
    if (_disposed) return;
    await process.rawMessage(instanceId, message);
  }

  // --- Lifecycle & event plumbing --------------------------------------------

  Future<bool> _ensureCreated() {
    if (_disposed) return Future.value(false);
    if (_releasing case final pending?) {
      return pending.then((_) => _ensureCreated());
    }
    if (_created && process.isRunning) return Future.value(true);
    if (_creating case final active?) return active;
    final gen = _createGeneration;
    late final Future<bool> run;
    run = _create(gen).whenComplete(() {
      if (identical(_creating, run)) _creating = null;
      if (!_disposed && _releaseWanted && _activeTurnIds.isEmpty) {
        scheduleMicrotask(() {
          if (!_disposed &&
              _releaseWanted &&
              _activeTurnIds.isEmpty &&
              _creating == null) {
            release();
          }
        });
      }
    });
    return _creating = run;
  }

  Future<bool> _create(int gen) async {
    final activeInstanceId = _instanceIdFor(gen);
    bool stale() => _disposed || _createGeneration != gen;
    _health = const KernelHealth(KernelHealthStatus.starting);
    emitInfoChanged();
    process.attachSession(
      activeInstanceId,
      PluginSessionHooks(
        onEvent: (raw) {
          if (!stale()) _handleEvent(raw);
        },
        onState: (raw) {
          if (!stale()) _applyStateRaw(raw);
        },
        onProcessExit: (message, detail) {
          if (!stale()) _handleProcessExit(activeInstanceId, message, detail);
        },
        onBeforeEdit: (path) async =>
            stale() ? null : _editWatch?.beforeEdit(path),
        onAfterEdit: (path) async =>
            stale() ? null : _editWatch?.afterEdit(path),
        onStream: (message) {
          if (!stale()) onStream?.call(message);
        },
        onMcpCall: onMcpCall == null
            ? null
            : (server, message) {
                final handler = onMcpCall;
                if (handler == null || stale()) return Future.value(null);
                return handler(server, message);
              },
        onStoreNote: (op, entry) {
          if (!stale()) onStoreNote?.call(op, entry);
        },
        onReadStoreChain: onReadStoreChain == null
            ? null
            : () {
                final handler = onReadStoreChain;
                if (handler == null || stale()) {
                  return Future.value((
                    chain: const <Map<String, Object?>>[],
                    extras: const <Map<String, Object?>>[],
                    file: null,
                    sessionId: null,
                    leaf: null,
                  ));
                }
                return handler();
              },
      ),
    );
    try {
      final workspace = context.workspace?.call();
      final mcpServers = mcpServersProvider == null
          ? const <Map<String, Object?>>[]
          : await mcpServersProvider!();
      final sdkServers = sdkServersProvider?.call() ?? const <String>[];
      final brief = briefProvider == null ? null : await briefProvider!();
      if (stale()) {
        process.detachSession(activeInstanceId);
        return false;
      }
      final settings = {
        ...context.settings,
        ...?settingsProvider?.call(),
        ..._pendingSettings,
      };
      final sentSelects = Map<String, ({String id, String? model, int seq})>.of(
        _pendingSelects,
      );
      final resolvedLaunchOptions =
          launchOptionsProvider?.call() ?? launchOptions;
      final restore =
          _wasCreated &&
          (_capabilities.contains(KernelCapability.loadHistory) ||
              _sessionId != null) &&
          resolvedLaunchOptions?['persist'] != false;
      final resume = restore
          ? _sessionId == null
                ? null
                : SessionRecord(
                    id: _sessionId!,
                    title: '',
                    updatedAt: DateTime.now(),
                    cwd: context.cwd ?? context.resume?.cwd ?? '',
                    path: context.resume?.path,
                  )
          : context.resume;
      _suppressReplayHistory = restore && resume != null;
      _replayingSuppressedHistory = false;
      final result = await process.request('session/create', {
        'instanceId': activeInstanceId,
        'cwd': ?context.cwd,
        if (resume != null)
          'resume': PluginEventCodec.encodeSessionRecord(resume),
        'settings': {
          ...settings,
          if (restore && resume != null) 'historyAlreadyShown': 'true',
        },
        if (workspace != null)
          'workspace': PluginEventCodec.encodeWorkspace(workspace),
        if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
        if (sdkServers.isNotEmpty) 'sdkServers': sdkServers,
        'brief': ?brief,
        'sessionId': ?sharedSessionId,
        'handoffDir': ?handoffDir,
        ...?resolvedLaunchOptions,
      });
      if (stale()) {
        _suppressReplayHistory = false;
        _replayingSuppressedHistory = false;
        process.detachSession(activeInstanceId);
        if (process.isRunning) {
          unawaited(
            _fireAndIgnore(
              process.request('session/dispose', {
                'instanceId': activeInstanceId,
              }, const Duration(seconds: 3)),
            ),
          );
        }
        return false;
      }
      _created = true;
      _wasCreated = true;
      final preApplySelects =
          Map<String, ({String id, String? model, int seq})>.of(
            _pendingSelects,
          );
      var sessionIdChanged = false;
      if (result is Map) {
        if (result['sessionId'] case final String id
            when id.isNotEmpty && id != _sessionId) {
          _sessionId = id;
          sessionIdChanged = true;
        }
        _applyStateRaw(result['state'] ?? result);
      }
      // Replay any selections that arrived while session/create was in flight
      // (skipping any superseded synchronously during _applyStateRaw).
      for (final MapEntry(key: kind, value: pending)
          in preApplySelects.entries) {
        if (sentSelects[kind] == pending) continue;
        if (_pendingSelects[kind]?.seq != pending.seq) continue;
        unawaited(
          _enqueueSelect({
            'instanceId': activeInstanceId,
            'kind': kind,
            'id': pending.id,
            'model': ?pending.model,
          }),
        );
      }
      if (_health.status == KernelHealthStatus.starting) {
        _health = KernelHealth.ready;
        emitInfoChanged();
      } else if (sessionIdChanged) {
        emitInfoChanged();
      }
      return true;
    } on Object catch (error) {
      process.detachSession(activeInstanceId);
      if (!stale()) {
        _created = false;
        _suppressReplayHistory = false;
        _replayingSuppressedHistory = false;
        _setFailed('$error', detail: process.stderrTail());
      }
      return false;
    }
  }

  void _handleEvent(Object? raw) {
    if (_disposed) return;
    if (raw is Map &&
        (raw['type'] == 'accountSwitched' ||
            raw['type'] == 'compactionRecorded')) {
      onProtocolEvent?.call({
        for (final MapEntry(:key, :value) in raw.entries)
          if (key is String) key: value,
      });
      return;
    }
    final event = PluginEventCodec.decodeEvent(raw, nextSeq);
    if (event == null) return;
    if (event is TurnStarted) {
      // Do NOT clear `_suppressReplayHistory` here: ACP emits `TurnStarted`
      // and the new `UserMessage` BEFORE `ensureStarted() -> session/load`
      // replays historical items. Suppression clears on `loadingHistory: false`
      // or `TurnEnded`.
      _activeTurnIds.add(event.turnId);
    } else if (_suppressReplayHistory &&
        (_replayingSuppressedHistory || _isReplayHistoryEvent(event)) &&
        (event is ItemUpserted ||
            event is TextDelta ||
            event is ItemCompleted ||
            event is ItemRemoved)) {
      // ACP ignores `historyAlreadyShown` and replays `session/load` history
      // after an idle dispose/re-create. Drop duplicate replay items here so
      // the UI transcript does not double.
      return;
    } else if (event is ItemRemoved) {
      _activeTurnIds.remove(event.id);
      _maybeRunDeferredRelease();
    } else if (event is TurnEnded) {
      _suppressReplayHistory = false;
      _replayingSuppressedHistory = false;
      _activeTurnIds.remove(event.turnId);
      _maybeRunDeferredRelease();
    }
    emit(event);
  }

  static bool _isReplayHistoryEvent(KernelEvent event) => switch (event) {
    ItemUpserted(:final id) ||
    TextDelta(:final id) ||
    ItemCompleted(:final id) ||
    ItemRemoved(:final id) => id.startsWith('replay:'),
    _ => false,
  };

  void _maybeRunDeferredRelease() {
    if (_disposed ||
        !_releaseWanted ||
        _activeTurnIds.isNotEmpty ||
        _creating != null ||
        _releasing != null ||
        _replayingSuppressedHistory) {
      return;
    }
    scheduleMicrotask(() {
      if (!_disposed &&
          _releaseWanted &&
          _activeTurnIds.isEmpty &&
          _creating == null &&
          _releasing == null &&
          !_replayingSuppressedHistory) {
        release();
      }
    });
  }

  void _applyStateRaw(Object? raw) {
    if (_disposed || raw is! Map) return;
    final patch = PluginEventCodec.decodeStatePatch(raw);
    var changed = false;

    if (patch.health case final health?) {
      _health = health;
      changed = true;
    }
    if (patch.hasSessionId && patch.sessionId != _sessionId) {
      _sessionId = patch.sessionId;
      changed = true;
    }
    if (patch.capabilities case final caps?) {
      _capabilities = Set.of(caps);
      changed = true;
    }
    if (_applyChoice(_model, patch.model)) changed = true;
    if (_applyChoice(_mode, patch.mode)) changed = true;
    if (_applyChoice(_permission, patch.permission)) changed = true;
    if (_effort.apply(patch.effort)) changed = true;
    if (_contextSize.apply(patch.contextSize)) changed = true;
    if (_fast.apply(patch.fast)) changed = true;
    if (patch.commands case final commands?) {
      _commands = commands;
      changed = true;
    }
    if (patch.contextWindow case final window? when window != _contextWindow) {
      _contextWindow = window;
      changed = true;
    }
    if (patch.hasMcpServers) {
      _mcpServers = patch.mcpServers;
      changed = true;
    }
    if (patch.accountLimits case final limits?) {
      _accountLimits = limits;
      changed = true;
    }
    if (patch.hasUsageAccount && patch.usageAccount != _usageAccount) {
      _usageAccount = patch.usageAccount;
      changed = true;
    }
    if (patch.hasUsageLimitResetsAt &&
        patch.usageLimitResetsAt != _usageLimitResetsAt) {
      _usageLimitResetsAt = patch.usageLimitResetsAt;
      changed = true;
    }
    if (patch.usageLimitApplies case final applies?
        when applies != _usageLimitApplies) {
      _usageLimitApplies = applies;
      changed = true;
    }
    if (patch.canFork case final canFork? when canFork != _canFork) {
      _canFork = canFork;
      changed = true;
    }
    if (patch.loadingHistory case final loading?) {
      if (_suppressReplayHistory && loading) {
        _replayingSuppressedHistory = true;
      } else if (_replayingSuppressedHistory && !loading) {
        _replayingSuppressedHistory = false;
        _suppressReplayHistory = false;
        _maybeRunDeferredRelease();
      } else if (loading != _loadingHistory) {
        _loadingHistory = loading;
        changed = true;
      }
    }
    if (patch.hasEarlierHistory case final hasEarlier?
        when hasEarlier != _hasEarlierHistory) {
      _hasEarlierHistory = hasEarlier;
      changed = true;
    }
    if (patch.loadingEarlier case final loading?
        when loading != _loadingEarlier) {
      _loadingEarlier = loading;
      changed = true;
    }
    if (patch.hasFallbackModel && patch.fallbackModel != _fallbackModel) {
      _fallbackModel = patch.fallbackModel;
      changed = true;
    }
    if (patch.restartModels case final models?) {
      _restartModels = models;
      changed = true;
    }
    if (patch.switchRestartsAll case final all?
        when all != _switchRestartsAll) {
      _switchRestartsAll = all;
      changed = true;
    }

    if (changed) emitInfoChanged();
  }

  static bool _applyChoice(LocalChoice target, PluginChoicePatch? patch) {
    if (patch == null) return false;
    var changed = false;
    if (patch.options case final options?) {
      target.options = options;
      changed = true;
    }
    if (patch.hasSelected) {
      target.reported = patch.selected;
      changed = true;
    }
    return changed;
  }

  void _handleProcessExit(
    String exitedInstanceId,
    String message,
    String detail,
  ) {
    if (_disposed || exitedInstanceId != instanceId) return;
    _created = false;
    process.detachSession(exitedInstanceId);
    _setFailed(message, detail: detail);
    for (final turnId in List.of(_activeTurnIds)) {
      _activeTurnIds.remove(turnId);
      emit(TurnEnded(nextSeq, turnId, interrupted: true));
    }
  }

  void _setFailed(String message, {String? detail}) {
    if (_disposed) return;
    _health = KernelHealth(
      KernelHealthStatus.failed,
      message: message,
      detail: detail != null && detail.trim().isNotEmpty ? detail : null,
    );
    emitInfoChanged();
  }

  static Future<void> _fireAndIgnore(Future<Object?> future) async {
    try {
      await future;
    } on Object {
      // Errors are surfaced via events/health updates.
    }
  }
}

class _PluginModelSetting implements ModelSetting {
  _PluginModelSetting({
    required this.kind,
    required this._currentModel,
    required this._onSelect,
    String? initialSelected,
    bool initialToggle = false,
  }) : _selected = initialSelected,
       _toggle = initialToggle;

  final String kind;
  final String? Function() _currentModel;
  final void Function(String kind, String model, String id) _onSelect;

  List<KernelOption> _options = const [];
  Map<String, List<KernelOption>> _optionsByModel = const {};
  final Map<String, String> _selectedByModel = {};
  String? _selected;
  bool _toggle;

  bool apply(PluginModelSettingPatch? patch) {
    if (patch == null) return false;
    var changed = false;
    if (patch.options case final options?) {
      _options = options;
      changed = true;
    }
    if (patch.optionsByModel case final byModel?) {
      _optionsByModel = byModel;
      changed = true;
    }
    if (patch.selectedByModel case final selectedByModel?) {
      for (final MapEntry(:key, :value) in selectedByModel.entries) {
        if (value == null) {
          _selectedByModel.remove(key);
        } else {
          _selectedByModel[key] = value;
        }
      }
      changed = true;
    }
    if (patch.hasSelected) {
      _selected = patch.selected;
      if (_currentModel() case final active? when patch.selected != null) {
        _selectedByModel[active] = patch.selected!;
      }
      changed = true;
    }
    if (patch.toggle case final toggle? when toggle != _toggle) {
      _toggle = toggle;
      changed = true;
    }
    return changed;
  }

  @override
  bool get toggle => _toggle;

  Map<String, List<KernelOption>> get allOptionsByModel => {
    if (_options.isNotEmpty) '*': List.unmodifiable(_options),
    for (final MapEntry(:key, :value) in _optionsByModel.entries)
      if (value.isNotEmpty) key: List.unmodifiable(value),
  };

  Map<String, List<KernelOption>> get allOptionsByModelIncludingEmpty => {
    if (_options.isNotEmpty) '*': List.unmodifiable(_options),
    for (final MapEntry(:key, :value) in _optionsByModel.entries)
      key: List.unmodifiable(value),
  };

  @override
  List<KernelOption> optionsFor(String model) =>
      _optionsByModel[model] ?? _options;

  @override
  String? get selected => _selected;

  @override
  String? selectedFor(String model) {
    if (model == _currentModel()) return _selected;
    if (_selectedByModel.containsKey(model)) return _selectedByModel[model];
    if (_toggle) return null;
    return optionsFor(model).firstOrNull?.id;
  }

  @override
  void select(String model, String id) {
    var next = id;
    if (_toggle &&
        optionsFor(model).any((o) => o.id == id) &&
        selectedFor(model) == id) {
      next = 'standard';
    }
    selectValue(model, next);
  }

  void selectValue(String model, String id) {
    _selectedByModel[model] = id;
    if (model == _currentModel() || _currentModel() == null) {
      _selected = id;
    }
    _onSelect(kind, model, id);
  }
}
