import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../api/sse.dart';
import '../util/json.dart';
import '../util/processes.dart';
import 'jsonrpc.dart';

/// How an MCP server's messages travel.
abstract class McpTransport {
  /// The messages it sends.
  Stream<Map<String, Object?>> get messages;

  Future<void> start();

  Future<void> send(Map<String, Object?> message);

  Future<void> close();

  /// What went wrong, as far as it can tell (a process's last words).
  String? get detail => null;
}

/// A server run as a process, one JSON message a line on its stdin and
/// stdout.
class StdioTransport extends McpTransport {
  StdioTransport({
    required this.command,
    this.arguments = const [],
    this.environment = const {},
    this.workingDirectory,
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      String? workingDirectory,
      Map<String, String>? environment,
      bool includeParentEnvironment,
      bool runInShell,
    })?
    startProcess,
    WindowsChildJob? Function(int pid)? attachChildJob,
  }) : _startProcess = startProcess ?? Process.start,
       _attachChildJob = attachChildJob ?? WindowsChildJob.attach;

  final String command;
  final List<String> arguments;
  final Map<String, String> environment;
  final String? workingDirectory;
  final Future<Process> Function(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment,
    bool runInShell,
  })
  _startProcess;
  final WindowsChildJob? Function(int pid) _attachChildJob;

  Process? _process;
  WindowsChildJob? _childJob;
  bool _closed = false;
  Future<void>? _closing;
  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();
  final List<String> _stderr = [];

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  @override
  String? get detail => _stderr.isEmpty ? null : _stderr.join('\n');

  @override
  Future<void> start() async {
    if (_closed) throw const JsonRpcError('Transport closed');
    final process = await _startProcess(
      command,
      arguments,
      environment: environment,
      includeParentEnvironment: false,
      workingDirectory: workingDirectory,
      runInShell: Platform.isWindows,
    );
    final childJob = _attachChildJob(process.pid);
    if (childJob == null) {
      trackManagedChildProcess(process.pid);
    }
    if (_closed) {
      // Closed while Process.start was in flight: snapshot descendants before
      // closing stdin so a launcher (e.g. `npx`/`sh`) exiting on EOF cannot
      // orphan grandchildren, terminate any Windows child job atomically, close
      // stdin with a strict bound, and force-kill the process tree.
      final snapshot = snapshotProcessTreeSync(process.pid);
      childJob?.terminateAndClose();
      try {
        await process.stdin
            .close()
            .timeout(const Duration(milliseconds: 500))
            .catchError((Object _) {});
      } on Object {
        // Gone already.
      }
      await killTree(
        process.pid,
        force: true,
        exited: process.exitCode.then<void>((_) {}),
        initialSnapshot: snapshot,
        childJob: childJob,
      );
      if (!_messages.isClosed) unawaited(_messages.close());
      throw const JsonRpcError('Transport closed');
    }
    _process = process;
    _childJob = childJob;
    process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (line.trim().isEmpty) return;
            try {
              final decoded = jsonDecode(line);
              if (decoded is Map) {
                _messages.add(decoded.cast<String, Object?>());
              } else if (decoded is List) {
                for (final item in decoded) {
                  if (item is Map) _messages.add(item.cast<String, Object?>());
                }
              }
            } on FormatException {
              _note(line);
            }
          },
          onDone: () {
            if (!_messages.isClosed) _messages.close();
          },
        );
    process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_note);
    unawaited(
      process.exitCode.then((code) {
        if (code != 0) _note('Process exited with code $code');
        if (identical(_childJob, childJob)) {
          _childJob = null;
          childJob?.close();
        }
      }),
    );
  }

  void _note(String line) {
    _stderr.add(line);
    if (_stderr.length > 20) _stderr.removeAt(0);
  }

  @override
  Future<void> send(Map<String, Object?> message) async {
    final process = _process;
    if (process == null || _closed) throw const JsonRpcError('Not started');
    process.stdin.writeln(jsonEncode(message));
  }

  @override
  Future<void> close() {
    _closed = true;
    return _closing ??= _closeImpl();
  }

  Future<void> _closeImpl() async {
    final process = _process;
    final childJob = _childJob;
    _process = null;
    _childJob = null;
    if (process == null) {
      childJob?.terminateAndClose();
      if (!_messages.isClosed) unawaited(_messages.close());
      return;
    }
    // Snapshot descendants before closing stdin so an MCP launcher (e.g.
    // `npx` or `cmd.exe`) exiting quickly cannot orphan its `node` server.
    final snapshot = snapshotProcessTreeSync(process.pid);
    try {
      await process.stdin.close();
    } on Object {
      // Gone already.
    }
    final exited = await process.exitCode.timeout(
      const Duration(seconds: 2),
      onTimeout: () => -1,
    );
    childJob?.terminateAndClose();
    if (exited == -1 || !snapshot.isEmpty) {
      await killTree(
        process.pid,
        exited: process.exitCode.then<void>((_) {}),
        initialSnapshot: snapshot,
        childJob: childJob,
      );
    }
    if (!_messages.isClosed) unawaited(_messages.close());
  }
}

