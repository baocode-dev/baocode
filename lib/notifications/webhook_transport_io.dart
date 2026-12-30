import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../network/network_proxy_io.dart';
import '../network/tls.dart';
import 'webhook_security.dart';
import 'webhook_transport.dart';

typedef WebhookDnsLookup = Future<List<InternetAddress>> Function(String host);
typedef WebhookProxyResolver = String Function(Uri uri);
typedef WebhookHttpClientFactory = HttpClient Function(
  SecurityContext? context,
);

/// Hardened `dart:io` webhook transport:
/// - Validates static URL policy and DNS results on BOTH direct and proxy
///   paths (fail-closed);
/// - Forces private LAN targets (`allowPrivateNetwork == true` and all resolved
///   IPs private) onto pinned direct connections so a proxy can never send
///   plaintext `http://` to a public host;
/// - Enforces HTTPS-only and all-public local DNS resolution on proxy paths,
///   mounting [upstreamSecurityContext] (the validated public hostname is
///   passed through the user-configured HTTPS proxy so TLS SNI and certificate
///   verification succeed over the CONNECT tunnel);
/// - Pins direct TCP/TLS connections to validated [InternetAddress]es (up to
///   4 candidates for dual-stack resilience) via `Socket.startConnect`,
///   destroying late sockets/TLS handles on timeout or cancellation;
/// - Disables HTTP redirects (`followRedirects = false`, `maxRedirects = 0`);
/// - Enforces header injection validation, an active deadline timer that
///   aborts in-flight requests, completes response draining, cancels tasks,
///   destroys raw sockets, and force-closes the client, plus a 4 KB drain cap.
class IoWebhookTransport implements WebhookTransport {
  IoWebhookTransport({
    WebhookDnsLookup? lookup,
    WebhookProxyResolver? findProxy,
    WebhookHttpClientFactory? clientFactory,
    Future<SecurityContext> Function()? securityContext,
  }) : _lookup = lookup ?? InternetAddress.lookup,
       _findProxy = findProxy ?? NetworkProxy.instance.findProxy,
       _clientFactory = clientFactory ?? ((ctx) => HttpClient(context: ctx)),
       _securityContext = securityContext ?? upstreamSecurityContext;

  static const int maxPinnedAddressAttempts = 4;

  final WebhookDnsLookup _lookup;
  final WebhookProxyResolver _findProxy;
  final WebhookHttpClientFactory _clientFactory;
  final Future<SecurityContext> Function() _securityContext;

  @override
  Future<WebhookResponse> post(WebhookRequest request) async {
    // 1. Static SSRF, scheme, and port check.
    final validatedUri = WebhookSecurity.validateWebhookUri(
      request.uri.toString(),
      allowPrivateNetwork: request.allowPrivateNetwork,
    );

    // 2. Validate outgoing headers against CR/LF/NUL injection before opening
    //    any socket or DNS query.
    final validatedHeaders = <String, String>{};
    for (final MapEntry(:key, :value) in request.headers.entries) {
      WebhookSecurity.validateHeaderName(key);
      validatedHeaders[key] = WebhookSecurity.validateHeaderValue(value);
    }

    final rawDirective = _findProxy(validatedUri).trim();
    final isDirect =
        rawDirective.isEmpty || rawDirective.toUpperCase() == 'DIRECT';

    return _send(
      validatedUri,
      validatedHeaders,
      request,
      isDirect: isDirect,
      proxyDirective: rawDirective,
    );
  }

