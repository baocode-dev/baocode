import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../models/secret_store.dart';
import '../platform/event_log.dart';
import 'webhook_security.dart';
import 'webhook_settings.dart';
import 'webhook_transport.dart';

/// Structured, privacy-minimized notification input for [WebhookDispatcher].
///
/// Callers must NEVER pass user prompts, assistant replies, code snippets,
/// command arguments, or raw upstream error strings into this object.
class WebhookMessage {
  const WebhookMessage({
    required this.event,
    required this.targetId,
    required this.summary,
    this.sessionId,
    this.projectPath,
    this.rawTitle,
    this.timestamp,
  }) : isTest = false;

  const WebhookMessage.test({
    required this.summary,
    this.rawTitle,
    this.timestamp,
  }) : event = null,
       isTest = true,
       targetId = 'test',
       sessionId = null,
       projectPath = null;

  final WebhookEvent? event;
  final bool isTest;
  final String targetId;
  final String summary;
  final String? sessionId;
  final String? projectPath;
  final String? rawTitle;
  final DateTime? timestamp;

  String get wireEvent => isTest ? 'test' : event!.wireName;
  bool get isUrgent => !isTest && (event?.isUrgent ?? false);
}

/// Sanitized outcome of a webhook delivery attempt.
///
/// Never contains the full endpoint URL, auth token, headers, upstream
/// response body, or raw exception messages.
enum WebhookDeliveryFailureKind {
  disabled,
  missingUrl,
  secretStoreUnavailable,
  invalidUrl,
  invalidToken,
  redirectBlocked,
  httpStatus,
  networkError,
  timeout,
}

class WebhookDeliveryResult {
  const WebhookDeliveryResult({
    required this.ok,
    this.statusCode,
    this.failureKind,
    this.validationError,
    this.safeOrigin,
    this.detail,
  });

  final bool ok;
  final int? statusCode;
  final WebhookDeliveryFailureKind? failureKind;
  final WebhookUrlError? validationError;
  final String? safeOrigin;
  final String? detail;
}

