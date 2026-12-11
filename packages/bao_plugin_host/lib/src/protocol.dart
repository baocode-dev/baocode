import 'dart:async';
import 'dart:collection';
import 'dart:convert';

/// Wire protocol version for NDJSON over stdio frames.
const protocolVersion = 1;

/// Raised when an incoming NDJSON frame cannot be decoded or validated.
class ProtocolException implements Exception {
  const ProtocolException(this.message, {this.rawLine});

  final String message;
  final String? rawLine;

  @override
  String toString() => 'ProtocolException: $message';
}

/// Structured error propagated across the Dart <-> Bun plugin boundary.
class PluginHostException implements Exception {
  const PluginHostException({
    required this.code,
    required this.message,
    this.statusCode,
    this.retryable = false,
    this.details,
  });

  final String code;
  final String message;
  final int? statusCode;
  final bool retryable;
  final Map<String, Object?>? details;

  factory PluginHostException.fromJson(Map<String, Object?> json) {
    final rawDetails = json['details'];
    return PluginHostException(
      code: json['code'] is String ? json['code'] as String : 'PLUGIN_ERROR',
      message: json['message'] is String
          ? json['message'] as String
          : 'Unknown plugin error',
      statusCode: json['statusCode'] is num
          ? (json['statusCode'] as num).toInt()
          : null,
      retryable: json['retryable'] == true,
      details: rawDetails is Map
          ? {
              for (final entry in rawDetails.entries)
                '${entry.key}': entry.value,
            }
          : null,
    );
  }

  Map<String, Object?> toJson() => {
    'code': code,
    'message': message,
    if (statusCode != null) 'statusCode': statusCode,
    if (retryable) 'retryable': true,
    if (details != null && details!.isNotEmpty) 'details': details,
  };

  @override
  String toString() => statusCode == null
      ? 'PluginHostException($code): $message'
      : 'PluginHostException($code, HTTP $statusCode): $message';
}

/// Raised when an operation is cancelled via [PluginCancellationToken] or
/// stream subscription cancellation.
class PluginCancelledException extends PluginHostException {
  const PluginCancelledException([String? reason])
    : super(
        code: 'CANCELLED',
        message: reason ?? 'Operation cancelled',
        retryable: false,
      );
}

/// Raised when the Bun host process exits unexpectedly while calls are active.
class PluginHostCrashedException extends PluginHostException {
  const PluginHostCrashedException(String message, {this.exitCode})
    : super(
        code: 'HOST_CRASHED',
        message: message,
        retryable: true,
      );

  final int? exitCode;
}

/// Raised when an RPC or startup step exceeds its configured timeout.
class PluginTimeoutException extends PluginHostException {
  const PluginTimeoutException(String message)
    : super(
        code: 'TIMEOUT',
        message: message,
        retryable: true,
      );
}

/// Cooperative cancellation token propagated across the wire as a `cancel`
/// frame and mapped to a standard `AbortSignal` inside Bun.
class PluginCancellationToken {
  bool _cancelled = false;
  String? _reason;
  final Completer<void> _completer = Completer<void>();
  final List<void Function(String? reason)> _listeners = [];

  bool get isCancelled => _cancelled;

  String? get reason => _reason;

  Future<void> get onCancel => _completer.future;

  /// Cancels the token once. Subsequent calls are no-ops.
  void cancel([String? reason]) {
    if (_cancelled) return;
    _cancelled = true;
    _reason = reason;
    if (!_completer.isCompleted) {
      _completer.complete();
    }
    final snapshot = List<void Function(String?)>.of(_listeners);
    _listeners.clear();
    for (final listener in snapshot) {
      listener(reason);
    }
  }

  /// Registers [listener] to run synchronously on cancellation (or immediately
  /// if already cancelled). Returns an unsubscribe callback.
  void Function() addListener(void Function(String? reason) listener) {
    if (_cancelled) {
      listener(_reason);
      return () {};
    }
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }

  /// Throws [PluginCancelledException] if already cancelled.
  void throwIfCancelled() {
    if (_cancelled) {
      throw PluginCancelledException(_reason);
    }
  }
}

/// Registration target kind announced by a plugin inside Bun.
enum PluginRegistrationKind {
  modelProvider('model_provider'),
  modelInterceptor('model_interceptor'),
  kernel('kernel');