/// Supplies the headers a request to a server signs in with.
typedef HeaderSource = Future<Map<String, String>> Function();

/// The server answered 401: the user is to sign in.
class McpUnauthorized implements Exception {
  const McpUnauthorized(this.url, {this.resourceMetadata});

  final Uri url;

  /// Where the server says its sign-in is described
  /// (`WWW-Authenticate: Bearer resource_metadata="…"`).
  final Uri? resourceMetadata;

  @override
  String toString() {
    final safe = url.pathSegments.length >= 2 && url.pathSegments.first == 'mcp'
        ? '${url.scheme}://${url.host}${url.hasPort ? ':${url.port}' : ''}'
              '/mcp/[REDACTED]'
        : url
              .replace(
                userInfo: '',
                query: url.hasQuery ? '' : null,
                fragment: null,
              )
              .toString()
              .replaceFirst(RegExp(r'\?$'), '');
    return 'Authentication required for $safe';
  }
}

HttpClient _httpClient(
  Map<String, String> environment, {
  Duration connectionTimeout = const Duration(seconds: 30),
}) => HttpClient()
  ..connectionTimeout = connectionTimeout
  ..findProxy = (url) {
    final host = url.host.toLowerCase();
    if (host == '127.0.0.1' || host == 'localhost' || host == '::1') {
      return 'DIRECT';
    }
    return HttpClient.findProxyFromEnvironment(url, environment: environment);
  };

Future<void> _drainBounded(
  HttpClientResponse response, {
  Duration timeout = const Duration(seconds: 5),
}) => response.drain<void>().timeout(timeout, onTimeout: () {});

Future<String> _readTextBounded(
  HttpClientResponse response, {
  required Duration timeout,
  required String label,
}) {
  final completer = Completer<String>();
  final buffer = StringBuffer();
  StreamSubscription<String>? sub;
  Timer? timer;

  void finish() {
    timer?.cancel();
    if (!completer.isCompleted) completer.complete(buffer.toString());
  }

  void fail(Object error, [StackTrace? stack]) {
    timer?.cancel();
    final active = sub;
    sub = null;
    if (active != null) unawaited(active.cancel().catchError((_) {}));
    if (!completer.isCompleted) completer.completeError(error, stack);
  }

  timer = Timer(timeout, () {
    fail(JsonRpcError('$label timed out after ${timeout.inSeconds}s'));
  });
  sub = response
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen(buffer.write, onError: fail, onDone: finish, cancelOnError: true);
  return completer.future;
}

Uri? _resourceMetadata(HttpClientResponse response) {
  final header = response.headers.value(HttpHeaders.wwwAuthenticateHeader);
  if (header == null) return null;
  final match = RegExp(r'resource_metadata="([^"]+)"').firstMatch(header);
  return match == null ? null : Uri.tryParse(match[1]!);
}

/// A server over Streamable HTTP: each message POSTed, answered with JSON
/// or an event stream.
class StreamableHttpTransport extends McpTransport {
  StreamableHttpTransport(
    this.url, {
    this.headers = const {},
    this.auth,
    this.environment = const {},
    this.requestTimeout = const Duration(seconds: 60),
    this.streamIdleTimeout = const Duration(seconds: 120),
    Map<String, String> oneShotInitHeaders = const {},
  }) : _oneShotInitHeaders = Map<String, String>.of(oneShotInitHeaders);

  final Uri url;
  final Map<String, String> headers;
  final HeaderSource? auth;
  final Map<String, String> environment;
  final Duration requestTimeout;
  final Duration streamIdleTimeout;
  final Map<String, String> _oneShotInitHeaders;