/// Builds a preset-specific [WebhookRequest] from [message] and [settings].
///
/// Pure function suitable for unit testing without any network or secret store.
WebhookRequest buildWebhookRequest({
  required WebhookPreset preset,
  required Uri uri,
  required String? token,
  required WebhookMessage message,
  required String desktopName,
  required bool includeTitle,
  required bool allowPrivateNetwork,
  required DateTime timestamp,
}) {
  final project = WebhookSecurity.safeProjectName(message.projectPath);
  final sanitizedTitle = includeTitle && message.rawTitle != null
      ? WebhookSecurity.sanitizeTitle(message.rawTitle!)
      : '';
  final safeSummary = WebhookSecurity.sanitizeTitle(
    message.summary,
    maxLength: 160,
  );
  final safeDesktop = WebhookSecurity.sanitizeTitle(desktopName, maxLength: 64);
  final safeSessionId = message.sessionId == null
      ? null
      : WebhookSecurity.sanitizeTitle(message.sessionId!, maxLength: 64);

  final headline = _composeHeadline(
    summary: safeSummary,
    project: project,
    title: sanitizedTitle,
  );
  final bodyText = _composeTextBody(
    summary: safeSummary,
    project: project,
    title: sanitizedTitle,
    desktopName: safeDesktop,
  );

  final validatedToken = WebhookSecurity.validateToken(token);
  final headers = <String, String>{};
  final String body;

  switch (preset) {
    case WebhookPreset.generic:
      headers['Content-Type'] = 'application/json; charset=utf-8';
      if (validatedToken != null) {
        headers['Authorization'] = 'Bearer $validatedToken';
      }
      body = jsonEncode({
        'event': message.wireEvent,
        'desktopName': safeDesktop,
        'project': project.isEmpty ? null : project,
        'sessionId': safeSessionId,
        'sessionTitle': sanitizedTitle.isEmpty ? null : sanitizedTitle,
        'summary': safeSummary,
        'timestamp': timestamp.toUtc().toIso8601String(),
      });

    case WebhookPreset.ntfy:
      headers['Content-Type'] = 'text/plain; charset=utf-8';
      headers['Title'] = WebhookSecurity.encodeNtfyTitle(headline);
      headers['Priority'] = message.isUrgent ? 'high' : 'default';
      headers['Tags'] = _ntfyTags(message);
      if (validatedToken != null) {
        headers['Authorization'] = 'Bearer $validatedToken';
      }
      body = bodyText;

    case WebhookPreset.serverchan:
      headers['Content-Type'] = 'application/json; charset=utf-8';
      body = jsonEncode({
        'title': WebhookSecurity.sanitizeTitle(headline, maxLength: 100),
        'desp': bodyText,
      });

    case WebhookPreset.bark:
      headers['Content-Type'] = 'application/json; charset=utf-8';
      body = jsonEncode({
        'title': WebhookSecurity.sanitizeTitle(headline, maxLength: 100),
        'body': bodyText,
        'group': 'BaoCode',
      });

    case WebhookPreset.gotify:
      headers['Content-Type'] = 'application/json; charset=utf-8';
      if (validatedToken != null) {
        headers['X-Gotify-Key'] = validatedToken;
      }
      body = jsonEncode({
        'title': WebhookSecurity.sanitizeTitle(headline, maxLength: 100),
        'message': bodyText,
        'priority': message.isUrgent ? 8 : 5,
      });
  }

  // Defense-in-depth validation on every outgoing header before transport.
  for (final MapEntry(:key, :value) in headers.entries) {
    WebhookSecurity.validateHeaderName(key);
    WebhookSecurity.validateHeaderValue(value);
  }

  return WebhookRequest(
    uri: uri,
    headers: headers,
    body: body,
    allowPrivateNetwork: allowPrivateNetwork,
  );
}

String _composeHeadline({
  required String summary,
  required String project,
  required String title,
}) {
  final parts = <String>['BaoCode'];
  if (project.isNotEmpty) parts.add(project);
  parts.add(summary.isEmpty ? 'Notification' : summary);
  final joined = parts.join(' · ');
  if (title.isEmpty) return joined;
  return '$joined ($title)';
}

String _composeTextBody({
  required String summary,
  required String project,
  required String title,
  required String desktopName,
}) {
  final lines = <String>[
    summary.isEmpty ? 'Notification' : summary,
    if (project.isNotEmpty) 'Project: $project',
    if (title.isNotEmpty) 'Title: $title',
    if (desktopName.isNotEmpty) 'Host: $desktopName',
  ];
  return lines.join('\n');
}

String _ntfyTags(WebhookMessage message) {
  if (message.isTest) return 'bell';
  return switch (message.event) {
    WebhookEvent.interactionRequired => 'bell',
    WebhookEvent.swarmBlocked => 'warning',
    WebhookEvent.turnError || WebhookEvent.scheduleFailed => 'x,warning',
    WebhookEvent.turnDone ||
    WebhookEvent.swarmDone ||
    WebhookEvent.scheduleDone => 'white_check_mark',
    null => 'bell',
  };
}

class _QueuedWebhookEntry {
  const _QueuedWebhookEntry({
    required this.message,
    required this.dedupeKey,
    required this.reservedAt,
  });

  final WebhookMessage message;
  final String dedupeKey;
  final DateTime reservedAt;
}

/// Asynchronous, bounded, rate-limited, privacy-hardened webhook dispatcher.
class WebhookDispatcher {
  WebhookDispatcher({
    required this.settings,
    SecretStore? secrets,
    WebhookTransport? transport,
    DateTime Function()? clock,
    String Function()? desktopName,
    void Function(String message)? log,
    this.dedupeWindow = defaultDedupeWindow,
    this.maxPerMinute = defaultMaxPerMinute,
    this.maxQueueSize = defaultMaxQueueSize,
    this.maxConcurrency = defaultMaxConcurrency,
  }) : secrets = secrets ?? SecretStore.instance,
       transport = transport ?? defaultWebhookTransport(),
       _clock = clock ?? DateTime.now,
       _desktopName = desktopName ?? localDesktopName,
       _log = log ?? _defaultLog;