  const PluginRegistrationKind(this.wireName);

  final String wireName;

  static PluginRegistrationKind parse(Object? raw) {
    for (final value in values) {
      if (value.wireName == raw) return value;
    }
    throw ProtocolException('Unknown registration kind: $raw');
  }
}

/// Describes one plugin to load inside the Bun host process.
class PluginLoadSpec {
  const PluginLoadSpec({
    required this.id,
    required this.name,
    required this.version,
    required this.rootDir,
    required this.entryPath,
    this.config = const {},
  });

  final String id;
  final String name;
  final String version;
  final String rootDir;
  final String entryPath;
  final Map<String, Object?> config;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'version': version,
    'rootDir': rootDir,
    'entryPath': entryPath,
    'config': config,
  };

  factory PluginLoadSpec.fromJson(Map<String, Object?> json) => PluginLoadSpec(
    id: _requireString(json, 'id'),
    name: _requireString(json, 'name'),
    version: _requireString(json, 'version'),
    rootDir: _requireString(json, 'rootDir'),
    entryPath: _requireString(json, 'entryPath'),
    config: _readMap(json['config']),
  );
}

/// Base class for every NDJSON message exchanged over stdio between Dart and Bun.
sealed class ProtocolMessage {
  const ProtocolMessage();

  String get type;

  Map<String, Object?> toJson();

  factory ProtocolMessage.fromJson(Map<String, Object?> json) {
    final version = json['v'];
    if (version != null && version != protocolVersion) {
      throw ProtocolException('Unsupported protocol version: $version');
    }
    final type = json['type'];
    if (type is! String || type.isEmpty) {
      throw const ProtocolException('Missing message "type".');
    }
    return switch (type) {
      'hello' => HelloMessage.fromJson(json),
      'load_plugins' => LoadPluginsMessage.fromJson(json),
      'unload_plugin' => UnloadPluginMessage.fromJson(json),
      'shutdown' => ShutdownMessage.fromJson(json),
      'register' => RegisterMessage.fromJson(json),
      'unregister' => UnregisterMessage.fromJson(json),
      'rpc' => RpcRequestMessage.fromJson(json),
      'rpc_result' => RpcResponseMessage.fromJson(json),
      'stream_open' => StreamOpenMessage.fromJson(json),
      'stream_chunk' => StreamChunkMessage.fromJson(json),
      'stream_credit' => StreamCreditMessage.fromJson(json),
      'stream_end' => StreamEndMessage.fromJson(json),
      'host_call' => HostCallMessage.fromJson(json),
      'host_result' => HostResultMessage.fromJson(json),
      'intercept' => InterceptMessage.fromJson(json),
      'forward' => ForwardMessage.fromJson(json),
      'cancel' => CancelMessage.fromJson(json),
      'log' => LogMessage.fromJson(json),
      'process_event' => ProcessEventMessage.fromJson(json),
      _ => throw ProtocolException('Unknown protocol message type: "$type"'),
    };
  }
}

final class HelloMessage extends ProtocolMessage {
  const HelloMessage({
    required this.role,
    this.bunVersion,
    this.metadata = const {},
  });

  final String role; // 'host' | 'bun'
  final String? bunVersion;
  final Map<String, Object?> metadata;

  @override
  String get type => 'hello';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'role': role,
    if (bunVersion != null) 'bunVersion': bunVersion,
    if (metadata.isNotEmpty) 'metadata': metadata,
  };

  factory HelloMessage.fromJson(Map<String, Object?> json) => HelloMessage(
    role: _requireString(json, 'role'),
    bunVersion: json['bunVersion'] is String
        ? json['bunVersion'] as String
        : null,
    metadata: _readMap(json['metadata']),
  );
}

final class LoadPluginsMessage extends ProtocolMessage {
  const LoadPluginsMessage({required this.id, required this.plugins});

  final String id;
  final List<PluginLoadSpec> plugins;

  @override
  String get type => 'load_plugins';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'id': id,
    'plugins': [for (final p in plugins) p.toJson()],
  };

  factory LoadPluginsMessage.fromJson(Map<String, Object?> json) {
    final rawList = json['plugins'];
    if (rawList is! List) {
      throw const ProtocolException('load_plugins requires "plugins" list.');
    }
    return LoadPluginsMessage(
      id: _requireString(json, 'id'),
      plugins: [
        for (final item in rawList) PluginLoadSpec.fromJson(_requireMap(item)),
      ],
    );
  }
}

