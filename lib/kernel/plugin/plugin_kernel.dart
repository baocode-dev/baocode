import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:bao_plugin_host/bao_plugin_host.dart';
import 'package:flutter/material.dart';

import '../../chat/chat_models.dart';
import '../../models/model_provider.dart' show ProviderProtocol, parseModelRef;
import '../../models/model_providers.dart' show ModelProviders;
import '../../models/model_runtime.dart' show ProxyEndpoint, modelProxyEndpoint;
import '../agent_kernel.dart';
import '../kernel_event.dart';
import '../kernel_types.dart';

/// Local loopback `ModelProxy` endpoint credentials injected into plugin kernel
/// sessions so plugins share BaoCode's configured model upstreams without ever
/// seeing raw upstream API keys.
typedef PluginProxyEndpoint = ProxyEndpoint;

/// Resolves a local [PluginProxyEndpoint] for [providerId] (or the default
/// enabled provider when omitted).
typedef PluginProxyEndpointResolver =
    Future<PluginProxyEndpoint?> Function([String? providerId]);

/// Adapts a plugin-contributed agent kernel ([PluginKernelInfo] +
/// [KernelPluginBridge]) to BaoCode's [AgentKernel] contract.
///
/// Optional capability interfaces that `ChatSession` probes via runtime type
/// checks (`AcceptsImages`, `ReportsContext`) are mixed in dynamically via the
/// factory constructor based on [PluginKernelCapabilities]. Selection facets
/// (`SelectsModel`, `SelectsMode`, `SelectsPermission`, `ProvidesCommands`)
/// expose empty option lists when unsupported, which `ChatSession` hides
/// automatically.
class PluginAgentKernel
    with KernelEventSource
    implements
        AgentKernel,
        SelectsModel,
        SelectsMode,
        SelectsPermission,
        ProvidesCommands,
        ConsumesHandoffContext,
        ReportsExternalSessionId {
  factory PluginAgentKernel(
    KernelDescriptor descriptor,
    KernelContext context, {
    required PluginKernelInfo info,
    required KernelPluginBridge bridge,
    PluginProxyEndpointResolver? proxyEndpoint,
    PluginExecutionEnvironment? environment,
  }) {
    final hasImages = info.capabilities.supportsImages;
    final window = info.capabilities.contextWindow;
    final hasContext = window != null && window > 0;
    if (hasImages && hasContext) {
      return _PluginAgentKernelImagesContext._(
        descriptor,
        context,
        info: info,
        bridge: bridge,
        proxyEndpoint: proxyEndpoint,
        environment: environment,
        contextWindow: window,
      );
    }
    if (hasImages) {
      return _PluginAgentKernelImages._(
        descriptor,
        context,
        info: info,
        bridge: bridge,
        proxyEndpoint: proxyEndpoint,
        environment: environment,
      );
    }
    if (hasContext) {
      return _PluginAgentKernelContext._(
        descriptor,
        context,
        info: info,
        bridge: bridge,
        proxyEndpoint: proxyEndpoint,
        environment: environment,
        contextWindow: window,
      );
    }
    return PluginAgentKernel._(
      descriptor,
      context,
      info: info,
      bridge: bridge,
      proxyEndpoint: proxyEndpoint,
      environment: environment,
    );
  }

  PluginAgentKernel._(
    this.descriptor,
    this._context, {
    required this.info,
    required this._bridge,
    this._proxyEndpoint,
    this._environment,
  }) {
    final caps = info.capabilities;
    final modelOptions = caps.supportsModelSelection
        ? [
            for (final opt in caps.models)
              KernelOption(
                opt.id,
                opt.label,
                Icons.auto_awesome_rounded,
                opt.description,
                caution: opt.caution,
              ),
          ]
        : const <KernelOption>[];
    final modeOptions = caps.supportsModeSelection
        ? [
            for (final opt in caps.modes)
              KernelOption(
                opt.id,
                opt.label,
                Icons.tune_rounded,
                opt.description,
                caution: opt.caution,
              ),
          ]
        : const <KernelOption>[];
    final permissionOptions = caps.supportsPermissionSelection
        ? [
            for (final opt in caps.permissions)
              KernelOption(
                opt.id,
                opt.label,
                Icons.verified_user_outlined,
                opt.description,
                caution: opt.caution,
              ),
          ]
        : const <KernelOption>[];

    _model = LocalChoice(
      modelOptions,
      selected: _initialSelection(
        modelOptions,
        _context.settings[KernelChoiceKind.model.name],
      ),
      onChanged: (_) => _onSettingChanged(),
    );
    _mode = LocalChoice(
      modeOptions,
      selected: _initialSelection(
        modeOptions,
        _context.settings[KernelChoiceKind.mode.name],
      ),
      onChanged: (_) => _onSettingChanged(),
    );
    _permission = LocalChoice(
      permissionOptions,
      selected: _initialSelection(
        permissionOptions,
        _context.settings[KernelChoiceKind.permission.name],
      ),
      onChanged: (_) => _onSettingChanged(),
    );
    commands = List.unmodifiable([
      for (final cmd in caps.commands)
        KernelCommand(
          cmd.name,
          cmd.description,
          Icons.terminal_rounded,
          argumentHint: cmd.argumentHint,
        ),
    ]);
  }

  /// Default resolver used when [PluginAgentKernel] is constructed without an
  /// explicit `proxyEndpoint` override. Wired to `lib/models/model_runtime.dart`
  /// by the plugin runtime / app startup.
  static PluginProxyEndpointResolver? defaultProxyEndpoint;

  /// Builds a [KernelDescriptor] wrapping [info] and [bridge] for registration
  /// in `KernelRegistry`.
  static KernelDescriptor descriptorFor(
    PluginKernelInfo info,
    KernelPluginBridge bridge, {
    PluginProxyEndpointResolver? proxyEndpoint,
    PluginExecutionEnvironment? environment,
  }) {
    late final KernelDescriptor desc;
    desc = KernelDescriptor(
      id: info.id,
      label: info.label,
      icon: iconFor(info.icon),
      description: info.description?.trim().isNotEmpty == true
          ? info.description!.trim()
          : 'Plugin agent (${info.pluginId})',
      supportsHandoff: info.capabilities.supportsHandoff,
      create: (context) => PluginAgentKernel(
        desc,
        context,
        info: info,
        bridge: bridge,
        proxyEndpoint: proxyEndpoint,
        environment: environment,
      ),
    );
    return desc;
  }

  /// Maps a plugin-declared icon name (e.g. `'sparkle'`, `'terminal'`) to a
  /// Material [IconData].
  static IconData iconFor(String? name) => switch (name?.trim().toLowerCase()) {
    'sparkle' || 'sparkles' || 'auto_awesome' => Icons.auto_awesome_rounded,
    'terminal' || 'code' || 'cli' => Icons.terminal_rounded,
    'bolt' || 'flash' || 'fast' => Icons.bolt_rounded,
    'bot' || 'robot' || 'smart_toy' => Icons.smart_toy_outlined,
    'brain' || 'psychology' => Icons.psychology_outlined,
    'hub' => Icons.hub_outlined,
    _ => Icons.extension_outlined,
  };

  @override
  final KernelDescriptor descriptor;

  /// Plugin metadata for this kernel.
  final PluginKernelInfo info;

  final KernelContext _context;
  final KernelPluginBridge _bridge;
  final PluginProxyEndpointResolver? _proxyEndpoint;
  final PluginExecutionEnvironment? _environment;

  late final LocalChoice _model;
  late final LocalChoice _mode;
  late final LocalChoice _permission;

  @override
  KernelChoiceSource get model => _model;

  @override
  KernelChoiceSource get mode => _mode;

  @override
  KernelChoiceSource get permission => _permission;

  @override
  late final List<KernelCommand> commands;

  KernelHealth _health = KernelHealth.ready;

  @override
  KernelHealth get health => _health;

  PluginKernelSessionHandle? _session;
  Future<PluginKernelSessionHandle>? _sessionFlight;
  String? _externalSessionId;
  bool _disposed = false;
  final Completer<void> _stoppedCompleter = Completer<void>();

  @override
  String? get sessionId => _session?.sessionId ?? _context.resume?.id;

  @override
  String? get externalSessionId =>
      _externalSessionId ?? _session?.externalSessionId;

  @override
  Future<void> get stopped => _stoppedCompleter.future;

  // --- Turn & streaming state ------------------------------------------------

  final Set<String> _sentTurns = {};
  final Set<String> _previousTurnItemIds = {};
  final Set<String> _currentTurnItemIds = {};

  String? _activeTurnId;
  DateTime? _activeTurnStartedAt;
  PluginCancellationToken? _activeCancelToken;
  StreamSubscription<PluginKernelEvent>? _activeTurnSub;
  Completer<void>? _activeTurnDone;

  int _syntheticCounter = 0;
  int _askCounter = 0;

  String? _openTextId;
  String? _openThinkingId;
  final Map<String, int> _textOffsets = {};
  final Map<String, _StreamingThinking> _thinkingStates = {};
  final Map<String, _PendingToolCall> _tools = {};
  final Map<String, _PendingAsk> _pendingAsks = {};
  PluginUsageEvent? _lastUsage;

  // --- Lifecycle & commands --------------------------------------------------

  @override
  void prepare() {
    // Session creation stays lazy until the first send() so any model/mode
    // selections picked before sending are captured in createSession options.
  }

  @override
  void release() {
    // Keep the live in-memory Bun session intact while switching views.
  }

  @override
  void restart() {
    if (_disposed) return;
    if (_activeTurnId != null) {
      cancel();
    }
    final previous = _session;
    _session = null;
    _sessionFlight = null;
    _externalSessionId = null;
    if (previous != null) {
      unawaited(previous.dispose().catchError((Object _) {}));
    }
    _setHealth(KernelHealth.ready);
  }

  @override
  void send(KernelTurn turn) {
    if (_disposed || !_sentTurns.add(turn.id)) return;
    if (_activeTurnId != null) return;

    final startedAt = DateTime.now();
    _activeTurnId = turn.id;
    _activeTurnStartedAt = startedAt;
    _lastUsage = null;
    _currentTurnItemIds.clear();
    _openTextId = null;
    _openThinkingId = null;

    final cancelToken = PluginCancellationToken();
    _activeCancelToken = cancelToken;

    emit(TurnStarted(nextSeq, turn.id));
    emit(
      ItemUpserted(
        nextSeq,
        turn.id,
        UserMessageItem(
          text: turn.text,
          images: turn.images,
          sentAt: startedAt,
        ),
      ),
    );

    unawaited(_runTurn(turn, cancelToken));
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {
    final pending = _pendingAsks.remove(requestId);
    if (pending == null) return;
    if (!_disposed) {
      emit(InteractionResolved(nextSeq, requestId));
    }
    if (pending.completer.isCompleted) return;
    final response = switch (answer) {
      ApprovalAnswer(:final decision, :final message) =>
        PluginAskResponse.approval(
          decision: switch (decision) {
            ApprovalDecision.allowOnce => 'allow_once',
            ApprovalDecision.allowAlways => 'allow_always',
            ApprovalDecision.deny => 'deny',
          },
          message: message,
        ),
      QuestionAnswer(:final picks, :final skipped) =>
        PluginAskResponse.question(picks: picks, skipped: skipped),
    };
    pending.completer.complete(response);
  }

  @override
  void cancel() {
    final turnId = _activeTurnId;
    if (turnId == null) return;

    final token = _activeCancelToken;
    final session = _session;
    final sub = _activeTurnSub;
    _activeCancelToken = null;
    _activeTurnSub = null;
    if (session == null) {
      _sessionFlight = null;
    }

    token?.cancel('Cancelled by user');
    if (session != null) {
      unawaited(
        session
            .cancelTurn(turnId, reason: 'Cancelled by user')
            .catchError((Object _) {}),
      );
    }
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }
    if (!_disposed && _health.status == KernelHealthStatus.starting) {
      _setHealth(KernelHealth.ready);
    }

    _finishTurn(turnId, interrupted: true);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;

    final turnId = _activeTurnId;
    final token = _activeCancelToken;
    final sub = _activeTurnSub;
    final done = _activeTurnDone;
    final session = _session;
    final flight = _sessionFlight;
    _activeTurnId = null;
    _activeCancelToken = null;
    _activeTurnSub = null;
    _activeTurnDone = null;
    _session = null;
    _sessionFlight = null;

    if (done != null && !done.isCompleted) {
      done.complete();
    }
    _rejectAllPendingAsks(emitResolved: false);
    token?.cancel('Kernel disposed');
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }

    unawaited(_disposeRemoteSession(session, flight, turnId));
    closeEvents();
  }

  Future<void> _disposeRemoteSession(
    PluginKernelSessionHandle? existing,
    Future<PluginKernelSessionHandle>? inFlight,
    String? activeTurnId,
  ) async {
    try {
      var handle = existing;
      if (handle == null && inFlight != null) {
        try {
          handle = await inFlight;
        } on Object {
          handle = null;
        }
      }
      if (handle != null) {
        if (activeTurnId != null) {
          await handle
              .cancelTurn(activeTurnId, reason: 'Kernel disposed')
              .catchError((Object _) {});
        }
        await handle.dispose().catchError((Object _) {});
      }
    } finally {
      if (!_stoppedCompleter.isCompleted) {
        _stoppedCompleter.complete();
      }
    }
  }

  // --- Turn execution --------------------------------------------------------

  Future<void> _runTurn(
    KernelTurn turn,
    PluginCancellationToken cancelToken,
  ) async {
    try {
      final handle = await _ensureSession(cancelToken);
      if (_disposed || _activeTurnId != turn.id || cancelToken.isCancelled) {
        return;
      }

      final pluginTurn = PluginKernelTurn(
        id: turn.id,
        text: turn.text,
        mentions: turn.mentions,
        notes: turn.notes,
        images: info.capabilities.supportsImages
            ? [
                for (final img in turn.images)
                  PluginKernelImage(
                    mediaType: img.mediaType,
                    base64Data: base64Encode(img.bytes),
                    name: img.name,
                  ),
              ]
            : const [],
        settings: _currentSettings(),
      );

      final done = Completer<void>();
      _activeTurnDone = done;
      final stream = handle.sendTurn(pluginTurn, cancelToken: cancelToken);
      _activeTurnSub = stream.listen(
        (event) {
          if (_disposed || _activeTurnId != turn.id) return;
          _handlePluginEvent(turn.id, event);
        },
        onError: (Object error, StackTrace _) {
          if (_disposed || _activeTurnId != turn.id) {
            if (!done.isCompleted) done.complete();
            return;
          }
          if (error is PluginCancelledException || cancelToken.isCancelled) {
            _finishTurn(turn.id, interrupted: true);
          } else {
            _handleTurnFailure(turn.id, error);
          }
          if (!done.isCompleted) done.complete();
        },
        onDone: () {
          if (!_disposed && _activeTurnId == turn.id) {
            _finishTurn(turn.id, interrupted: cancelToken.isCancelled);
          }
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );

      await done.future;
      if (identical(_activeTurnDone, done)) {
        _activeTurnDone = null;
      }
    } on PluginCancelledException {
      if (!_disposed && _health.status == KernelHealthStatus.starting) {
        _setHealth(KernelHealth.ready);
      }
      if (!_disposed && _activeTurnId == turn.id) {
        _finishTurn(turn.id, interrupted: true);
      }
    } on Object catch (error) {
      if (!_disposed && _activeTurnId == turn.id) {
        _handleTurnFailure(turn.id, error);
      }
    }
  }

  Future<PluginKernelSessionHandle> _ensureSession(
    PluginCancellationToken cancelToken,
  ) async {
    final existing = _session;
    if (existing != null) return existing;

    final inFlight = _sessionFlight;
    if (inFlight != null) return inFlight;

    final future = _createSession(cancelToken);
    _sessionFlight = future;
    try {
      final handle = await future;
      if (_disposed || !identical(_sessionFlight, future)) {
        unawaited(handle.dispose().catchError((Object _) {}));
        throw const PluginCancelledException('Kernel session superseded');
      }
      _session = handle;
      if (handle.externalSessionId case final ext? when ext.isNotEmpty) {
        _externalSessionId = ext;
      }
      _setHealth(KernelHealth.ready);
      return handle;
    } finally {
      if (identical(_sessionFlight, future)) {
        _sessionFlight = null;
      }
    }
  }

  Future<PluginKernelSessionHandle> _createSession(
    PluginCancellationToken cancelToken,
  ) async {
    _setHealth(const KernelHealth(KernelHealthStatus.starting));
    try {
      final endpoint = await _resolveProxyEndpoint();
      cancelToken.throwIfCancelled();

      final workspace = _context.workspace?.call();
      final options = PluginKernelSessionOptions(
        kernelId: info.id,
        cwd: _context.cwd,
        handoffMarkdown: _context.handoffMarkdown,
        proxyUrl: endpoint?.baseUrl,
        proxyToken: endpoint?.token,
        settings: _currentSettings(),
        workspaceFolders: workspace?.folders ?? const [],
        resumeSessionId: _context.resume?.id,
        onAsk: _handleAsk,
        environment: _environment,
      );

      return await _bridge.createSession(options, cancelToken: cancelToken);
    } on PluginCancelledException {
      if (!_disposed && _health.status == KernelHealthStatus.starting) {
        _setHealth(KernelHealth.ready);
      }
      rethrow;
    }
  }

  Future<PluginProxyEndpoint?> _resolveProxyEndpoint() async {
    final resolver = _proxyEndpoint ?? defaultProxyEndpoint ?? modelProxyEndpoint;
    try {
      return await resolver(_pickDefaultProxyProviderId());
    } on Object {
      // Proxy resolution failure should not prevent offline/self-contained
      // plugin kernels from starting.
      return null;
    }
  }

  static String? _pickDefaultProxyProviderId() {
    final providers = ModelProviders.current;
    final defaultRef = parseModelRef(providers.defaultModel);
    if (defaultRef != null) {
      final candidate = providers.provider(defaultRef.provider);
      if (candidate != null &&
          candidate.enabled &&
          candidate.connected &&
          candidate.protocol != ProviderProtocol.antigravity &&
          candidate.protocol != ProviderProtocol.agy) {
        return candidate.id;
      }
    }
    for (final provider in providers.enabled) {
      if (provider.connected &&
          provider.protocol != ProviderProtocol.antigravity &&
          provider.protocol != ProviderProtocol.agy) {
        return provider.id;
      }
    }
    return null;
  }

  // --- Plugin event translation ----------------------------------------------

  void _handlePluginEvent(String turnId, PluginKernelEvent event) {
    switch (event) {
      case PluginThinkingEvent(:final text, :final itemId, :final tokens):
        _settleAllText();
        final id = itemId != null && itemId.isNotEmpty
            ? _resolveItemId(turnId, itemId, 'thinking')
            : (_openThinkingId ??= '$turnId:thinking:${++_syntheticCounter}');
        _openThinkingId = id;
        var state = _thinkingStates[id];
        if (state == null) {
          _currentTurnItemIds.add(id);
          final now = DateTime.now();
          state = _StreamingThinking(startedAt: now);
          _thinkingStates[id] = state;
          emit(
            ItemUpserted(
              nextSeq,
              id,
              ThinkingItem(text: '', tokens: 0, startedAt: now),
              streaming: true,
            ),
          );
        }
        if (tokens != null) {
          state.tokens = math.max(state.tokens, tokens);
        }
        if (text.isNotEmpty) {
          final offset = state.buffer.length;
          state.buffer.write(text);
          emit(
            TextDelta(
              nextSeq,
              id,
              offset,
              text,
              tokens: state.tokens > 0 ? state.tokens : null,
            ),
          );
        }

      case PluginTextEvent(:final text, :final itemId):
        _settleAllThinking();
        final id = itemId != null && itemId.isNotEmpty
            ? _resolveItemId(turnId, itemId, 'text')
            : (_openTextId ??= '$turnId:text:${++_syntheticCounter}');
        _openTextId = id;
        if (!_textOffsets.containsKey(id)) {
          _currentTurnItemIds.add(id);
          _textOffsets[id] = 0;
          emit(
            ItemUpserted(
              nextSeq,
              id,
              const AssistantTextItem(''),
              streaming: true,
            ),
          );
        }
        if (text.isNotEmpty) {
          final offset = _textOffsets[id]!;
          _textOffsets[id] = offset + text.length;
          emit(TextDelta(nextSeq, id, offset, text));
        }

      case PluginToolStartEvent(
        :final toolCallId,
        :final name,
        :final input,
        :final title,
      ):
        _settleAllThinking();
        _settleAllText();
        final id = toolCallId.isNotEmpty
            ? _resolveItemId(turnId, toolCallId, 'tool')
            : '$turnId:tool:${++_syntheticCounter}';
        _currentTurnItemIds.add(id);
        final now = DateTime.now();
        final command = _extractCommand(name, input);
        final isTerminal = command != null;
        final pending = _PendingToolCall(
          id: id,
          name: name,
          input: Map<String, Object?>.of(input),
          title: title,
          isTerminal: isTerminal,
          command: command,
          startedAt: now,
        );
        _tools[toolCallId.isNotEmpty ? toolCallId : id] = pending;
        _emitRunningTool(pending);

      case PluginToolInputDeltaEvent(
        :final toolCallId,
        :final partialJson,
        :final input,
        :final title,
        :final outputDelta,
      ):
        final pending = _tools[toolCallId];
        if (pending == null) break;
        if (partialJson != null && partialJson.isNotEmpty) {
          pending.partialJsonBuffer.write(partialJson);
          try {
            final parsed = jsonDecode(pending.partialJsonBuffer.toString());
            if (parsed is Map) {
              for (final entry in parsed.entries) {
                pending.input['${entry.key}'] = entry.value;
              }
            }
          } on FormatException {
            // Partial JSON fragment not complete yet; keep accumulating.
          }
        }
        if (input != null && input.isNotEmpty) {
          pending.input.addAll(input);
        }
        if (title != null && title.isNotEmpty) {
          pending.title = title;
        }
        if (outputDelta != null && outputDelta.isNotEmpty) {
          pending.outputBuffer.write(outputDelta);
        }
        pending.command ??= _extractCommand(pending.name, pending.input);
        pending.isTerminal = pending.command != null;
        _emitRunningTool(pending);

      case PluginToolEndEvent(
        :final toolCallId,
        :final output,
        :final isError,
        :final metadata,
      ):
        final pending = _tools.remove(toolCallId);
        final id = pending?.id ?? _resolveItemId(turnId, toolCallId, 'tool');
        _currentTurnItemIds.add(id);
        final isTerminal = pending?.isTerminal ?? false;
        var formatted = _formatToolOutput(output, isTerminal: isTerminal);
        if (formatted.isEmpty &&
            pending != null &&
            pending.outputBuffer.isNotEmpty) {
          formatted = pending.outputBuffer.toString();
        }
        if (isTerminal && pending != null) {
          emit(
            ItemUpserted(
              nextSeq,
              id,
              TerminalItem(
                command: pending.command!,
                description: pending.title,
                output: formatted,
                status: isError ? CommandStatus.failed : CommandStatus.succeeded,
                startedAt: pending.startedAt,
              ),
            ),
          );
        } else {
          final name = pending?.name ?? 'tool';
          final input = pending != null
              ? Map<String, Object?>.unmodifiable(pending.input)
              : const <String, Object?>{};
          final status = !isError
              ? ToolStatus.succeeded
              : (metadata['denied'] == true
                    ? ToolStatus.denied
                    : ToolStatus.failed);
          emit(
            ItemUpserted(
              nextSeq,
              id,
              ToolCallItem(
                kind: _toolKindFor(name),
                target: _toolTargetFor(name, input, pending?.title),
                detail: pending?.title,
                path: _toolPathFor(input),
                label: name,
                status: status,
                output: formatted.isEmpty ? null : formatted,
                tool: name,
                callId: id,
                input: input,
              ),
            ),
          );
        }

      case PluginPlanWrittenEvent(:final path, :final entries):
        if (path != null && path.isNotEmpty) {
          emit(PlanWritten(nextSeq, path));
        }
        if (entries.isNotEmpty) {
          final now = DateTime.now();
          emit(
            TasksReported(nextSeq, [
              for (var i = 0; i < entries.length; i++)
                KernelTask(
                  id: entries[i].id ?? 'plan-$i',
                  description: entries[i].content,
                  kind: KernelTaskKind.other,
                  status: switch (entries[i].status.trim().toLowerCase()) {
                    'completed' ||
                    'done' ||
                    'succeeded' => CommandStatus.succeeded,
                    'failed' || 'error' || 'cancelled' => CommandStatus.failed,
                    _ => CommandStatus.running,
                  },
                  startedAt: now,
                  background: false,
                  stoppable: false,
                ),
            ]),
          );
        }

      case PluginFileEditEvent(
        :final path,
        :final kind,
        :final diff,
        :final originalContent,
      ):
        _settleAllThinking();
        _settleAllText();
        final id = '$turnId:edit:${++_syntheticCounter}';
        _currentTurnItemIds.add(id);
        final parsed = _parseUnifiedDiff(diff ?? '');
        final slash = path.lastIndexOf(RegExp(r'[/\\]'));
        emit(
          ItemUpserted(
            nextSeq,
            id,
            CodeDiffItem(
              fileName: path.substring(slash + 1),
              directory: slash < 0 ? '' : path.substring(0, slash),
              lines: parsed.lines,
            ),
          ),
        );
        emit(
          FileEdited(
            nextSeq,
            FileChange(
              path: path,
              added: parsed.added,
              removed: parsed.removed,
              kind: _fileChangeKind(kind),
            ),
            turnId: turnId,
            original: originalContent != null
                ? OriginalText(originalContent)
                : switch (kind.toLowerCase()) {
                    'add' || 'added' || 'create' || 'created' =>
                      const OriginalText(null),
                    _ when diff != null && diff.isNotEmpty =>
                      OriginalByPatch(diff),
                    _ => null,
                  },
          ),
        );

      case PluginUsageEvent():
        _lastUsage = event;
        _emitContextUsage(event);

      case PluginActivityEvent(:final activity):
        final mapped = switch (activity?.trim().toLowerCase()) {
          null || '' => null,
          'compacting' => KernelActivity(
            KernelActivityKind.compacting,
            DateTime.now(),
          ),
          _ => KernelActivity(KernelActivityKind.waiting, DateTime.now()),
        };
        emit(ActivityReported(nextSeq, mapped));

      case PluginSessionIdEvent(:final sessionId):
        if (sessionId.isNotEmpty && _externalSessionId != sessionId) {
          _externalSessionId = sessionId;
          emitInfoChanged();
        }

      case PluginSessionRenamedEvent(:final title, :final automatic):
        final trimmed = title.trim();
        if (trimmed.isNotEmpty) {
          emit(SessionRenamed(nextSeq, trimmed, automatic: automatic));
        }

      case PluginErrorEvent(:final message, :final code, :final recoverable):
        _settleAllThinking();
        _settleAllText();
        final text = code != null && code.isNotEmpty
            ? '[$code] $message'
            : message;
        final id = '$turnId:error:${++_syntheticCounter}';
        _currentTurnItemIds.add(id);
        emit(ItemUpserted(nextSeq, id, NoticeItem(NoticeKind.error, text)));
        if (!recoverable) {
          _setHealth(
            KernelHealth(
              KernelHealthStatus.failed,
              message: message,
              detail: code,
            ),
          );
        }

      case PluginDoneEvent(:final interrupted, :final durationMs, :final usage):
        final effectiveUsage = usage ?? _lastUsage;
        if (usage != null && _lastUsage == null) {
          _emitContextUsage(usage);
        }
        final worked = durationMs != null
            ? Duration(milliseconds: durationMs)
            : switch (_activeTurnStartedAt) {
                final started? => DateTime.now().difference(started),
                null => null,
              };
        _finishTurn(
          turnId,
          interrupted: interrupted,
          worked: worked,
          usage: effectiveUsage == null
              ? null
              : TurnUsage(
                  inputTokens:
                      effectiveUsage.inputTokens +
                      effectiveUsage.cacheReadTokens +
                      effectiveUsage.cacheWriteTokens,
                  outputTokens: effectiveUsage.outputTokens,
                  costUsd: effectiveUsage.costUsd,
                ),
        );
    }
  }

  void _emitContextUsage(PluginUsageEvent usage) {
    final window = usage.contextWindow ?? info.capabilities.contextWindow ?? 0;
    if (window <= 0) return;
    final used =
        usage.inputTokens +
        usage.outputTokens +
        usage.cacheReadTokens +
        usage.cacheWriteTokens;
    emit(UsageReported(nextSeq, ContextUsage(window: window, used: used)));
  }

  // --- Interactive approval / question suspension ----------------------------

  Future<PluginAskResponse> _handleAsk(PluginAskRequest request) {
    if (_disposed) {
      return Future.value(
        const PluginAskResponse.approval(
          decision: 'deny',
          message: 'Kernel disposed.',
        ),
      );
    }
    final requestId = request.requestId.isNotEmpty
        ? request.requestId
        : 'ask:${++_askCounter}';
    final completer = Completer<PluginAskResponse>();
    _pendingAsks[requestId] = _PendingAsk(
      kind: request.kind,
      completer: completer,
    );

    final InteractionRequest interaction;
    if (request.kind == 'question') {
      interaction = QuestionRequest(
        id: requestId,
        title: request.title.isNotEmpty ? request.title : 'Question',
        questions: [
          for (final q in request.questions)
            Question(
              prompt: q.prompt,
              header: q.header,
              allowMultiple: q.allowMultiple,
              allowOther: q.allowOther,
              options: [
                for (final opt in q.options)
                  QuestionOption(opt.label, description: opt.description),
              ],
            ),
        ],
      );
    } else {
      final ApprovalPreview? preview;
      if (request.command != null && request.command!.isNotEmpty) {
        preview = CommandPreview(request.command!, description: request.reason);
      } else if (request.diffPath != null &&
          request.diffPath!.isNotEmpty &&
          request.previewText != null) {
        preview = DiffPreview(
          request.diffPath!,
          _parseUnifiedDiff(request.previewText!).lines,
        );
      } else if (request.previewText != null &&
          request.previewText!.isNotEmpty) {
        preview = TextPreview(request.previewText!);
      } else {
        preview = null;
      }
      interaction = ApprovalRequest(
        id: requestId,
        title: request.title.isNotEmpty ? request.title : 'Approval required',
        toolName: request.toolName ?? 'tool',
        reason: request.reason,
        preview: preview,
        alwaysAllowLabel: request.alwaysAllowLabel,
      );
    }

    emit(InteractionRequested(nextSeq, interaction));
    return completer.future;
  }

  void _rejectAllPendingAsks({required bool emitResolved}) {
    if (_pendingAsks.isEmpty) return;
    final entries = Map<String, _PendingAsk>.of(_pendingAsks);
    _pendingAsks.clear();
    for (final MapEntry(:key, :value) in entries.entries) {
      if (emitResolved && !_disposed) {
        emit(InteractionResolved(nextSeq, key));
      }
      if (!value.completer.isCompleted) {
        value.completer.complete(
          value.kind == 'question'
              ? const PluginAskResponse.question(picks: [], skipped: true)
              : const PluginAskResponse.approval(
                  decision: 'deny',
                  message: 'Turn cancelled.',
                ),
        );
      }
    }
  }

  // --- Turn settlement -------------------------------------------------------

  void _handleTurnFailure(String turnId, Object error) {
    _settleAllThinking();
    _settleAllText();
    final message = switch (error) {
      PluginHostException(:final message) => message,
      _ => '$error',
    };
    final id = '$turnId:error:${++_syntheticCounter}';
    _currentTurnItemIds.add(id);
    emit(ItemUpserted(nextSeq, id, NoticeItem(NoticeKind.error, message)));
    if (error is PluginHostCrashedException ||
        (error is PluginHostException && error.code == 'SESSION_NOT_FOUND')) {
      _session = null;
      _setHealth(KernelHealth(KernelHealthStatus.failed, message: message));
    } else if (_session == null) {
      _setHealth(KernelHealth(KernelHealthStatus.failed, message: message));
    }
    _finishTurn(turnId, interrupted: true);
  }

  void _finishTurn(
    String turnId, {
    required bool interrupted,
    Duration? worked,
    TurnUsage? usage,
  }) {
    if (_activeTurnId != turnId) return;
    _activeTurnId = null;
    final startedAt = _activeTurnStartedAt;
    final done = _activeTurnDone;
    _activeTurnStartedAt = null;
    _activeCancelToken = null;
    _activeTurnSub = null;
    _activeTurnDone = null;
    _lastUsage = null;
    if (done != null && !done.isCompleted) {
      done.complete();
    }

    _settleAllThinking();
    _settleAllText();
    _settleRunningTools(interrupted: interrupted);
    _rejectAllPendingAsks(emitResolved: true);

    _previousTurnItemIds.addAll(_currentTurnItemIds);
    _currentTurnItemIds.clear();

    if (_disposed) return;
    emit(
      TurnEnded(
        nextSeq,
        turnId,
        interrupted: interrupted,
        worked:
            worked ??
            (startedAt == null ? null : DateTime.now().difference(startedAt)),
        usage: usage,
        finishedAt: DateTime.now(),
      ),
    );
  }

  void _settleAllThinking() {
    if (_thinkingStates.isEmpty) {
      _openThinkingId = null;
      return;
    }
    final entries = Map<String, _StreamingThinking>.of(_thinkingStates);
    _thinkingStates.clear();
    _openThinkingId = null;
    for (final MapEntry(:key, :value) in entries.entries) {
      final seconds = math.max(
        1,
        DateTime.now().difference(value.startedAt).inSeconds,
      );
      final text = value.buffer.toString();
      emit(
        ItemCompleted(
          nextSeq,
          key,
          item: ThinkingItem(
            text: text,
            tokens: value.tokens > 0 ? value.tokens : text.length,
            seconds: seconds,
          ),
        ),
      );
    }
  }

  void _settleAllText() {
    if (_textOffsets.isEmpty) {
      _openTextId = null;
      return;
    }
    final ids = List<String>.of(_textOffsets.keys);
    _textOffsets.clear();
    _openTextId = null;
    for (final id in ids) {
      emit(ItemCompleted(nextSeq, id));
    }
  }

  void _emitRunningTool(_PendingToolCall pending) {
    final snapshotInput = Map<String, Object?>.unmodifiable(pending.input);
    final streamedOutput = pending.outputBuffer.toString();
    if (pending.isTerminal) {
      emit(
        ItemUpserted(
          nextSeq,
          pending.id,
          TerminalItem(
            command: pending.command!,
            description: pending.title,
            output: streamedOutput,
            status: CommandStatus.running,
            startedAt: pending.startedAt,
          ),
        ),
      );
    } else {
      emit(
        ItemUpserted(
          nextSeq,
          pending.id,
          ToolCallItem(
            kind: _toolKindFor(pending.name),
            target: _toolTargetFor(pending.name, snapshotInput, pending.title),
            detail: pending.title,
            path: _toolPathFor(snapshotInput),
            label: pending.name,
            status: ToolStatus.running,
            output: streamedOutput.isEmpty ? null : streamedOutput,
            tool: pending.name,
            callId: pending.id,
            input: snapshotInput,
          ),
        ),
      );
    }
  }

  void _settleRunningTools({required bool interrupted}) {
    if (_tools.isEmpty) return;
    final pending = List<_PendingToolCall>.of(_tools.values);
    _tools.clear();
    if (!interrupted || _disposed) return;
    for (final tool in pending) {
      final streamedOutput = tool.outputBuffer.toString();
      if (tool.isTerminal) {
        emit(
          ItemUpserted(
            nextSeq,
            tool.id,
            TerminalItem(
              command: tool.command!,
              description: tool.title,
              output: streamedOutput,
              status: CommandStatus.failed,
              startedAt: tool.startedAt,
            ),
          ),
        );
      } else {
        final snapshotInput = Map<String, Object?>.unmodifiable(tool.input);
        emit(
          ItemUpserted(
            nextSeq,
            tool.id,
            ToolCallItem(
              kind: _toolKindFor(tool.name),
              target: _toolTargetFor(tool.name, snapshotInput, tool.title),
              detail: tool.title,
              path: _toolPathFor(snapshotInput),
              label: tool.name,
              status: ToolStatus.failed,
              output: streamedOutput.isEmpty ? null : streamedOutput,
              tool: tool.name,
              callId: tool.id,
              input: snapshotInput,
            ),
          ),
        );
      }
    }
  }

  // --- Helpers ---------------------------------------------------------------

  String _resolveItemId(String turnId, String rawId, String kind) {
    if (rawId.isEmpty) return '$turnId:$kind:${++_syntheticCounter}';
    if (_previousTurnItemIds.contains(rawId)) return '$turnId:$rawId';
    return rawId;
  }

  void _setHealth(KernelHealth next) {
    if (_health.status == next.status &&
        _health.message == next.message &&
        _health.detail == next.detail) {
      return;
    }
    _health = next;
    if (!_disposed) emitInfoChanged();
  }

  void _onSettingChanged() {
    if (_disposed) return;
    emitInfoChanged();
    final handle = _session;
    if (handle != null) {
      unawaited(
        handle.updateSettings(_currentSettings()).catchError((Object _) {}),
      );
    }
  }

  Map<String, Object?> _currentSettings() => {
    if (_model.options.isNotEmpty && _model.selected != null)
      'model': _model.selected,
    if (_mode.options.isNotEmpty && _mode.selected != null)
      'mode': _mode.selected,
    if (_permission.options.isNotEmpty && _permission.selected != null)
      'permission': _permission.selected,
  };

  static String? _initialSelection(
    List<KernelOption> options,
    String? requested,
  ) {
    if (options.isEmpty) return null;
    if (requested != null && options.any((o) => o.id == requested)) {
      return requested;
    }
    return options.first.id;
  }

  static String? _extractCommand(String name, Map<String, Object?> input) {
    final lower = name.toLowerCase();
    const terminalNames = {
      'bash',
      'shell',
      'shell_exec',
      'terminal',
      'exec',
      'run_command',
    };
    if (!terminalNames.contains(lower)) return null;
    final command = input['command'];
    return command is String && command.isNotEmpty ? command : null;
  }

  static ToolKind _toolKindFor(String name) {
    final lower = name.toLowerCase();
    if (lower.contains('read') || lower.contains('view')) return ToolKind.read;
    if (lower.contains('grep')) return ToolKind.grep;
    if (lower.contains('search') ||
        lower.contains('find') ||
        lower.contains('glob')) {
      return ToolKind.search;
    }
    if (lower.contains('list') || lower.contains('dir')) {
      return ToolKind.listDir;
    }
    if (lower.contains('edit') ||
        lower.contains('write') ||
        lower.contains('patch')) {
      return ToolKind.edit;
    }
    if (lower.contains('bash') ||
        lower.contains('shell') ||
        lower.contains('exec') ||
        lower.contains('command')) {
      return ToolKind.command;
    }
    if (lower.contains('web') ||
        lower.contains('fetch') ||
        lower.contains('http')) {
      return ToolKind.web;
    }
    if (lower.contains('mcp')) return ToolKind.mcp;
    if (lower.contains('todo')) return ToolKind.todo;
    return ToolKind.other;
  }

  static String? _toolPathFor(Map<String, Object?> input) {
    for (final key in const ['path', 'file_path', 'filePath']) {
      final value = input[key];
      if (value is String && value.isNotEmpty) return value;
    }
    return null;
  }

  static String _toolTargetFor(
    String name,
    Map<String, Object?> input,
    String? title,
  ) {
    for (final key in const [
      'path',
      'file_path',
      'filePath',
      'command',
      'query',
      'url',
      'cwd',
    ]) {
      final value = input[key];
      if (value is String && value.isNotEmpty) return value;
    }
    if (title != null && title.isNotEmpty) return title;
    return name;
  }

  static String _formatToolOutput(Object? output, {required bool isTerminal}) {
    if (output == null) return '';
    if (output is String) return output;
    if (isTerminal && output is Map) {
      final stdout = output['stdout'];
      final stderr = output['stderr'];
      if (stdout is String || stderr is String) {
        return [
          if (stdout is String && stdout.isNotEmpty) stdout,
          if (stderr is String && stderr.isNotEmpty) stderr,
        ].join('\n');
      }
    }
    try {
      return jsonEncode(output);
    } on Object {
      return '$output';
    }
  }

  static FileChangeKind _fileChangeKind(String raw) =>
      switch (raw.trim().toLowerCase()) {
        'add' || 'added' || 'create' || 'created' => FileChangeKind.added,
        'delete' || 'deleted' || 'remove' || 'removed' =>
          FileChangeKind.deleted,
        _ => FileChangeKind.modified,
      };

  static ({List<DiffLine> lines, int added, int removed}) _parseUnifiedDiff(
    String diff,
  ) {
    if (diff.isEmpty) return (lines: const [], added: 0, removed: 0);
    final lines = <DiffLine>[];
    var added = 0;
    var removed = 0;
    var oldLine = 1;
    var newLine = 1;
    final hunk = RegExp(r'^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@');
    for (final line in diff.split('\n')) {
      if (line.startsWith('--- ') || line.startsWith('+++ ')) continue;
      if (hunk.firstMatch(line) case final match?) {
        oldLine = int.parse(match.group(1)!);
        newLine = int.parse(match.group(2)!);
        continue;
      }
      if (line.isEmpty) continue;
      final prefix = line[0];
      if (prefix == '+') {
        lines.add(DiffLine(DiffLineType.added, newLine++, line.substring(1)));
        added++;
      } else if (prefix == '-') {
        lines.add(DiffLine(DiffLineType.removed, oldLine++, line.substring(1)));
        removed++;
      } else if (prefix == ' ') {
        lines.add(DiffLine(DiffLineType.context, newLine++, line.substring(1)));
        oldLine++;
      } else {
        lines.add(DiffLine(DiffLineType.context, newLine++, line));
        oldLine++;
      }
    }
    return (lines: lines, added: added, removed: removed);
  }
}