  late final HttpClient _client = _httpClient(
    environment,
    connectionTimeout: requestTimeout < const Duration(seconds: 30)
        ? requestTimeout
        : const Duration(seconds: 30),
  );
  String? _sessionId;
  String? _protocolVersion;
  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();
  final Set<Timer> _activeTimers = {};
  final Set<StreamSubscription<SseEvent>> _activeStreams = {};

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  set protocolVersion(String version) => _protocolVersion = version;

  @override
  Future<void> start() async {}

  @override
  Future<void> send(Map<String, Object?> message) async {
    final watch = Stopwatch()..start();
    Duration remaining() {
      final left = requestTimeout - watch.elapsed;
      return left > Duration.zero ? left : const Duration(milliseconds: 1);
    }

    final HttpClientRequest request;
    try {
      request = await _client.postUrl(url).timeout(remaining());
    } on TimeoutException {
      throw JsonRpcError(
        'MCP HTTP request to ${url.host} timed out after ${requestTimeout.inSeconds}s',
      );
    }
    request.headers
      ..set(HttpHeaders.contentTypeHeader, 'application/json')
      ..set(HttpHeaders.acceptHeader, 'application/json, text/event-stream');
    for (final MapEntry(:key, :value) in headers.entries) {
      request.headers.set(key, value);
    }
    if (message['method'] == 'initialize' && _oneShotInitHeaders.isNotEmpty) {
      for (final MapEntry(:key, :value) in _oneShotInitHeaders.entries) {
        request.headers.set(key, value);
      }
      _oneShotInitHeaders.clear();
    }
    if (auth case final auth?) {
      for (final MapEntry(:key, :value) in (await auth().timeout(
        remaining(),
      )).entries) {
        request.headers.set(key, value);
      }
    }
    if (_sessionId case final id?) request.headers.set('mcp-session-id', id);
    if (_protocolVersion case final version?) {
      request.headers.set('mcp-protocol-version', version);
    }
    // Some gateways answer initialize themselves but cannot forward a
    // chunked POST to the server that lists and runs the tools.
    final bytes = utf8.encode(jsonEncode(message));
    request.contentLength = bytes.length;
    request.add(bytes);
    final HttpClientResponse response;
    try {
      response = await request.close().timeout(
        remaining(),
        onTimeout: () {
          request.abort(TimeoutException('MCP HTTP request timed out'));
          throw TimeoutException('MCP HTTP request timed out', requestTimeout);
        },
      );
    } on TimeoutException {
      throw JsonRpcError(
        'MCP HTTP response from ${url.host} timed out after ${requestTimeout.inSeconds}s',
      );
    }
    if (response.headers.value('mcp-session-id') case final id?) {
      _sessionId = id;
    }
    if (response.statusCode == 401) {
      await _drainBounded(response);
      throw McpUnauthorized(url, resourceMetadata: _resourceMetadata(response));
    }
    if (response.statusCode == 202 || response.statusCode == 204) {
      await _drainBounded(response);
      return;
    }
    if (response.statusCode >= 400) {
      final body = await _readTextBounded(
        response,
        timeout: remaining(),
        label: 'MCP HTTP error response',
      );
      // The session expired: a new one is started by the next initialize.
      if (response.statusCode == 404 && _sessionId != null) _sessionId = null;
      throw JsonRpcError(
        'HTTP ${response.statusCode}: ${body.length > 300 ? body.substring(0, 300) : body}',
        code: response.statusCode,
      );
    }
    final type = response.headers.contentType?.mimeType ?? '';
    if (type == 'text/event-stream') {
      _pumpSseResponse(response, requestId: message['id']);
      return;
    }
    final body = await _readTextBounded(
      response,
      timeout: remaining(),
      label: 'MCP HTTP response body',
    );
    if (body.trim().isEmpty) return;
    final decoded = jsonDecode(body);
    if (decoded is Map) {
      _messages.add(decoded.cast<String, Object?>());
    } else if (decoded is List) {
      for (final item in decoded) {
        if (item is Map) _messages.add(item.cast<String, Object?>());
      }
    }
  }