final class UnloadPluginMessage extends ProtocolMessage {
  const UnloadPluginMessage({required this.id, required this.pluginId});

  final String id;
  final String pluginId;

  @override
  String get type => 'unload_plugin';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'id': id,
    'pluginId': pluginId,
  };

  factory UnloadPluginMessage.fromJson(Map<String, Object?> json) =>
      UnloadPluginMessage(
        id: _requireString(json, 'id'),
        pluginId: _requireString(json, 'pluginId'),
      );
}

final class ShutdownMessage extends ProtocolMessage {
  const ShutdownMessage({required this.id});

  final String id;

  @override
  String get type => 'shutdown';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'id': id,
  };

  factory ShutdownMessage.fromJson(Map<String, Object?> json) =>
      ShutdownMessage(id: _requireString(json, 'id'));
}

final class RegisterMessage extends ProtocolMessage {
  const RegisterMessage({
    required this.pluginId,
    required this.kind,
    required this.registrationId,
    required this.spec,
  });

  final String pluginId;
  final PluginRegistrationKind kind;
  final String registrationId;
  final Map<String, Object?> spec;

  @override
  String get type => 'register';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'pluginId': pluginId,
    'kind': kind.wireName,
    'registrationId': registrationId,
    'spec': spec,
  };

  factory RegisterMessage.fromJson(Map<String, Object?> json) =>
      RegisterMessage(
        pluginId: _requireString(json, 'pluginId'),
        kind: PluginRegistrationKind.parse(json['kind']),
        registrationId: _requireString(json, 'registrationId'),
        spec: _readMap(json['spec']),
      );
}

final class UnregisterMessage extends ProtocolMessage {
  const UnregisterMessage({
    required this.pluginId,
    required this.kind,
    required this.registrationId,
  });

  final String pluginId;
  final PluginRegistrationKind kind;
  final String registrationId;

  @override
  String get type => 'unregister';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'pluginId': pluginId,
    'kind': kind.wireName,
    'registrationId': registrationId,
  };

  factory UnregisterMessage.fromJson(Map<String, Object?> json) =>
      UnregisterMessage(
        pluginId: _requireString(json, 'pluginId'),
        kind: PluginRegistrationKind.parse(json['kind']),
        registrationId: _requireString(json, 'registrationId'),
      );
}

final class RpcRequestMessage extends ProtocolMessage {
  const RpcRequestMessage({
    required this.id,
    required this.method,
    this.params = const {},
    this.callId,
  });

  final String id;
  final String method;
  final Map<String, Object?> params;
  final String? callId;

  @override
  String get type => 'rpc';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'id': id,
    'method': method,
    'params': params,
    if (callId != null) 'callId': callId,
  };

  factory RpcRequestMessage.fromJson(Map<String, Object?> json) =>
      RpcRequestMessage(
        id: _requireString(json, 'id'),
        method: _requireString(json, 'method'),
        params: _readMap(json['params']),
        callId: json['callId'] is String ? json['callId'] as String : null,
      );
}

final class RpcResponseMessage extends ProtocolMessage {
  const RpcResponseMessage({required this.id, this.result, this.error});

  final String id;
  final Object? result;
  final PluginHostException? error;

  bool get isError => error != null;

  @override
  String get type => 'rpc_result';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'id': id,
    if (error != null) 'error': error!.toJson() else 'result': result,
  };

  factory RpcResponseMessage.fromJson(Map<String, Object?> json) {
    final err = json['error'];
    return RpcResponseMessage(
      id: _requireString(json, 'id'),
      result: json['result'],
      error: err is Map
          ? PluginHostException.fromJson(_readMap(err))
          : null,
    );
  }
}

final class StreamOpenMessage extends ProtocolMessage {
  const StreamOpenMessage({
    required this.id,
    required this.method,
    this.params = const {},
    this.initialCredit = 32,
    this.callId,
  });

  final String id;
  final String method;
  final Map<String, Object?> params;
  final int initialCredit;
  final String? callId;

