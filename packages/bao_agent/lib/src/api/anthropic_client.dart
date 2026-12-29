import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../util/cancel.dart';
import 'model_client.dart';
import 'sse.dart';

/// Where the API is and how to sign in to it.
class ApiConfig {
  const ApiConfig({
    this.baseUrl = defaultBaseUrl,
    this.apiKey,
    this.authToken,
    this.resolveApiKey,
    this.headers = const {},
    this.environment = const {},
    this.maxRetries = 10,
    this.maxTimeoutRetries = 3,
    this.connectTimeout = const Duration(seconds: 30),
    this.headerTimeout,
    this.idleTimeout = const Duration(seconds: 180),
    this.userAgent = 'baocode-agent',
    this.userId,
    this.deviceId,
  });

  static const defaultBaseUrl = 'https://api.anthropic.com';

  final String baseUrl;

  /// Sent as `x-api-key`.
  final String? apiKey;

  /// Sent as `Authorization: Bearer`.
  final String? authToken;

  /// Resolves `x-api-key` asynchronously (e.g. `apiKeyHelper`) so slow or
  /// stuck helpers never block the isolate synchronously.
  final Future<String?> Function()? resolveApiKey;

  /// More headers for every request (`ANTHROPIC_CUSTOM_HEADERS`).
  final Map<String, String> headers;

  /// The environment the proxy settings are read from (`HTTPS_PROXY`,
  /// `NO_PROXY`, …).
  final Map<String, String> environment;
  final int maxRetries;

  /// Caps retries caused by network/stream timeouts so a stalled upstream
  /// fails promptly instead of retrying for tens of minutes.
  final int maxTimeoutRetries;

  /// TCP connection timeout.
  final Duration connectTimeout;

  /// Max wait for HTTP response headers (TTFB); defaults to [idleTimeout].
  final Duration? headerTimeout;

  /// How long a streamed answer may go without a meaningful protocol event
  /// (ignoring `ping` keep-alives) before it is given up on and retried.
  final Duration idleTimeout;
  final String userAgent;

  Duration get effectiveHeaderTimeout => headerTimeout ?? idleTimeout;

  /// Sent as every request's `metadata.user_id`: the session, by which a
  /// proxy or gateway keeps a conversation on the upstream (and the
  /// account) that has it cached.
  final String? userId;

  /// The machine, as Anthropic's own API is told it with [userId].
  final String? deviceId;

  bool get hasCredentials =>
      (apiKey?.isNotEmpty ?? false) ||
      (authToken?.isNotEmpty ?? false) ||
      resolveApiKey != null;

  /// Whether this is Anthropic's own API (or, with
  /// `BAOCODE_FIRST_PARTY_API`, a server that speaks all of it).
  bool get firstParty => isFirstParty(baseUrl, environment);

  /// Whether requests to [baseUrl] go to Anthropic's own API (or the
  /// environment says to treat them so).
  static bool isFirstParty(String baseUrl, Map<String, String> environment) {
    final forced = environment['BAOCODE_FIRST_PARTY_API'];
    if (forced != null && forced.isNotEmpty) {
      return forced != '0' && forced != 'false';
    }
    final host = Uri.tryParse(baseUrl)?.host ?? '';
    return host == 'api.anthropic.com';
  }

  /// `metadata.user_id`: for Anthropic's own API the machine, the account
  /// and the session; for others the session alone.
  String? get metadataUserId {
    final id = userId;
    if (id == null || !firstParty) return id;
    try {
      final session = jsonDecode(id);
      if (session is Map) {
        return jsonEncode({
          'device_id': deviceId ?? '',
          'account_uuid': '',
          'session_id': session['session_id'],
        });
      }
    } on FormatException {
      // As it is.
    }
    return id;
  }

  Uri endpoint(String path) {
    var base = baseUrl.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    // A base that already names the version (`…/v1`) is taken as it is.
    if (base.endsWith('/v1') && path.startsWith('/v1/')) {
      path = path.substring(3);
    }
    return Uri.parse('$base$path');
  }
}

/// The Messages API over HTTPS: streamed answers, retried as the API asks
/// (rate limits, overload, a dropped connection).
class AnthropicClient implements ModelClient {
  AnthropicClient(this.config, {HttpClient Function()? httpClient})
    : _newClient = httpClient ?? HttpClient.new;

  final ApiConfig config;
  final HttpClient Function() _newClient;

  static const apiVersion = '2023-06-01';

  @override
  bool get firstParty => config.firstParty;

  HttpClient _client() {
    final client = _newClient()..connectionTimeout = config.connectTimeout;
    if (config.environment.isNotEmpty) {
      client.findProxy = (uri) => HttpClient.findProxyFromEnvironment(
        uri,
        environment: _proxyEnvironment(config.environment),
      );
    }
    return client;
  }

