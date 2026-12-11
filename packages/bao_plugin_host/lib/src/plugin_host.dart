import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import 'bun_runtime.dart';
import 'kernel_plugin_bridge.dart';
import 'model_plugin_bridge.dart';
import 'plugin_execution_env.dart';
import 'plugin_manifest.dart';
import 'protocol.dart';

/// Lifecycle state of [PluginHost].
enum PluginHostState {
  stopped,
  starting,
  running,
  restarting,
  failed,
  disposed,
}

/// Classification of an algebraic-effect / protocol span recorded in [EffectTrace].
enum EffectKind {
  lifecycle,
  rpc,
  stream,
  intercept,
  forward,
  hostCall,
  cancel,
}

/// Terminal or in-flight status of an [EffectTraceEntry].
enum EffectStatus { running, ok, error, cancelled }

/// Lightweight trace record for recent host/plugin control-flow invocations.
class EffectTraceEntry {
  const EffectTraceEntry({
    required this.id,
    required this.kind,
    required this.target,
    required this.startedAt,
    required this.status,
    this.callId,
    this.parentId,
    this.pluginId,
    this.endedAt,
    this.summary,
    this.error,
  });

  final String id;
  final String? callId;
  final String? parentId;
  final String? pluginId;
  final EffectKind kind;
  final String target;
  final DateTime startedAt;
  final DateTime? endedAt;
  final EffectStatus status;
  final String? summary;
  final String? error;

  Duration? get duration => endedAt?.difference(startedAt);

  EffectTraceEntry copyWith({
    DateTime? endedAt,
    EffectStatus? status,
    String? summary,
    String? error,
  }) => EffectTraceEntry(
    id: id,
    callId: callId,
    parentId: parentId,
    pluginId: pluginId,
    kind: kind,
    target: target,
    startedAt: startedAt,
    endedAt: endedAt ?? this.endedAt,
    status: status ?? this.status,
    summary: summary ?? this.summary,
    error: error ?? this.error,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    if (callId != null) 'callId': callId,
    if (parentId != null) 'parentId': parentId,
    if (pluginId != null) 'pluginId': pluginId,
    'kind': kind.name,
    'target': target,
    'startedAt': startedAt.toIso8601String(),
    if (endedAt != null) 'endedAt': endedAt!.toIso8601String(),
    if (duration != null) 'durationMs': duration!.inMilliseconds,
    'status': status.name,
    if (summary != null) 'summary': summary,
    if (error != null) 'error': error,
  };
}

/// Bounded ring-buffer recording recent plugin host effects for diagnostics.
class EffectTrace {
  EffectTrace({this.capacity = 200}) : assert(capacity > 0);

  final int capacity;
  final ListQueue<EffectTraceEntry> _entries = ListQueue<EffectTraceEntry>();
  final StreamController<EffectTraceEntry> _updates =
      StreamController<EffectTraceEntry>.broadcast();

  Stream<EffectTraceEntry> get updates => _updates.stream;

  List<EffectTraceEntry> recent([int? limit]) {
    final all = _entries.toList(growable: false);
    if (limit == null || limit >= all.length) return all;
    if (limit <= 0) return const [];
    return all.sublist(all.length - limit);
  }

  EffectTraceEntry begin({
    required String id,
    required EffectKind kind,
    required String target,
    String? callId,
    String? parentId,
    String? pluginId,
    String? summary,
  }) {
    final entry = EffectTraceEntry(
      id: id,
      callId: callId,
      parentId: parentId,
      pluginId: pluginId,
      kind: kind,
      target: target,
      startedAt: DateTime.now(),
      status: EffectStatus.running,
      summary: summary,
    );
    _append(entry);
    return entry;
  }

  EffectTraceEntry recordInstant({
    required String id,
    required EffectKind kind,
    required String target,
    required EffectStatus status,
    String? callId,
    String? parentId,
    String? pluginId,
    String? summary,
    String? error,
  }) {
    final now = DateTime.now();
    final entry = EffectTraceEntry(
      id: id,
      callId: callId,
      parentId: parentId,
      pluginId: pluginId,
      kind: kind,
      target: target,
      startedAt: now,
      endedAt: now,
      status: status,
      summary: summary,
      error: error,
    );
    _append(entry);
    return entry;
  }

  void complete(
    String id, {
    EffectStatus status = EffectStatus.ok,
    String? summary,
    String? error,
  }) {
    final items = _entries.toList();
    for (var i = items.length - 1; i >= 0; i--) {
      if (items[i].id == id) {
        final updated = items[i].copyWith(
          endedAt: DateTime.now(),
          status: status,
          summary: summary,
          error: error,
        );
        items[i] = updated;
        _entries
          ..clear()
          ..addAll(items);
        if (!_updates.isClosed) _updates.add(updated);
        return;
      }
    }
  }

  void clear() => _entries.clear();

  void _append(EffectTraceEntry entry) {
    while (_entries.length >= capacity) {
      _entries.removeFirst();
    }
    _entries.addLast(entry);
    if (!_updates.isClosed) _updates.add(entry);
  }

  Future<void> close() => _updates.close();
}

/// Structured log emitted by the Bun host or a plugin.
class PluginLogEntry {
  const PluginLogEntry({
    required this.level,
    required this.message,
    required this.timestamp,
    this.pluginId,
    this.details,
  });

  final String level;
  final String message;
  final DateTime timestamp;
  final String? pluginId;
  final Map<String, Object?>? details;
}

/// Result returned to a plugin from `ctx.auth.openLoopback(url)`.
class LoopbackAuthResult {
  const LoopbackAuthResult({
    required this.callbackUrl,
    this.queryParameters = const {},
  });

  final Uri callbackUrl;
  final Map<String, String> queryParameters;

  Map<String, Object?> toJson() => {
    'callbackUrl': callbackUrl.toString(),
    'query': queryParameters.isNotEmpty
        ? queryParameters
        : callbackUrl.queryParameters,
  };
}

/// Host secret storage scoped per [pluginId] (never shared across plugins).
abstract interface class PluginSecretStore {
  Future<String?> get(String pluginId, String key);
  Future<void> set(String pluginId, String key, String value);
  Future<void> delete(String pluginId, String key);
}

/// Host persistent state storage scoped per [pluginId].
abstract interface class PluginStateStore {
  Future<Object?> get(String pluginId, String key);
  Future<void> set(String pluginId, String key, Object? value);
}

/// Callback invoked when a plugin calls `ctx.auth.openLoopback(url)`.
typedef LoopbackAuthHandler =
    Future<LoopbackAuthResult> Function({
      required String pluginId,
      required Uri authorizeUrl,
      String? callbackPath,
      int? port,
      Duration? timeout,
    });