  @override
  String get type => 'stream_open';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'id': id,
    'method': method,
    'params': params,
    'initialCredit': initialCredit,
    if (callId != null) 'callId': callId,
  };

  factory StreamOpenMessage.fromJson(Map<String, Object?> json) =>
      StreamOpenMessage(
        id: _requireString(json, 'id'),
        method: _requireString(json, 'method'),
        params: _readMap(json['params']),
        initialCredit: _readInt(json['initialCredit'], fallback: 32),
        callId: json['callId'] is String ? json['callId'] as String : null,
      );
}

final class StreamChunkMessage extends ProtocolMessage {
  const StreamChunkMessage({
    required this.id,
    required this.seq,
    required this.data,
  });

  final String id;
  final int seq;
  final Object? data;

  @override
  String get type => 'stream_chunk';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'id': id,
    'seq': seq,
    'data': data,
  };

  factory StreamChunkMessage.fromJson(Map<String, Object?> json) =>
      StreamChunkMessage(
        id: _requireString(json, 'id'),
        seq: _readInt(json['seq']),
        data: json['data'],
      );
}

final class StreamCreditMessage extends ProtocolMessage {
  const StreamCreditMessage({required this.id, required this.credits});

  final String id;
  final int credits;

  @override
  String get type => 'stream_credit';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'id': id,
    'credits': credits,
  };

  factory StreamCreditMessage.fromJson(Map<String, Object?> json) =>
      StreamCreditMessage(
        id: _requireString(json, 'id'),
        credits: _readInt(json['credits']),
      );
}

final class StreamEndMessage extends ProtocolMessage {
  const StreamEndMessage({required this.id, this.error});

  final String id;
  final PluginHostException? error;

  bool get isError => error != null;

  @override
  String get type => 'stream_end';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'id': id,
    if (error != null) 'error': error!.toJson(),
  };

  factory StreamEndMessage.fromJson(Map<String, Object?> json) {
    final err = json['error'];
    return StreamEndMessage(
      id: _requireString(json, 'id'),
      error: err is Map ? PluginHostException.fromJson(_readMap(err)) : null,
    );
  }
}

final class HostCallMessage extends ProtocolMessage {
  const HostCallMessage({
    required this.id,
    required this.pluginId,
    required this.method,
    this.params = const {},
    this.callId,
  });

  final String id;
  final String pluginId;
  final String method;
  final Map<String, Object?> params;
  final String? callId;

  @override
  String get type => 'host_call';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'id': id,
    'pluginId': pluginId,
    'method': method,
    'params': params,
    if (callId != null) 'callId': callId,
  };

  factory HostCallMessage.fromJson(Map<String, Object?> json) =>
      HostCallMessage(
        id: _requireString(json, 'id'),
        pluginId: _requireString(json, 'pluginId'),
        method: _requireString(json, 'method'),
        params: _readMap(json['params']),
        callId: json['callId'] is String ? json['callId'] as String : null,
      );
}

final class HostResultMessage extends ProtocolMessage {
  const HostResultMessage({required this.id, this.result, this.error});

  final String id;
  final Object? result;
  final PluginHostException? error;

  @override
  String get type => 'host_result';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'id': id,
    if (error != null) 'error': error!.toJson() else 'result': result,
  };

  factory HostResultMessage.fromJson(Map<String, Object?> json) {
    final err = json['error'];
    return HostResultMessage(
      id: _requireString(json, 'id'),
      result: json['result'],
      error: err is Map ? PluginHostException.fromJson(_readMap(err)) : null,
    );
  }
}

/// Host -> Bun invocation of a registered model interceptor layer.
///
/// The interceptor responds by streaming output chunks on [id] (governed by
/// [initialCredit] + `stream_credit`) and optionally calling `next(req)` which
/// emits a [ForwardMessage] referencing `parentId: id`.
final class InterceptMessage extends ProtocolMessage {
  const InterceptMessage({
    required this.id,
    required this.callId,
    required this.interceptorId,
    required this.request,
    this.initialCredit = 32,
  });

  final String id;
  final String callId;
  final String interceptorId;
  final Map<String, Object?> request;
  final int initialCredit;

