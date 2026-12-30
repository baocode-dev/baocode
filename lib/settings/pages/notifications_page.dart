import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../ide/ide_button.dart';
import '../../ide/ide_input.dart';
import '../../ide/ide_menu.dart';
import '../../l10n/l10n.dart';
import '../../models/secret_store.dart';
import '../../notifications/attention_host.dart';
import '../../notifications/attention_settings.dart';
import '../../notifications/notification_sound.dart';
import '../../notifications/webhook_dispatcher.dart';
import '../../notifications/webhook_security.dart';
import '../../notifications/webhook_settings.dart';
import '../../notifications/webhook_transport.dart';
import '../../platform/app_platform.dart';
import '../../platform/event_log.dart';
import '../../theme/codicons.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../user_settings.dart';
import 'settings_dropdown.dart';
import 'settings_widgets.dart';

/// Settings → Notifications: when agents notify, with what sound, and the
/// tray icon (see [AttentionSettings] for the settings.json keys). A choice
/// is written at once; a default is not written.
class NotificationsSettingsPage extends StatefulWidget {
  const NotificationsSettingsPage({
    super.key,
    this.settings,
    this.host,
    this.secrets,
    this.webhookTransport,
  });

  /// settings.json; none under test, where choices are not kept.
  final UserSettings? settings;

  /// Plays a sound to hear it, and picks a sound file; the app's by
  /// default.
  final AttentionHost? host;

  /// System keychain backing webhook URL and auth token; [SecretStore.instance]
  /// by default.
  final SecretStore? secrets;

  /// HTTP transport used by the "Send test notification" button; platform
  /// default when omitted.
  final WebhookTransport? webhookTransport;

  static String presetName(BuildContext context, WebhookPreset preset) =>
      switch (preset) {
        WebhookPreset.generic => context.l10n.webhookPresetGeneric,
        WebhookPreset.ntfy => context.l10n.webhookPresetNtfy,
        WebhookPreset.serverchan => context.l10n.webhookPresetServerChan,
        WebhookPreset.bark => context.l10n.webhookPresetBark,
        WebhookPreset.gotify => context.l10n.webhookPresetGotify,
      };

  static String whenName(BuildContext context, NotifyWhen when) =>
      switch (when) {
        NotifyWhen.unfocused => context.l10n.notificationsWhenUnfocused,
        NotifyWhen.always => context.l10n.notificationsWhenAlways,
      };

  /// [sound] as the dropdown shows it.
  static String soundName(BuildContext context, String sound) {
    final l10n = context.l10n;
    if (sound == NotificationSoundValue.microwave) {
      return l10n.notificationsSoundMicrowave;
    }
    if (sound == NotificationSoundValue.manOhYeah) {
      return l10n.notificationsSoundManOhYeah;
    }
    if (sound == NotificationSoundValue.gulpGulpGulpGulp) {
      return l10n.notificationsSoundGulpGulpGulpGulp;
    }
    if (sound == NotificationSoundValue.none) {
      return l10n.notificationsSoundNone;
    }
    return NotificationSoundValue.systemName(sound) ??
        p.basenameWithoutExtension(sound);
  }

  @override
  State<NotificationsSettingsPage> createState() =>
      _NotificationsSettingsPageState();
}

class _NotificationsSettingsPageState extends State<NotificationsSettingsPage> {
  static const double _webhookFieldWidth = 260;

  AttentionHost get _host => widget.host ?? ChannelAttentionHost.instance;
  SecretStore get _secrets => widget.secrets ?? SecretStore.instance;

  /// The system's sounds, once listed.
  Map<String, String> _systemSounds = const {};

  final _urlController = TextEditingController();
  final _urlFocus = FocusNode();
  final _tokenController = TextEditingController();
  final _tokenFocus = FocusNode();

  bool _secretsLoaded = false;
  bool _secretsLoading = false;
  int _secretLoadGeneration = 0;
  bool _urlDirty = false;
  bool _tokenDirty = false;
  bool _urlCommittedDuringLoad = false;
  bool _tokenCommittedDuringLoad = false;
  bool _suppressTextTracking = false;
  String _pendingUrlText = '';
  String _pendingTokenText = '';
  bool _showToken = false;
  bool _testingWebhook = false;
  String? _savedUrl;
  String? _savedToken;
  String? _urlError;
  String? _tokenError;
  String? _secretStoreError;
  String? _testStatus;
  bool _testFailed = false;

