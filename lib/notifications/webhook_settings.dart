import 'attention_settings.dart';

/// Supported zero-dependency push / webhook channel presets.
enum WebhookPreset {
  generic,
  ntfy,
  serverchan,
  bark,
  gotify;

  /// Whether this preset accepts an optional auth token header
  /// (`Authorization: Bearer` for [generic]/[ntfy], `X-Gotify-Key` for
  /// [gotify]).
  ///
  /// [serverchan] and [bark] embed their key in the endpoint URL.
  bool get supportsAuthToken =>
      this == generic || this == ntfy || this == gotify;

  static WebhookPreset parse(Object? raw) => switch (raw) {
    final String name => values.firstWhere(
      (preset) => preset.name == name,
      orElse: () => generic,
    ),
    _ => generic,
  };
}

/// Event kinds delivered to a configured webhook.
enum WebhookEvent {
  interactionRequired('interaction_required'),
  turnDone('turn_done'),
  turnError('turn_error'),
  swarmDone('swarm_done'),
  swarmBlocked('swarm_blocked'),
  scheduleDone('schedule_done'),
  scheduleFailed('schedule_failed');

  const WebhookEvent(this.wireName);

  /// Stable snake_case wire identifier used in payloads and `settings.json`.
  final String wireName;

  /// Events that warrant high delivery priority on channels that support it.
  bool get isUrgent =>
      this == interactionRequired ||
      this == swarmBlocked ||
      this == turnError ||
      this == scheduleFailed;

  static WebhookEvent? parseWire(Object? raw) {
    if (raw is! String) return null;
    for (final event in values) {
      if (event.wireName == raw) return event;
    }
    return null;
  }
}

/// Non-sensitive webhook configuration kept in `settings.json`.
///
/// The endpoint URL and optional auth token are intentionally NEVER stored in
/// `settings.json`; they live exclusively in `SecretStore` under
/// [urlSecretKey] and [tokenSecretKey].
class WebhookSettings {
  const WebhookSettings({
    this.enabled = false,
    this.preset = WebhookPreset.generic,
    this.when = NotifyWhen.unfocused,
    this.events = allEvents,
    this.includeTitle = false,
    this.allowPrivateNetwork = false,
  });

  // Non-sensitive settings.json keys.
  static const enabledKey = 'notifications.webhook.enabled';
  static const presetKey = 'notifications.webhook.preset';
  static const whenKey = 'notifications.webhook.when';
  static const eventsKey = 'notifications.webhook.events';
  static const includeTitleKey = 'notifications.webhook.includeTitle';
  static const allowPrivateNetworkKey =
      'notifications.webhook.allowPrivateNetwork';

  // SecretStore-only credential keys (NEVER written to settings.json).
  static const urlSecretKey = 'notifications.webhook.url';
  static const tokenSecretKey = 'notifications.webhook.token';

  static const Set<WebhookEvent> allEvents = {
    WebhookEvent.interactionRequired,
    WebhookEvent.turnDone,
    WebhookEvent.turnError,
    WebhookEvent.swarmDone,
    WebhookEvent.swarmBlocked,
    WebhookEvent.scheduleDone,
    WebhookEvent.scheduleFailed,
  };

  static const defaults = WebhookSettings();

  final bool enabled;
  final WebhookPreset preset;
  final NotifyWhen when;
  final Set<WebhookEvent> events;
  final bool includeTitle;
  final bool allowPrivateNetwork;

  factory WebhookSettings.parse(Map<String, Object?> values) {
    final rawEvents = values[eventsKey];
    return WebhookSettings(
      enabled: switch (values[enabledKey]) {
        final bool value => value,
        _ => defaults.enabled,
      },
      preset: WebhookPreset.parse(values[presetKey]),
      when: switch (values[whenKey]) {
        'always' => NotifyWhen.always,
        _ => defaults.when,
      },
      events: rawEvents is List
          ? {for (final item in rawEvents) ?WebhookEvent.parseWire(item)}
          : defaults.events,
      includeTitle: switch (values[includeTitleKey]) {
        final bool value => value,
        _ => defaults.includeTitle,
      },
      allowPrivateNetwork: switch (values[allowPrivateNetworkKey]) {
        final bool value => value,
        _ => defaults.allowPrivateNetwork,
      },
    );
  }

  /// Whether [event] should be pushed over the webhook.
  bool notifies(WebhookEvent event) => enabled && events.contains(event);

  /// Encodes [events] for `settings.json`; returns `null` when equal to the
  /// default set (all events).
  static List<String>? encodeEvents(Set<WebhookEvent> events) =>
      events.length == allEvents.length && events.containsAll(allEvents)
      ? null
      : [
          for (final event in WebhookEvent.values)
            if (events.contains(event)) event.wireName,
        ];
}