  /// The proxy variables, in either case.
  static Map<String, String> _proxyEnvironment(Map<String, String> env) => {
    for (final name in const ['http_proxy', 'https_proxy', 'no_proxy'])
      if (env[name] ?? env[name.toUpperCase()] case final value?
          when value.isNotEmpty)
        name: value,
  };

  Map<String, String> _headers({
    String? apiKey,
    List<String> betas = const [],
    Map<String, String> extra = const {},
  }) => {
    'content-type': 'application/json',
    'anthropic-version': apiVersion,
    'user-agent': config.userAgent,
    if (apiKey ?? config.apiKey case final key? when key.isNotEmpty)
      'x-api-key': key,
    if (config.authToken case final token? when token.isNotEmpty)
      'authorization': 'Bearer $token',
    if (betas.isNotEmpty) 'anthropic-beta': betas.join(','),
    ...extra,
    ...config.headers,
  };

  @override
  Stream<Map<String, Object?>> stream(
    ModelRequest request, {
    CancelToken? cancel,
    void Function(RetryInfo info)? onRetry,
  }) async* {
    cancel ??= CancelToken();
    var attempt = 0;
    var timeoutAttempts = 0;
    var started = false;
    while (true) {
      cancel.check();
      try {
        await for (final event in _once(request, cancel)) {
          if (!started) started = true;
          yield event;
        }
        return;
      } on Cancelled {
        rethrow;
      } on ApiError catch (error) {
        final isTimeout = error.type == 'timeout_error';
        if (!error.retryable ||
            attempt >= config.maxRetries ||
            (isTimeout && timeoutAttempts >= config.maxTimeoutRetries)) {
          rethrow;
        }
        attempt++;
        if (isTimeout) timeoutAttempts++;
        final maxRetries = isTimeout
            ? math.min(config.maxRetries, config.maxTimeoutRetries)
            : config.maxRetries;
        final delay = _delay(attempt, error.retryAfter);
        onRetry?.call(
          RetryInfo(
            attempt: attempt,
            maxRetries: maxRetries,
            delay: delay,
            status: error.status,
            message: error.message,
          ),
        );
        await cancel.guard(Future<void>.delayed(delay));
        if (started) {
          started = false;
          yield const {'type': 'stream_restart'};
        }
      }
    }
  }

  /// How long to wait before attempt [attempt]: what the API said, else
  /// doubling from half a second up to half a minute, with some jitter.
  static Duration _delay(int attempt, Duration? retryAfter) {
    if (retryAfter != null && retryAfter <= const Duration(minutes: 5)) {
      return retryAfter;
    }
    final base = 500 * math.pow(2, attempt - 1);
    final capped = math.min(base, 32000).toInt();
    final jitter = math.Random().nextInt(math.max(1, capped ~/ 4));
    return Duration(milliseconds: capped + jitter);
  }

  Future<String?> _resolveApiKey(CancelToken? cancel) async {
    if (config.apiKey case final key? when key.isNotEmpty) return key;
    if (config.authToken case final token? when token.isNotEmpty) return null;
    final resolver = config.resolveApiKey;
    if (resolver == null) return null;
    final future = resolver();
    final key = cancel == null ? await future : await cancel.guard(future);
    if (key == null || key.isEmpty) {
      throw const ApiError(
        'API key helper returned no key',
        status: 401,
        type: 'authentication_error',
      );
    }
    return key;
  }