  /// Reads a Streamable HTTP SSE response with [streamIdleTimeout]. If the
  /// stream stalls, errors, or closes before delivering a reply for
  /// [requestId], emits a synthetic JSON-RPC error so [JsonRpcPeer] fails
  /// immediately instead of hanging until `MCP_TOOL_TIMEOUT`.
  void _pumpSseResponse(HttpClientResponse response, {Object? requestId}) {
    var answered = false;
    StreamSubscription<SseEvent>? sub;
    Timer? idle;

    void clearTimer() {
      if (idle != null) {
        idle!.cancel();
        _activeTimers.remove(idle);
        idle = null;
      }
    }

    void detachSub() {
      final active = sub;
      sub = null;
      if (active != null) {
        _activeStreams.remove(active);
        unawaited(active.cancel().catchError((_) {}));
      }
    }

    void emitFailure(String reason) {
      if (answered || requestId == null || _messages.isClosed) return;
      answered = true;
      _messages.add({
        'jsonrpc': '2.0',
        'id': requestId,
        'error': {'code': -32000, 'message': reason},
      });
    }

    void arm() {
      clearTimer();
      final timer = Timer(streamIdleTimeout, () {
        clearTimer();
        detachSub();
        emitFailure(
          'MCP event stream stalled after ${streamIdleTimeout.inSeconds}s',
        );
      });
      idle = timer;
      _activeTimers.add(timer);
    }

    arm();
    final subscription = response
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const SseDecoder())
        .listen(
          (event) {
            arm();
            if (event.json case final data?) {
              if (requestId != null &&
                  data['id'] != null &&
                  '${data['id']}' == '$requestId' &&
                  data['method'] == null) {
                answered = true;
              }
              if (!_messages.isClosed) _messages.add(data);
            }
          },
          onError: (Object error) {
            clearTimer();
            if (sub != null) _activeStreams.remove(sub);
            sub = null;
            emitFailure('MCP event stream failed: $error');
          },
          onDone: () {
            clearTimer();
            if (sub != null) _activeStreams.remove(sub);
            sub = null;
            emitFailure('MCP event stream closed before response');
          },
          cancelOnError: true,
        );
    sub = subscription;
    _activeStreams.add(subscription);
  }

  @override
  Future<void> close() async {
    for (final timer in [..._activeTimers]) {
      timer.cancel();
    }
    _activeTimers.clear();
    for (final sub in [..._activeStreams]) {
      unawaited(sub.cancel().catchError((_) {}));
    }
    _activeStreams.clear();
    if (_sessionId case final id?) {
      try {
        final request = await _client
            .deleteUrl(url)
            .timeout(const Duration(seconds: 3));
        request.headers.set('mcp-session-id', id);
        final response = await request.close().timeout(
          const Duration(seconds: 3),
          onTimeout: () {
            request.abort();
            throw TimeoutException('MCP close timed out');
          },
        );
        await _drainBounded(response, timeout: const Duration(seconds: 2));
      } on Object {
        // Gone with it.
      }
    }
    _client.close(force: true);
    if (!_messages.isClosed) await _messages.close();
  }
}

/// A server over the older HTTP+SSE transport: an event stream to read, and
/// an endpoint it names to POST to.
class SseTransport extends McpTransport {
  SseTransport(
    this.url, {
    this.headers = const {},
    this.auth,
    this.environment = const {},
    this.requestTimeout = const Duration(seconds: 30),
  });

  final Uri url;
  final Map<String, String> headers;
  final HeaderSource? auth;
  final Map<String, String> environment;
  final Duration requestTimeout;

  late final HttpClient _client = _httpClient(
    environment,
    connectionTimeout: requestTimeout,
  );
  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();
  Uri? _endpoint;
  StreamSubscription<SseEvent>? _subscription;
  String? _lastError;

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  @override
  String? get detail => _lastError;

  Future<Map<String, String>> _headers() async => {
    ...headers,
    if (auth != null) ...await auth!().timeout(requestTimeout),
  };