  Future<WebhookResponse> _send(
    Uri uri,
    Map<String, String> headers,
    WebhookRequest request, {
    required bool isDirect,
    required String proxyDirective,
  }) async {
    final deadline = DateTime.now().add(request.totalTimeout);
    var timedOut = false;
    final timeoutCompleter = Completer<Never>();

    HttpClient? client;
    HttpClientRequest? httpRequest;
    StreamSubscription<List<int>>? responseSub;
    void Function(Object error)? cancelDrain;
    ConnectionTask<Socket>? activeTcpTask;
    Socket? activeRawSocket;

    void abortAll([Object? reason]) {
      final tcpTask = activeTcpTask;
      activeTcpTask = null;
      tcpTask?.cancel();
      final raw = activeRawSocket;
      activeRawSocket = null;
      raw?.destroy();
      final drainAbort = cancelDrain;
      cancelDrain = null;
      if (drainAbort != null) {
        drainAbort(reason ?? TimeoutException('Webhook delivery cancelled.'));
      }
      final sub = responseSub;
      responseSub = null;
      if (sub != null) {
        unawaited(sub.cancel());
      }
      final req = httpRequest;
      httpRequest = null;
      if (req != null) {
        try {
          req.abort(reason);
        } on Object {
          // Request may already be closed or aborted.
        }
      }
      final c = client;
      client = null;
      c?.close(force: true);
    }

    final timer = Timer(request.totalTimeout, () {
      if (timedOut) return;
      timedOut = true;
      final err = TimeoutException('Webhook delivery timed out.');
      abortAll(err);
      if (!timeoutCompleter.isCompleted) {
        timeoutCompleter.completeError(err);
      }
    });

    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      if (timedOut || left <= Duration.zero) {
        throw TimeoutException('Webhook delivery timed out.');
      }
      return left;
    }

    Duration capped(Duration maxDuration) {
      final left = remaining();
      return left < maxDuration ? left : maxDuration;
    }

    Future<WebhookResponse> run() async {
      // Strip any "; DIRECT" fallback so a proxy failure cannot silently drop
      // to an unpinned direct connection.
      String? effectiveProxy;
      if (!isDirect) {
        final stripped = stripDirectProxyFallback(proxyDirective);
        if (stripped.isNotEmpty && stripped.toUpperCase() != 'DIRECT') {
          effectiveProxy = stripped;
        }
      }

      // Fail-closed DNS + IP policy check on BOTH direct AND proxy paths.
      final resolvedAddresses = await _resolveAndValidate(
        uri,
        allowPrivateNetwork: request.allowPrivateNetwork,
        timeout: capped(request.connectTimeout),
      );
      if (timedOut) {
        throw TimeoutException('Webhook delivery timed out.');
      }

      // Classify resolved addresses to enforce strict proxy/direct isolation.
      var allPrivate = true;
      var allPublic = true;
      for (final address in resolvedAddresses) {
        final ipClass = WebhookSecurity.classifyIp(address.address);
        if (ipClass == WebhookIpClass.privateAddress) {
          allPublic = false;
        } else if (ipClass == WebhookIpClass.publicAddress) {
          allPrivate = false;
        } else {
          allPrivate = false;
          allPublic = false;
        }
      }

      if (effectiveProxy != null) {
        if (request.allowPrivateNetwork && allPrivate) {
          // Rule (a): Private LAN targets NEVER route through a proxy — pin
          // them directly so a proxy cannot resolve them differently and leak
          // plaintext http:// to the public internet.
          effectiveProxy = null;
        } else {
          // Rule (b): Proxied requests MUST use https:// and resolve solely to
          // public addresses locally.
          if (uri.scheme.toLowerCase() != 'https') {
            throw const WebhookValidationException(
              WebhookUrlError.httpsRequired,
              'Proxied webhook requests must use https://.',
            );
          }
          if (!allPublic) {
            throw const WebhookValidationException(
              WebhookUrlError.privateNetworkBlocked,
              'Proxied webhook requests must resolve exclusively to public addresses.',
            );
          }
        }
      }

      final SecurityContext? context = uri.scheme.toLowerCase() == 'https'
          ? await _securityContext().timeout(remaining())
          : null;
      if (timedOut) {
        throw TimeoutException('Webhook delivery timed out.');
      }

      final activeClient = _clientFactory(context)
        ..connectionTimeout = capped(request.connectTimeout);
      client = activeClient;

      if (effectiveProxy != null) {
        // Under a user-configured HTTPS proxy, pass the already-validated
        // public hostname so TLS SNI and certificate verification succeed over
        // the CONNECT tunnel.
        final directive = effectiveProxy;
        activeClient.findProxy = (_) => directive;
      } else {
        final targetHost = uri.host.toLowerCase();
        final targetScheme = uri.scheme.toLowerCase();
        final candidates = resolvedAddresses.length > maxPinnedAddressAttempts
            ? resolvedAddresses.sublist(0, maxPinnedAddressAttempts)
            : resolvedAddresses;
        activeClient.findProxy = (_) => 'DIRECT';
        activeClient.connectionFactory = (target, proxyHost, proxyPort) =>
            _pinnedConnect(
              target,
              proxyHost: proxyHost,
              proxyPort: proxyPort,
              expectedScheme: targetScheme,
              expectedHost: targetHost,
              candidates: candidates,
              connectTimeout: request.connectTimeout,
              remainingTimeout: remaining,
              securityContext: context,
              isTimedOut: () => timedOut,
              onTcpTask: (task) {
                if (timedOut) {
                  task?.cancel();
                  activeTcpTask = null;
                } else {
                  activeTcpTask = task;
                }
              },
              onRawSocket: (socket) {
                if (timedOut) {
                  socket?.destroy();
                  activeRawSocket = null;
                } else {
                  activeRawSocket = socket;
                }
              },
            );
      }

      final req = await activeClient.postUrl(uri);
      if (timedOut) {
        try {
          req.abort(TimeoutException('Webhook delivery timed out.'));
        } on Object {
          // Already closing.
        }
        throw TimeoutException('Webhook delivery timed out.');
      }
      httpRequest = req;
      req.followRedirects = false;
      req.maxRedirects = 0;
      for (final MapEntry(:key, :value) in headers.entries) {
        req.headers.set(key, value);
      }
      final bodyBytes = utf8.encode(request.body);
      req.contentLength = bodyBytes.length;
      req.add(bodyBytes);

      final response = await req.close();
      if (timedOut) {
        throw TimeoutException('Webhook delivery timed out.');
      }
      final statusCode = response.statusCode;
      final redirected = statusCode >= 300 && statusCode < 400;
      final truncated = await drainResponseCapped(
        response,
        maxBytes: request.maxResponseBytes,
        onSubscription: (sub) {
          if (timedOut) {
            unawaited(sub.cancel());
          } else {
            responseSub = sub;
          }
        },
        onRegisterAbort: (abortFn) {
          if (timedOut) {
            abortFn(TimeoutException('Webhook delivery timed out.'));
          } else {
            cancelDrain = abortFn;
          }
        },
      );
      cancelDrain = null;
      responseSub = null;
      return WebhookResponse(
        statusCode: statusCode,
        redirected: redirected,
        responseTruncated: truncated,
      );
    }