  @override
  String get type => 'intercept';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'id': id,
    'callId': callId,
    'interceptorId': interceptorId,
    'request': request,
    'initialCredit': initialCredit,
  };

  factory InterceptMessage.fromJson(Map<String, Object?> json) =>
      InterceptMessage(
        id: _requireString(json, 'id'),
        callId: _requireString(json, 'callId'),
        interceptorId: _requireString(json, 'interceptorId'),
        request: _readMap(json['request']),
        initialCredit: _readInt(json['initialCredit'], fallback: 32),
      );
}

/// Bun -> Host continuation emitted when an interceptor calls `next(req)`.
///
/// The host runs the remaining onion layers (or terminal provider) and streams
/// chunks back to Bun on [id], governed by [initialCredit] + `stream_credit`.
final class ForwardMessage extends ProtocolMessage {
  const ForwardMessage({
    required this.id,
    required this.parentId,
    required this.callId,
    required this.request,
    this.initialCredit = 32,
  });

  final String id;
  final String parentId;
  final String callId;
  final Map<String, Object?> request;
  final int initialCredit;

  @override
  String get type => 'forward';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'id': id,
    'parentId': parentId,
    'callId': callId,
    'request': request,
    'initialCredit': initialCredit,
  };

  factory ForwardMessage.fromJson(Map<String, Object?> json) => ForwardMessage(
    id: _requireString(json, 'id'),
    parentId: _requireString(json, 'parentId'),
    callId: _requireString(json, 'callId'),
    request: _readMap(json['request']),
    initialCredit: _readInt(json['initialCredit'], fallback: 32),
  );
}

final class CancelMessage extends ProtocolMessage {
  const CancelMessage({required this.id, this.callId, this.reason});

  final String id;
  final String? callId;
  final String? reason;

  @override
  String get type => 'cancel';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'id': id,
    if (callId != null) 'callId': callId,
    if (reason != null) 'reason': reason,
  };

  factory CancelMessage.fromJson(Map<String, Object?> json) => CancelMessage(
    id: _requireString(json, 'id'),
    callId: json['callId'] is String ? json['callId'] as String : null,
    reason: json['reason'] is String ? json['reason'] as String : null,
  );
}

final class LogMessage extends ProtocolMessage {
  const LogMessage({
    required this.level,
    required this.message,
    this.pluginId,
    this.details,
  });

  final String level; // 'debug' | 'info' | 'warn' | 'error'
  final String message;
  final String? pluginId;
  final Map<String, Object?>? details;

  @override
  String get type => 'log';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'level': level,
    'message': message,
    if (pluginId != null) 'pluginId': pluginId,
    if (details != null) 'details': details,
  };

  factory LogMessage.fromJson(Map<String, Object?> json) => LogMessage(
    level: json['level'] is String ? json['level'] as String : 'info',
    message: json['message'] is String ? json['message'] as String : '',
    pluginId: json['pluginId'] is String ? json['pluginId'] as String : null,
    details: json['details'] is Map ? _readMap(json['details']) : null,
  );
}

/// Host -> Bun streaming notification for a child process spawned via
/// `host.spawn` (`env.spawn`): carries UTF-8 `stdout` / `stderr` chunks or
/// terminal `exit` with [exitCode].
final class ProcessEventMessage extends ProtocolMessage {
  const ProcessEventMessage({
    required this.procId,
    required this.event,
    this.data,
    this.exitCode,
  });

  final String procId;

  /// `'stdout'`, `'stderr'`, or `'exit'`.
  final String event;
  final String? data;
  final int? exitCode;

  @override
  String get type => 'process_event';

  @override
  Map<String, Object?> toJson() => {
    'v': protocolVersion,
    'type': type,
    'procId': procId,
    'event': event,
    if (data != null) 'data': data,
    if (exitCode != null) 'exitCode': exitCode,
  };

  factory ProcessEventMessage.fromJson(Map<String, Object?> json) =>
      ProcessEventMessage(
        procId: _requireString(json, 'procId'),
        event: _requireString(json, 'event'),
        data: json['data'] is String ? json['data'] as String : null,
        exitCode: json['exitCode'] is num
            ? (json['exitCode'] as num).toInt()
            : null,
      );
}

/// Encodes and decodes newline-delimited JSON protocol frames.
class NdjsonCodec {
  const NdjsonCodec._();

  static String encodeLine(ProtocolMessage message) =>
      '${jsonEncode(message.toJson())}\n';