/// Host-side services injected into [PluginHost] by the embedding app.
class PluginHostServices {
  const PluginHostServices({
    this.secrets,
    this.state,
    this.openLoopback,
    this.onLog,
    this.executionEnvironmentResolver,
  });

  final PluginSecretStore? secrets;
  final PluginStateStore? state;
  final LoopbackAuthHandler? openLoopback;
  final void Function(PluginLogEntry entry)? onLog;

  /// Resolves the [PluginExecutionEnvironment] (local vs SSH remote) for a
  /// kernel session based on its `cwd`. Defaults to [LocalExecutionEnvironment].
  final PluginExecutionEnvironmentResolver? executionEnvironmentResolver;
}

/// In-memory [PluginSecretStore] isolated by `pluginId`, suitable for tests
/// and standalone host usage.
class MemoryPluginSecretStore implements PluginSecretStore {
  final Map<String, Map<String, String>> _store = {};

  @override
  Future<String?> get(String pluginId, String key) async =>
      _store[pluginId]?[key];

  @override
  Future<void> set(String pluginId, String key, String value) async {
    (_store[pluginId] ??= {})[key] = value;
  }

  @override
  Future<void> delete(String pluginId, String key) async {
    _store[pluginId]?.remove(key);
  }
}

/// In-memory [PluginStateStore] isolated by `pluginId`, suitable for tests
/// and standalone host usage.
class MemoryPluginStateStore implements PluginStateStore {
  final Map<String, Map<String, Object?>> _store = {};

  @override
  Future<Object?> get(String pluginId, String key) async =>
      _store[pluginId]?[key];

  @override
  Future<void> set(String pluginId, String key, Object? value) async {
    final bucket = _store[pluginId] ??= {};
    if (value == null) {
      bucket.remove(key);
    } else {
      bucket[key] = value;
    }
  }
}

/// Snapshot of every capability currently registered by loaded plugins.
class PluginRegistrySnapshot {
  const PluginRegistrySnapshot({
    required this.modelProviders,
    required this.modelInterceptors,
    required this.kernels,
  });

  final List<PluginModelProviderInfo> modelProviders;
  final List<PluginModelInterceptorInfo> modelInterceptors;
  final List<PluginKernelInfo> kernels;
}

typedef ForwardStreamBuilder =
    Future<Stream<Map<String, Object?>>> Function(
      Map<String, Object?> request,
      PluginCancellationToken cancelToken,
    );

typedef InternalHostCallHandler =
    Future<Object?> Function(HostCallMessage message);

/// Single-process resident Bun plugin host managed over NDJSON stdio.
///
/// Key guarantees:
/// - **Zero-plugin zero-overhead**: if [discover] finds zero enabled plugins,
///   [ensureStarted] never resolves Bun and never spawns a child process.
/// - **Crash resilience**: detects unexpected Bun exit, fails active calls
///   cleanly with [PluginHostCrashedException], and automatically restarts
///   up to [maxAutoRestarts] consecutive times.
/// - **Backpressure & cancellation**: every inbound/outbound stream uses
///   explicit credit windows (`stream_credit`) and propagates `cancel` frames
///   to Bun `AbortSignal`s.
class PluginHost {
  PluginHost({
    required PluginDiscoveryConfig discovery,
    BunRuntime? runtime,
    PluginHostServices services = const PluginHostServices(),
    this.hostScriptPath,
    this.rpcTimeout = const Duration(seconds: 30),
    this.startupTimeout = const Duration(seconds: 15),
    this.maxAutoRestarts = 3,
    this.restartBackoff = const Duration(milliseconds: 300),
    this.defaultStreamCredit = 32,
    this.traceCapacity = 200,
    this.onManifestError,
  }) : assert(defaultStreamCredit > 0),
       // ignore: prefer_initializing_formals
       _discovery = discovery,
       runtime = runtime ?? BunRuntime(),
       _secrets = services.secrets ?? MemoryPluginSecretStore(),
       _stateStore = services.state ?? MemoryPluginStateStore(),
       _openLoopback = services.openLoopback,
       _onLog = services.onLog,
       effectTrace = EffectTrace(capacity: traceCapacity) {
    models = ModelPluginBridge(this);
    kernels = KernelPluginBridge(
      this,
      environmentResolver: services.executionEnvironmentResolver,
    );
  }

  /// Optional environment variable overriding the bundled `host.ts` entrypoint.
  static const hostScriptEnvVar = 'BAOCODE_PLUGIN_HOST_SCRIPT';

  PluginDiscoveryConfig _discovery;

  /// Current plugin discovery configuration (search dirs, disabled ids, configs).
  PluginDiscoveryConfig get discovery => _discovery;

  /// Replaces [discovery] for subsequent [discover] / [reload] runs without
  /// tearing down bridges or stream subscriptions.
  void updateDiscovery(PluginDiscoveryConfig next) {
    _checkNotDisposed();
    _discovery = next;
  }
  final BunRuntime runtime;
  final String? hostScriptPath;
  final Duration rpcTimeout;
  final Duration startupTimeout;
  final int maxAutoRestarts;
  final Duration restartBackoff;
  final int defaultStreamCredit;
  final int traceCapacity;
  final void Function(String path, Object error)? onManifestError;

  final PluginSecretStore _secrets;
  final PluginStateStore _stateStore;
  final LoopbackAuthHandler? _openLoopback;
  final void Function(PluginLogEntry entry)? _onLog;

  /// Strongly typed bridge for `lib/models/`.
  late final ModelPluginBridge models;

  /// Strongly typed bridge for `lib/kernel/`.
  late final KernelPluginBridge kernels;

  /// Ring-buffer trace of recent RPC, stream, intercept, and host-call effects.
  final EffectTrace effectTrace;

  final StreamController<PluginHostState> _stateController =
      StreamController<PluginHostState>.broadcast();
  final StreamController<PluginRegistrySnapshot> _registryController =
      StreamController<PluginRegistrySnapshot>.broadcast();

  PluginHostState _state = PluginHostState.stopped;
  List<DiscoveredPlugin>? _discovered;
  final Map<String, DiscoveredPlugin> _enabledById = {};

  Process? _process;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  final List<String> _recentStderr = [];
  bool _intentionalStop = false;
  bool _disposed = false;
  Future<void>? _startFlight;
  Timer? _restartTimer;
  Timer? _healthyResetTimer;
  int _restartCount = 0;
  int _consecutiveCrashes = 0;
  int _idCounter = 0;