  @override
  void initState() {
    super.initState();
    _urlFocus.addListener(_urlFocusChanged);
    _tokenFocus.addListener(_tokenFocusChanged);
    _urlController.addListener(_trackUrlText);
    _tokenController.addListener(_trackTokenText);
    unawaited(
      NotificationSound.systemSounds().then((sounds) {
        if (mounted) setState(() => _systemSounds = sounds);
      }),
    );
    final initialWebhook = WebhookSettings.parse(
      widget.settings?.values ?? const {},
    );
    if (initialWebhook.enabled) {
      unawaited(_loadWebhookSecrets());
    }
  }

  void _trackUrlText() {
    if (_suppressTextTracking) return;
    final next = _urlController.text;
    if (next != _pendingUrlText) {
      _pendingUrlText = next;
      _urlDirty = true;
    }
  }

  void _trackTokenText() {
    if (_suppressTextTracking) return;
    final next = _tokenController.text;
    if (next != _pendingTokenText) {
      _pendingTokenText = next;
      _tokenDirty = true;
    }
  }

  void _setControllerTextSilently(
    TextEditingController controller,
    String text, {
    required bool isUrl,
  }) {
    _suppressTextTracking = true;
    try {
      controller.text = text;
      if (isUrl) {
        _pendingUrlText = text;
      } else {
        _pendingTokenText = text;
      }
    } finally {
      _suppressTextTracking = false;
    }
  }

  @override
  void dispose() {
    final pendingUrl = _pendingUrlText;
    final pendingToken = _pendingTokenText;
    final urlDirty = _urlDirty;
    final tokenDirty = _tokenDirty;
    final savedUrl = _savedUrl;
    final savedToken = _savedToken;
    final webhook = _currentWebhook();
    final secrets = _secrets;

    _urlFocus.removeListener(_urlFocusChanged);
    _urlFocus.dispose();
    _urlController.removeListener(_trackUrlText);
    _urlController.dispose();
    _tokenFocus.removeListener(_tokenFocusChanged);
    _tokenFocus.dispose();
    _tokenController.removeListener(_trackTokenText);
    _tokenController.dispose();

    // Safely persist valid dirty edits that were not yet blurred before close,
    // without touching disposed controllers or widget state.
    if (urlDirty) {
      unawaited(
        _persistUrlOnDispose(
          secrets: secrets,
          raw: pendingUrl,
          savedUrl: savedUrl,
          allowPrivateNetwork: webhook.allowPrivateNetwork,
        ),
      );
    }
    if (tokenDirty && webhook.preset.supportsAuthToken) {
      unawaited(
        _persistTokenOnDispose(
          secrets: secrets,
          raw: pendingToken,
          savedToken: savedToken,
        ),
      );
    }
    super.dispose();
  }