  static const String defaultPrivacyDesktopName = 'BaoCode';
  static const Duration defaultDedupeWindow = Duration(seconds: 15);
  static const int defaultMaxPerMinute = 12;
  static const int defaultMaxQueueSize = 16;
  static const int defaultMaxConcurrency = 2;

  static void _defaultLog(String message) => appEvent('webhook', message);

  final WebhookSettings Function() settings;
  final SecretStore secrets;
  final WebhookTransport transport;
  final DateTime Function() _clock;
  final String Function() _desktopName;
  final void Function(String message) _log;

  final Duration dedupeWindow;
  final int maxPerMinute;
  final int maxQueueSize;
  final int maxConcurrency;

  final Queue<_QueuedWebhookEntry> _queue = Queue<_QueuedWebhookEntry>();
  final Map<String, DateTime> _lastSentByKey = {};
  final Queue<DateTime> _recentSends = Queue<DateTime>();
  final Set<Future<void>> _inFlight = {};

  int _droppedCount = 0;
  bool _disposed = false;

  /// Number of queued notifications dropped because the bounded queue was full.
  int get droppedCount => _droppedCount;

  /// Number of notifications currently waiting in the queue.
  int get queuedCount => _queue.length;

  /// Waits until all queued and in-flight background deliveries settle.
  @visibleForTesting
  Future<void> drain() async {
    while (_queue.isNotEmpty || _inFlight.isNotEmpty) {
      if (_inFlight.isEmpty) {
        _pump();
      }
      if (_inFlight.isNotEmpty) {
        await Future.wait(List.of(_inFlight));
      }
    }
  }

  /// Enqueues [message] for asynchronous delivery without blocking the caller
  /// or throwing exceptions.
  void notify(WebhookMessage message) {
    if (_disposed) return;
    try {
      final current = settings();
      final event = message.event;
      if (event == null || !current.notifies(event)) return;

      final now = _clock();
      final dedupeKey = '${event.wireName}\x00${message.targetId}';
      _pruneHistory(now);

      final lastSent = _lastSentByKey[dedupeKey];
      if (lastSent != null && now.difference(lastSent) < dedupeWindow) {
        return;
      }

      if (_recentSends.length >= maxPerMinute) {
        _log('rate_limited (${event.wireName})');
        return;
      }

      // Reserve the dedupe and rate-limit slot when accepted into the queue
      // so bursty events within the same tick cannot flood past the cap.
      _lastSentByKey[dedupeKey] = now;
      _recentSends.addLast(now);

      if (_queue.length >= maxQueueSize) {
        final dropped = _queue.removeFirst();
        _refundReservation(dropped);
        _droppedCount++;
        _log('queue_full dropped_oldest total=$_droppedCount');
      }
      _queue.addLast(
        _QueuedWebhookEntry(
          message: message,
          dedupeKey: dedupeKey,
          reservedAt: now,
        ),
      );
      _pump();
    } on Object catch (error) {
      _log('enqueue_failed: ${classifyTransportError(error)}');
    }
  }

  void _refundReservation(_QueuedWebhookEntry entry) {
    if (_lastSentByKey[entry.dedupeKey] == entry.reservedAt) {
      _lastSentByKey.remove(entry.dedupeKey);
    }
    _recentSends.remove(entry.reservedAt);
  }