    try {
      return await Future.any<WebhookResponse>([
        run(),
        timeoutCompleter.future,
      ]);
    } finally {
      timer.cancel();
      abortAll();
    }
  }

  Future<List<InternetAddress>> _resolveAndValidate(
    Uri uri, {
    required bool allowPrivateNetwork,
    required Duration timeout,
  }) async {
    final normalizedHost = uri.host.startsWith('[') && uri.host.endsWith(']')
        ? uri.host.substring(1, uri.host.length - 1)
        : uri.host;
    final literal = InternetAddress.tryParse(normalizedHost);
    if (literal != null) {
      WebhookSecurity.validateResolvedAddresses(uri, [
        literal.address,
      ], allowPrivateNetwork: allowPrivateNetwork);
      return [literal];
    }

    final List<InternetAddress> addresses;
    try {
      addresses = await _lookup(normalizedHost).timeout(timeout);
    } on TimeoutException {
      rethrow;
    } on Object {
      // Fail closed when DNS resolution fails (including on proxy paths).
      throw const WebhookValidationException(
        WebhookUrlError.missingHost,
        'Webhook host could not be resolved.',
      );
    }
    WebhookSecurity.validateResolvedAddresses(uri, [
      for (final address in addresses) address.address,
    ], allowPrivateNetwork: allowPrivateNetwork);
    return addresses;
  }

  Future<ConnectionTask<Socket>> _pinnedConnect(
    Uri target, {
    required String? proxyHost,
    required int? proxyPort,
    required String expectedScheme,
    required String expectedHost,
    required List<InternetAddress> candidates,
    required Duration connectTimeout,
    required Duration Function() remainingTimeout,
    required SecurityContext? securityContext,
    required bool Function() isTimedOut,
    required void Function(ConnectionTask<Socket>? task) onTcpTask,
    required void Function(Socket? socket) onRawSocket,
  }) async {
    if (proxyHost != null) {
      throw const WebhookValidationException(
        WebhookUrlError.invalidUrl,
        'Unexpected proxy route for pinned webhook connection.',
      );
    }
    if (target.scheme.toLowerCase() != expectedScheme ||
        target.host.toLowerCase() != expectedHost) {
      throw const WebhookValidationException(
        WebhookUrlError.invalidUrl,
        'Redirect or host mismatch blocked on pinned webhook connection.',
      );
    }
    final port = target.hasPort
        ? target.port
        : (expectedScheme == 'https' ? 443 : 80);

    var cancelled = false;
    ConnectionTask<Socket>? currentTcpTask;
    Socket? rawSocket;

    void cancelSocket() {
      cancelled = true;
      final task = currentTcpTask;
      currentTcpTask = null;
      onTcpTask(null);
      task?.cancel();
      final socket = rawSocket;
      rawSocket = null;
      onRawSocket(null);
      socket?.destroy();
    }

    final socketFuture = () async {
      Object? lastError;
      final attempts = math.min(candidates.length, maxPinnedAddressAttempts);
      for (var i = 0; i < attempts; i++) {
        if (cancelled || isTimedOut()) {
          throw const SocketException('Webhook connection cancelled.');
        }
        final rem = remainingTimeout();
        final perAttempt = rem < connectTimeout ? rem : connectTimeout;
        final address = candidates[i];
        ConnectionTask<Socket>? tcpTask;
        Socket? connected;
        try {
          tcpTask = await Socket.startConnect(address, port);
          currentTcpTask = tcpTask;
          onTcpTask(tcpTask);
          connected = await awaitSocketWithTimeout<Socket>(
            tcpTask.socket,
            timeout: perAttempt,
            isCancelled: () => cancelled || isTimedOut(),
            onCancel: tcpTask.cancel,
            onLateSocket: (socket) => socket.destroy(),
          );
          currentTcpTask = null;
          onTcpTask(null);
          rawSocket = connected;
          onRawSocket(connected);
          if (cancelled || isTimedOut()) {
            connected.destroy();
            rawSocket = null;
            onRawSocket(null);
            throw const SocketException('Webhook connection cancelled.');
          }
          if (expectedScheme == 'http') {
            return connected;
          }
          final tlsTimeout = remainingTimeout();
          final context =
              securityContext ?? await _securityContext().timeout(tlsTimeout);
          if (cancelled || isTimedOut()) {
            connected.destroy();
            rawSocket = null;
            onRawSocket(null);
            throw const SocketException('Webhook connection cancelled.');
          }
          // Note: dart:io's SecureSocket.secure detaches Socket._raw and
          // HttpClient.connectionFactory requires a Socket (SecureSocket._ is
          // private), so an in-progress stalled handshake cannot be aborted
          // mid-flight at the Dart API layer; awaitSocketWithTimeout enforces
          // the hard deadline and destroys any late-arriving SecureSocket,
          // while WebhookDispatcher bounds maxConcurrency to 2.
          final secureFuture = SecureSocket.secure(
            connected,
            host: expectedHost,
            context: context,
          );
          final secure = await awaitSocketWithTimeout<SecureSocket>(
            secureFuture,
            timeout: remainingTimeout(),
            isCancelled: () => cancelled || isTimedOut(),
            onLateSocket: (socket) => socket.destroy(),
          );
          if (cancelled || isTimedOut()) {
            secure.destroy();
            rawSocket = null;
            onRawSocket(null);
            throw const SocketException('Webhook connection cancelled.');
          }
          rawSocket = secure;
          onRawSocket(secure);
          return secure;
        } on TimeoutException catch (error) {
          tcpTask?.cancel();
          currentTcpTask = null;
          onTcpTask(null);
          connected?.destroy();
          rawSocket = null;
          onRawSocket(null);
          lastError = error;
          if (cancelled || isTimedOut()) rethrow;
          try {
            remainingTimeout();
          } on TimeoutException {
            rethrow;
          }
        } on HandshakeException catch (error) {
          tcpTask?.cancel();
          currentTcpTask = null;
          onTcpTask(null);
          connected?.destroy();
          rawSocket = null;
          onRawSocket(null);
          lastError = error;
          rethrow;
        } on Object catch (error) {
          tcpTask?.cancel();
          currentTcpTask = null;
          onTcpTask(null);
          connected?.destroy();
          rawSocket = null;
          onRawSocket(null);
          lastError = error;
        }
      }
      throw lastError ??
          const SocketException('Failed to connect to webhook endpoint.');
    }();

    return ConnectionTask.fromSocket(socketFuture, cancelSocket);
  }
}

