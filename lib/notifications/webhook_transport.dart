import 'webhook_transport_stub.dart'
    if (dart.library.io) 'webhook_transport_io.dart'
    as platform;

/// Outbound HTTP request built by `WebhookDispatcher`.
class WebhookRequest {
  const WebhookRequest({
    required this.uri,
    required this.headers,
    required this.body,
    required this.allowPrivateNetwork,
    this.connectTimeout = defaultConnectTimeout,
    this.totalTimeout = defaultTotalTimeout,
    this.maxResponseBytes = defaultMaxResponseBytes,
  });

  static const Duration defaultConnectTimeout = Duration(seconds: 5);
  static const Duration defaultTotalTimeout = Duration(seconds: 10);
  static const int defaultMaxResponseBytes = 4096;

  final Uri uri;
  final Map<String, String> headers;
  final String body;
  final bool allowPrivateNetwork;
  final Duration connectTimeout;
  final Duration totalTimeout;
  final int maxResponseBytes;
}

/// Sanitized result of a webhook HTTP POST.
///
/// Intentionally omits the raw upstream response body so untrusted server text
/// never reaches logs or UI error banners.
class WebhookResponse {
  const WebhookResponse({
    required this.statusCode,
    this.redirected = false,
    this.responseTruncated = false,
  });

  final int statusCode;
  final bool redirected;
  final bool responseTruncated;

  bool get isSuccess => !redirected && statusCode >= 200 && statusCode < 300;
}

/// Pluggable HTTP transport for webhook delivery and deterministic unit tests.
abstract interface class WebhookTransport {
  Future<WebhookResponse> post(WebhookRequest request);
}

/// Platform default [WebhookTransport].
WebhookTransport defaultWebhookTransport() =>
    platform.defaultWebhookTransport();

/// Platform display name / hostname for the `desktopName` payload field.
String localDesktopName() => platform.localDesktopName();

/// Maps an arbitrary transport error to a fixed, non-sensitive category code
/// using real runtime type checks (resilient to private SDK subclasses such as
/// `_HttpException` and code obfuscation).
String classifyTransportError(Object error) =>
    platform.classifyTransportError(error);