  /// Sends an immediate test notification, bypassing cooldown, global rate
  /// limit, and focus suppression.
  ///
  /// Set [useUrlOverride] / [useTokenOverride] to `true` to pass explicit
  /// values (including empty/`null` to clear) without falling back to
  /// [secrets].
  Future<WebhookDeliveryResult> sendTest({
    required String summary,
    String? title,
    WebhookPreset? presetOverride,
    String? urlOverride,
    bool useUrlOverride = false,
    String? tokenOverride,
    bool useTokenOverride = false,
    bool? allowPrivateNetworkOverride,
  }) async {
    if (_disposed) {
      return const WebhookDeliveryResult(
        ok: false,
        failureKind: WebhookDeliveryFailureKind.disabled,
      );
    }
    final current = settings();
    final preset = presetOverride ?? current.preset;
    final allowPrivate =
        allowPrivateNetworkOverride ?? current.allowPrivateNetwork;
    return _deliver(
      WebhookMessage.test(
        summary: summary,
        rawTitle: title,
        timestamp: _clock(),
      ),
      preset: preset,
      includeTitle: title != null && title.trim().isNotEmpty,
      allowPrivateNetwork: allowPrivate,
      urlOverride: urlOverride,
      useUrlOverride: useUrlOverride || urlOverride != null,
      tokenOverride: tokenOverride,
      useTokenOverride: useTokenOverride || tokenOverride != null,
    );
  }

  void _pump() {
    while (!_disposed &&
        _inFlight.length < maxConcurrency &&
        _queue.isNotEmpty) {
      final entry = _queue.removeFirst();
      final message = entry.message;
      final current = settings();
      final event = message.event;
      // Re-check enabled state and event subscription at dequeue time so
      // disabling webhooks immediately drops already-queued notifications and
      // refunds their reserved dedupe/rate-limit slot.
      if (!message.isTest && (event == null || !current.notifies(event))) {
        _refundReservation(entry);
        continue;
      }
      late final Future<void> task;
      task =
          _deliver(
                message,
                preset: current.preset,
                includeTitle: current.includeTitle,
                allowPrivateNetwork: current.allowPrivateNetwork,
                onDropped: () => _refundReservation(entry),
              )
              .catchError(
                (Object _) => const WebhookDeliveryResult(
                  ok: false,
                  failureKind: WebhookDeliveryFailureKind.networkError,
                ),
              )
              .whenComplete(() {
                _inFlight.remove(task);
                _pump();
              });
      _inFlight.add(task);
    }
  }

