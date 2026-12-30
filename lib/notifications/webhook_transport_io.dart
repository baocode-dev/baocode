import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../network/network_proxy_io.dart';
import '../network/tls.dart';
import 'webhook_security.dart';
import 'webhook_transport.dart';

typedef WebhookDnsLookup = Future<List<InternetAddress>> Function(String host);
typedef WebhookProxyResolver = String Function(Uri uri);
typedef WebhookHttpClientFactory = HttpClient Function();

/// Hardened `dart:io` webhook transport:
/// - Validates static URL policy and DNS results before connecting;
/// - Pins direct TCP/TLS connections to the validated [InternetAddress] via
///   [HttpClient.connectionFactory] to block DNS rebinding (TOCTOU) while
///   preserving original hostname SNI and certificate verification;
/// - Disables HTTP redirects (`followRedirects = false`);
/// - Enforces header injection validation, connect/total timeouts, and a
///   4 KB response drain ceiling.
class IoWebhookTransport implements WebhookTransport {
  IoWebhookTransport({
    WebhookDnsLookup? lookup,
    WebhookProxyResolver? findProxy,
    WebhookHttpClientFactory? clientFactory,
    Future<SecurityContext> Function()? securityContext,
  }) : _lookup = lookup ?? InternetAddress.lookup,
       _findProxy = findProxy ?? NetworkProxy.instance.findProxy,
       _clientFactory = clientFactory ?? HttpClient.new,
       _securityContext = securityContext ?? upstreamSecurityContext;

  final WebhookDnsLookup _lookup;
  final WebhookProxyResolver _findProxy;
  final WebhookHttpClientFactory _clientFactory;
  final Future<SecurityContext> Function() _securityContext;

  @override
  Future<WebhookResponse> post(WebhookRequest request) async {
    // 1. Static SSRF & scheme check.
    final validatedUri = WebhookSecurity.validateWebhookUri(
      request.uri.toString(),
      allowPrivateNetwork: request.allowPrivateNetwork,
    );

    // 2. Validate outgoing headers against CR/LF/NUL injection before opening
    //    any network socket.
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
    ).timeout(request.totalTimeout);
  }

  Future<WebhookResponse> _send(
    Uri uri,
    Map<String, String> headers,
    WebhookRequest request, {
    required bool isDirect,
    required String proxyDirective,
  }) async {
    InternetAddress? pinnedAddress;
    String? effectiveProxy;

    if (isDirect) {
      pinnedAddress = await _resolveAndValidateDirect(
        uri,
        allowPrivateNetwork: request.allowPrivateNetwork,
        timeout: request.connectTimeout,
      );
    } else {
      // Strip any trailing "; DIRECT" fallback so proxy failure cannot drop
      // down to an unpinned direct connection.
      effectiveProxy = stripDirectProxyFallback(proxyDirective);
      if (effectiveProxy.isEmpty || effectiveProxy.toUpperCase() == 'DIRECT') {
        pinnedAddress = await _resolveAndValidateDirect(
          uri,
          allowPrivateNetwork: request.allowPrivateNetwork,
          timeout: request.connectTimeout,
        );
        effectiveProxy = null;
      }
    }

    final client = _clientFactory()..connectionTimeout = request.connectTimeout;
    try {
      if (effectiveProxy != null) {
        final directive = effectiveProxy;
        client.findProxy = (_) => directive;
      } else {
        final targetHost = uri.host.toLowerCase();
        final targetScheme = uri.scheme.toLowerCase();
        final pinned = pinnedAddress!;
        client.findProxy = (_) => 'DIRECT';
        client.connectionFactory = (target, proxyHost, proxyPort) =>
            _pinnedConnect(
              target,
              proxyHost: proxyHost,
              proxyPort: proxyPort,
              expectedScheme: targetScheme,
              expectedHost: targetHost,
              pinnedAddress: pinned,
              connectTimeout: request.connectTimeout,
            );
      }

      final httpRequest = await client.postUrl(uri);
      httpRequest.followRedirects = false;
      httpRequest.maxRedirects = 0;
      for (final MapEntry(:key, :value) in headers.entries) {
        httpRequest.headers.set(key, value);
      }
      final bodyBytes = utf8.encode(request.body);
      httpRequest.contentLength = bodyBytes.length;
      httpRequest.add(bodyBytes);

      final response = await httpRequest.close();
      final statusCode = response.statusCode;
      final redirected = statusCode >= 300 && statusCode < 400;
      final truncated = await drainResponseCapped(
        response,
        maxBytes: request.maxResponseBytes,
      );
      return WebhookResponse(
        statusCode: statusCode,
        redirected: redirected,
        responseTruncated: truncated,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<InternetAddress> _resolveAndValidateDirect(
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
      return literal;
    }

    final addresses = await _lookup(normalizedHost).timeout(timeout);
    WebhookSecurity.validateResolvedAddresses(uri, [
      for (final address in addresses) address.address,
    ], allowPrivateNetwork: allowPrivateNetwork);
    return addresses.first;
  }

  Future<ConnectionTask<Socket>> _pinnedConnect(
    Uri target, {
    required String? proxyHost,
    required int? proxyPort,
    required String expectedScheme,
    required String expectedHost,
    required InternetAddress pinnedAddress,
    required Duration connectTimeout,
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

    if (expectedScheme == 'http') {
      return Socket.startConnect(pinnedAddress, port);
    }

    // Connect TCP directly to the validated IP, then upgrade to TLS using the
    // original hostname so SNI and certificate hostname verification stay intact.
    var cancelled = false;
    Socket? rawSocket;
    final secureFuture = () async {
      final socket = await Socket.connect(
        pinnedAddress,
        port,
        timeout: connectTimeout,
      );
      rawSocket = socket;
      if (cancelled) {
        socket.destroy();
        throw const SocketException('Webhook connection cancelled.');
      }
      final context = await _securityContext();
      if (cancelled) {
        socket.destroy();
        throw const SocketException('Webhook connection cancelled.');
      }
      return SecureSocket.secure(socket, host: expectedHost, context: context);
    }();
    return ConnectionTask.fromSocket(secureFuture, () {
      cancelled = true;
      rawSocket?.destroy();
    });
  }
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
/// subscription immediately if the server sends more data.
///
/// Returns `true` when the stream exceeded [maxBytes] and was truncated.
Future<bool> drainResponseCapped(
  Stream<List<int>> stream, {
  int maxBytes = WebhookRequest.defaultMaxResponseBytes,
}) async {
  var received = 0;
  var truncated = false;
  final completer = Completer<void>();
  late final StreamSubscription<List<int>> subscription;
  subscription = stream.listen(
    (chunk) {
      received += chunk.length;
      if (received > maxBytes) {
        truncated = true;
        unawaited(subscription.cancel());
        if (!completer.isCompleted) completer.complete();
      }
    },
    onError: (Object _) {
      if (!completer.isCompleted) completer.complete();
    },
    onDone: () {
      if (!completer.isCompleted) completer.complete();
    },
    cancelOnError: true,
  );
  await completer.future;
  return truncated;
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
  return 'BaoCode Desktop';
}