  Stream<Map<String, Object?>> _once(
    ModelRequest request,
    CancelToken cancel,
  ) async* {
    final resolvedKey = await _resolveApiKey(cancel);
    final client = _client();
    HttpClientRequest? http;
    final aborted = cancel.whenCancelled.then((_) {
      http?.abort(const Cancelled());
      client.close(force: true);
    });
    try {
      final endpoint = config.endpoint('/v1/messages');
      final uri = config.firstParty
          ? endpoint.replace(queryParameters: {'beta': 'true'})
          : endpoint;
      final headerTimeout = config.effectiveHeaderTimeout;
      final HttpClientResponse response;
      try {
        final watch = Stopwatch()..start();
        final req = await cancel.guard(
          client
              .postUrl(uri)
              .timeout(
                headerTimeout,
                onTimeout: () {
                  client.close(force: true);
                  throw TimeoutException(
                    'Timed out connecting to ${uri.host}',
                    headerTimeout,
                  );
                },
              ),
        );
        http = req;
        cancel.check();
        _headers(
          apiKey: resolvedKey,
          betas: request.betas,
          extra: request.headers,
        ).forEach(req.headers.set);
        req.add(utf8.encode(jsonEncode(_body(request.body))));
        final remaining = headerTimeout - watch.elapsed;
        response = await cancel.guard(
          req.close().timeout(
            remaining > Duration.zero
                ? remaining
                : const Duration(milliseconds: 1),
            onTimeout: () {
              req.abort(TimeoutException('Response header timed out'));
              client.close(force: true);
              throw TimeoutException(
                'Timed out waiting for response headers from ${uri.host}',
                headerTimeout,
              );
            },
          ),
        );
      } on Cancelled {
        rethrow;
      } on TimeoutException {
        if (cancel.isCancelled) throw Cancelled(cancel.reason);
        throw ApiError(
          'Timed out waiting for response from ${uri.host}',
          type: 'timeout_error',
          retryable: true,
        );
      } on Object catch (error) {
        if (cancel.isCancelled) throw Cancelled(cancel.reason);
        if (_isRetryableTransportError(error)) {
          throw ApiError(
            'Could not reach ${uri.host}: $error',
            retryable: true,
          );
        }
        throw ApiError(
          'Invalid request for ${uri.host}: $error',
          type: 'invalid_request_error',
          retryable: false,
        );
      }
      final requestId = response.headers.value('request-id');
      if (response.statusCode != 200) {
        final body = await _readBody(response);
        throw _error(response.statusCode, body, response.headers, requestId);
      }
      final events = _watchProgressEvents(
        response
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const SseDecoder()),
        idleTimeout: config.idleTimeout,
        initialTimeout: config.effectiveHeaderTimeout,
        onTimeout: () => client.close(force: true),
      );
      try {
        await for (final json in events) {
          final type = json['type'];
          if (type == 'error') {
            final error = json['error'];
            final kind = error is Map ? '${error['type']}' : 'error';
            final message = error is Map ? '${error['message']}' : '$error';
            throw ApiError(
              message,
              type: kind,
              retryable: _retryableType(kind),
              requestId: requestId,
            );
          }
          if (type == 'message_start' && requestId != null) {
            final message = json['message'];
            if (message is Map) {
              yield {
                ...json,
                'message': {...message, '_request_id': requestId},
              };
              continue;
            }
          }
          yield json;
          if (type == 'message_stop') return;
        }
      } on ApiError {
        rethrow;
      } on Cancelled {
        rethrow;
      } on Object catch (error) {
        if (cancel.isCancelled) throw Cancelled(cancel.reason);
        throw ApiError('The connection broke: $error', retryable: true);
      }
      // Ended without `message_stop`: cut off.
      if (cancel.isCancelled) throw Cancelled(cancel.reason);
      throw const ApiError('The answer ended early', retryable: true);
    } finally {
      unawaited(aborted);
      client.close(force: true);
    }
  }

  /// Filters out non-JSON and `ping` keep-alive events BEFORE applying
  /// [idleTimeout] so an upstream/proxy sending only `ping` or empty delta
  /// frames cannot keep a stalled response alive forever.
  ///
  /// Uses [initialTimeout] (when provided) before the first meaningful content
  /// or terminal event arrives, then switches to [idleTimeout].
  static Stream<Map<String, Object?>> _watchProgressEvents(
    Stream<SseEvent> source, {
    required Duration idleTimeout,
    Duration? initialTimeout,
    required void Function() onTimeout,
  }) {
    StreamSubscription<SseEvent>? subscription;
    Timer? timer;
    var sawProgress = false;
    final progressWatch = Stopwatch()..start();
    late final StreamController<Map<String, Object?>> controller;

    Duration currentLimit() =>
        sawProgress ? idleTimeout : (initialTimeout ?? idleTimeout);

    void stopTimer() {
      timer?.cancel();
      timer = null;
    }

    void arm() {
      timer?.cancel();
      final remaining = currentLimit() - progressWatch.elapsed;
      final delay = remaining > Duration.zero
          ? remaining
          : const Duration(milliseconds: 1);
      timer = Timer(delay, () {
        final sub = subscription;
        subscription = null;
        if (sub != null) unawaited(sub.cancel().catchError((_) {}));
        onTimeout();
        if (!controller.isClosed) {
          controller
            ..addError(
              const ApiError(
                'The answer stopped coming: no data for too long',
                type: 'timeout_error',
                retryable: true,
              ),
            )
            ..close();
        }
      });
    }

    bool isMeaningfulProgress(Object? type, Map<String, Object?> json) {
      if (type == 'message_start') return false;
      if (type == 'content_block_delta') {
        final delta = json['delta'];
        if (delta is Map) {
          final text =
              delta['text'] ??
              delta['thinking'] ??
              delta['partial_json'] ??
              delta['signature'];
          return text is String && text.isNotEmpty;
        }
        return false;
      }
      return true;
    }

    controller = StreamController<Map<String, Object?>>(
      onListen: () {
        progressWatch.reset();
        arm();
        subscription = source.listen(
          (event) {
            final json = event.json;
            if (json == null) return;
            final type = json['type'] ?? event.event;
            if (type == 'ping') return;
            if (isMeaningfulProgress(type, json)) {
              sawProgress = true;
              progressWatch.reset();
              arm();
            }
            final normalized = json.containsKey('type') || type == null
                ? json
                : {...json, 'type': type};
            if (!controller.isClosed) controller.add(normalized);
          },
          onError: (Object error, StackTrace stack) {
            stopTimer();
            if (!controller.isClosed) controller.addError(error, stack);
          },
          onDone: () {
            stopTimer();
            if (!controller.isClosed) controller.close();
          },
          cancelOnError: true,
        );
      },
      onPause: () {
        stopTimer();
        subscription?.pause();
      },
      onResume: () {
        if (subscription != null && !controller.isClosed) arm();
        subscription?.resume();
      },
      onCancel: () {
        stopTimer();
        final sub = subscription;
        subscription = null;
        return sub?.cancel();
      },
    );
    return controller.stream;
  }

  /// [body] as sent: the conversation, the system prompt and the tools
  /// first, then who asks, then the rest.
  Map<String, Object?> _body(Map<String, Object?> body) {
    final out = <String, Object?>{
      for (final key in const ['model', 'messages', 'system', 'tools'])
        if (body.containsKey(key)) key: body[key],
      if (config.metadataUserId case final id?) 'metadata': {'user_id': id},
    };
    for (final MapEntry(:key, :value) in body.entries) {
      out.putIfAbsent(key, () => value);
    }
    out['stream'] = true;
    return out;
  }

  static bool _isRetryableTransportError(Object error) =>
      error is SocketException ||
      error is HttpException ||
      error is HandshakeException ||
      error is TlsException ||
      error is OSError;

  static bool _retryableType(String type) =>
      type == 'overloaded_error' ||
      type == 'api_error' ||
      type == 'rate_limit_error' ||
      type == 'timeout_error';

  static Future<String> _readBody(HttpClientResponse response) async {
    try {
      return await response
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(const Duration(seconds: 30));
    } on Object {
      return '';
    }
  }

  static ApiError _error(
    int status,
    String body,
    HttpHeaders headers,
    String? requestId,
  ) {
    String message = body.trim();
    String? type;
    try {
      final json = jsonDecode(body);
      if (json is Map && json['error'] is Map) {
        final error = json['error'] as Map;
        message = '${error['message'] ?? message}';
        type = error['type'] as String?;
      }
    } on FormatException {
      // Not JSON: the text as it came (a gateway's page, say).
    }
    if (message.isEmpty) message = 'HTTP $status';
    if (message.length > 2000) message = '${message.substring(0, 2000)}…';
    final retryAfter = switch (int.tryParse(
      headers.value('retry-after-ms') ?? '',
    )) {
      final ms? => Duration(milliseconds: ms),
      null => switch (int.tryParse(headers.value('retry-after') ?? '')) {
        final seconds? => Duration(seconds: seconds),
        null => null,
      },
    };
    final shouldRetry = headers.value('x-should-retry');
    final retryable = switch (shouldRetry) {
      'true' => true,
      'false' => false,
      _ =>
        status == 408 ||
            status == 409 ||
            status == 429 ||
            status >= 500 ||
            (type != null && _retryableType(type)),
    };
    return ApiError(
      message,
      status: status,
      type: type,
      retryable: retryable,
      retryAfter: retryAfter,
      requestId: requestId,
    );
  }

  @override
  Future<List<Map<String, Object?>>?> models() async {
    final client = _client();
    try {
      final resolvedKey = await _resolveApiKey(null);
      final models = <Map<String, Object?>>[];
      String? after;
      for (var page = 0; page < 5; page++) {
        final uri = config
            .endpoint('/v1/models')
            .replace(queryParameters: {'limit': '100', 'after_id': ?after});
        final request = await client
            .getUrl(uri)
            .timeout(const Duration(seconds: 15));
        _headers(apiKey: resolvedKey).forEach(request.headers.set);
        final response = await request.close().timeout(
          const Duration(seconds: 15),
          onTimeout: () {
            request.abort(TimeoutException('models request timed out'));
            throw TimeoutException('models request timed out');
          },
        );
        if (response.statusCode != 200) {
          await response.drain<void>().timeout(
            const Duration(seconds: 5),
            onTimeout: () {},
          );
          return models.isEmpty ? null : models;
        }
        final json = jsonDecode(await _readBody(response));
        if (json is! Map) break;
        for (final model in json['data'] as List? ?? const []) {
          if (model is Map) models.add(model.cast<String, Object?>());
        }
        if (json['has_more'] != true) break;
        after = json['last_id'] as String?;
        if (after == null) break;
      }
      return models;
    } on Object {
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
