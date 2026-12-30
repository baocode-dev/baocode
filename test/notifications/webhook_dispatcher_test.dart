import 'dart:async';
import 'dart:convert';

import 'package:baocode/models/secret_store.dart';
import 'package:baocode/notifications/webhook_dispatcher.dart';
import 'package:baocode/notifications/webhook_settings.dart';
import 'package:baocode/notifications/webhook_transport.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingTransport implements WebhookTransport {
  final List<WebhookRequest> requests = [];
  WebhookResponse Function(WebhookRequest request)? onPost;

  @override
  Future<WebhookResponse> post(WebhookRequest request) async {
    requests.add(request);
    if (onPost != null) return onPost!(request);
    return const WebhookResponse(statusCode: 200);
  }
}

class _FailingSecretStore implements SecretStore {
  @override
  Future<String?> read(String id) =>
      Future.error(const SecretStoreException('keychain locked'));

  @override
  Future<void> write(String id, String value) =>
      Future.error(const SecretStoreException('keychain locked'));

  @override
  Future<void> delete(String id) =>
      Future.error(const SecretStoreException('keychain locked'));
}

void main() {
  test('defaults to disabled and sends nothing when off', () async {
    final transport = _RecordingTransport();
    final secrets = MemorySecretStore({
      WebhookSettings.urlSecretKey: 'https://hooks.example.com/notify',
    });
    final settings = WebhookSettings.parse(const {});
    expect(settings.enabled, isFalse);
    expect(settings.includeTitle, isFalse);
    expect(settings.allowPrivateNetwork, isFalse);
    expect(settings.preset, WebhookPreset.generic);

    final dispatcher = WebhookDispatcher(
      settings: () => settings,
      secrets: secrets,
      transport: transport,
    );
    addTearDown(dispatcher.dispose);

    dispatcher.notify(
      const WebhookMessage(
        event: WebhookEvent.turnDone,
        targetId: 's1',
        summary: 'Turn completed',
      ),
    );
    await dispatcher.drain();
    expect(transport.requests, isEmpty);
  });

  test('formats payloads and headers for all 5 presets with privacy '
      'minimization', () async {
    final fixedTime = DateTime.utc(2026, 12, 30, 8, 0, 0);
    const msg = WebhookMessage(
      event: WebhookEvent.interactionRequired,
      targetId: 'sess-1',
      sessionId: 'sess-1',
      projectPath: '/Users/alice/private/baocode',
      rawTitle: 'Refactor sk-1234567890abcdef',
      summary: 'Waiting for approval',
      timestamp: null,
    );
    final uri = Uri.parse('https://push.example.com/endpoint');

    // generic (includeTitle: false)
    final genericMin = buildWebhookRequest(
      preset: WebhookPreset.generic,
      uri: uri,
      token: 'tok-generic',
      message: msg,
      desktopName: 'MacBook',
      includeTitle: false,
      allowPrivateNetwork: false,
      timestamp: fixedTime,
    );
    expect(genericMin.headers['Authorization'], 'Bearer tok-generic');
    expect(genericMin.headers['Content-Type'], contains('application/json'));
    final genericJson = jsonDecode(genericMin.body) as Map<String, Object?>;
    expect(genericJson['event'], 'interaction_required');
    expect(genericJson['desktopName'], 'MacBook');
    expect(genericJson['project'], 'baocode');
    expect(genericJson['sessionId'], 'sess-1');
    expect(genericJson['sessionTitle'], isNull);
    expect(genericJson['summary'], 'Waiting for approval');
    expect(genericJson['timestamp'], fixedTime.toIso8601String());
    expect(genericMin.body, isNot(contains('/Users/alice')));

    // generic (includeTitle: true -> redacted)
    final genericWithTitle = buildWebhookRequest(
      preset: WebhookPreset.generic,
      uri: uri,
      token: null,
      message: msg,
      desktopName: 'MacBook',
      includeTitle: true,
      allowPrivateNetwork: false,
      timestamp: fixedTime,
    );
    final withTitleJson =
        jsonDecode(genericWithTitle.body) as Map<String, Object?>;
    expect(withTitleJson['sessionTitle'], 'Refactor [REDACTED]');
    expect(genericWithTitle.headers.containsKey('Authorization'), isFalse);

    // ntfy with non-ASCII Chinese summary
    final ntfy = buildWebhookRequest(
      preset: WebhookPreset.ntfy,
      uri: uri,
      token: 'tok-ntfy',
      message: const WebhookMessage(
        event: WebhookEvent.swarmBlocked,
        targetId: 'coord-1',
        projectPath: '/home/dev/demo',
        summary: '蜂群任务阻塞',
      ),
      desktopName: 'Studio',
      includeTitle: false,
      allowPrivateNetwork: false,
      timestamp: fixedTime,
    );
    expect(ntfy.headers['Content-Type'], 'text/plain; charset=utf-8');
    expect(ntfy.headers['Priority'], 'high');
    expect(ntfy.headers['Tags'], 'warning');
    expect(ntfy.headers['Authorization'], 'Bearer tok-ntfy');
    expect(ntfy.headers['Title'], startsWith('=?UTF-8?B?'));
    expect(RegExp(r'^[\x20-\x7E]+$').hasMatch(ntfy.headers['Title']!), isTrue);
    expect(ntfy.body, contains('蜂群任务阻塞'));
    expect(ntfy.body, contains('Project: demo'));
    expect(ntfy.body, isNot(contains('/home/dev')));

    // serverchan
    final sc = buildWebhookRequest(
      preset: WebhookPreset.serverchan,
      uri: uri,
      token: 'ignored',
      message: msg,
      desktopName: 'MacBook',
      includeTitle: false,
      allowPrivateNetwork: false,
      timestamp: fixedTime,
    );
    final scJson = jsonDecode(sc.body) as Map<String, Object?>;
    expect(scJson.keys, unorderedEquals(['title', 'desp']));
    expect(sc.headers.containsKey('Authorization'), isFalse);

    // bark
    final bark = buildWebhookRequest(
      preset: WebhookPreset.bark,
      uri: uri,
      token: null,
      message: msg,
      desktopName: 'MacBook',
      includeTitle: false,
      allowPrivateNetwork: false,
      timestamp: fixedTime,
    );
    final barkJson = jsonDecode(bark.body) as Map<String, Object?>;
    expect(barkJson['group'], 'BaoCode');
    expect(barkJson.containsKey('title'), isTrue);
    expect(barkJson.containsKey('body'), isTrue);

    // gotify
    final gotify = buildWebhookRequest(
      preset: WebhookPreset.gotify,
      uri: uri,
      token: 'gotify-key',
      message: msg,
      desktopName: 'MacBook',
      includeTitle: false,
      allowPrivateNetwork: false,
      timestamp: fixedTime,
    );
    expect(gotify.headers['X-Gotify-Key'], 'gotify-key');
    final gotifyJson = jsonDecode(gotify.body) as Map<String, Object?>;
    expect(gotifyJson['priority'], 8);
    expect(gotifyJson.containsKey('title'), isTrue);
    expect(gotifyJson.containsKey('message'), isTrue);

    final gotifyNormal = buildWebhookRequest(
      preset: WebhookPreset.gotify,
      uri: uri,
      token: null,
      message: const WebhookMessage(
        event: WebhookEvent.turnDone,
        targetId: 's2',
        summary: 'Turn completed',
      ),
      desktopName: 'MacBook',
      includeTitle: false,
      allowPrivateNetwork: false,
      timestamp: fixedTime,
    );
    expect((jsonDecode(gotifyNormal.body) as Map)['priority'], 5);
  });

  test('deduplicates within 15s, enforces 12/min cap, bounds queue, and test '
      'bypasses cooldown', () async {
    var now = DateTime.utc(2026, 12, 30, 12, 0, 0);
    final transport = _RecordingTransport();
    final secrets = MemorySecretStore({
      WebhookSettings.urlSecretKey: 'https://hooks.example.com/notify',
    });
    final dispatcher = WebhookDispatcher(
      settings: () => const WebhookSettings(enabled: true),
      secrets: secrets,
      transport: transport,
      clock: () => now,
      maxPerMinute: 12,
      maxQueueSize: 16,
      dedupeWindow: const Duration(seconds: 15),
    );
    addTearDown(dispatcher.dispose);

    // Duplicate (event, targetId) within 15s is dropped.
    dispatcher.notify(
      const WebhookMessage(
        event: WebhookEvent.turnDone,
        targetId: 's1',
        summary: 'Turn completed',
      ),
    );
    now = now.add(const Duration(seconds: 10));
    dispatcher.notify(
      const WebhookMessage(
        event: WebhookEvent.turnDone,
        targetId: 's1',
        summary: 'Turn completed',
      ),
    );
    await dispatcher.drain();
    expect(transport.requests, hasLength(1));

    // After 15s it sends again.
    now = now.add(const Duration(seconds: 6));
    dispatcher.notify(
      const WebhookMessage(
        event: WebhookEvent.turnDone,
        targetId: 's1',
        summary: 'Turn completed',
      ),
    );
    await dispatcher.drain();
    expect(transport.requests, hasLength(2));

    // Fill remaining 10 slots of the 12/min limit.
    for (var i = 0; i < 15; i++) {
      dispatcher.notify(
        WebhookMessage(
          event: WebhookEvent.turnDone,
          targetId: 'burst-$i',
          summary: 'Turn completed',
        ),
      );
    }
    await dispatcher.drain();
    expect(transport.requests, hasLength(12));

    // Test delivery bypasses global rate limit and cooldown.
    final testResult = await dispatcher.sendTest(summary: 'Test ping');
    expect(testResult.ok, isTrue);
    expect(transport.requests, hasLength(13));
    expect((jsonDecode(transport.requests.last.body) as Map)['event'], 'test');
  });

  test('drops oldest when bounded queue overflows', () async {
    final gate = Completer<WebhookResponse>();
    final slowTransport = _AsyncGateTransport(gate.future);
    final bounded = WebhookDispatcher(
      settings: () => const WebhookSettings(enabled: true),
      secrets: MemorySecretStore({
        WebhookSettings.urlSecretKey: 'https://hooks.example.com/notify',
      }),
      transport: slowTransport,
      maxConcurrency: 1,
      maxQueueSize: 2,
      maxPerMinute: 100,
    );
    addTearDown(bounded.dispose);

    for (var i = 0; i < 5; i++) {
      bounded.notify(
        WebhookMessage(
          event: WebhookEvent.scheduleDone,
          targetId: 't-$i',
          summary: 'Scheduled',
        ),
      );
    }
    await Future<void>.delayed(Duration.zero);
    // 1 in-flight + 2 queued, 2 dropped oldest.
    expect(bounded.droppedCount, greaterThanOrEqualTo(2));
    gate.complete(const WebhookResponse(statusCode: 200));
    await bounded.drain();
  });

  test('logs never leak full URL or token and SecretStoreException is reported '
      'cleanly', () async {
    const secretUrl = 'https://sctapi.ftqq.com/SCT999SUPERSECRET.send';
    const secretToken = 'tok_super_secret_xyz';
    final logs = <String>[];
    final transport = _RecordingTransport()
      ..onPost = (_) =>
          throw Exception('failed contacting $secretUrl $secretToken');

    final dispatcher = WebhookDispatcher(
      settings: () => const WebhookSettings(enabled: true),
      secrets: MemorySecretStore({
        WebhookSettings.urlSecretKey: secretUrl,
        WebhookSettings.tokenSecretKey: secretToken,
      }),
      transport: transport,
      log: logs.add,
    );
    addTearDown(dispatcher.dispose);

    final result = await dispatcher.sendTest(summary: 'Test');
    expect(result.ok, isFalse);
    expect(result.failureKind, WebhookDeliveryFailureKind.networkError);
    expect(result.safeOrigin, 'https://sctapi.ftqq.com');
    for (final line in logs) {
      expect(line, isNot(contains('SCT999SUPERSECRET')));
      expect(line, isNot(contains(secretToken)));
    }
    expect(result.detail, isNot(contains('SCT999SUPERSECRET')));
    expect(result.detail, isNot(contains(secretToken)));

    // SecretStore unavailable -> clear error, no crash.
    final brokenDispatcher = WebhookDispatcher(
      settings: () => const WebhookSettings(enabled: true),
      secrets: _FailingSecretStore(),
      transport: _RecordingTransport(),
      log: logs.add,
    );
    addTearDown(brokenDispatcher.dispose);
    final secretError = await brokenDispatcher.sendTest(summary: 'Test');
    expect(secretError.ok, isFalse);
    expect(
      secretError.failureKind,
      WebhookDeliveryFailureKind.secretStoreUnavailable,
    );
    expect(secretError.detail, 'secret_store_error');
  });

  test('omits OS hostname when includeTitle is false, drops queued events when '
      'disabled, handles clock rollback, and honors explicit empty token override', () async {
    var settings = const WebhookSettings(enabled: true, includeTitle: false);
    final transport = _RecordingTransport();
    final secrets = MemorySecretStore({
      WebhookSettings.urlSecretKey: 'https://hooks.example.com/notify',
      WebhookSettings.tokenSecretKey: 'stale_keychain_token',
    });
    var now = DateTime.utc(2026, 12, 30, 12, 0, 0);
    final dispatcher = WebhookDispatcher(
      settings: () => settings,
      secrets: secrets,
      transport: transport,
      desktopName: () => 'Alice-Private-MacBook',
      clock: () => now,
      maxConcurrency: 1,
      maxPerMinute: 2,
      dedupeWindow: const Duration(seconds: 15),
    );
    addTearDown(dispatcher.dispose);

    // Default privacy mode omits real OS hostname.
    dispatcher.notify(
      const WebhookMessage(
        event: WebhookEvent.turnDone,
        targetId: 's1',
        summary: 'Turn completed',
      ),
    );
    await dispatcher.drain();
    final payloadMin = jsonDecode(transport.requests.single.body) as Map;
    expect(payloadMin['desktopName'], 'BaoCode');
    expect(transport.requests.single.body, isNot(contains('Alice-Private')));

    // Backward clock jump clears future timestamps so throttling never locks.
    now = now.subtract(const Duration(hours: 2));
    dispatcher.notify(
      const WebhookMessage(
        event: WebhookEvent.turnDone,
        targetId: 's1',
        summary: 'Turn completed',
      ),
    );
    await dispatcher.drain();
    expect(transport.requests, hasLength(2));

    // useTokenOverride: true with null token NEVER reads stale keychain token.
    final testRes = await dispatcher.sendTest(
      summary: 'Test',
      useUrlOverride: true,
      urlOverride: 'https://hooks.example.com/notify',
      useTokenOverride: true,
      tokenOverride: null,
    );
    expect(testRes.ok, isTrue);
    expect(
      transport.requests.last.headers.containsKey('Authorization'),
      isFalse,
    );

    // Disabling webhook drops already-queued notifications before transport
    // and refunds their reserved dedupe/rate-limit slot so re-enabling delivers.
    final gate = Completer<WebhookResponse>();
    var sendCount = 0;
    final countingTransport = _CountingGateTransport(
      gate.future,
      onPost: () => sendCount++,
    );
    final gatedRefund = WebhookDispatcher(
      settings: () => settings,
      secrets: secrets,
      transport: countingTransport,
      clock: () => now,
      maxConcurrency: 1,
      maxPerMinute: 2,
      dedupeWindow: const Duration(seconds: 15),
    );
    addTearDown(gatedRefund.dispose);
    settings = const WebhookSettings(enabled: true);
    gatedRefund.notify(
      const WebhookMessage(
        event: WebhookEvent.turnDone,
        targetId: 'g1',
        summary: 'First',
      ),
    );
    gatedRefund.notify(
      const WebhookMessage(
        event: WebhookEvent.turnDone,
        targetId: 'g2',
        summary: 'Queued',
      ),
    );
    expect(gatedRefund.queuedCount, 1);
    settings = const WebhookSettings(enabled: false);
    gate.complete(const WebhookResponse(statusCode: 200));
    await gatedRefund.drain();
    expect(gatedRefund.queuedCount, 0);
    expect(sendCount, 1);

    // Re-enabling immediately delivers g2 because its dedupe/rate slot was refunded.
    settings = const WebhookSettings(enabled: true);
    gatedRefund.notify(
      const WebhookMessage(
        event: WebhookEvent.turnDone,
        targetId: 'g2',
        summary: 'Queued again',
      ),
    );
    await gatedRefund.drain();
    expect(sendCount, 2);

    // Also verify sendTest returns disabled after dispose().
    gatedRefund.dispose();
    final afterDispose = await gatedRefund.sendTest(summary: 'After dispose');
    expect(afterDispose.ok, isFalse);
    expect(afterDispose.failureKind, WebhookDeliveryFailureKind.disabled);
  });
}

class _CountingGateTransport implements WebhookTransport {
  _CountingGateTransport(this._gate, {required this.onPost});
  final Future<WebhookResponse> _gate;
  final void Function() onPost;

  @override
  Future<WebhookResponse> post(WebhookRequest request) {
    onPost();
    return _gate;
  }
}

class _AsyncGateTransport implements WebhookTransport {
  _AsyncGateTransport(this._gate);
  final Future<WebhookResponse> _gate;

  @override
  Future<WebhookResponse> post(WebhookRequest request) => _gate;
}