  static List<int> encodeBytes(ProtocolMessage message) =>
      utf8.encode(encodeLine(message));

  static ProtocolMessage decodeLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) {
      throw const ProtocolException('Cannot decode empty NDJSON line.');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException catch (error) {
      throw ProtocolException(
        'Invalid JSON frame: ${error.message}',
        rawLine: trimmed,
      );
    }
    if (decoded is! Map) {
      throw ProtocolException(
        'NDJSON frame must be a JSON object.',
        rawLine: trimmed,
      );
    }
    final map = <String, Object?>{
      for (final entry in decoded.entries) '${entry.key}': entry.value,
    };
    return ProtocolMessage.fromJson(map);
  }
}

/// Consumer-side credit tracker for inbound streams.
///
/// Replenishes credits once [watermark] chunks have been delivered to an
/// unpaused downstream listener, and suppresses replenishment while paused so
/// the remote producer halts naturally at zero credit.
class InboundCreditTracker {
  InboundCreditTracker({required this.windowSize, int? watermark})
    : assert(windowSize > 0),
      watermark = (watermark ?? (windowSize ~/ 2)).clamp(1, windowSize);

  final int windowSize;
  final int watermark;

  int _unacked = 0;

  int get unacked => _unacked;

  /// Records that one chunk arrived and was handed to the consumer.
  /// Returns the number of credits to send back immediately (0 if paused or
  /// below [watermark]).
  int onChunkDelivered({required bool paused}) {
    _unacked++;
    if (paused || _unacked < watermark) return 0;
    final grant = _unacked;
    _unacked = 0;
    return grant;
  }

  /// Flushes accumulated unacknowledged credits when the consumer resumes.
  int onResumed() {
    if (_unacked == 0) return 0;
    final grant = _unacked;
    _unacked = 0;
    return grant;
  }
}

/// Producer-side credit gate for outbound streams (e.g. host -> Bun `forward`).
class OutboundCreditGate {
  OutboundCreditGate({required int initialCredit}) : _credits = initialCredit;

  int _credits;
  bool _closed = false;
  Object? _closeError;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  int get availableCredits => _credits;
  bool get isClosed => _closed;

  /// Consumes 1 credit, suspending until credit is granted or cancelled/closed.
  Future<void> acquire({PluginCancellationToken? cancelToken}) {
    cancelToken?.throwIfCancelled();
    if (_closed) {
      return Future<void>.error(
        _closeError ?? const PluginCancelledException('Stream closed'),
      );
    }
    if (_credits > 0) {
      _credits--;
      return Future<void>.value();
    }
    final waiter = Completer<void>();
    _waiters.addLast(waiter);
    if (cancelToken != null) {
      final remove = cancelToken.addListener((reason) {
        if (!waiter.isCompleted) {
          _waiters.remove(waiter);
          waiter.completeError(PluginCancelledException(reason));
        }
      });
      return waiter.future.whenComplete(remove);
    }
    return waiter.future;
  }

  /// Grants [credits] from the remote consumer and wakes queued producers.
  void grant(int credits) {
    if (_closed || credits <= 0) return;
    _credits += credits;
    while (_credits > 0 && _waiters.isNotEmpty) {
      final waiter = _waiters.removeFirst();
      if (!waiter.isCompleted) {
        _credits--;
        waiter.complete();
      }
    }
  }

  /// Closes the gate and fails any waiting producers.
  void close([Object? error]) {
    if (_closed) return;
    _closed = true;
    _closeError = error;
    while (_waiters.isNotEmpty) {
      final waiter = _waiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.completeError(
          error ?? const PluginCancelledException('Stream closed'),
        );
      }
    }
  }
}

String _requireString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! String || value.isEmpty) {
    throw ProtocolException('Missing or invalid string field "$key".');
  }
  return value;
}

Map<String, Object?> _requireMap(Object? value) {
  if (value is! Map) {
    throw const ProtocolException('Expected JSON object.');
  }
  return {for (final entry in value.entries) '${entry.key}': entry.value};
}

Map<String, Object?> _readMap(Object? value) {
  if (value is! Map) return const {};
  return {for (final entry in value.entries) '${entry.key}': entry.value};
}

int _readInt(Object? value, {int fallback = 0}) =>
    value is num ? value.toInt() : fallback;
