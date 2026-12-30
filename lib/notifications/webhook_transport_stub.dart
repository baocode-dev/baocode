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

String localDesktopName() => 'BaoCode Desktop';