  Future<WebhookDeliveryResult> _deliver(
    WebhookMessage message, {
    required WebhookPreset preset,
    required bool includeTitle,
    required bool allowPrivateNetwork,
    String? urlOverride,
    bool useUrlOverride = false,
    String? tokenOverride,
    bool useTokenOverride = false,
    void Function()? onDropped,
  }) async {
    if (!message.isTest) {
      final current = settings();
      final event = message.event;
      if (_disposed || event == null || !current.notifies(event)) {
        onDropped?.call();
        return const WebhookDeliveryResult(
          ok: false,
          failureKind: WebhookDeliveryFailureKind.disabled,
        );
      }
    }

    String? rawUrl = useUrlOverride ? urlOverride : null;
    String? rawToken = useTokenOverride ? tokenOverride : null;

    try {
      if (!useUrlOverride) {
        rawUrl = await secrets.read(WebhookSettings.urlSecretKey);
      }
      if (preset.supportsAuthToken && !useTokenOverride) {
        rawToken = await secrets.read(WebhookSettings.tokenSecretKey);
      }
    } on SecretStoreException {
      _log('secret_store_error (${message.wireEvent})');
      return const WebhookDeliveryResult(
        ok: false,
        failureKind: WebhookDeliveryFailureKind.secretStoreUnavailable,
        detail: 'secret_store_error',
      );
    }

    if (rawUrl == null || rawUrl.trim().isEmpty) {
      _log('skipped (${message.wireEvent}): missing_url');
      return const WebhookDeliveryResult(
        ok: false,
        failureKind: WebhookDeliveryFailureKind.missingUrl,
      );
    }

    final Uri uri;
    try {
      uri = WebhookSecurity.validateWebhookUri(
        rawUrl,
        allowPrivateNetwork: allowPrivateNetwork,
      );
    } on WebhookValidationException catch (error) {
      _log('blocked (${message.wireEvent}): ${error.error.name}');
      return WebhookDeliveryResult(
        ok: false,
        failureKind: WebhookDeliveryFailureKind.invalidUrl,
        validationError: error.error,
        detail: error.error.name,
      );
    }

    final origin = WebhookSecurity.safeOrigin(uri);
    final effectiveDesktopName = includeTitle
        ? _desktopName()
        : defaultPrivacyDesktopName;
    final WebhookRequest request;
    try {
      request = buildWebhookRequest(
        preset: preset,
        uri: uri,
        token: preset.supportsAuthToken ? rawToken : null,
        message: message,
        desktopName: effectiveDesktopName,
        includeTitle: includeTitle,
        allowPrivateNetwork: allowPrivateNetwork,
        timestamp: message.timestamp ?? _clock(),
      );
    } on WebhookValidationException catch (error) {
      _log('blocked (${message.wireEvent}) $origin: ${error.error.name}');
      return WebhookDeliveryResult(
        ok: false,
        failureKind: WebhookDeliveryFailureKind.invalidToken,
        validationError: error.error,
        safeOrigin: origin,
        detail: error.error.name,
      );
    }

    try {
      final response = await transport.post(request);
      if (response.redirected) {
        _log(
          'failed (${message.wireEvent}) $origin: redirect_blocked '
          'status=${response.statusCode}',
        );
        return WebhookDeliveryResult(
          ok: false,
          statusCode: response.statusCode,
          failureKind: WebhookDeliveryFailureKind.redirectBlocked,
          safeOrigin: origin,
        );
      }
      if (!response.isSuccess) {
        _log(
          'failed (${message.wireEvent}) $origin: http_error '
          'status=${response.statusCode}',
        );
        return WebhookDeliveryResult(
          ok: false,
          statusCode: response.statusCode,
          failureKind: WebhookDeliveryFailureKind.httpStatus,
          safeOrigin: origin,
        );
      }
      _log(
        'delivered (${message.wireEvent}) $origin: status=${response.statusCode}',
      );
      return WebhookDeliveryResult(
        ok: true,
        statusCode: response.statusCode,
        safeOrigin: origin,
      );
    } on WebhookValidationException catch (error) {
      _log('blocked (${message.wireEvent}) $origin: ${error.error.name}');
      return WebhookDeliveryResult(
        ok: false,
        failureKind: WebhookDeliveryFailureKind.invalidUrl,
        validationError: error.error,
        safeOrigin: origin,
        detail: error.error.name,
      );
    } on TimeoutException {
      _log('failed (${message.wireEvent}) $origin: timeout');
      return WebhookDeliveryResult(
        ok: false,
        failureKind: WebhookDeliveryFailureKind.timeout,
        safeOrigin: origin,
        detail: 'timeout',
      );
    } on Object catch (error) {
      final category = classifyTransportError(error);
      _log('failed (${message.wireEvent}) $origin: $category');
      return WebhookDeliveryResult(
        ok: false,
        failureKind: WebhookDeliveryFailureKind.networkError,
        safeOrigin: origin,
        detail: category,
      );
    }
  }

  void _pruneHistory(DateTime now) {
    final minuteCutoff = now.subtract(const Duration(minutes: 1));
    // Also drop future timestamps so a backward system clock jump cannot
    // lock rate limiting or deduplication.
    _recentSends.removeWhere(
      (ts) => ts.isAfter(now) || !ts.isAfter(minuteCutoff),
    );
    final dedupeCutoff = now.subtract(dedupeWindow);
    _lastSentByKey.removeWhere(
      (_, ts) => ts.isAfter(now) || !ts.isAfter(dedupeCutoff),
    );
  }

  void dispose() {
    _disposed = true;
    _queue.clear();
  }
}