  @override
  Future<void> start() async {
    final watch = Stopwatch()..start();
    Duration remaining() {
      final left = requestTimeout - watch.elapsed;
      return left > Duration.zero ? left : const Duration(milliseconds: 1);
    }

    final HttpClientRequest request;
    try {
      request = await _client.getUrl(url).timeout(remaining());
    } on TimeoutException {
      throw JsonRpcError(
        'MCP SSE connect to ${url.host} timed out after ${requestTimeout.inSeconds}s',
      );
    }
    request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
    for (final MapEntry(:key, :value) in (await _headers()).entries) {
      request.headers.set(key, value);
    }
    final HttpClientResponse response;
    try {
      response = await request.close().timeout(
        remaining(),
        onTimeout: () {
          request.abort(TimeoutException('MCP SSE open timed out'));
          throw TimeoutException('MCP SSE open timed out', requestTimeout);
        },
      );
    } on TimeoutException {
      throw JsonRpcError(
        'MCP SSE response from ${url.host} timed out after ${requestTimeout.inSeconds}s',
      );
    }
    if (response.statusCode == 401) {
      await _drainBounded(response);
      throw McpUnauthorized(url, resourceMetadata: _resourceMetadata(response));
    }
    if (response.statusCode >= 400) {
      await _drainBounded(response);
      throw JsonRpcError(
        'HTTP ${response.statusCode}',
        code: response.statusCode,
      );
    }
    final endpoint = Completer<Uri>();
    _subscription = response
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const SseDecoder())
        .listen(
          (event) {
            if (event.event == 'endpoint') {
              if (!endpoint.isCompleted) {
                endpoint.complete(url.resolve(event.data.trim()));
              }
              return;
            }
            if (event.json case final data?) {
              if (!_messages.isClosed) _messages.add(data);
            }
          },
          onError: (Object error) {
            _lastError = '$error';
            if (!endpoint.isCompleted) endpoint.completeError(error);
            if (!_messages.isClosed) _messages.close();
          },
          onDone: () {
            if (!endpoint.isCompleted) {
              endpoint.completeError(
                const JsonRpcError('SSE stream closed before endpoint event'),
              );
            }
            if (!_messages.isClosed) _messages.close();
          },
          cancelOnError: true,
        );
    try {
      _endpoint = await endpoint.future.timeout(remaining());
    } on TimeoutException {
      await _subscription?.cancel();
      throw JsonRpcError(
        'MCP SSE endpoint announcement timed out after ${requestTimeout.inSeconds}s',
      );
    }
  }

  @override
  Future<void> send(Map<String, Object?> message) async {
    final endpoint = _endpoint;
    if (endpoint == null) throw const JsonRpcError('Not connected');
    final watch = Stopwatch()..start();
    Duration remaining() {
      final left = requestTimeout - watch.elapsed;
      return left > Duration.zero ? left : const Duration(milliseconds: 1);
    }

    final HttpClientRequest request;
    try {
      request = await _client.postUrl(endpoint).timeout(remaining());
    } on TimeoutException {
      throw JsonRpcError(
        'MCP SSE POST to ${endpoint.host} timed out after ${requestTimeout.inSeconds}s',
      );
    }
    request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
    for (final MapEntry(:key, :value) in (await _headers()).entries) {
      request.headers.set(key, value);
    }
    request.add(utf8.encode(jsonEncode(message)));
    final HttpClientResponse response;
    try {
      response = await request.close().timeout(
        remaining(),
        onTimeout: () {
          request.abort(TimeoutException('MCP SSE POST timed out'));
          throw TimeoutException('MCP SSE POST timed out', requestTimeout);
        },
      );
    } on TimeoutException {
      throw JsonRpcError(
        'MCP SSE POST response from ${endpoint.host} timed out after ${requestTimeout.inSeconds}s',
      );
    }
    await _drainBounded(response);
    if (response.statusCode == 401) {
      throw McpUnauthorized(url, resourceMetadata: _resourceMetadata(response));
    }
    if (response.statusCode >= 400) {
      throw JsonRpcError(
        'HTTP ${response.statusCode}',
        code: response.statusCode,
      );
    }
  }

  @override
  Future<void> close() async {
    // The connection first: a stream the server holds open is not let go
    // of by cancelling it alone.
    _client.close(force: true);
    await _subscription?.cancel().timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
    if (!_messages.isClosed) await _messages.close();
  }
}

/// A server of the host's own: its messages go through the control
/// channel (`mcp_message`).
class SdkTransport extends McpTransport {
  SdkTransport(this.name, this._request);

  final String name;

  /// Sends a control request to the host and waits for its answer.
  final Future<Map<String, Object?>> Function(
    String subtype,
    Map<String, Object?> fields,
  )
  _request;

  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  @override
  Future<void> start() async {}

  @override
  Future<void> send(Map<String, Object?> message) async {
    final response = await _request('mcp_message', {
      'server_name': name,
      'message': message,
    });
    final answer = asMap(response['mcp_response']);
    if (answer.isNotEmpty && message.containsKey('id')) _messages.add(answer);
  }

  @override
  Future<void> close() async {
    if (!_messages.isClosed) await _messages.close();
  }
}