  Completer<HelloMessage>? _helloCompleter;
  final Map<String, _PendingRpc> _pendingRpcs = {};
  final Map<String, _InboundStream> _inboundStreams = {};
  final Map<String, _OutboundForward> _outboundForwards = {};
  final Map<String, ForwardStreamBuilder> _forwardHandlers = {};
  final Map<String, InternalHostCallHandler> _customHostCallHandlers = {};

  final LinkedHashMap<String, PluginModelProviderInfo> _modelProviders =
      LinkedHashMap<String, PluginModelProviderInfo>();
  final LinkedHashMap<String, PluginModelInterceptorInfo> _modelInterceptors =
      LinkedHashMap<String, PluginModelInterceptorInfo>();
  final LinkedHashMap<String, PluginKernelInfo> _kernels =
      LinkedHashMap<String, PluginKernelInfo>();

  PluginHostState get state => _state;
  Stream<PluginHostState> get stateChanges => _stateController.stream;
  Stream<PluginRegistrySnapshot> get registryChanges =>
      _registryController.stream;

  bool get isRunning => _state == PluginHostState.running && _process != null;
  bool get isDisposed => _disposed;
  int get restartCount => _restartCount;

  /// True if [discover] found at least one enabled plugin.
  bool get hasEnabledPlugins => _enabledById.isNotEmpty;

  /// Last discovered plugins (empty before [discover] is called).
  List<DiscoveredPlugin> get discoveredPlugins =>
      List.unmodifiable(_discovered ?? const []);

  List<PluginModelProviderInfo> get registeredModelProviders =>
      List.unmodifiable(_modelProviders.values);

  List<PluginModelInterceptorInfo> get registeredModelInterceptors =>
      List.unmodifiable(_modelInterceptors.values);

  List<PluginKernelInfo> get registeredKernels =>
      List.unmodifiable(_kernels.values);

  /// Scans configured plugin directories without starting Bun.
  Future<List<DiscoveredPlugin>> discover() async {
    _checkNotDisposed();
    final found = await PluginScanner.scan(
      discovery,
      onError: onManifestError,
    );
    _discovered = found;
    _enabledById
      ..clear()
      ..addEntries(
        found.where((p) => p.enabled).map((p) => MapEntry(p.id, p)),
      );
    return found;
  }

  /// Ensures the resident Bun host process is running if and only if there is
  /// at least one enabled plugin. When zero plugins are enabled, returns
  /// immediately without touching [runtime] or spawning any process.
  Future<void> ensureStarted() async {
    _checkNotDisposed();
    if (_discovered == null) {
      await discover();
    }
    if (_enabledById.isEmpty) {
      return;
    }
    if (isRunning) return;
    _restartTimer?.cancel();
    _restartTimer = null;
    await (_startFlight ??= _startInternal().whenComplete(
      () => _startFlight = null,
    ));
  }

  /// Stops any running Bun process, rescans plugins, and restarts if any
  /// enabled plugins exist.
  Future<void> reload() async {
    _checkNotDisposed();
    await _stopProcess(reason: 'Reloading plugin host');
    await discover();
    if (_enabledById.isNotEmpty) {
      await ensureStarted();
    }
  }

