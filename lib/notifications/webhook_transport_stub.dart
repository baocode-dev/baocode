import 'dart:async';

import 'webhook_security.dart';
import 'webhook_transport.dart';

class _StubWebhookTransport implements WebhookTransport {
  const _StubWebhookTransport();

  @override
  Future<WebhookResponse> post(WebhookRequest request) =>
      throw UnsupportedError(
        'Webhook delivery is not supported on this platform.',
      );
}

WebhookTransport defaultWebhookTransport() => const _StubWebhookTransport();

String localDesktopName() => 'BaoCode';

String classifyTransportError(Object error) {
  if (error is WebhookValidationException) {
    return 'validation_error:${error.error.name}';
  }
  if (error is TimeoutException) return 'timeout';
  if (error is FormatException) return 'format_error';
  return 'network_error';
}