/// Awaits a socket or TLS handshake future with a hard [timeout] and ensures
/// that if the underlying operation completes late after timeout or
/// cancellation, [onLateSocket] immediately destroys the leaked handle.
Future<T> awaitSocketWithTimeout<T extends Socket>(
  Future<T> future, {
  required Duration timeout,
  required bool Function() isCancelled,
  void Function()? onCancel,
  required void Function(T socket) onLateSocket,
}) {
  void safeCancel() {
    try {
      onCancel?.call();
    } on Object {
      // Best-effort cancellation must never produce an unhandled async error.
    }
  }

  void safeDestroy(T socket) {
    try {
      onLateSocket(socket);
    } on Object {
      // Best-effort cleanup must never produce an unhandled async error.
    }
  }

  final completer = Completer<T>();
  var abandoned = false;

  if (isCancelled()) {
    abandoned = true;
    safeCancel();
    future.then(safeDestroy, onError: (Object _, StackTrace _) {});
    completer.completeError(
      const SocketException('Webhook connection cancelled.'),
    );
    return completer.future;
  }

  final timer = Timer(timeout, () {
    if (completer.isCompleted) return;
    abandoned = true;
    safeCancel();
    completer.completeError(TimeoutException('Webhook connection timed out.'));
  });

  future.then(
    (socket) {
      timer.cancel();
      if (abandoned || completer.isCompleted) {
        safeDestroy(socket);
        return;
      }
      if (isCancelled()) {
        abandoned = true;
        safeDestroy(socket);
        completer.completeError(
          const SocketException('Webhook connection cancelled.'),
        );
        return;
      }
      completer.complete(socket);
    },
    onError: (Object error, StackTrace stack) {
      timer.cancel();
      if (abandoned || completer.isCompleted) return;
      completer.completeError(error, stack);
    },
  );

  return completer.future;
}