  /// Stops the Bun process and frees all resources permanently.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _restartTimer?.cancel();
    _restartTimer = null;
    _healthyResetTimer?.cancel();
    _healthyResetTimer = null;
    await _stopProcess(reason: 'PluginHost disposed');
    _setState(PluginHostState.disposed);
    await _stateController.close();
    await _registryController.close();
    await effectTrace.close();
  }

  /// Internal helper allowing bridges (e.g. [KernelPluginBridge]) to register
  /// custom `host_call` handlers such as `session.ask` and `env.*`.
  void registerHostCallHandler(
    String method,
    InternalHostCallHandler handler,
  ) {
    _customHostCallHandlers[method] = handler;
  }

  /// Sends a host-to-Bun process stream notification (`stdout`, `stderr`, or
  /// `exit`) for a child process spawned via `env.spawn`.
  void sendProcessEvent(ProcessEventMessage message) {
    if (!isRunning) return;
    _send(message);
  }

  /// Generates a unique monotonic message/call identifier.
  String nextId(String prefix) => '$prefix-${++_idCounter}';

  /// Executes a request/response RPC against the Bun host.
  Future<Object?> callRpc(
    String method,
    Map<String, Object?> params, {
    String? callId,
    Duration? timeout,
    PluginCancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    await ensureStarted();
    cancelToken?.throwIfCancelled();
    if (!isRunning) {
      throw const PluginHostException(
        code: 'HOST_NOT_RUNNING',
        message: 'Plugin host is not running (no enabled plugins loaded).',
      );
    }

    final id = nextId('rpc');
    final effectiveCallId = callId ?? id;
    final completer = Completer<Object?>();
    final effectiveTimeout = timeout ?? rpcTimeout;

    effectTrace.begin(
      id: id,
      callId: effectiveCallId,
      kind: EffectKind.rpc,
      target: method,
    );

    Timer? timer;
    void Function()? removeCancelListener;

    void cleanup() {
      timer?.cancel();
      removeCancelListener?.call();
      _pendingRpcs.remove(id);
    }

    timer = Timer(effectiveTimeout, () {
      if (completer.isCompleted) return;
      cleanup();
      _send(
        CancelMessage(
          id: id,
          reason: 'RPC timed out after ${effectiveTimeout.inMilliseconds}ms',
        ),
      );
      final error = PluginTimeoutException(
        'RPC "$method" timed out after ${effectiveTimeout.inMilliseconds}ms',
      );
      effectTrace.complete(id, status: EffectStatus.error, error: '$error');
      completer.completeError(error);
    });

    if (cancelToken != null) {
      removeCancelListener = cancelToken.addListener((reason) {
        if (completer.isCompleted) return;
        cleanup();
        _send(
          CancelMessage(
            id: id,
            reason: reason ?? 'Cancelled by host',
          ),
        );
        final error = PluginCancelledException(reason);
        effectTrace.complete(
          id,
          status: EffectStatus.cancelled,
          error: '$error',
        );
        completer.completeError(error);
      });
    }

    if (completer.isCompleted) {
      return completer.future;
    }

    _pendingRpcs[id] = _PendingRpc(
      id: id,
      method: method,
      completer: completer,
      cleanup: cleanup,
    );

    _send(
      RpcRequestMessage(
        id: id,
        method: method,
        params: params,
        callId: effectiveCallId,
      ),
    );

    return completer.future;
  }

  /// Opens an inbound credit-controlled stream (`stream_open`) from Bun.
  Stream<Object?> openStream(
    String method,
    Map<String, Object?> params, {
    String? callId,
    int? initialCredit,
    PluginCancellationToken? cancelToken,
  }) {
    final streamId = nextId('stream');
    final effectiveCallId = callId ?? streamId;
    final creditWindow = initialCredit ?? defaultStreamCredit;

    return _createInboundStream(
      streamId: streamId,
      callId: effectiveCallId,
      kind: EffectKind.stream,
      target: method,
      creditWindow: creditWindow,
      cancelToken: cancelToken,
      sendOpen: () => _send(
        StreamOpenMessage(
          id: streamId,
          method: method,
          params: params,
          initialCredit: creditWindow,
          callId: effectiveCallId,
        ),
      ),
    );
  }

  /// Opens an `intercept` stream layer against [interceptorId], wiring
  /// [onForward] to handle any `forward` (`next(req)`) call emitted by the
  /// interceptor.
  Stream<Object?> openInterceptStream({
    required String callId,
    required String interceptorId,
    required Map<String, Object?> request,
    required ForwardStreamBuilder onForward,
    int? initialCredit,
    PluginCancellationToken? cancelToken,
  }) {
    final streamId = nextId('ic');
    final creditWindow = initialCredit ?? defaultStreamCredit;
    _forwardHandlers[streamId] = onForward;

    return _createInboundStream(
      streamId: streamId,
      callId: callId,
      kind: EffectKind.intercept,
      target: interceptorId,
      creditWindow: creditWindow,
      cancelToken: cancelToken,
      onFinalCleanup: () => _forwardHandlers.remove(streamId),
      sendOpen: () => _send(
        InterceptMessage(
          id: streamId,
          callId: callId,
          interceptorId: interceptorId,
          request: request,
          initialCredit: creditWindow,
        ),
      ),
    );
  }

  /// Sends an explicit cancellation frame for [callId] / [id] when the host is
  /// running.
  void sendCancel(String id, {String? callId, String? reason}) {
    if (!isRunning) return;
    effectTrace.recordInstant(
      id: nextId('cancel'),
      callId: callId ?? id,
      kind: EffectKind.cancel,
      target: id,
      status: EffectStatus.cancelled,
      summary: reason,
    );
    _send(CancelMessage(id: id, callId: callId, reason: reason));
  }

  Stream<Object?> _createInboundStream({
    required String streamId,
    required String callId,
    required EffectKind kind,
    required String target,
    required int creditWindow,
    required void Function() sendOpen,
    PluginCancellationToken? cancelToken,
    void Function()? onFinalCleanup,
  }) {
    late final StreamController<Object?> controller;
    final tracker = InboundCreditTracker(windowSize: creditWindow);
    void Function()? removeCancelListener;
    var opened = false;
    var finished = false;

    void finalize(EffectStatus status, {String? error}) {
      if (finished) return;
      finished = true;
      removeCancelListener?.call();
      _inboundStreams.remove(streamId);
      onFinalCleanup?.call();
      effectTrace.complete(streamId, status: status, error: error);
    }

    controller = StreamController<Object?>(
      onListen: () {
        unawaited(() async {
          try {
            cancelToken?.throwIfCancelled();
            await ensureStarted();
            cancelToken?.throwIfCancelled();
            if (!isRunning) {
              throw const PluginHostException(
                code: 'HOST_NOT_RUNNING',
                message:
                    'Plugin host is not running (no enabled plugins loaded).',
              );
            }
            if (controller.isClosed || finished) return;

            effectTrace.begin(
              id: streamId,
              callId: callId,
              kind: kind,
              target: target,
            );

            _inboundStreams[streamId] = _InboundStream(
              id: streamId,
              callId: callId,
              controller: controller,
              tracker: tracker,
              finalize: finalize,
            );

            if (cancelToken != null) {
              removeCancelListener = cancelToken.addListener((reason) {
                if (finished) return;
                _send(
                  CancelMessage(
                    id: streamId,
                    reason: reason ?? 'Cancelled by host',
                  ),
                );
                _cancelOutboundByParent(streamId, reason);
                finalize(EffectStatus.cancelled, error: reason);
                if (!controller.isClosed) {
                  controller
                    ..addError(PluginCancelledException(reason))
                    ..close();
                }
              });
            }

            if (finished || controller.isClosed) return;
            opened = true;
            sendOpen();
          } on Object catch (error, stack) {
            finalize(
              error is PluginCancelledException
                  ? EffectStatus.cancelled
                  : EffectStatus.error,
              error: '$error',
            );
            if (!controller.isClosed) {
              controller
                ..addError(error, stack)
                ..close();
            }
          }
        }());
      },
      onResume: () {
        if (!opened || finished) return;
        final grant = tracker.onResumed();
        if (grant > 0) {
          _send(StreamCreditMessage(id: streamId, credits: grant));
        }
      },
      onCancel: () {
        if (finished) return;
        if (opened) {
          _send(
            CancelMessage(
              id: streamId,
              reason: 'Consumer cancelled stream',
            ),
          );
        }
        _cancelOutboundByParent(streamId, 'Consumer cancelled stream');
        finalize(EffectStatus.cancelled, error: 'Consumer cancelled stream');
      },
    );

    return controller.stream;
  }

  // --- Process lifecycle -----------------------------------------------------

  Future<void> _startInternal() async {
    _checkNotDisposed();
    final lifecycleId = nextId('start');
    effectTrace.begin(
      id: lifecycleId,
      kind: EffectKind.lifecycle,
      target: 'bun_host.start',
      summary: '${_enabledById.length} enabled plugin(s)',
    );
    _setState(PluginHostState.starting);

    try {
      final resolution = await runtime.resolve();
      if (_disposed) {
        throw const PluginCancelledException('PluginHost disposed during startup');
      }
      final scriptPath = _resolveHostScriptPath();
      if (!File(scriptPath).existsSync()) {
        throw PluginHostException(
          code: 'HOST_SCRIPT_MISSING',
          message: 'Bun host script not found at $scriptPath',
        );
      }

      _intentionalStop = false;
      _recentStderr.clear();
      _helloCompleter = Completer<HelloMessage>();

      final process = await Process.start(
        resolution.executablePath,
        ['run', scriptPath],
        environment: {
          ...Platform.environment,
          'BAOCODE_PLUGIN_HOST': '1',
        },
      );
      if (_disposed) {
        process.kill(ProcessSignal.sigkill);
        throw const PluginCancelledException('PluginHost disposed during startup');
      }
      _process = process;
      unawaited(process.stdin.done.catchError((Object _) {}));

      _stdoutSub = decodeUtf8Lines(process.stdout).listen(
        _handleStdoutLine,
        onError: (Object error) => _emitLog(
          'error',
          'Bun host stdout error: $error',
        ),
      );
      _stderrSub = decodeUtf8Lines(process.stderr).listen((line) {
        if (_recentStderr.length >= 40) {
          _recentStderr.removeAt(0);
        }
        _recentStderr.add(line);
        _emitLog('warn', line);
      });

      unawaited(
        process.exitCode.then((code) => _handleProcessExit(process, code)),
      );

      // Send host hello and await Bun hello.
      _send(const HelloMessage(role: 'host'));
      await _helloCompleter!.future.timeout(
        startupTimeout,
        onTimeout: () => throw PluginTimeoutException(
          'Timed out waiting for Bun host handshake after '
          '${startupTimeout.inSeconds}s. ${_stderrSummary()}',
        ),
      );

      // Load all enabled plugins. Registrations emitted by activate(ctx) arrive
      // on stdout ahead of load_plugins's rpc_result.
      final loadId = nextId('load');
      final loadCompleter = Completer<Object?>();
      _pendingRpcs[loadId] = _PendingRpc(
        id: loadId,
        method: 'load_plugins',
        completer: loadCompleter,
        cleanup: () => _pendingRpcs.remove(loadId),
      );

      final specs = [
        for (final plugin in _enabledById.values)
          PluginLoadSpec(
            id: plugin.manifest.id,
            name: plugin.manifest.name,
            version: plugin.manifest.version,
            rootDir: plugin.manifest.rootDir,
            entryPath: plugin.manifest.entryPath,
            config: plugin.config,
          ),
      ];
      _send(LoadPluginsMessage(id: loadId, plugins: specs));

      await loadCompleter.future.timeout(
        startupTimeout,
        onTimeout: () {
          _pendingRpcs.remove(loadId);
          throw PluginTimeoutException(
            'Timed out loading ${specs.length} plugin(s) after '
            '${startupTimeout.inSeconds}s.',
          );
        },
      );

      _setState(PluginHostState.running);
      _healthyResetTimer?.cancel();
      _healthyResetTimer = Timer(const Duration(seconds: 10), () {
        if (isRunning) _consecutiveCrashes = 0;
      });
      effectTrace.complete(lifecycleId, status: EffectStatus.ok);
    } on Object catch (error) {
      effectTrace.complete(
        lifecycleId,
        status: EffectStatus.error,
        error: '$error',
      );
      await _stopProcess(reason: 'Startup failed: $error');
      if (!_disposed) {
        _setState(PluginHostState.failed);
      }
      rethrow;
    }
  }

  Future<void> _stopProcess({required String reason}) async {
    _intentionalStop = true;
    _restartTimer?.cancel();
    _restartTimer = null;
    _healthyResetTimer?.cancel();
    _healthyResetTimer = null;

    final process = _process;
    _process = null;

    if (process != null) {
      try {
        final shutdownId = nextId('shutdown');
        process.stdin.add(
          NdjsonCodec.encodeBytes(ShutdownMessage(id: shutdownId)),
        );
        await process.stdin.close().timeout(const Duration(milliseconds: 500));
      } on Object {
        // Ignore broken pipe while stopping.
      }

      final exited = await process.exitCode
          .then<int?>((code) => code)
          .timeout(const Duration(seconds: 2), onTimeout: () => null);
      if (exited == null) {
        process.kill(ProcessSignal.sigterm);
        final afterTerm = await process.exitCode
            .then<int?>((code) => code)
            .timeout(const Duration(seconds: 1), onTimeout: () => null);
        if (afterTerm == null) {
          process.kill(ProcessSignal.sigkill);
        }
      }
    }

    await _stdoutSub?.cancel();
    _stdoutSub = null;
    await _stderrSub?.cancel();
    _stderrSub = null;

    final cancelErr = PluginCancelledException(reason);
    _failAllInFlight(cancelErr);
    kernels.resetOnProcessStopped(reason);
    _clearRegistrations();

    if (!_disposed) {
      _setState(PluginHostState.stopped);
    }
  }

  void _handleProcessExit(Process process, int exitCode) {
    if (process != _process) return;
    _process = null;
    unawaited(_stdoutSub?.cancel());
    _stdoutSub = null;
    unawaited(_stderrSub?.cancel());
    _stderrSub = null;
    _healthyResetTimer?.cancel();
    _healthyResetTimer = null;

    if (_intentionalStop || _disposed) return;

    final stderrDetail = _stderrSummary();
    final crash = PluginHostCrashedException(
      'Bun plugin host exited unexpectedly with code $exitCode.'
      '${stderrDetail.isEmpty ? '' : ' $stderrDetail'}',
      exitCode: exitCode,
    );

    effectTrace.recordInstant(
      id: nextId('crash'),
      kind: EffectKind.lifecycle,
      target: 'bun_host.crash',
      status: EffectStatus.error,
      summary: 'exitCode=$exitCode',
      error: crash.message,
    );

    if (_helloCompleter != null && !_helloCompleter!.isCompleted) {
      _helloCompleter!.completeError(crash);
    }

    _failAllInFlight(crash);
    kernels.resetOnProcessStopped(crash.message);
    _clearRegistrations();

    _consecutiveCrashes++;
    if (_consecutiveCrashes <= maxAutoRestarts && _enabledById.isNotEmpty) {
      _restartCount++;
      _setState(PluginHostState.restarting);
      final delay = restartBackoff * _consecutiveCrashes;
      _emitLog(
        'warn',
        'Bun host crashed (code $exitCode); scheduling restart '
        '#$_restartCount in ${delay.inMilliseconds}ms.',
      );
      _restartTimer?.cancel();
      _restartTimer = Timer(delay, () {
        if (_disposed || _intentionalStop) return;
        unawaited(
          ensureStarted().catchError((Object error) {
            _emitLog('error', 'Auto-restart failed: $error');
          }),
        );
      });
    } else {
      _setState(PluginHostState.failed);
      _emitLog(
        'error',
        'Bun host exceeded max auto-restarts ($maxAutoRestarts); staying failed.',
      );
    }
  }

  void _failAllInFlight(PluginHostException error) {
    if (_helloCompleter != null && !_helloCompleter!.isCompleted) {
      _helloCompleter!.completeError(error);
    }
    final rpcs = List<_PendingRpc>.of(_pendingRpcs.values);
    _pendingRpcs.clear();
    for (final rpc in rpcs) {
      rpc.cleanup();
      effectTrace.complete(rpc.id, status: EffectStatus.error, error: '$error');
      if (!rpc.completer.isCompleted) {
        rpc.completer.completeError(error);
      }
    }

    final streams = List<_InboundStream>.of(_inboundStreams.values);
    _inboundStreams.clear();
    for (final stream in streams) {
      stream.finalize(EffectStatus.error, error: '$error');
      if (!stream.controller.isClosed) {
        stream.controller
          ..addError(error)
          ..close();
      }
    }

    final forwards = List<_OutboundForward>.of(_outboundForwards.values);
    _outboundForwards.clear();
    for (final forward in forwards) {
      forward.cancel(error);
    }
    _forwardHandlers.clear();
  }

  void _clearRegistrations() {
    final hadAny =
        _modelProviders.isNotEmpty ||
        _modelInterceptors.isNotEmpty ||
        _kernels.isNotEmpty;
    _modelProviders.clear();
    _modelInterceptors.clear();
    _kernels.clear();
    if (hadAny) _emitRegistryChange();
  }

  // --- Wire dispatch ---------------------------------------------------------

  void _send(ProtocolMessage message) {
    final process = _process;
    if (process == null) return;
    try {
      process.stdin.add(NdjsonCodec.encodeBytes(message));
    } on Object catch (error) {
      _emitLog('error', 'Failed writing frame ${message.type}: $error');
    }
  }

  void _handleStdoutLine(String rawLine) {
    final line = rawLine.trim();
    if (line.isEmpty) return;

    final ProtocolMessage message;
    try {
      message = NdjsonCodec.decodeLine(line);
    } on Object catch (error) {
      _emitLog('warn', 'Ignoring non-protocol line from Bun host: $error');
      return;
    }

    switch (message) {
      case HelloMessage():
        if (message.role == 'bun' &&
            _helloCompleter != null &&
            !_helloCompleter!.isCompleted) {
          _helloCompleter!.complete(message);
        }
      case RegisterMessage():
        _handleRegister(message);
      case UnregisterMessage():
        _handleUnregister(message);
      case RpcResponseMessage():
        _handleRpcResponse(message);
      case StreamChunkMessage():
        _handleStreamChunk(message);
      case StreamCreditMessage():
        _handleStreamCredit(message);
      case StreamEndMessage():
        _handleStreamEnd(message);
      case HostCallMessage():
        unawaited(_handleHostCall(message));
      case ForwardMessage():
        unawaited(_handleForward(message));
      case CancelMessage():
        _handleRemoteCancel(message);
      case LogMessage():
        _emitLog(
          message.level,
          message.message,
          pluginId: message.pluginId,
          details: message.details,
        );
      case LoadPluginsMessage() ||
          UnloadPluginMessage() ||
          ShutdownMessage() ||
          RpcRequestMessage() ||
          StreamOpenMessage() ||
          HostResultMessage() ||
          InterceptMessage() ||
          ProcessEventMessage():
        _emitLog(
          'warn',
          'Unexpected host-bound message type from Bun: ${message.type}',
        );
    }
  }

  void _handleRegister(RegisterMessage msg) {
    switch (msg.kind) {
      case PluginRegistrationKind.modelProvider:
        _modelProviders[msg.registrationId] = PluginModelProviderInfo.fromSpec(
          id: msg.registrationId,
          pluginId: msg.pluginId,
          spec: msg.spec,
        );
      case PluginRegistrationKind.modelInterceptor:
        _modelInterceptors[msg.registrationId] =
            PluginModelInterceptorInfo.fromSpec(
              id: msg.registrationId,
              pluginId: msg.pluginId,
              spec: msg.spec,
            );
      case PluginRegistrationKind.kernel:
        _kernels[msg.registrationId] = PluginKernelInfo.fromSpec(
          id: msg.registrationId,
          pluginId: msg.pluginId,
          spec: msg.spec,
        );
    }
    _emitRegistryChange();
  }

  void _handleUnregister(UnregisterMessage msg) {
    final removed = switch (msg.kind) {
      PluginRegistrationKind.modelProvider =>
        _modelProviders.remove(msg.registrationId) != null,
      PluginRegistrationKind.modelInterceptor =>
        _modelInterceptors.remove(msg.registrationId) != null,
      PluginRegistrationKind.kernel =>
        _kernels.remove(msg.registrationId) != null,
    };
    if (removed) _emitRegistryChange();
  }

  void _handleRpcResponse(RpcResponseMessage msg) {
    final pending = _pendingRpcs.remove(msg.id);
    if (pending == null) return;
    pending.cleanup();
    if (pending.completer.isCompleted) return;
    if (msg.isError) {
      effectTrace.complete(
        msg.id,
        status: msg.error!.code == 'CANCELLED'
            ? EffectStatus.cancelled
            : EffectStatus.error,
        error: '${msg.error}',
      );
      pending.completer.completeError(msg.error!);
    } else {
      effectTrace.complete(msg.id, status: EffectStatus.ok);
      pending.completer.complete(msg.result);
    }
  }

  void _handleStreamChunk(StreamChunkMessage msg) {
    final stream = _inboundStreams[msg.id];
    if (stream == null || stream.controller.isClosed) return;
    stream.controller.add(msg.data);
    final grant = stream.tracker.onChunkDelivered(
      paused: stream.controller.isPaused,
    );
    if (grant > 0) {
      _send(StreamCreditMessage(id: msg.id, credits: grant));
    }
  }

  void _handleStreamCredit(StreamCreditMessage msg) {
    final outbound = _outboundForwards[msg.id];
    outbound?.gate.grant(msg.credits);
  }

  void _handleStreamEnd(StreamEndMessage msg) {
    final stream = _inboundStreams.remove(msg.id);
    if (stream == null) return;
    if (msg.isError) {
      final err = msg.error!;
      stream.finalize(
        err.code == 'CANCELLED' ? EffectStatus.cancelled : EffectStatus.error,
        error: '$err',
      );
      if (!stream.controller.isClosed) {
        stream.controller
          ..addError(err)
          ..close();
      }
    } else {
      stream.finalize(EffectStatus.ok);
      if (!stream.controller.isClosed) {
        stream.controller.close();
      }
    }
  }

  Future<void> _handleHostCall(HostCallMessage msg) async {
    effectTrace.begin(
      id: msg.id,
      callId: msg.callId,
      pluginId: msg.pluginId,
      kind: EffectKind.hostCall,
      target: msg.method,
    );

    try {
      final result = await _dispatchHostCall(msg);
      effectTrace.complete(msg.id, status: EffectStatus.ok);
      _send(HostResultMessage(id: msg.id, result: result));
    } on PluginHostException catch (error) {
      effectTrace.complete(
        msg.id,
        status: error is PluginCancelledException
            ? EffectStatus.cancelled
            : EffectStatus.error,
        error: '$error',
      );
      _send(HostResultMessage(id: msg.id, error: error));
    } on Object catch (error) {
      final wrapped = PluginHostException(
        code: 'HOST_CALL_ERROR',
        message: '$error',
      );
      effectTrace.complete(
        msg.id,
        status: EffectStatus.error,
        error: wrapped.message,
      );
      _send(HostResultMessage(id: msg.id, error: wrapped));
    }
  }

  Future<Object?> _dispatchHostCall(HostCallMessage msg) async {
    final custom = _customHostCallHandlers[msg.method];
    if (custom != null) {
      return custom(msg);
    }

    switch (msg.method) {
      case 'secrets.get':
        final key = _requireParamString(msg.params, 'key');
        return _secrets.get(msg.pluginId, key);
      case 'secrets.set':
        final key = _requireParamString(msg.params, 'key');
        final value = _requireParamString(msg.params, 'value');
        await _secrets.set(msg.pluginId, key, value);
        return null;
      case 'secrets.delete':
        final key = _requireParamString(msg.params, 'key');
        await _secrets.delete(msg.pluginId, key);
        return null;
      case 'state.get':
        final key = _requireParamString(msg.params, 'key');
        return _stateStore.get(msg.pluginId, key);
      case 'state.set':
        final key = _requireParamString(msg.params, 'key');
        await _stateStore.set(msg.pluginId, key, msg.params['value']);
        return null;
      case 'config.get':
        final plugin = _enabledById[msg.pluginId];
        final config = plugin?.config ?? const <String, Object?>{};
        final key = msg.params['key'];
        if (key == null || (key is String && key.isEmpty)) {
          return config;
        }
        if (key is! String) {
          throw const PluginHostException(
            code: 'INVALID_PARAMS',
            message: 'config.get "key" must be a string.',
          );
        }
        return _lookupConfigKey(config, key);
      case 'auth.openLoopback':
        final handler = _openLoopback;
        if (handler == null) {
          throw const PluginHostException(
            code: 'UNSUPPORTED',
            message: 'Loopback auth is not configured on this PluginHost.',
          );
        }
        final urlRaw = _requireParamString(msg.params, 'url');
        final uri = Uri.tryParse(urlRaw);
        if (uri == null || !uri.hasScheme) {
          throw PluginHostException(
            code: 'INVALID_PARAMS',
            message: 'Invalid authorize URL: $urlRaw',
          );
        }
        final timeoutMs = msg.params['timeoutMs'];
        final portRaw = msg.params['port'];
        final result = await handler(
          pluginId: msg.pluginId,
          authorizeUrl: uri,
          callbackPath: msg.params['callbackPath'] is String
              ? msg.params['callbackPath'] as String
              : null,
          port: portRaw is num ? portRaw.toInt() : null,
          timeout: timeoutMs is num
              ? Duration(milliseconds: timeoutMs.toInt())
              : null,
        );
        return result.toJson();
      default:
        throw PluginHostException(
          code: 'UNKNOWN_HOST_METHOD',
          message: 'Unknown host_call method "${msg.method}".',
        );
    }
  }

  Future<void> _handleForward(ForwardMessage msg) async {
    effectTrace.begin(
      id: msg.id,
      callId: msg.callId,
      parentId: msg.parentId,
      kind: EffectKind.forward,
      target: 'forward:${msg.parentId}',
    );

    final handler = _forwardHandlers[msg.parentId];
    if (handler == null) {
      const error = PluginHostException(
        code: 'UNKNOWN_INTERCEPT_PARENT',
        message: 'No active intercept frame matches forward parentId.',
      );
      effectTrace.complete(msg.id, status: EffectStatus.error, error: '$error');
      _send(StreamEndMessage(id: msg.id, error: error));
      return;
    }

    final gate = OutboundCreditGate(initialCredit: msg.initialCredit);
    final cancelToken = PluginCancellationToken();
    final forward = _OutboundForward(
      id: msg.id,
      parentId: msg.parentId,
      callId: msg.callId,
      gate: gate,
      cancelToken: cancelToken,
    );
    _outboundForwards[msg.id] = forward;

    StreamIterator<Map<String, Object?>>? iterator;
    try {
      final stream = await handler(msg.request, cancelToken);
      iterator = StreamIterator<Map<String, Object?>>(stream);
      forward.onCancel = () => unawaited(iterator?.cancel());
      var seq = 0;

      while (true) {
        await gate.acquire(cancelToken: cancelToken);
        if (cancelToken.isCancelled || _outboundForwards[msg.id] == null) {
          return;
        }
        final hasNext = await iterator.moveNext();
        if (!hasNext) break;
        if (cancelToken.isCancelled || _outboundForwards[msg.id] == null) {
          return;
        }
        _send(
          StreamChunkMessage(id: msg.id, seq: seq++, data: iterator.current),
        );
      }

      if (_outboundForwards.remove(msg.id) != null) {
        gate.close();
        effectTrace.complete(msg.id, status: EffectStatus.ok);
        _send(StreamEndMessage(id: msg.id));
      }
    } on PluginHostException catch (error) {
      if (_outboundForwards.remove(msg.id) != null) {
        gate.close(error);
        effectTrace.complete(
          msg.id,
          status: error is PluginCancelledException
              ? EffectStatus.cancelled
              : EffectStatus.error,
          error: '$error',
        );
        _send(StreamEndMessage(id: msg.id, error: error));
      }
    } on Object catch (error) {
      if (_outboundForwards.remove(msg.id) != null) {
        final wrapped = PluginHostException(
          code: 'FORWARD_ERROR',
          message: '$error',
        );
        gate.close(wrapped);
        effectTrace.complete(
          msg.id,
          status: EffectStatus.error,
          error: wrapped.message,
        );
        _send(StreamEndMessage(id: msg.id, error: wrapped));
      }
    } finally {
      await iterator?.cancel().catchError((Object _) {});
    }
  }

  void _handleRemoteCancel(CancelMessage msg) {
    final outbound = _outboundForwards.remove(msg.id);
    if (outbound != null) {
      outbound.cancel(PluginCancelledException(msg.reason));
      effectTrace.complete(
        msg.id,
        status: EffectStatus.cancelled,
        error: msg.reason,
      );
    }
  }

  void _cancelOutboundByParent(String parentId, String? reason) {
    final matches = [
      for (final entry in _outboundForwards.entries)
        if (entry.value.parentId == parentId) entry.key,
    ];
    for (final key in matches) {
      final forward = _outboundForwards.remove(key);
      forward?.cancel(PluginCancelledException(reason));
    }
  }

  // --- Helpers ---------------------------------------------------------------

  String _resolveHostScriptPath() {
    final explicit = hostScriptPath;
    if (explicit != null && explicit.isNotEmpty) {
      return p.normalize(p.absolute(explicit));
    }
    return defaultHostScriptPath();
  }

  /// Resolves the `sdk/host.ts` entrypoint across packaged desktop bundles
  /// (`Contents/Resources/plugin-sdk/host.ts` on macOS, `data/plugin-sdk/host.ts`
  /// on Windows/Linux), package URI resolution in tests, and `flutter run`
  /// checkouts where `Directory.current` is reset to `/`.
  static String defaultHostScriptPath({
    Map<String, String>? environment,
    String? executable,
    String? current,
  }) {
    final env = environment ?? Platform.environment;
    final envOverride = env[hostScriptEnvVar]?.trim();
    if (envOverride != null &&
        envOverride.isNotEmpty &&
        File(envOverride).existsSync()) {
      return p.normalize(p.absolute(envOverride));
    }

    final exePath = executable ?? Platform.resolvedExecutable;
    final exeDir = p.dirname(exePath);
    final cwd = current ?? Directory.current.path;

    final bundledCandidates = <String>[
      // macOS .app bundle: Contents/MacOS/<exe> -> Contents/Resources/plugin-sdk/host.ts
      p.join(exeDir, '..', 'Resources', 'plugin-sdk', 'host.ts'),
      // Windows / Linux desktop bundle: <bundle>/data/plugin-sdk/host.ts
      p.join(exeDir, 'data', 'plugin-sdk', 'host.ts'),
      p.join(exeDir, 'plugin-sdk', 'host.ts'),
    ];
    for (final candidate in bundledCandidates) {
      if (File(candidate).existsSync()) {
        return p.normalize(p.absolute(candidate));
      }
    }

    if (executable == null && current == null && environment == null) {
      try {
        final resolved = Isolate.resolvePackageUriSync(
          Uri.parse('package:bao_plugin_host/bao_plugin_host.dart'),
        );
        if (resolved != null && resolved.scheme == 'file') {
          final libDir = p.dirname(resolved.toFilePath());
          final candidate = p.normalize(p.join(libDir, '..', 'sdk', 'host.ts'));
          if (File(candidate).existsSync()) {
            return candidate;
          }
        }
      } on Object {
        // Fall through to executable / CWD probing below.
      }
    }

    final devCandidates = <String>[
      // Debug / Profile builds launched via `flutter run` have CWD = `/`,
      // while the executable sits under `<repo>/build/...`.
      for (var dir = exeDir, i = 0; i < 10; dir = p.dirname(dir), i++)
        if (p.basename(dir) == 'build')
          p.join(
            p.dirname(dir),
            'packages',
            'bao_plugin_host',
            'sdk',
            'host.ts',
          ),
      p.join(cwd, 'sdk', 'host.ts'),
      p.join(cwd, 'packages', 'bao_plugin_host', 'sdk', 'host.ts'),
    ];
    for (final candidate in devCandidates) {
      if (File(candidate).existsSync()) {
        return p.normalize(p.absolute(candidate));
      }
    }
    return p.normalize(p.absolute(bundledCandidates.first));
  }

  void _setState(PluginHostState next) {
    if (_state == next) return;
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  void _emitRegistryChange() {
    if (_registryController.isClosed) return;
    _registryController.add(
      PluginRegistrySnapshot(
        modelProviders: registeredModelProviders,
        modelInterceptors: registeredModelInterceptors,
        kernels: registeredKernels,
      ),
    );
  }

  void _emitLog(
    String level,
    String message, {
    String? pluginId,
    Map<String, Object?>? details,
  }) {
    _onLog?.call(
      PluginLogEntry(
        level: level,
        message: message,
        timestamp: DateTime.now(),
        pluginId: pluginId,
        details: details,
      ),
    );
  }

  String _stderrSummary() {
    if (_recentStderr.isEmpty) return '';
    final tail = _recentStderr.length > 8
        ? _recentStderr.sublist(_recentStderr.length - 8)
        : _recentStderr;
    return 'Recent stderr: ${tail.join(' | ')}';
  }

  void _checkNotDisposed() {
    if (_disposed) {
      throw StateError('PluginHost has already been disposed.');
    }
  }

  static String _requireParamString(Map<String, Object?> params, String key) {
    final value = params[key];
    if (value is! String) {
      throw PluginHostException(
        code: 'INVALID_PARAMS',
        message: 'Missing or invalid string parameter "$key".',
      );
    }
    return value;
  }

  static Object? _lookupConfigKey(Map<String, Object?> config, String key) {
    if (config.containsKey(key)) return config[key];
    Object? current = config;
    for (final segment in key.split('.')) {
      if (current is Map && current.containsKey(segment)) {
        current = current[segment];
      } else {
        return null;
      }
    }
    return current;
  }
}

class _PendingRpc {
  const _PendingRpc({
    required this.id,
    required this.method,
    required this.completer,
    required this.cleanup,
  });

  final String id;
  final String method;
  final Completer<Object?> completer;
  final void Function() cleanup;
}

class _InboundStream {
  const _InboundStream({
    required this.id,
    required this.callId,
    required this.controller,
    required this.tracker,
    required this.finalize,
  });

  final String id;
  final String callId;
  final StreamController<Object?> controller;
  final InboundCreditTracker tracker;
  final void Function(EffectStatus status, {String? error}) finalize;
}

class _OutboundForward {
  _OutboundForward({
    required this.id,
    required this.parentId,
    required this.callId,
    required this.gate,
    required this.cancelToken,
  });

  final String id;
  final String parentId;
  final String callId;
  final OutboundCreditGate gate;
  final PluginCancellationToken cancelToken;
  void Function()? onCancel;

  void cancel([Object? error]) {
    cancelToken.cancel(error?.toString());
    gate.close(error);
    final callback = onCancel;
    onCancel = null;
    callback?.call();
  }
}

/// Ensures UTF-8 encoding of a JSON value without leaking newlines.
String encodeJsonSingleLine(Object? value) => jsonEncode(value);