  static Future<void> _persistUrlOnDispose({
    required SecretStore secrets,
    required String raw,
    required String? savedUrl,
    required bool allowPrivateNetwork,
  }) async {
    try {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        // Unconditionally delete when the user explicitly cleared the field,
        // even if the initial SecretStore read had not completed before close.
        await secrets.delete(WebhookSettings.urlSecretKey);
        return;
      }
      WebhookSecurity.validateWebhookUri(
        raw,
        allowPrivateNetwork: allowPrivateNetwork,
      );
      if (trimmed != (savedUrl ?? '')) {
        await secrets.write(WebhookSettings.urlSecretKey, trimmed);
      }
    } on Object catch (error) {
      appEvent(
        'webhook',
        'dispose persist url failed (${WebhookSecurity.safeErrorCategory(error)})',
      );
    }
  }

  static Future<void> _persistTokenOnDispose({
    required SecretStore secrets,
    required String raw,
    required String? savedToken,
  }) async {
    try {
      final validated = WebhookSecurity.validateToken(raw);
      if (validated == null) {
        await secrets.delete(WebhookSettings.tokenSecretKey);
        return;
      }
      if (validated != (savedToken ?? '')) {
        await secrets.write(WebhookSettings.tokenSecretKey, validated);
      }
    } on Object catch (error) {
      appEvent(
        'webhook',
        'dispose persist token failed (${WebhookSecurity.safeErrorCategory(error)})',
      );
    }
  }

  void _urlFocusChanged() {
    if (!_urlFocus.hasFocus && _urlDirty) {
      unawaited(_commitWebhookUrl(_urlController.text));
    }
  }

  void _tokenFocusChanged() {
    if (!_tokenFocus.hasFocus && _tokenDirty) {
      unawaited(_commitWebhookToken(_tokenController.text));
    }
  }

  Future<void> _loadWebhookSecrets() async {
    if (_secretsLoaded || _secretsLoading) return;
    _secretsLoading = true;
    final generation = ++_secretLoadGeneration;
    _urlCommittedDuringLoad = false;
    _tokenCommittedDuringLoad = false;
    try {
      final url = await _secrets.read(WebhookSettings.urlSecretKey);
      final token = await _secrets.read(WebhookSettings.tokenSecretKey);
      if (!mounted || generation != _secretLoadGeneration) return;
      setState(() {
        _secretsLoaded = true;
        _secretsLoading = false;
        _secretStoreError = null;
        if (!_urlDirty && !_urlCommittedDuringLoad) {
          _savedUrl = url;
          if (!_urlFocus.hasFocus || _urlController.text.isEmpty) {
            _setControllerTextSilently(_urlController, url ?? '', isUrl: true);
          }
        }
        if (!_tokenDirty && !_tokenCommittedDuringLoad) {
          _savedToken = token;
          if (!_tokenFocus.hasFocus || _tokenController.text.isEmpty) {
            _setControllerTextSilently(
              _tokenController,
              token ?? '',
              isUrl: false,
            );
          }
        }
      });
    } on SecretStoreException {
      if (!mounted || generation != _secretLoadGeneration) return;
      setState(() {
        // Leave _secretsLoaded false so subsequent retries can succeed once the
        // keychain unlocks.
        _secretsLoaded = false;
        _secretsLoading = false;
        _secretStoreError = context.l10n.webhookErrorKeychain;
      });
    }
  }

  WebhookSettings _currentWebhook() =>
      WebhookSettings.parse(widget.settings?.values ?? const {});

  String _localizedUrlError(AppLocalizations l10n, WebhookUrlError error) =>
      switch (error) {
        WebhookUrlError.empty ||
        WebhookUrlError.invalidUrl ||
        WebhookUrlError.missingHost => l10n.webhookErrorInvalidUrl,
        WebhookUrlError.controlCharacters => l10n.webhookErrorControlChars,
        WebhookUrlError.unsupportedScheme => l10n.webhookErrorUnsupportedScheme,
        WebhookUrlError.userInfoNotAllowed => l10n.webhookErrorUserInfo,
        WebhookUrlError.httpsRequired => l10n.webhookErrorHttpsRequired,
        WebhookUrlError.loopbackBlocked => l10n.webhookErrorLoopback,
        WebhookUrlError.linkLocalOrMetadataBlocked => l10n.webhookErrorMetadata,
        WebhookUrlError.reservedOrMulticastBlocked => l10n.webhookErrorReserved,
        WebhookUrlError.privateNetworkBlocked =>
          l10n.webhookErrorPrivateNetwork,
      };

  Future<bool> _commitWebhookUrl(
    String raw, {
    bool? allowPrivateNetworkOverride,
  }) async {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      if (_urlError != null && mounted) setState(() => _urlError = null);
      // If the user explicitly cleared the field (even before initial keychain
      // load completed), delete unconditionally so no stale URL stays behind.
      if (!_urlDirty && (_savedUrl ?? '').isEmpty) {
        return true;
      }
      try {
        await _secrets.delete(WebhookSettings.urlSecretKey);
        if (!mounted) return true;
        final stillEmpty = _urlController.text.trim().isEmpty;
        setState(() {
          _savedUrl = null;
          if (stillEmpty) _urlDirty = false;
          _urlCommittedDuringLoad = true;
          _urlError = null;
          _secretStoreError = null;
        });
        return true;
      } on SecretStoreException {
        if (!mounted) return false;
        setState(() => _secretStoreError = context.l10n.webhookErrorKeychain);
        return false;
      }
    }

    final allowPrivate =
        allowPrivateNetworkOverride ?? _currentWebhook().allowPrivateNetwork;
    try {
      WebhookSecurity.validateWebhookUri(
        raw,
        allowPrivateNetwork: allowPrivate,
      );
    } on WebhookValidationException catch (error) {
      if (!mounted) return false;
      setState(() {
        _urlError = _localizedUrlError(context.l10n, error.error);
      });
      return false;
    }

    if (trimmed == (_savedUrl ?? '')) {
      if (_urlController.text.trim() == trimmed) {
        _urlDirty = false;
      }
      _urlCommittedDuringLoad = true;
      if (_urlError != null && mounted) setState(() => _urlError = null);
      return true;
    }

    try {
      await _secrets.write(WebhookSettings.urlSecretKey, trimmed);
      if (!mounted) return true;
      final unchanged = _urlController.text.trim() == trimmed;
      setState(() {
        _savedUrl = trimmed;
        if (unchanged) _urlDirty = false;
        _urlCommittedDuringLoad = true;
        _urlError = null;
        _secretStoreError = null;
      });
      return true;
    } on SecretStoreException {
      if (!mounted) return false;
      setState(() {
        _secretStoreError = context.l10n.webhookErrorKeychain;
      });
      return false;
    }
  }

  Future<bool> _commitWebhookToken(String raw) async {
    final String? validated;
    try {
      validated = WebhookSecurity.validateToken(raw);
    } on WebhookValidationException catch (error) {
      if (!mounted) return false;
      setState(() {
        _tokenError = _localizedUrlError(context.l10n, error.error);
      });
      return false;
    }

    if (validated == null) {
      if (_tokenError != null && mounted) setState(() => _tokenError = null);
      // If the user explicitly cleared the field (even before initial keychain
      // load completed), delete unconditionally so no stale token stays behind.
      if (!_tokenDirty && (_savedToken ?? '').isEmpty) {
        return true;
      }
      try {
        await _secrets.delete(WebhookSettings.tokenSecretKey);
        if (!mounted) return true;
        final stillEmpty = _tokenController.text.trim().isEmpty;
        setState(() {
          _savedToken = null;
          if (stillEmpty) _tokenDirty = false;
          _tokenCommittedDuringLoad = true;
          _tokenError = null;
          _secretStoreError = null;
        });
        return true;
      } on SecretStoreException {
        if (!mounted) return false;
        setState(() => _secretStoreError = context.l10n.webhookErrorKeychain);
        return false;
      }
    }

    if (validated == (_savedToken ?? '')) {
      if (_tokenController.text.trim() == validated) {
        _tokenDirty = false;
      }
      _tokenCommittedDuringLoad = true;
      if (_tokenError != null && mounted) setState(() => _tokenError = null);
      return true;
    }

    try {
      await _secrets.write(WebhookSettings.tokenSecretKey, validated);
      if (!mounted) return true;
      final unchanged = _tokenController.text.trim() == validated;
      setState(() {
        _savedToken = validated;
        if (unchanged) _tokenDirty = false;
        _tokenCommittedDuringLoad = true;
        _tokenError = null;
        _secretStoreError = null;
      });
      return true;
    } on SecretStoreException {
      if (!mounted) return false;
      setState(() {
        _secretStoreError = context.l10n.webhookErrorKeychain;
      });
      return false;
    }
  }

  void _revalidateUrlForPolicy(bool allowPrivateNetwork) {
    final text = _urlController.text;
    if (text.trim().isEmpty) {
      if (_urlError != null && mounted) setState(() => _urlError = null);
      return;
    }
    final hadUrlError = _urlError != null;
    try {
      WebhookSecurity.validateWebhookUri(
        text,
        allowPrivateNetwork: allowPrivateNetwork,
      );
      if (hadUrlError && mounted) setState(() => _urlError = null);
      // Only auto-commit when enabling LAN access genuinely cleared a prior
      // validation error on the currently entered URL.
      if (allowPrivateNetwork &&
          hadUrlError &&
          text.trim() != (_savedUrl ?? '')) {
        unawaited(
          _commitWebhookUrl(
            text,
            allowPrivateNetworkOverride: allowPrivateNetwork,
          ),
        );
      }
    } on WebhookValidationException catch (error) {
      if (!mounted) return;
      setState(() {
        _urlError = _localizedUrlError(context.l10n, error.error);
      });
    }
  }

  Future<void> _sendWebhookTest() async {
    if (_testingWebhook) return;
    final l10n = context.l10n;
    // Always read the latest settings snapshot rather than a stale closure
    // from an earlier build().
    final latestWebhook = _currentWebhook();
    final urlText = _urlController.text;
    final tokenText = _tokenController.text;
    final trimmedUrl = urlText.trim();
    final trimmedToken = tokenText.trim();

    setState(() {
      _testingWebhook = true;
      _testStatus = null;
      _testFailed = false;
    });
    WebhookDispatcher? dispatcher;
    try {
      final urlOk = await _commitWebhookUrl(
        urlText,
        allowPrivateNetworkOverride: latestWebhook.allowPrivateNetwork,
      );
      if (!urlOk) {
        if (!mounted) return;
        setState(() {
          _testFailed = true;
          _testStatus = _secretStoreError ?? _urlError;
        });
        return;
      }
      if (latestWebhook.preset.supportsAuthToken) {
        final tokenOk = await _commitWebhookToken(tokenText);
        if (!tokenOk) {
          if (!mounted) return;
          setState(() {
            _testFailed = true;
            _testStatus = _secretStoreError ?? _tokenError;
          });
          return;
        }
      }
      if (!mounted) return;
      dispatcher = WebhookDispatcher(
        settings: _currentWebhook,
        secrets: _secrets,
        transport: widget.webhookTransport,
      );
      final result = await dispatcher.sendTest(
        summary: l10n.webhookTestSummary,
        presetOverride: latestWebhook.preset,
        useUrlOverride: true,
        urlOverride: trimmedUrl,
        useTokenOverride: true,
        tokenOverride:
            latestWebhook.preset.supportsAuthToken && trimmedToken.isNotEmpty
            ? trimmedToken
            : null,
        allowPrivateNetworkOverride: latestWebhook.allowPrivateNetwork,
      );
      if (!mounted) return;
      final message = result.ok
          ? l10n.webhookTestSuccess(result.statusCode ?? 200)
          : _localizedTestFailure(l10n, result);
      setState(() {
        _testFailed = !result.ok;
        _testStatus = message;
      });
    } finally {
      dispatcher?.dispose();
      if (mounted) {
        setState(() => _testingWebhook = false);
      }
    }
  }

  String _localizedTestFailure(
    AppLocalizations l10n,
    WebhookDeliveryResult result,
  ) => switch (result.failureKind) {
    WebhookDeliveryFailureKind.missingUrl => l10n.webhookTestFailedMissingUrl,
    WebhookDeliveryFailureKind.secretStoreUnavailable =>
      l10n.webhookErrorKeychain,
    WebhookDeliveryFailureKind.invalidUrl ||
    WebhookDeliveryFailureKind.invalidToken =>
      result.validationError != null
          ? _localizedUrlError(l10n, result.validationError!)
          : l10n.webhookErrorInvalidUrl,
    WebhookDeliveryFailureKind.redirectBlocked =>
      l10n.webhookTestFailedRedirect(result.statusCode ?? 302),
    WebhookDeliveryFailureKind.httpStatus => l10n.webhookTestFailedHttp(
      result.statusCode ?? 0,
    ),
    WebhookDeliveryFailureKind.timeout => l10n.webhookTestFailedTimeout,
    WebhookDeliveryFailureKind.disabled ||
    WebhookDeliveryFailureKind.networkError ||
    null => l10n.webhookTestFailedNetwork,
  };

  void _write(String key, Object? value) {
    final settings = widget.settings;
    if (settings == null) return;
    unawaited(
      settings.update(key, value).catchError((Object error) {
        // A settings file that does not parse is left as it is; its error
        // is shown.
        debugPrint('$key not kept: $error');
      }),
    );
  }

  void _setSound(String sound) {
    _write(
      AttentionSettings.soundKey,
      sound == AttentionSettings.defaults.sound ? null : sound,
    );
    unawaited(NotificationSound.play(_host, sound));
  }

  Future<void> _chooseSound() async {
    final path = await _host.pickSound();
    if (path != null) _setSound(path);
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    return ListenableBuilder(
      listenable: settings ?? Listenable.merge(const []),
      builder: (context, _) {
        final values = settings?.values ?? const {};
        return _page(
          context,
          AttentionSettings.parse(values),
          WebhookSettings.parse(values),
        );
      },
    );
  }

  Widget _page(
    BuildContext context,
    AttentionSettings current,
    WebhookSettings webhook,
  ) {
    final l10n = context.l10n;
    final whenName = NotificationsSettingsPage.whenName(context, current.when);
    final soundName = NotificationsSettingsPage.soundName(
      context,
      current.sound,
    );
    final enabled = current.enabled;
    return SettingsPage(
      title: l10n.notificationsSettingsTitle,
      children: [
        SettingsCard(
          children: [
            SettingsSwitchRow(
              label: l10n.notificationsEnabled,
              description: l10n.notificationsEnabledDescription,
              value: enabled,
              onChanged: (value) =>
                  _write(AttentionSettings.enabledKey, value ? null : false),
            ),
          ],
        ),
        SettingsGroup(
          title: l10n.notificationsEvents,
          children: [
            for (final (event, label, detail) in [
              (
                AttentionEvent.needsInput,
                l10n.notificationsEventNeedsInput,
                l10n.notificationsEventNeedsInputDetail,
              ),
              (
                AttentionEvent.finished,
                l10n.notificationsEventFinished,
                l10n.notificationsEventFinishedDetail,
              ),
            ])
              SettingsSwitchRow(
                label: label,
                description: detail,
                value: current.events.contains(event),
                enabled: enabled,
                onChanged: (value) => _write(
                  AttentionSettings.eventsKey,
                  AttentionSettings.encodeEvents(
                    value
                        ? {...current.events, event}
                        : ({...current.events}..remove(event)),
                  ),
                ),
              ),
            SettingsRow(
              label: l10n.notificationsWhen,
              description: l10n.notificationsWhenDescription,
              trailing: SettingsDropdown(
                current: whenName,
                semanticLabel: l10n.notificationsWhenLabel(whenName),
                entries: () => [
                  for (final when in NotifyWhen.values)
                    IdeMenuAction(
                      NotificationsSettingsPage.whenName(context, when),
                      checked: when == current.when,
                      onSelected: () => _write(
                        AttentionSettings.whenKey,
                        when == AttentionSettings.defaults.when
                            ? null
                            : when.name,
                      ),
                    ),
                ],
              ),
            ),
            SettingsRow(
              label: l10n.notificationsSound,
              trailing: SettingsButtons(
                children: [
                  SettingsDropdown(
                    current: soundName,
                    semanticLabel: l10n.notificationsSoundLabel(soundName),
                    entries: () => _soundEntries(context, current.sound),
                  ),
                  IdeButton(
                    label: l10n.notificationsSoundPlay,
                    icon: Codicons.play,
                    secondary: true,
                    onPressed: current.sound == NotificationSoundValue.none
                        ? null
                        : () => unawaited(
                            NotificationSound.play(_host, current.sound),
                          ),
                  ),
                ],
              ),
            ),
          ],
        ),
        _webhookSection(context, webhook),
        if (AppPlatform.isMacOS || AppPlatform.isWindows)
          SettingsGroup(
            title: l10n.traySettings,
            children: [
              SettingsSwitchRow(
                label: AppPlatform.isWindows
                    ? l10n.trayEnabledWindows
                    : l10n.trayEnabledMacOS,
                description: l10n.trayEnabledDescription,
                value: current.tray,
                onChanged: (value) =>
                    _write(AttentionSettings.trayKey, value ? null : false),
              ),
            ],
          ),
      ],
    );
  }

  Widget _webhookSection(BuildContext context, WebhookSettings webhook) {
    final l10n = context.l10n;
    final presetName = NotificationsSettingsPage.presetName(
      context,
      webhook.preset,
    );
    final whenName = NotificationsSettingsPage.whenName(context, webhook.when);
    final errorColor = themeColors['errorForeground'];

    Widget eventGroupRow({
      required String label,
      required String detail,
      required List<WebhookEvent> events,
    }) {
      final enabled = events.every(webhook.events.contains);
      return SettingsSwitchRow(
        label: label,
        description: detail,
        value: enabled,
        onChanged: (value) {
          final next = {...webhook.events};
          if (value) {
            next.addAll(events);
          } else {
            next.removeAll(events);
          }
          _write(WebhookSettings.eventsKey, WebhookSettings.encodeEvents(next));
        },
      );
    }

    return SettingsCard(
      children: [
        SettingsSwitchRow(
          label: l10n.webhookEnabled,
          description: l10n.webhookEnabledDescription,
          value: webhook.enabled,
          onChanged: (value) {
            _write(WebhookSettings.enabledKey, value ? true : null);
            if (value) {
              unawaited(_loadWebhookSecrets());
            } else if (_testStatus != null) {
              setState(() => _testStatus = null);
            }
          },
        ),
        if (webhook.enabled) ...[
          SettingsRow(
            label: l10n.webhookPreset,
            trailing: SettingsDropdown(
              current: presetName,
              semanticLabel: l10n.webhookPresetLabel(presetName),
              entries: () => [
                for (final preset in WebhookPreset.values)
                  IdeMenuAction(
                    NotificationsSettingsPage.presetName(context, preset),
                    checked: preset == webhook.preset,
                    onSelected: () => _write(
                      WebhookSettings.presetKey,
                      preset == WebhookSettings.defaults.preset
                          ? null
                          : preset.name,
                    ),
                  ),
              ],
            ),
          ),
          SettingsRow(
            label: l10n.webhookUrl,
            description: l10n.webhookUrlDescription,
            below: [
              if (_secretStoreError ?? _urlError case final message?)
                Text(
                  message,
                  style: SettingsText.description.copyWith(color: errorColor),
                ),
            ],
            trailing: SizedBox(
              width: _webhookFieldWidth,
              child: IdeInputBox(
                controller: _urlController,
                focusNode: _urlFocus,
                placeholder: l10n.webhookUrlHint,
                semanticsLabel: l10n.webhookUrl,
                onChanged: (_) {
                  if (_urlError != null) setState(() => _urlError = null);
                },
                onSubmitted: (text) => unawaited(_commitWebhookUrl(text)),
              ),
            ),
          ),
          if (webhook.preset.supportsAuthToken)
            SettingsRow(
              label: l10n.webhookToken,
              description: l10n.webhookTokenDescription,
              below: [
                if (_tokenError case final message?)
                  Text(
                    message,
                    style: SettingsText.description.copyWith(color: errorColor),
                  ),
              ],
              trailing: SizedBox(
                width: _webhookFieldWidth,
                child: IdeInputBox(
                  controller: _tokenController,
                  focusNode: _tokenFocus,
                  placeholder: l10n.webhookTokenHint,
                  semanticsLabel: l10n.webhookToken,
                  obscureText: !_showToken,
                  toggles: [
                    IdeInputToggle(
                      icon: _showToken ? Codicons.eyeClosed : Codicons.eye,
                      tooltip: _showToken
                          ? l10n.webhookTokenHide
                          : l10n.webhookTokenShow,
                      checked: false,
                      onChanged: (_) =>
                          setState(() => _showToken = !_showToken),
                    ),
                  ],
                  onChanged: (_) {
                    if (_tokenError != null) setState(() => _tokenError = null);
                  },
                  onSubmitted: (text) => unawaited(_commitWebhookToken(text)),
                ),
              ),
            ),
          SettingsRow(
            label: l10n.webhookWhen,
            trailing: SettingsDropdown(
              current: whenName,
              semanticLabel: l10n.webhookWhenLabel(whenName),
              entries: () => [
                for (final when in NotifyWhen.values)
                  IdeMenuAction(
                    NotificationsSettingsPage.whenName(context, when),
                    checked: when == webhook.when,
                    onSelected: () => _write(
                      WebhookSettings.whenKey,
                      when == WebhookSettings.defaults.when ? null : when.name,
                    ),
                  ),
              ],
            ),
          ),
          eventGroupRow(
            label: l10n.webhookEventInteraction,
            detail: l10n.webhookEventInteractionDetail,
            events: const [WebhookEvent.interactionRequired],
          ),
          eventGroupRow(
            label: l10n.webhookEventTurn,
            detail: l10n.webhookEventTurnDetail,
            events: const [WebhookEvent.turnDone, WebhookEvent.turnError],
          ),
          eventGroupRow(
            label: l10n.webhookEventSwarm,
            detail: l10n.webhookEventSwarmDetail,
            events: const [WebhookEvent.swarmDone, WebhookEvent.swarmBlocked],
          ),
          eventGroupRow(
            label: l10n.webhookEventSchedule,
            detail: l10n.webhookEventScheduleDetail,
            events: const [
              WebhookEvent.scheduleDone,
              WebhookEvent.scheduleFailed,
            ],
          ),
          SettingsSwitchRow(
            label: l10n.webhookIncludeTitle,
            description: l10n.webhookIncludeTitleDescription,
            value: webhook.includeTitle,
            onChanged: (value) =>
                _write(WebhookSettings.includeTitleKey, value ? true : null),
          ),
          SettingsSwitchRow(
            label: l10n.webhookAllowPrivateNetwork,
            description: l10n.webhookAllowPrivateNetworkDescription,
            value: webhook.allowPrivateNetwork,
            onChanged: (value) {
              _write(
                WebhookSettings.allowPrivateNetworkKey,
                value ? true : null,
              );
              if (value && !_secretsLoaded && !_secretsLoading) {
                unawaited(_loadWebhookSecrets());
              }
              _revalidateUrlForPolicy(value);
            },
          ),
          SettingsRow(
            label: l10n.webhookTest,
            description: _testFailed ? null : _testStatus,
            below: [
              if (_testFailed && _testStatus != null)
                Text(
                  _testStatus!,
                  style: SettingsText.description.copyWith(color: errorColor),
                ),
            ],
            trailing: IdeButton(
              label: l10n.webhookTestButton,
              icon: Codicons.send,
              secondary: true,
              spinning: _testingWebhook,
              onPressed: _testingWebhook
                  ? null
                  : () => unawaited(_sendWebhookTest()),
            ),
          ),
        ],
      ],
    );
  }

  List<IdeMenuEntry> _soundEntries(BuildContext context, String current) {
    final l10n = context.l10n;
    IdeMenuAction choice(String label, String sound) => IdeMenuAction(
      label,
      checked: sound == current,
      onSelected: () => _setSound(sound),
    );
    return [
      choice(
        l10n.notificationsSoundMicrowave,
        NotificationSoundValue.microwave,
      ),
      choice(
        l10n.notificationsSoundManOhYeah,
        NotificationSoundValue.manOhYeah,
      ),
      choice(
        l10n.notificationsSoundGulpGulpGulpGulp,
        NotificationSoundValue.gulpGulpGulpGulp,
      ),
      choice(l10n.notificationsSoundNone, NotificationSoundValue.none),
      if (_systemSounds.isNotEmpty) const IdeMenuSeparator(),
      for (final name in _systemSounds.keys)
        choice(name, NotificationSoundValue.system(name)),
      const IdeMenuSeparator(),
      if (NotificationSoundValue.isFile(current))
        choice(p.basename(current), current),
      IdeMenuAction(
        l10n.notificationsSoundChoose,
        onSelected: () => unawaited(_chooseSound()),
      ),
    ];
  }
}