/// Removes any `DIRECT` fallback entries from a PAC/proxy directive string so
/// a proxied webhook cannot silently downgrade to an unpinned direct socket.
String stripDirectProxyFallback(String directive) {
  final parts = directive
      .split(';')
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty && part.toUpperCase() != 'DIRECT')
      .toList();
  return parts.join('; ');
}

/// Reads and discards at most [maxBytes] from [stream], cancelling the
/// subscription immediately if the server sends more data or if the caller
/// triggers the abort callback registered via [onRegisterAbort].
///
/// Returns `true` when the stream exceeded [maxBytes] and was truncated.
Future<bool> drainResponseCapped(
  Stream<List<int>> stream, {
  int maxBytes = WebhookRequest.defaultMaxResponseBytes,
  void Function(StreamSubscription<List<int>> subscription)? onSubscription,
  void Function(void Function(Object error) abort)? onRegisterAbort,
}) async {
  var received = 0;
  var truncated = false;
  final completer = Completer<bool>();
  late final StreamSubscription<List<int>> subscription;
  subscription = stream.listen(
    (chunk) {
      received += chunk.length;
      if (received > maxBytes) {
        truncated = true;
        unawaited(subscription.cancel());
        if (!completer.isCompleted) completer.complete(true);
      }
    },
    onError: (Object _) {
      if (!completer.isCompleted) completer.complete(truncated);
    },
    onDone: () {
      if (!completer.isCompleted) completer.complete(truncated);
    },
    cancelOnError: true,
  );
  onSubscription?.call(subscription);
  onRegisterAbort?.call((Object error) {
    unawaited(subscription.cancel());
    if (!completer.isCompleted) completer.completeError(error);
  });
  return completer.future;
}

WebhookTransport defaultWebhookTransport() => IoWebhookTransport();

String localDesktopName() {
  try {
    final hostname = WebhookSecurity.stripControlChars(Platform.localHostname)
        .trim();
    if (hostname.isNotEmpty) {
      return WebhookSecurity.sanitizeTitle(hostname, maxLength: 64);
    }
  } on Object {
    // Fall back to static label when hostname lookup fails.
  }
  return 'BaoCode';
}

String classifyTransportError(Object error) {
  if (error is WebhookValidationException) {
    return 'validation_error:${error.error.name}';
  }
  if (error is TimeoutException) return 'timeout';
  if (error is HandshakeException || error is TlsException) return 'tls_error';
  if (error is HttpException) return 'http_error';
  if (error is SocketException || error is OSError) return 'network_error';
  if (error is FormatException) return 'format_error';
  return 'network_error';
}