final class _PluginAgentKernelImages extends PluginAgentKernel
    implements AcceptsImages {
  _PluginAgentKernelImages._(
    super.descriptor,
    super.context, {
    required super.info,
    required super.bridge,
    super.proxyEndpoint,
    super.environment,
  }) : super._();
}

final class _PluginAgentKernelContext extends PluginAgentKernel
    implements ReportsContext {
  _PluginAgentKernelContext._(
    super.descriptor,
    super.context, {
    required super.info,
    required super.bridge,
    super.proxyEndpoint,
    super.environment,
    required this.contextWindow,
  }) : super._();

  @override
  final int contextWindow;
}

final class _PluginAgentKernelImagesContext extends PluginAgentKernel
    implements AcceptsImages, ReportsContext {
  _PluginAgentKernelImagesContext._(
    super.descriptor,
    super.context, {
    required super.info,
    required super.bridge,
    super.proxyEndpoint,
    super.environment,
    required this.contextWindow,
  }) : super._();

  @override
  final int contextWindow;
}

class _StreamingThinking {
  _StreamingThinking({required this.startedAt});

  final DateTime startedAt;
  final StringBuffer buffer = StringBuffer();
  int tokens = 0;
}

class _PendingToolCall {
  _PendingToolCall({
    required this.id,
    required this.name,
    required this.input,
    required this.title,
    required this.isTerminal,
    required this.command,
    required this.startedAt,
  });

  final String id;
  final String name;
  final Map<String, Object?> input;
  String? title;
  bool isTerminal;
  String? command;
  final DateTime startedAt;
  final StringBuffer partialJsonBuffer = StringBuffer();
  final StringBuffer outputBuffer = StringBuffer();
}

class _PendingAsk {
  const _PendingAsk({required this.kind, required this.completer});

  final String kind;
  final Completer<PluginAskResponse> completer;
}
