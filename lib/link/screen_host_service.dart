import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_link/bao_link.dart';
import 'package:bao_link/v3.dart';
import 'package:bao_screen/bao_screen.dart';
import 'package:flutter/foundation.dart';

import 'virtual_display_manager.dart';

/// Localized default strings displayed on native privacy screen overlays.
@immutable
class PrivacyScreenOverlayStrings {
  const PrivacyScreenOverlayStrings({
    required this.defaultTitle,
    required this.defaultSubtitle,
    required this.escapeHint,
    required this.previewEscapeHint,
  });

  static const english = PrivacyScreenOverlayStrings(
    defaultTitle: 'Privacy Screen Active',
    defaultSubtitle: 'Remote session in progress — local screen is hidden',
    escapeHint: 'Press Esc 3× or Ctrl+Option+P to exit privacy screen',
    previewEscapeHint: 'Click anywhere or press Esc to close preview',
  );

  final String defaultTitle;
  final String defaultSubtitle;
  final String escapeHint;
  final String previewEscapeHint;
}

/// Visible desktop status indicator while a paired phone is viewing or
/// controlling this computer's screen.
@immutable
class RemoteScreenSessionBanner {
  const RemoteScreenSessionBanner({
    required this.deviceId,
    required this.deviceName,
    required this.controlling,
    required this.displayName,
    this.privacyScreenActive = false,
    this.privacyScreenSupported = false,
  });

  final String deviceId;
  final String deviceName;
  final bool controlling;
  final String displayName;
  final bool privacyScreenActive;
  final bool privacyScreenSupported;

  RemoteScreenSessionBanner copyWith({
    String? deviceId,
    String? deviceName,
    bool? controlling,
    String? displayName,
    bool? privacyScreenActive,
    bool? privacyScreenSupported,
  }) => RemoteScreenSessionBanner(
    deviceId: deviceId ?? this.deviceId,
    deviceName: deviceName ?? this.deviceName,
    controlling: controlling ?? this.controlling,
    displayName: displayName ?? this.displayName,
    privacyScreenActive: privacyScreenActive ?? this.privacyScreenActive,
    privacyScreenSupported:
        privacyScreenSupported ?? this.privacyScreenSupported,
  );

  @override
  bool operator ==(Object other) =>
      other is RemoteScreenSessionBanner &&
      other.deviceId == deviceId &&
      other.deviceName == deviceName &&
      other.controlling == controlling &&
      other.displayName == displayName &&
      other.privacyScreenActive == privacyScreenActive &&
      other.privacyScreenSupported == privacyScreenSupported;

  @override
  int get hashCode => Object.hash(
    deviceId,
    deviceName,
    controlling,
    displayName,
    privacyScreenActive,
    privacyScreenSupported,
  );

  @override
  String toString() =>
      'RemoteScreenSessionBanner(deviceId: $deviceId, deviceName: $deviceName, '
      'controlling: $controlling, displayName: $displayName, '
      'privacyScreenActive: $privacyScreenActive)';
}

/// QUIC send-stream priority levels aligned with `IrohStreamPriority` so video
/// frames stay below interactive control traffic without coupling
/// `ScreenHostService` directly to `bao_iroh`.
abstract final class ScreenStreamPriority {
  static const int control = 100;
  static const int interactive = 50;
  static const int video = -50;

  /// Alias matching Protocol v3 media priority (`QUIC_PRIORITY_LOW` = `-50`).
  static const int media = video;
}

/// Optional transport hook allowing the host to apply a send-stream priority
/// once `LinkChannel` exposes priority controls.
typedef ScreenStreamPrioritySetter = void Function(
  LinkChannel channel,
  int priority,
);

/// Optional transport hook invoked when a screen session starts with a
/// separate high-priority control/input channel so mouse/keyboard events and
/// status packets are never head-of-line blocked by video frames.
typedef ScreenInputChannelOpener = Future<LinkChannel?> Function(
  LinkPeer peer,
  LinkChannel videoChannel,
);

/// Manages the desktop end of remote screen preview and control sessions over
/// [LinkChannel], backed by [BaoScreenHost].
///
/// Enforces desktop privacy toggles ([allowView], [allowControl]), OS-level
/// screen/input permissions, single active session ownership, closed-loop
/// `FrameAck` backpressure, and dynamic rate/path adaptation.
class ScreenHostService extends ChangeNotifier {
  ScreenHostService({
    BaoScreenHost? host,
    VirtualDisplayDriverFetcher? driverFetcher,
    this.virtualDisplayPollInterval = const Duration(milliseconds: 250),
    this.virtualDisplayReadyTimeout = const Duration(seconds: 4),
    this.virtualDisplayIdleDisableDelay = const Duration(seconds: 2),
    this.resolutionSettleDelay = const Duration(milliseconds: 250),
    this.maxInFlightFrames = 2,
    this.idrSafeInFlight = 1,
    this.idrCooldown = const Duration(milliseconds: 1500),
    this.onApplyStreamPriority,
    this.onOpenInputChannel,
    this.rateClockMs,
  }) : _host = host,
       _ownsHost = host == null,
       _driverFetcher = driverFetcher ?? VirtualDisplayDriverFetcher() {
    if (host != null) {
      _subscribePermissions(host);
    }
  }

  BaoScreenHost? _host;
  BaoScreenHost? _subscribedHost;
  StreamSubscription<ScreenPermissions>? _permissionsSub;
  StreamSubscription<void>? _privacyDismissedSub;
  final bool _ownsHost;
  final VirtualDisplayDriverFetcher _driverFetcher;
  final Duration virtualDisplayPollInterval;
  final Duration virtualDisplayReadyTimeout;
  final Duration virtualDisplayIdleDisableDelay;
  final Duration resolutionSettleDelay;

  /// Hard cap on end-to-end unacknowledged frames once `FrameAck` is active.
  final int maxInFlightFrames;

  /// Maximum `inFlightFrames` allowed when emitting a recovery IDR keyframe.
  final int idrSafeInFlight;

  /// Backoff cooldown between recovery IDR requests.
  final Duration idrCooldown;

  /// Optional callback invoked when a screen session starts so the transport
  /// layer can lower the video channel below control/interactive traffic.
  final ScreenStreamPrioritySetter? onApplyStreamPriority;

  /// Optional callback returning a dedicated high-priority input/control
  /// channel separated from the low-priority video stream.
  final ScreenInputChannelOpener? onOpenInputChannel;

  /// Applies Protocol v3 QUIC stream priorities for separated video (`-50`)
  /// and interactive control/input (`+50`) streams.
  static void applyV3StreamPriorities({
    required void Function(int priority) setVideoPriority,
    void Function(int priority)? setInputPriority,
  }) {
    setVideoPriority(ScreenStreamPriority.media);
    setInputPriority?.call(ScreenStreamPriority.interactive);
  }

  /// Optional monotonic millisecond clock for deterministic rate-controller
  /// tests.
  final int Function()? rateClockMs;

  /// Optional provider of localized strings for native privacy screen overlays.
  PrivacyScreenOverlayStrings Function()? privacyScreenStrings;

  bool _allowView = false;
  bool _allowControl = false;
  bool _autoVirtualDisplay = true;
  bool _privacyScreenEnabled = true;
  PrivacyScreenConfig _privacyScreenConfig = PrivacyScreenConfig.defaults;
  bool? _privacyScreenSupported;
  bool _privacyScreenActive = false;
  bool _privacyScreenPreviewing = false;
  bool _autoPromptedScreen = false;
  bool _autoPromptedInput = false;
  ScreenPermissions? _permissions;
  VirtualDisplayStatus? _virtualDisplayStatus;
  bool _virtualDisplayBusy = false;
  String? _virtualDisplayError;
  bool _virtualDisplayOwned = false;
  bool _virtualDisplayActivating = false;
  Timer? _virtualDisplayDisableTimer;
  final Map<int, ({int width, int height})> _savedResolutions = {};
  bool _disposed = false;
  int _generation = 0;

  _ActiveScreenSession? _activeSession;

  final ValueNotifier<RemoteScreenSessionBanner?> _activeBanner = ValueNotifier(
    null,
  );

  /// Whether paired devices are allowed to view this desktop's screen.
  bool get allowView => _allowView;

  /// Whether paired devices are allowed to inject mouse and keyboard input
  /// (requires [allowView]).
  bool get allowControl => _allowView && _allowControl;

  /// Whether BaoCode should automatically enable an installed headless virtual
  /// display when a remote screen request finds 0 displays and disable it once
  /// the session ends.
  bool get autoVirtualDisplay => _autoVirtualDisplay;

  /// Whether the desktop physical monitor privacy screen is enabled by default
  /// whenever a remote screen session starts.
  bool get privacyScreenEnabled => _privacyScreenEnabled;

  /// Custom appearance configuration for the privacy screen.
  PrivacyScreenConfig get privacyScreenConfig => _privacyScreenConfig;

  /// Whether this host platform supports hiding local privacy overlays from
  /// remote screen capture (defaults to false until queried).
  bool get privacyScreenSupported => _privacyScreenSupported ?? false;

  /// Whether the local privacy screen overlay is currently displayed on screen.
  bool get privacyScreenActive => _privacyScreenActive;

  /// Whether the privacy screen is currently being previewed locally.
  bool get privacyScreenPreviewing => _privacyScreenPreviewing;

  /// Last queried Windows virtual display driver status, or null before
  /// [refreshVirtualDisplayStatus] runs.
  VirtualDisplayStatus? get virtualDisplayStatus => _virtualDisplayStatus;

  /// Whether a virtual display install/uninstall operation is in progress.
  bool get virtualDisplayBusy => _virtualDisplayBusy;

  /// Error message from the most recent virtual display install/uninstall.
  String? get virtualDisplayError => _virtualDisplayError;

  /// Whether the current virtual display was enabled automatically by BaoCode.
  bool get virtualDisplayOwned => _virtualDisplayOwned;

  /// Last checked OS permissions, or null before [refreshPermissions] runs.
  ScreenPermissions? get permissions => _permissions;

  /// Whether a remote screen stream is currently active.
  bool get isActive => _activeSession != null;

  /// Current top-banner state for the desktop window, or null when idle.
  ValueListenable<RemoteScreenSessionBanner?> get activeBanner => _activeBanner;

  BaoScreenHost? _ensureHost() {
    if (_disposed) return null;
    var host = _host;
    if (host == null) {
      try {
        host = _host = MethodChannelBaoScreenHost();
      } on FlutterError {
        // Pure Dart unit tests without an initialized ServicesBinding.
        return null;
      } on StateError {
        return null;
      }
    }
    _subscribePermissions(host);
    return host;
  }

  void _subscribePermissions(BaoScreenHost host) {
    if (identical(_subscribedHost, host)) return;
    unawaited(_permissionsSub?.cancel());
    unawaited(_privacyDismissedSub?.cancel());
    _subscribedHost = host;
    _permissionsSub = host.permissionsChanged.listen(
      _applyPermissions,
      onError: (Object _) {},
    );
    _privacyDismissedSub = host.privacyScreenDismissed.listen(
      (_) => _onPrivacyScreenDismissed(),
      onError: (Object _) {},
    );
  }

  void _onPrivacyScreenDismissed() {
    if (_disposed) return;
    final wasActive = _privacyScreenActive || _privacyScreenPreviewing;
    _privacyScreenActive = false;
    _privacyScreenPreviewing = false;
    if (!wasActive) return;
    if (_activeSession case final session?) {
      _syncBanner(session);
      session.sendStatus();
    }
    _notify();
  }

  void _applyPermissions(ScreenPermissions next) {
    if (_disposed) return;
    if (next.screen) _autoPromptedScreen = false;
    if (next.input) _autoPromptedInput = false;
    final changed = _permissions != next;
    _permissions = next;
    if (changed) {
      _activeSession?.onPermissionsOrPolicyChanged();
      _notify();
    }
  }

  /// Updates [allowView] and/or [allowControl].
  ///
  /// Disabling viewing also disables control and immediately tears down any
  /// active stream. Changing control permission while streaming immediately
  /// updates the banner and pushes a [StatusJsonPacket] to the connected peer.
  void configure({
    bool? allowView,
    bool? allowControl,
    bool? autoVirtualDisplay,
    bool? privacyScreenEnabled,
    PrivacyScreenConfig? privacyScreenConfig,
  }) {
    final prevView = _allowView;
    final prevControl = this.allowControl;
    final prevAutoVdd = _autoVirtualDisplay;
    final prevPrivacyEnabled = _privacyScreenEnabled;
    final prevPrivacyConfig = _privacyScreenConfig;

    if (allowView != null) {
      _allowView = allowView;
      if (!_allowView) {
        _allowControl = false;
        _autoPromptedScreen = false;
        _autoPromptedInput = false;
      }
    }
    if (allowControl != null) {
      _allowControl = _allowView && allowControl;
      if (!this.allowControl) {
        _autoPromptedInput = false;
      }
    }
    if (autoVirtualDisplay != null) {
      _autoVirtualDisplay = autoVirtualDisplay;
    }
    if (privacyScreenEnabled != null) {
      _privacyScreenEnabled = privacyScreenEnabled;
    }
    if (privacyScreenConfig != null) {
      _privacyScreenConfig = privacyScreenConfig;
    }

    final changed =
        prevView != _allowView ||
        prevControl != this.allowControl ||
        prevAutoVdd != _autoVirtualDisplay ||
        prevPrivacyEnabled != _privacyScreenEnabled ||
        prevPrivacyConfig != _privacyScreenConfig;
    if (!_allowView && _activeSession != null) {
      unawaited(stopAll());
    } else if (_activeSession != null) {
      if (prevPrivacyEnabled != _privacyScreenEnabled) {
        unawaited(setSessionPrivacyScreen(_privacyScreenEnabled));
      } else if (prevPrivacyConfig != _privacyScreenConfig &&
          _privacyScreenActive) {
        unawaited(setSessionPrivacyScreen(true));
      }
      if (prevView != _allowView || prevControl != this.allowControl) {
        _activeSession!.onPermissionsOrPolicyChanged();
      }
    }
    if (changed) {
      _notify();
    }
  }

  void setAllowView(bool value) => configure(allowView: value);

  void setAllowControl(bool value) => configure(allowControl: value);

  void setAutoVirtualDisplay(bool value) =>
      configure(autoVirtualDisplay: value);

  void setPrivacyScreenEnabled(bool value) =>
      configure(privacyScreenEnabled: value);

  void setPrivacyScreenConfig(PrivacyScreenConfig config) =>
      configure(privacyScreenConfig: config);

  /// Queries whether this host OS supports local privacy screen overlays that
  /// are excluded from remote capture.
  Future<bool> refreshPrivacyScreenSupport() async {
    final host = _ensureHost();
    if (host == null) return _privacyScreenSupported ?? false;
    final supported = await host.isPrivacyScreenSupported();
    if (_disposed) return supported;
    final changed = _privacyScreenSupported != supported;
    _privacyScreenSupported = supported;
    if (changed) {
      if (_activeSession case final session?) {
        _syncBanner(session);
      }
      _notify();
    }
    return supported;
  }

  PrivacyScreenConfig _effectivePrivacyConfig() {
    final strings =
        privacyScreenStrings?.call() ?? PrivacyScreenOverlayStrings.english;
    return _privacyScreenConfig.copyWith(
      title: (_privacyScreenConfig.title?.trim().isNotEmpty ?? false)
          ? _privacyScreenConfig.title
          : strings.defaultTitle,
      subtitle: (_privacyScreenConfig.subtitle?.trim().isNotEmpty ?? false)
          ? _privacyScreenConfig.subtitle
          : strings.defaultSubtitle,
    );
  }

  String _privacyEscapeHint({required bool preview}) {
    final strings =
        privacyScreenStrings?.call() ?? PrivacyScreenOverlayStrings.english;
    return preview ? strings.previewEscapeHint : strings.escapeHint;
  }

  /// Toggles the privacy screen overlay for the currently active remote screen
  /// session (without altering the user's saved default preference).
  Future<Map<String, Object?>> setSessionPrivacyScreen(bool enabled) async {
    final host = _ensureHost();
    if (host == null || _disposed) {
      return {'ok': false, 'active': false, 'supported': false};
    }
    final supported =
        _privacyScreenSupported ?? await refreshPrivacyScreenSupport();
    if (_disposed) {
      return {'ok': false, 'active': false, 'supported': supported};
    }
    if (!supported) {
      _privacyScreenActive = false;
      _privacyScreenPreviewing = false;
      if (_activeSession case final session?) {
        _syncBanner(session);
        session.sendStatus();
      }
      _notify();
      return {'ok': !enabled, 'active': false, 'supported': false};
    }

    final active = await host.setPrivacyScreen(
      enabled: enabled,
      config: _effectivePrivacyConfig(),
      escapeHint: _privacyEscapeHint(preview: false),
      preview: false,
    );
    if (_disposed) {
      return {'ok': false, 'active': false, 'supported': supported};
    }
    _privacyScreenActive = active;
    _privacyScreenPreviewing = false;
    if (_activeSession case final session?) {
      _syncBanner(session);
      session.sendStatus();
    }
    _notify();
    return {
      'ok': enabled ? active : !active,
      'active': active,
      'supported': supported,
    };
  }

  /// Shows a temporary local preview of the configured privacy screen (click
  /// anywhere or press Esc to close). No-op if a remote session is active.
  Future<bool> previewPrivacyScreen() async {
    if (_disposed || _activeSession != null) return false;
    final host = _ensureHost();
    if (host == null) return false;
    final supported =
        _privacyScreenSupported ?? await refreshPrivacyScreenSupport();
    if (!supported || _disposed || _activeSession != null) return false;
    final active = await host.setPrivacyScreen(
      enabled: true,
      config: _effectivePrivacyConfig(),
      escapeHint: _privacyEscapeHint(preview: true),
      preview: true,
    );
    if (_disposed) return false;
    _privacyScreenActive = active;
    _privacyScreenPreviewing = active;
    _notify();
    return active;
  }

  /// Closes an active local privacy screen preview.
  Future<void> stopPrivacyScreenPreview() async {
    if (!_privacyScreenPreviewing) return;
    _privacyScreenPreviewing = false;
    _privacyScreenActive = false;
    final host = _host;
    if (host != null && _activeSession == null) {
      await host.setPrivacyScreen(enabled: false);
    }
    _notify();
  }

  /// Queries the host OS for virtual display driver and service status.
  Future<VirtualDisplayStatus> refreshVirtualDisplayStatus() async {
    final host = _ensureHost();
    if (host == null) {
      return _virtualDisplayStatus ?? VirtualDisplayStatus.unsupported;
    }
    final next = await host.getVirtualDisplayStatus();
    if (_disposed) return next;
    final changed = _virtualDisplayStatus != next;
    _virtualDisplayStatus = next;
    if (changed) _notify();
    return next;
  }

  /// Refreshes virtual display status at startup and disables an orphaned
  /// BaoCode-managed virtual monitor left enabled after a reboot or unclean
  /// shutdown when no remote session is active.
  Future<VirtualDisplayStatus> reconcileVirtualDisplayOnStartup() async {
    final status = await refreshVirtualDisplayStatus();
    if (_disposed ||
        !_autoVirtualDisplay ||
        _activeSession != null ||
        _virtualDisplayOwned ||
        _virtualDisplayActivating ||
        !status.readyForAutoToggle ||
        !status.enabled) {
      return status;
    }
    final host = _ensureHost();
    if (host == null) return status;
    final res = await host.setVirtualDisplayEnabled(false);
    if (_disposed || !res.ok) return status;
    return refreshVirtualDisplayStatus();
  }

  /// Downloads (with SHA-256 verification) and installs the signed Windows
  /// virtual display driver plus auto-toggle service (triggers one-time UAC).
  Future<VirtualDisplayActionResult> installVirtualDisplay({
    VirtualDisplayDriverPackage? packageOverride,
  }) async {
    if (_virtualDisplayBusy) {
      return const VirtualDisplayActionResult(ok: false, error: 'busy');
    }
    final host = _ensureHost();
    if (host == null) return VirtualDisplayActionResult.unsupported;

    final pkg =
        packageOverride ?? VirtualDisplayDriverPackage.forCurrentPlatform();
    if (pkg == null) return VirtualDisplayActionResult.unsupported;

    _virtualDisplayBusy = true;
    _virtualDisplayError = null;
    _notify();

    ({Directory tempRoot, String driverDir})? extracted;
    try {
      extracted = await _driverFetcher.fetchAndExtract(pkg);
      if (_disposed) {
        return const VirtualDisplayActionResult(ok: false, error: 'disposed');
      }
      final res = await host.installVirtualDisplay(
        driverDir: extracted.driverDir,
      );
      if (_disposed) return res;
      if (!res.ok) {
        _virtualDisplayError = res.error ?? 'install_failed';
      } else {
        _virtualDisplayError = null;
        _autoVirtualDisplay = true;
      }
      await refreshVirtualDisplayStatus();
      return res;
    } catch (e) {
      if (!_disposed) {
        _virtualDisplayError = '$e';
      }
      return VirtualDisplayActionResult(ok: false, error: '$e');
    } finally {
      if (extracted != null) {
        try {
          await extracted.tempRoot.delete(recursive: true);
        } catch (_) {}
      }
      _virtualDisplayBusy = false;
      _notify();
    }
  }

  /// Uninstalls the managed Windows virtual display driver and service.
  Future<VirtualDisplayActionResult> uninstallVirtualDisplay() async {
    if (_virtualDisplayBusy) {
      return const VirtualDisplayActionResult(ok: false, error: 'busy');
    }
    final host = _ensureHost();
    if (host == null) return VirtualDisplayActionResult.unsupported;

    _virtualDisplayBusy = true;
    _virtualDisplayError = null;
    _notify();

    try {
      _virtualDisplayDisableTimer?.cancel();
      _virtualDisplayDisableTimer = null;
      _virtualDisplayOwned = false;
      final res = await host.uninstallVirtualDisplay();
      if (_disposed) return res;
      if (!res.ok) {
        _virtualDisplayError = res.error ?? 'uninstall_failed';
      }
      await refreshVirtualDisplayStatus();
      return res;
    } catch (e) {
      if (!_disposed) {
        _virtualDisplayError = '$e';
      }
      return VirtualDisplayActionResult(ok: false, error: '$e');
    } finally {
      _virtualDisplayBusy = false;
      _notify();
    }
  }

  /// Current [LinkScreenCapability] advertised to paired phones in [LinkState].
  LinkScreenCapability capability() {
    final perms = _permissions;
    final permScreen = perms?.screen ?? true;
    final permInput = perms?.input ?? true;
    return LinkScreenCapability(
      enabled: _allowView,
      canControl: _allowView && _allowControl && permInput,
      permissionScreen: permScreen,
      permissionInput: permInput,
      viewing: _activeSession != null,
    );
  }

  /// Refreshes OS screen/input permissions via [BaoScreenHost.checkPermissions].
  Future<ScreenPermissions> refreshPermissions() async {
    final host = _ensureHost();
    if (host == null) return _permissions ?? ScreenPermissions.unsupported;
    final next = await host.checkPermissions();
    _applyPermissions(next);
    return next;
  }

  /// Prompts the OS for screen and/or input permissions where supported.
  Future<ScreenPermissions> requestPermissions({
    bool screen = true,
    bool input = false,
  }) async {
    final host = _ensureHost();
    if (host == null) return _permissions ?? ScreenPermissions.unsupported;
    final next = await host.requestPermissions(screen: screen, input: input);
    _applyPermissions(next);
    return next;
  }

  /// Checks OS permissions and triggers an OS prompt only for any requested
  /// capability that is currently missing.
  Future<ScreenPermissions> ensurePermissions({
    bool screen = false,
    bool input = false,
  }) async {
    final current = await refreshPermissions();
    if (_disposed || current == ScreenPermissions.unsupported) return current;
    final needScreen = screen && !current.screen;
    final needInput = input && !current.input;
    if (!needScreen && !needInput) return current;
    return requestPermissions(screen: needScreen, input: needInput);
  }

  /// Opens the platform privacy settings pane for [kind] (registering/prompting
  /// the OS permission first where needed) and refreshes cached permissions.
  Future<bool> openPermissionSettings(ScreenPermissionKind kind) async {
    final host = _ensureHost();
    if (host == null) return false;
    final opened = await host.openPermissionSettings(kind);
    if (!_disposed) {
      unawaited(refreshPermissions());
    }
    return opened;
  }

  /// Answers [LinkMethods.screenStatus] with current settings, OS permissions,
  /// and available displays.
  Future<Map<String, Object?>> getStatus() async {
    final perms = await refreshPermissions();
    final host = _ensureHost();
    final displays = host == null
        ? const <ScreenDisplay>[]
        : await host.listDisplays();
    final activeDisplay =
        _activeSession?.activeDisplay ??
        (displays.isEmpty ? null : _pickDisplay(displays, null));
    return {
      'enabled': _allowView,
      'canControl': _allowView && _allowControl && perms.input,
      'allowView': _allowView,
      'allowControl': _allowView && _allowControl,
      'viewing': _activeSession != null,
      'controlling': _activeBanner.value?.controlling ?? false,
      'privacyScreenEnabled': _privacyScreenEnabled,
      'privacyScreenActive': _privacyScreenActive,
      'privacyScreenSupported': privacyScreenSupported,
      'permissionScreen': perms.screen,
      'permissionInput': perms.input,
      'platform': perms.platform,
      'permissions': perms.toJson(),
      'displays': [for (final d in displays) d.toJson()],
      if (activeDisplay != null) 'activeDisplay': activeDisplay.id,
    };
  }

  /// Reads desktop clipboard text for [LinkMethods.screenClipboardRead].
  Future<String> readClipboard() async {
    if (!_allowView) {
      throw const LinkRemoteException(
        'disabled',
        'Remote screen viewing is disabled on desktop',
      );
    }
    final host = _ensureHost();
    if (host == null) return '';
    return await host.readClipboard() ?? '';
  }

  /// Writes [text] to the desktop clipboard (and optionally triggers paste) for
  /// [LinkMethods.screenClipboardWrite]. Allowed only when [allowControl] is
  /// enabled.
  Future<bool> writeClipboard(String text, {bool paste = false}) async {
    if (!allowControl) {
      throw const LinkRemoteException(
        'disabled',
        'Remote control is disabled on desktop',
      );
    }
    final host = _ensureHost();
    if (host == null) return false;
    final wrote = await host.writeClipboard(text);
    if (wrote && paste) {
      final perms = _permissions ?? await refreshPermissions();
      if (perms.input &&
          allowControl &&
          !(_activeSession?.localInputActive ?? false)) {
        await host.injectInputEvent(
          const ShortcutEvent(shortcut: ScreenShortcut.paste),
        );
      }
    }
    return wrote;
  }

  /// Lists supported OS resolution modes for [displayId] (or the active
  /// display) for [LinkMethods.screenListModes].
  Future<Map<String, Object?>> listDisplayModes({int? displayId}) async {
    if (!_allowView) {
      throw const LinkRemoteException(
        'disabled',
        'Remote screen viewing is disabled on desktop',
      );
    }
    final host = _ensureHost();
    if (host == null) {
      return {'displayId': displayId ?? 0, 'modes': const <Object?>[]};
    }
    var targetId = displayId ?? _activeSession?.activeDisplay.id;
    if (targetId == null) {
      final displays = await host.listDisplays();
      if (displays.isEmpty) {
        return {'displayId': 0, 'modes': const <Object?>[]};
      }
      targetId = _pickDisplay(displays, null).id;
    }
    final modes = await host.listDisplayModes(targetId);
    return {
      'displayId': targetId,
      'modes': [for (final m in modes) m.toJson()],
    };
  }

  /// Switches the given (or active) desktop monitor to [width]×[height] for
  /// [LinkMethods.screenSetResolution]. Physical displays are saved before the
  /// first change and restored automatically when the remote session closes.
  Future<Map<String, Object?>> setDisplayResolution({
    int? displayId,
    required int width,
    required int height,
  }) async {
    if (!allowControl) {
      throw const LinkRemoteException(
        'disabled',
        'Remote control is disabled on desktop',
      );
    }
    if (width < 640 || height < 480) {
      return {'ok': false};
    }
    final host = _ensureHost();
    if (host == null) return {'ok': false};

    var targetId = displayId ?? _activeSession?.activeDisplay.id;
    ScreenDisplay? targetDisplay = _activeSession?.activeDisplay;
    if (targetId == null || targetDisplay?.id != targetId) {
      final displays = await host.listDisplays();
      if (displays.isEmpty) return {'ok': false};
      targetDisplay = _pickDisplay(displays, targetId);
      targetId = targetDisplay.id;
    }

    // Record the original resolution of physical (non-auto-VDD) monitors before
    // the first remote change so we can restore it on disconnect/dispose.
    var savedHere = false;
    if (!_virtualDisplayOwned && !_savedResolutions.containsKey(targetId)) {
      int origW = targetDisplay?.width ?? 0;
      int origH = targetDisplay?.height ?? 0;
      final modes = await host.listDisplayModes(targetId);
      for (final m in modes) {
        if (m.current && m.width > 0 && m.height > 0) {
          origW = m.width;
          origH = m.height;
          break;
        }
      }
      if (origW > 0 && origH > 0 && (origW != width || origH != height)) {
        _savedResolutions[targetId] = (width: origW, height: origH);
        savedHere = true;
      }
    }

    final ok = await host.setDisplayResolution(
      displayId: targetId,
      width: width,
      height: height,
    );
    if (!ok) {
      if (savedHere) {
        _savedResolutions.remove(targetId);
      }
      return {'ok': false};
    }

    final activeSession = _activeSession;
    if (activeSession != null && activeSession.activeDisplay.id == targetId) {
      if (resolutionSettleDelay > Duration.zero) {
        await Future<void>.delayed(resolutionSettleDelay);
      }
      if (!_disposed && identical(_activeSession, activeSession)) {
        await activeSession.reloadAfterResolutionChange();
      }
    }

    return {
      'ok': true,
      'displayId': targetId,
      'width': width,
      'height': height,
    };
  }

  /// Handles an incoming [LinkMethods.screenStream] duplex binary channel from
  /// a paired phone.
  ///
  /// Optionally accepts a dedicated high-priority [inputChannel] carrying
  /// mouse/keyboard input, stream configuration, `FrameAck`, and status
  /// packets so they never queue behind low-priority video frames.
  Future<Map<String, Object?>> handleChannel(
    LinkPeer peer,
    String deviceName,
    Map<String, Object?> params,
    LinkChannel channel, {
    LinkChannel? inputChannel,
  }) async {
    var ownsInput = false;
    LinkChannel? resolvedInput = inputChannel;
    try {
      final result = await _startScreenSession(
        peer: _LinkScreenPeerHandle(peer),
        deviceName: deviceName,
        params: params,
        videoChannel: _LinkScreenChannel(
          channel,
          onApplyPriority: onApplyStreamPriority,
        ),
        resolveInputChannel: () async {
          if (resolvedInput == null && onOpenInputChannel != null) {
            try {
              resolvedInput = await onOpenInputChannel!(peer, channel);
            } on Object {
              resolvedInput = null;
            }
          }
          if (resolvedInput == null || identical(resolvedInput, channel)) {
            return null;
          }
          return _LinkScreenChannel(
            resolvedInput!,
            onApplyPriority: onApplyStreamPriority,
          );
        },
        sendStatusAfterStart: true,
      );
      ownsInput = true;
      return result;
    } finally {
      if (!ownsInput &&
          resolvedInput != null &&
          !identical(resolvedInput, channel)) {
        unawaited(resolvedInput!.close());
      }
    }
  }

  /// Maximum byte length allowed for the initial UTF-8 JSON handshake object
  /// on a Protocol v3 remote screen control stream.
  static const int _maxV3HandshakeBytes = 8 * 1024;

  /// Handles a paired Protocol v3 remote screen session carried over two
  /// `STREAM_KIND_MEDIA` (`raw: true`) streams after their 17-byte
  /// [V3ScreenMediaHeader]s have been consumed and matched.
  ///
  /// Expects the client's first message on [controlStream] to be a UTF-8 JSON
  /// handshake map (`mode`, `maxWidth`, `maxHeight`, `fps`, `bitrateKbps`,
  /// `displayId`/`display`). Replies with a UTF-8 JSON handshake object on
  /// [controlStream] (or `{"error": {"code", "message"}}` on rejection), then
  /// streams `0x02 StatusJsonPacket` over [controlStream] and `0x01
  /// VideoFramePacket` over [mediaStream] while receiving `0x10 InputEvent`,
  /// `0x11 StreamConfigJson`, and `0x12 FrameAck` packets.
  Future<void> handleV3StreamPair({
    required String peerId,
    required String deviceName,
    required V3BufferedRawStream controlStream,
    required V3BufferedRawStream mediaStream,
    Future<LinkPath> Function()? resolvePath,
    Stream<LinkPath>? pathUpdates,
    Future<void>? peerClosed,
    bool Function()? isPeerClosed,
    bool Function()? canControlPeer,
    Duration handshakeTimeout = const Duration(seconds: 10),
  }) async {
    final controlChannel = _V3ScreenChannel(controlStream);
    final mediaChannel = _V3ScreenChannel(mediaStream);
    var sessionStarted = false;
    var handshakeReplySent = false;
    try {
      final Map<String, Object?>? params;
      try {
        params = await _readV3HandshakeParams(
          controlStream,
          timeout: handshakeTimeout,
        );
      } on FormatException catch (error) {
        await _sendV3HandshakeError(
          controlStream,
          mediaStream,
          code: 'bad',
          message: 'Invalid screen handshake payload: ${error.message}',
        );
        return;
      }
      if (params == null) {
        controlStream.reset();
        mediaStream.reset();
        return;
      }

      final peerHandle = _V3ScreenPeerHandle(
        peerId: peerId.toLowerCase(),
        resolvePath: resolvePath,
        pathUpdates: pathUpdates,
        peerClosed: peerClosed,
        isPeerClosed: isPeerClosed,
      );

      await _startScreenSession(
        peer: peerHandle,
        deviceName: deviceName,
        params: params,
        videoChannel: mediaChannel,
        resolveInputChannel: () async => controlChannel,
        canControlPeer: canControlPeer,
        onBeforeStartSession: (reply) async {
          handshakeReplySent = true;
          await controlStream.write(
            Uint8List.fromList(utf8.encode(jsonEncode(reply))),
          );
        },
        sendStatusAfterStart: true,
      );
      controlStream.setHighWatermarkBytes(512 * 1024);
      mediaStream.setHighWatermarkBytes(512 * 1024);
      sessionStarted = true;
    } on LinkRemoteException catch (error) {
      if (!sessionStarted) {
        if (handshakeReplySent) {
          controlStream.reset();
          mediaStream.reset();
        } else {
          await _sendV3HandshakeError(
            controlStream,
            mediaStream,
            code: error.code,
            message: error.message,
          );
        }
      }
    } on Object {
      if (!sessionStarted) {
        controlStream.reset();
        mediaStream.reset();
      }
    }
  }

  /// Reads one complete UTF-8 JSON handshake object from [controlStream],
  /// supporting both single-frame writes and split/coalesced raw byte chunks
  /// up to [_maxV3HandshakeBytes]. Any trailing bytes after the closing `}`
  /// are pushed back via [V3BufferedRawStream.unread].
  Future<Map<String, Object?>?> _readV3HandshakeParams(
    V3BufferedRawStream controlStream, {
    required Duration timeout,
  }) async {
    final deadline = DateTime.now().add(timeout);
    final builder = BytesBuilder(copy: false);
    while (true) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException('Timed out waiting for screen handshake');
      }
      final chunk = await controlStream.readNextChunk(timeout: remaining);
      if (chunk == null) {
        if (builder.isEmpty) return null;
        throw const FormatException('Truncated screen handshake JSON');
      }
      if (builder.length + chunk.length > _maxV3HandshakeBytes) {
        throw const FormatException(
          'Screen handshake JSON exceeds $_maxV3HandshakeBytes bytes',
        );
      }
      builder.add(chunk);
      final bytes = builder.toBytes();
      final endIndex = _findJsonObjectEnd(bytes);
      if (endIndex == -1) {
        throw const FormatException('Handshake must be a JSON object');
      }
      if (endIndex == null) {
        // Incomplete JSON object split across raw stream chunks; read more.
        continue;
      }
      final jsonSlice = endIndex + 1 == bytes.length
          ? bytes
          : Uint8List.sublistView(bytes, 0, endIndex + 1);
      final Object? decoded;
      try {
        decoded = jsonDecode(utf8.decode(jsonSlice));
      } on FormatException {
        rethrow;
      }
      if (decoded is! Map<String, Object?>) {
        throw const FormatException('Handshake must be a JSON object');
      }
      if (endIndex + 1 < bytes.length) {
        controlStream.unread(
          Uint8List.fromList(Uint8List.sublistView(bytes, endIndex + 1)),
        );
      }
      return decoded;
    }
  }

  /// Scans UTF-8 [bytes] for a complete top-level JSON object `{...}`.
  ///
  /// Returns:
  /// - `>= 0`: byte index of the matching closing `}`.
  /// - `null`: valid prefix of an incomplete JSON object (more bytes needed).
  /// - `-1`: invalid leading token (first non-whitespace byte is not `{`).
  static int? _findJsonObjectEnd(Uint8List bytes) {
    var start = 0;
    while (start < bytes.length) {
      final b = bytes[start];
      if (b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D) {
        start++;
        continue;
      }
      break;
    }
    if (start >= bytes.length) return null;
    if (bytes[start] != 0x7B /* '{' */ ) return -1;

    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = start; i < bytes.length; i++) {
      final b = bytes[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (b == 0x5C /* '\\' */ ) {
          escaped = true;
        } else if (b == 0x22 /* '"' */ ) {
          inString = false;
        }
        continue;
      }
      if (b == 0x22 /* '"' */ ) {
        inString = true;
      } else if (b == 0x7B /* '{' */ ) {
        depth++;
      } else if (b == 0x7D /* '}' */ ) {
        depth--;
        if (depth == 0) return i;
      }
    }
    return null;
  }

  Future<void> _sendV3HandshakeError(
    V3BufferedRawStream controlStream,
    V3BufferedRawStream mediaStream, {
    required String code,
    required String message,
  }) async {
    mediaStream.reset();
    try {
      await controlStream.write(
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'error': {'code': code, 'message': message},
            }),
          ),
        ),
      );
      await controlStream.finish();
    } on Object {
      controlStream.reset();
      return;
    }
    // Give the peer a brief window to read the error JSON before resetting.
    Timer(const Duration(milliseconds: 500), controlStream.reset);
  }

  Future<Map<String, Object?>> _startScreenSession({
    required _ScreenPeerHandle peer,
    required String deviceName,
    required Map<String, Object?> params,
    required _ScreenStreamChannel videoChannel,
    required Future<_ScreenStreamChannel?> Function() resolveInputChannel,
    bool Function()? canControlPeer,
    Future<void> Function(Map<String, Object?> reply)? onBeforeStartSession,
    required bool sendStatusAfterStart,
  }) async {
    if (_disposed || !_allowView) {
      throw const LinkRemoteException(
        'disabled',
        'Remote screen viewing is disabled on desktop',
      );
    }
    final host = _ensureHost();
    if (host == null) {
      throw const LinkRemoteException(
        'unsupported',
        'Remote screen capture is not available on this platform',
      );
    }

    var perms = await refreshPermissions();
    if (_disposed || !_allowView) {
      throw const LinkRemoteException(
        'disabled',
        'Remote screen viewing is disabled on desktop',
      );
    }
    if (!perms.screen && !_autoPromptedScreen) {
      _autoPromptedScreen = true;
      perms = await requestPermissions(screen: true, input: false);
      if (_disposed || !_allowView) {
        throw const LinkRemoteException(
          'disabled',
          'Remote screen viewing is disabled on desktop',
        );
      }
    }
    if (!perms.screen) {
      throw LinkRemoteException(
        'permissionRequired',
        jsonEncode({
          'screen': perms.screen,
          'input': perms.input,
          'platform': perms.platform,
        }),
      );
    }

    _virtualDisplayDisableTimer?.cancel();
    _virtualDisplayDisableTimer = null;

    var displays = await host.listDisplays();
    var activatedVddThisCall = false;
    if (displays.isEmpty && _autoVirtualDisplay) {
      _virtualDisplayActivating = true;
      try {
        final vdd = await refreshVirtualDisplayStatus();
        if (vdd.readyForAutoToggle) {
          final enableRes = await host.setVirtualDisplayEnabled(true);
          if (enableRes.ok) {
            _virtualDisplayOwned = true;
            activatedVddThisCall = true;
            displays = await _waitForDisplays(host);
            if (displays.isEmpty) {
              await _disableOwnedVirtualDisplayNow(host);
              activatedVddThisCall = false;
            } else {
              unawaited(refreshVirtualDisplayStatus());
            }
          }
        }
      } finally {
        _virtualDisplayActivating = false;
      }
    }
    if (displays.isEmpty) {
      throw const LinkRemoteException('noDisplay', 'No displays available');
    }
    final requestedDisplay = params['displayId'] ?? params['display'];
    final selected = _pickDisplay(displays, requestedDisplay);

    final myGeneration = ++_generation;
    await _closeActiveSession();

    if (_disposed ||
        myGeneration != _generation ||
        videoChannel.isClosed ||
        peer.isClosed ||
        !_allowView) {
      if (activatedVddThisCall && _activeSession == null) {
        await _disableOwnedVirtualDisplayNow(host);
      }
      throw const LinkRemoteException(
        'cancelled',
        'Remote screen session was cancelled',
      );
    }

    final initialMode = ScreenMode.fromName(params['mode'] as String?);
    final peerMayControl = allowControl && (canControlPeer?.call() ?? true);
    if (initialMode == ScreenMode.control &&
        peerMayControl &&
        !perms.input &&
        !_autoPromptedInput) {
      _autoPromptedInput = true;
      unawaited(requestPermissions(screen: false, input: true));
    }
    final linkPath = await peer.path();
    final screenPath = _toScreenLinkPath(linkPath.kind);
    final rateController = ScreenRateController(
      mode: initialMode,
      path: screenPath,
      maxInFlight: 1,
      maxInFlightFrames: maxInFlightFrames,
      idrSafeInFlight: idrSafeInFlight,
      idrCooldown: idrCooldown,
      clockMs: rateClockMs,
    );

    final initialOverride = _parseInitialConfigOverride(params);
    if (initialOverride != null) {
      rateController.applyClientConfig(initialOverride);
    }

    final profile = rateController.currentProfile;
    final privacySupported =
        _privacyScreenSupported ?? await refreshPrivacyScreenSupport();
    var activatedPrivacyThisCall = false;
    final wantPrivacy = _privacyScreenEnabled && privacySupported;
    if (wantPrivacy) {
      activatedPrivacyThisCall = await host.setPrivacyScreen(
        enabled: true,
        config: _effectivePrivacyConfig(),
        escapeHint: _privacyEscapeHint(preview: false),
        preview: false,
      );
    } else if (_privacyScreenPreviewing || _privacyScreenActive) {
      await host.setPrivacyScreen(enabled: false);
      _privacyScreenPreviewing = false;
      _privacyScreenActive = false;
    }

    Future<void> rollbackPrivacyIfNeeded() async {
      if (activatedPrivacyThisCall && _activeSession == null) {
        activatedPrivacyThisCall = false;
        _privacyScreenActive = false;
        _privacyScreenPreviewing = false;
        await host.setPrivacyScreen(enabled: false);
      }
    }

    final capture = await host.startCapture(
      displayId: selected.id,
      maxWidth: profile.maxWidth,
      maxHeight: profile.maxHeight,
      fps: profile.fps,
      bitrateKbps: profile.bitrateKbps,
    );

    if (!capture.ok) {
      await rollbackPrivacyIfNeeded();
      if (activatedVddThisCall && _activeSession == null) {
        await _disableOwnedVirtualDisplayNow(host);
      }
      if (capture.error == 'no_displays_found') {
        throw const LinkRemoteException('noDisplay', 'No displays available');
      }
      throw LinkRemoteException(
        'failed',
        capture.error ?? 'Failed to start screen capture',
      );
    }

    if (_disposed ||
        myGeneration != _generation ||
        videoChannel.isClosed ||
        peer.isClosed ||
        !_allowView) {
      await host.stopCapture();
      await rollbackPrivacyIfNeeded();
      if (activatedVddThisCall && _activeSession == null) {
        await _disableOwnedVirtualDisplayNow(host);
      }
      throw const LinkRemoteException(
        'cancelled',
        'Remote screen session was superseded',
      );
    }

    final resolvedInput = await resolveInputChannel();

    if (_disposed ||
        myGeneration != _generation ||
        videoChannel.isClosed ||
        (resolvedInput != null && resolvedInput.isClosed) ||
        peer.isClosed ||
        !_allowView) {
      await host.stopCapture();
      await rollbackPrivacyIfNeeded();
      if (activatedVddThisCall && _activeSession == null) {
        await _disableOwnedVirtualDisplayNow(host);
      }
      throw const LinkRemoteException(
        'cancelled',
        'Remote screen session was superseded',
      );
    }

    final session = _ActiveScreenSession(
      service: this,
      host: host,
      peer: peer,
      deviceName: deviceName,
      channel: videoChannel,
      inputChannel: resolvedInput,
      displays: displays,
      activeDisplay: selected,
      rateController: rateController,
      canControlPeer: canControlPeer,
    );
    final reply = <String, Object?>{
      'ok': true,
      'codec': 'h264',
      'canControl': session.canControlNow,
      'activeDisplay': selected.id,
      'mode': rateController.mode.name,
      'width': capture.width > 0 ? capture.width : selected.width,
      'height': capture.height > 0 ? capture.height : selected.height,
      'privacyScreen': activatedPrivacyThisCall,
      'privacyScreenSupported': privacySupported,
      'displays': [for (final d in displays) d.toJson()],
      'permissions': perms.toJson(),
    };

    if (onBeforeStartSession != null) {
      try {
        await onBeforeStartSession(reply);
      } on Object {
        await host.stopCapture();
        await rollbackPrivacyIfNeeded();
        if (activatedVddThisCall && _activeSession == null) {
          await _disableOwnedVirtualDisplayNow(host);
        }
        rethrow;
      }
      if (_disposed ||
          myGeneration != _generation ||
          videoChannel.isClosed ||
          (resolvedInput != null && resolvedInput.isClosed) ||
          peer.isClosed ||
          !_allowView) {
        await host.stopCapture();
        await rollbackPrivacyIfNeeded();
        if (activatedVddThisCall && _activeSession == null) {
          await _disableOwnedVirtualDisplayNow(host);
        }
        throw const LinkRemoteException(
          'cancelled',
          'Remote screen session was superseded',
        );
      }
    }

    _activeSession = session;
    _privacyScreenActive = activatedPrivacyThisCall;
    _privacyScreenPreviewing = false;
    session.start();
    _syncBanner(session);
    _notify();

    if (sendStatusAfterStart) {
      // Queued behind v2 LinkChannel's handshake-ready gate, or written right
      // after the v3 handshake reply above.
      session.sendStatus();
    }

    return reply;
  }

  /// Re-evaluates active session control permissions and sends an updated
  /// [StatusJsonPacket] when external peer policy changes.
  void notifyPolicyChanged() {
    if (_disposed) return;
    _activeSession?.onPermissionsOrPolicyChanged();
  }

  /// Immediately terminates any active remote screen session, stops capture,
  /// and clears [activeBanner].
  Future<void> stopAll() async {
    _generation++;
    if (_disposed) return;
    await _closeActiveSession();
  }

  /// Terminates the active session if it belongs to [peerId].
  Future<void> stopForPeer(String peerId) async {
    if (_disposed) return;
    if (_activeSession?.peer.peerId.toLowerCase() == peerId.toLowerCase()) {
      await stopAll();
    }
  }

  Future<void> _closeActiveSession() async {
    final session = _activeSession;
    if (session == null) {
      if (!_disposed && _activeBanner.value != null) {
        _activeBanner.value = null;
        _notify();
      }
      return;
    }
    await session.close();
  }

  void _syncBanner(_ActiveScreenSession session) {
    if (_disposed || !identical(_activeSession, session)) return;
    final next = RemoteScreenSessionBanner(
      deviceId: session.peer.peerId,
      deviceName: session.deviceName,
      controlling: session.isControlling,
      displayName: session.activeDisplay.name,
      privacyScreenActive: _privacyScreenActive,
      privacyScreenSupported: privacyScreenSupported,
    );
    if (_activeBanner.value != next) {
      _activeBanner.value = next;
    }
  }

  void _onSessionClosed(_ActiveScreenSession session) {
    if (!identical(_activeSession, session)) return;
    _activeSession = null;
    if (_privacyScreenActive || _privacyScreenPreviewing) {
      _privacyScreenActive = false;
      _privacyScreenPreviewing = false;
      final host = _host;
      if (host != null) {
        unawaited(host.setPrivacyScreen(enabled: false));
      }
    }
    if (_activeBanner.value != null) {
      _activeBanner.value = null;
    }
    if (_virtualDisplayOwned) {
      _savedResolutions.clear();
    } else {
      final host = _host;
      if (host != null && _savedResolutions.isNotEmpty) {
        unawaited(_restoreSavedResolutions(host));
      }
    }
    _scheduleVirtualDisplayDisable();
    _notify();
  }

  Future<void> _restoreSavedResolutions(BaoScreenHost host) async {
    if (_savedResolutions.isEmpty) return;
    final entries = Map<int, ({int width, int height})>.of(_savedResolutions);
    _savedResolutions.clear();
    for (final entry in entries.entries) {
      try {
        await host.setDisplayResolution(
          displayId: entry.key,
          width: entry.value.width,
          height: entry.value.height,
        );
      } on Object {
        // Best-effort restore on teardown.
      }
    }
  }

  Future<List<ScreenDisplay>> _waitForDisplays(BaoScreenHost host) async {
    final watch = Stopwatch()..start();
    while (!_disposed && watch.elapsed < virtualDisplayReadyTimeout) {
      final displays = await host.listDisplays();
      if (displays.isNotEmpty) return displays;
      await Future<void>.delayed(virtualDisplayPollInterval);
    }
    return const [];
  }

  void _scheduleVirtualDisplayDisable() {
    if (!_virtualDisplayOwned || _disposed) return;
    _virtualDisplayDisableTimer?.cancel();
    _virtualDisplayDisableTimer = Timer(virtualDisplayIdleDisableDelay, () {
      _virtualDisplayDisableTimer = null;
      if (_disposed || _activeSession != null || !_virtualDisplayOwned) return;
      final host = _host;
      if (host != null) {
        unawaited(_disableOwnedVirtualDisplayNow(host));
      }
    });
  }

  Future<void> _disableOwnedVirtualDisplayNow(BaoScreenHost host) async {
    _virtualDisplayDisableTimer?.cancel();
    _virtualDisplayDisableTimer = null;
    if (!_virtualDisplayOwned) return;
    _virtualDisplayOwned = false;
    await host.setVirtualDisplayEnabled(false);
    if (!_disposed) {
      unawaited(refreshVirtualDisplayStatus());
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  static ScreenDisplay _pickDisplay(
    List<ScreenDisplay> displays,
    Object? requested,
  ) {
    int? targetId;
    if (requested is num) {
      targetId = requested.toInt();
    } else if (requested is String && requested != 'active') {
      targetId = int.tryParse(requested);
    }
    if (targetId != null) {
      for (final d in displays) {
        if (d.id == targetId) return d;
      }
    }
    for (final d in displays) {
      if (d.active) return d;
    }
    for (final d in displays) {
      if (d.primary) return d;
    }
    return displays.first;
  }

  static ScreenLinkPath _toScreenLinkPath(LinkPathKind kind) => switch (kind) {
    LinkPathKind.lan => ScreenLinkPath.lan,
    LinkPathKind.direct => ScreenLinkPath.direct,
    LinkPathKind.relay || LinkPathKind.none => ScreenLinkPath.relay,
  };

  static ScreenStreamConfig? _parseInitialConfigOverride(
    Map<String, Object?> params,
  ) {
    final maxWidth =
        (params['maxWidth'] as num?)?.toInt() ??
        (params['maxW'] as num?)?.toInt();
    final maxHeight =
        (params['maxHeight'] as num?)?.toInt() ??
        (params['maxH'] as num?)?.toInt();
    final fps = (params['fps'] as num?)?.toInt();
    final bitrateKbps = (params['bitrateKbps'] as num?)?.toInt();
    if (maxWidth == null &&
        maxHeight == null &&
        fps == null &&
        bitrateKbps == null) {
      return null;
    }
    return ScreenStreamConfig(
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      fps: fps,
      bitrateKbps: bitrateKbps,
    );
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    unawaited(_permissionsSub?.cancel());
    _permissionsSub = null;
    unawaited(_privacyDismissedSub?.cancel());
    _privacyDismissedSub = null;
    _subscribedHost = null;
    final hidePrivacy = _privacyScreenActive || _privacyScreenPreviewing;
    _privacyScreenActive = false;
    _privacyScreenPreviewing = false;
    _virtualDisplayDisableTimer?.cancel();
    _virtualDisplayDisableTimer = null;
    final disableVdd = _virtualDisplayOwned;
    _virtualDisplayOwned = false;
    final savedResolutions = Map<int, ({int width, int height})>.of(
      _savedResolutions,
    );
    _savedResolutions.clear();
    final session = _activeSession;
    _activeSession = null;
    _activeBanner.value = null;
    if (session != null) {
      unawaited(session.close());
    }
    final host = _host;
    if (host != null) {
      if (hidePrivacy) {
        unawaited(host.setPrivacyScreen(enabled: false));
      }
      if (disableVdd) {
        unawaited(host.setVirtualDisplayEnabled(false));
      } else if (savedResolutions.isNotEmpty) {
        unawaited(() async {
          for (final entry in savedResolutions.entries) {
            try {
              await host.setDisplayResolution(
                displayId: entry.key,
                width: entry.value.width,
                height: entry.value.height,
              );
            } on Object {
              // Best-effort restore on dispose.
            }
          }
          if (_ownsHost) {
            await host.dispose();
          }
        }());
        _activeBanner.dispose();
        super.dispose();
        return;
      }
      if (_ownsHost) {
        unawaited(host.dispose());
      }
    }
    _activeBanner.dispose();
    super.dispose();
  }
}

abstract interface class _ScreenPeerHandle {
  String get peerId;
  bool get isClosed;
  Future<void> get done;
  Future<LinkPath> path();
  Stream<LinkPath> get paths;
}

final class _LinkScreenPeerHandle implements _ScreenPeerHandle {
  _LinkScreenPeerHandle(this._peer);

  final LinkPeer _peer;

  @override
  String get peerId => _peer.remote;

  @override
  bool get isClosed => _peer.isClosed;

  @override
  Future<void> get done => _peer.done;

  @override
  Future<LinkPath> path() => _peer.connection.path();

  @override
  Stream<LinkPath> get paths => _peer.connection.paths;
}

final class _V3ScreenPeerHandle implements _ScreenPeerHandle {
  _V3ScreenPeerHandle({
    required this.peerId,
    this._resolvePath,
    this._pathUpdates,
    this._peerClosed,
    this._isPeerClosed,
  });

  @override
  final String peerId;
  final Future<LinkPath> Function()? _resolvePath;
  final Stream<LinkPath>? _pathUpdates;
  final Future<void>? _peerClosed;
  final bool Function()? _isPeerClosed;

  @override
  bool get isClosed => _isPeerClosed?.call() ?? false;

  @override
  Future<void> get done => _peerClosed ?? Completer<void>().future;

  @override
  Future<LinkPath> path() async {
    final resolver = _resolvePath;
    if (resolver == null) return LinkPath.none;
    try {
      return await resolver();
    } on Object {
      return LinkPath.none;
    }
  }

  @override
  Stream<LinkPath> get paths => _pathUpdates ?? const Stream<LinkPath>.empty();
}

abstract interface class _ScreenStreamChannel {
  bool get isClosed;
  Stream<Uint8List> get incoming;
  Future<void> get done;
  Future<void> sendRaw(Uint8List bytes);
  void setPriority(int priority);
  Future<void> close();
}

final class _LinkScreenChannel implements _ScreenStreamChannel {
  _LinkScreenChannel(this._channel, {this.onApplyPriority});

  final LinkChannel _channel;
  final ScreenStreamPrioritySetter? onApplyPriority;

  @override
  bool get isClosed => _channel.isClosed;

  @override
  Stream<Uint8List> get incoming => _channel.incoming;

  @override
  Future<void> get done => _channel.done;

  @override
  Future<void> sendRaw(Uint8List bytes) => _channel.sendRaw(bytes);

  @override
  void setPriority(int priority) => onApplyPriority?.call(_channel, priority);

  @override
  Future<void> close() => _channel.close();
}

final class _V3ScreenChannel implements _ScreenStreamChannel {
  _V3ScreenChannel(this._stream);

  final V3BufferedRawStream _stream;

  @override
  bool get isClosed => _stream.isClosed;

  @override
  Stream<Uint8List> get incoming => _stream.incoming;

  @override
  Future<void> get done => _stream.done;

  @override
  Future<void> sendRaw(Uint8List bytes) async {
    if (_stream.isClosed) {
      throw const LinkClosedException('closed');
    }
    try {
      await _stream.write(bytes);
    } on Object catch (error) {
      _stream.reset();
      throw LinkClosedException('$error');
    }
  }

  @override
  void setPriority(int priority) => _stream.setPriority(priority);

  @override
  Future<void> close() async => _stream.reset();
}

class _ActiveScreenSession {
  _ActiveScreenSession({
    required this.service,
    required this.host,
    required this.peer,
    required this.deviceName,
    required this.channel,
    this.inputChannel,
    required List<ScreenDisplay> displays,
    required this.activeDisplay,
    required this.rateController,
    this.canControlPeer,
  }) : _displays = List<ScreenDisplay>.of(displays);

  final ScreenHostService service;
  final BaoScreenHost host;
  final _ScreenPeerHandle peer;
  final String deviceName;
  final _ScreenStreamChannel channel;
  final _ScreenStreamChannel? inputChannel;
  final ScreenRateController rateController;
  final bool Function()? canControlPeer;

  List<ScreenDisplay> _displays;
  ScreenDisplay activeDisplay;

  StreamSubscription<EncodedVideoFrame>? _framesSub;
  StreamSubscription<Uint8List>? _incomingSub;
  StreamSubscription<Uint8List>? _inputIncomingSub;
  StreamSubscription<LinkPath>? _pathsSub;
  StreamSubscription<bool>? _localInputSub;

  int _seq = 0;
  int _lastWidth = 0;
  int _lastHeight = 0;
  bool _localInputActive = false;
  bool _recheckingInputPermission = false;
  int _lastInputPermissionCheckMs = -10000;
  bool _closed = false;
  Future<void>? _closing;

  final Stopwatch _clock = Stopwatch()..start();

  bool get localInputActive => _localInputActive;

  bool get canControlNow =>
      service.allowView &&
      service.allowControl &&
      (service.permissions?.input ?? false) &&
      (canControlPeer?.call() ?? true);

  bool get isControlling =>
      rateController.mode == ScreenMode.control && canControlNow;

  void start() {
    channel.setPriority(ScreenStreamPriority.media);
    final dedicatedInput = inputChannel;
    if (dedicatedInput != null) {
      dedicatedInput.setPriority(ScreenStreamPriority.interactive);
      _inputIncomingSub = dedicatedInput.incoming.listen(
        _onIncoming,
        onError: (Object _) => unawaited(close()),
        onDone: () => unawaited(close()),
      );
      unawaited(
        dedicatedInput.done.then(
          (_) => close(),
          onError: (Object _) => close(),
        ),
      );
    }
    _framesSub = host.frames.listen(_onFrame, onError: (Object _) {});
    _incomingSub = channel.incoming.listen(
      _onIncoming,
      onError: (Object _) => unawaited(close()),
      onDone: () => unawaited(close()),
    );
    _pathsSub = peer.paths.listen(_onPathChanged);
    _localInputSub = host.localInputYielding.listen(
      _onLocalInputYieldChanged,
      onError: (Object _) {},
    );
    unawaited(channel.done.then((_) => close()));
    unawaited(peer.done.then((_) => close()));
  }

  void _onLocalInputYieldChanged(bool active) {
    if (_closed || _localInputActive == active) return;
    _localInputActive = active;
    sendStatus();
  }

  void onPermissionsOrPolicyChanged() {
    if (_closed) return;
    service._syncBanner(this);
    sendStatus();
  }

  void _onPathChanged(LinkPath path) {
    if (_closed) return;
    final nextPath = ScreenHostService._toScreenLinkPath(path.kind);
    if (nextPath == rateController.path) return;
    final adj = rateController.updatePath(nextPath);
    _applyRateAdjustment(adj);
  }

  void _onFrame(EncodedVideoFrame frame) {
    if (_closed) return;
    final timeoutAdj = rateController.checkAckTimeout();
    if (timeoutAdj != null) {
      _applyRateAdjustment(timeoutAdj);
    }

    final decision = rateController.tryAcquireSendSlot(isIdr: frame.isIdr);
    if (decision != FrameSendDecision.send) {
      final recoveryAdj = rateController.pollPendingIdr();
      if (recoveryAdj != null) {
        _applyRateAdjustment(recoveryAdj);
      }
      return;
    }

    final seq = ++_seq;
    _lastWidth = frame.width;
    _lastHeight = frame.height;
    rateController.onFrameSent(seq);

    final extraFlags = rateController.mode == ScreenMode.control
        ? EncodedVideoFrame.flagControlMode
        : 0;
    final packet = VideoFramePacket.fromEncodedFrame(
      seq: seq,
      displayId: activeDisplay.id,
      frame: frame,
      extraFlags: extraFlags,
    );
    final bytes = ScreenProtocol.encode(packet);
    final sendWatch = Stopwatch()..start();

    unawaited(
      channel
          .sendRaw(bytes)
          .then(
            (_) {
              sendWatch.stop();
              if (_closed) return;
              final adj = rateController.onSendComplete(sendWatch.elapsed);
              if (adj != null) {
                _applyRateAdjustment(adj);
              }
            },
            onError: (Object _) {
              sendWatch.stop();
              if (_closed) return;
              rateController.onSendFailed(seq: seq);
              if (channel.isClosed) {
                unawaited(close());
              } else {
                final recoveryAdj = rateController.pollPendingIdr();
                if (recoveryAdj != null) {
                  _applyRateAdjustment(recoveryAdj);
                }
              }
            },
          ),
    );
  }

  void _onIncoming(Uint8List bytes) {
    if (_closed) return;
    final ScreenPacket packet;
    try {
      packet = ScreenProtocol.decode(bytes);
    } on FormatException {
      return;
    }

    switch (packet) {
      case InputEventPacket(:final event):
        if (canControlNow) {
          if (_localInputActive && !_isReleaseOnlyEvent(event)) {
            break;
          }
          unawaited(host.injectInput(event.toNativePayload()));
        } else if (service.allowView &&
            service.allowControl &&
            (canControlPeer?.call() ?? true) &&
            !(service.permissions?.input ?? false)) {
          _recheckInputPermission();
        }
      case StreamConfigPacket(:final config):
        unawaited(_applyClientConfig(config));
      case FrameAckPacket(:final lastDecodedSeq):
        final adj = rateController.onAck(lastDecodedSeq: lastDecodedSeq);
        if (adj != null) {
          _applyRateAdjustment(adj);
        }
      case VideoFramePacket():
      case StatusJsonPacket():
        break;
    }
  }

  void _recheckInputPermission() {
    if (_recheckingInputPermission) return;
    final now = _clock.elapsedMilliseconds;
    if (now - _lastInputPermissionCheckMs < 1500) return;
    _lastInputPermissionCheckMs = now;
    _recheckingInputPermission = true;
    unawaited(
      service.refreshPermissions().then(
        (_) {
          _recheckingInputPermission = false;
        },
        onError: (Object _) {
          _recheckingInputPermission = false;
        },
      ),
    );
  }

  Future<void> _applyClientConfig(ScreenStreamConfig config) async {
    if (_closed) return;
    if (config.privacyScreen case final requestedPrivacy?) {
      await service.setSessionPrivacyScreen(requestedPrivacy);
      if (_closed) return;
    }
    if (config.mode == ScreenMode.control &&
        service.allowControl &&
        (canControlPeer?.call() ?? true) &&
        !(service.permissions?.input ?? false)) {
      final perms = await service.refreshPermissions();
      if (_closed) return;
      if (!perms.input && !service._autoPromptedInput) {
        service._autoPromptedInput = true;
        unawaited(service.requestPermissions(screen: false, input: true));
      }
    }

    var displayChanged = false;
    if (config.displayId case final requestedId?
        when requestedId != activeDisplay.id) {
      ScreenDisplay? matched = _findDisplay(_displays, requestedId);
      if (matched == null) {
        final refreshed = await host.listDisplays();
        if (_closed) return;
        if (refreshed.isNotEmpty) {
          _displays = refreshed;
          matched = _findDisplay(_displays, requestedId);
        }
      }
      if (matched != null) {
        activeDisplay = matched;
        displayChanged = true;
      }
    }

    if (config.forceIdr &&
        config.mode == null &&
        !config.hasProfileOverride &&
        !displayChanged) {
      final recovery = rateController.requestIdr();
      if (recovery != null) {
        final profile = recovery.profile;
        await host.updateCapture(
          maxWidth: profile.maxWidth,
          maxHeight: profile.maxHeight,
          fps: profile.fps,
          bitrateKbps: profile.bitrateKbps,
          forceIdr: recovery.forceIdr,
        );
      }
      return;
    }

    final adj = rateController.applyClientConfig(config);
    final profile = adj.profile;
    await host.updateCapture(
      displayId: displayChanged ? activeDisplay.id : null,
      maxWidth: profile.maxWidth,
      maxHeight: profile.maxHeight,
      fps: profile.fps,
      bitrateKbps: profile.bitrateKbps,
      forceIdr: adj.forceIdr || displayChanged,
    );
    if (_closed) return;

    service._syncBanner(this);
    sendStatus();
  }

  /// Refreshes display metadata and restarts native capture after an OS
  /// resolution change so the encoder and mobile aspect ratio update cleanly.
  Future<void> reloadAfterResolutionChange() async {
    if (_closed) return;
    final refreshed = await host.listDisplays();
    if (_closed) return;
    if (refreshed.isNotEmpty) {
      _displays = refreshed;
      final matched = _findDisplay(_displays, activeDisplay.id);
      if (matched != null) {
        activeDisplay = matched;
      }
    }
    final profile = rateController.currentProfile;
    final res = await host.startCapture(
      displayId: activeDisplay.id,
      maxWidth: profile.maxWidth,
      maxHeight: profile.maxHeight,
      fps: profile.fps,
      bitrateKbps: profile.bitrateKbps,
    );
    if (_closed) return;
    if (res.ok) {
      if (res.width > 0) _lastWidth = res.width;
      if (res.height > 0) _lastHeight = res.height;
    }
    service._syncBanner(this);
    sendStatus();
  }

  void _applyRateAdjustment(RateAdjustment adj) {
    if (_closed) return;
    final profile = adj.profile;
    unawaited(
      host.updateCapture(
        maxWidth: profile.maxWidth,
        maxHeight: profile.maxHeight,
        fps: profile.fps,
        bitrateKbps: profile.bitrateKbps,
        forceIdr: adj.forceIdr,
      ),
    );
  }

  void sendStatus({bool locked = false}) {
    final controlChannel = inputChannel ?? channel;
    if (_closed || controlChannel.isClosed) return;
    final status = ScreenHostStatus(
      displays: _displays,
      activeDisplay: activeDisplay.id,
      locked: locked,
      canControl: canControlNow,
      localInputActive: _localInputActive,
      privacyScreen: service.privacyScreenActive,
      mode: rateController.mode,
      stats: ScreenStreamStats(
        fps: rateController.currentProfile.fps.toDouble(),
        bitrateKbps: rateController.currentProfile.bitrateKbps,
        rttMs:
            rateController.smoothedRttMs?.round() ?? rateController.lastRttMs,
        droppedFrames: rateController.droppedFrames,
        sentFrames: rateController.sentFrames,
        width: _lastWidth > 0 ? _lastWidth : activeDisplay.width,
        height: _lastHeight > 0 ? _lastHeight : activeDisplay.height,
      ),
    );
    final bytes = ScreenProtocol.encode(StatusJsonPacket(status: status));
    unawaited(controlChannel.sendRaw(bytes).catchError((Object _) {}));
  }

  Future<void> close() {
    if (_closing case final closing?) return closing;
    _closed = true;
    final future = () async {
      final framesSub = _framesSub;
      final incomingSub = _incomingSub;
      final inputIncomingSub = _inputIncomingSub;
      final pathsSub = _pathsSub;
      final localInputSub = _localInputSub;
      _framesSub = null;
      _incomingSub = null;
      _inputIncomingSub = null;
      _pathsSub = null;
      _localInputSub = null;
      _localInputActive = false;
      unawaited(framesSub?.cancel());
      unawaited(incomingSub?.cancel());
      unawaited(inputIncomingSub?.cancel());
      unawaited(pathsSub?.cancel());
      unawaited(localInputSub?.cancel());
      unawaited(channel.close());
      final dedicatedInput = inputChannel;
      if (dedicatedInput != null) {
        unawaited(dedicatedInput.close());
      }
      try {
        await host.stopCapture();
      } on Object {
        // Ignore teardown errors from native capture.
      }
      service._onSessionClosed(this);
    }();
    return _closing = future;
  }

  static bool _isReleaseOnlyEvent(ScreenInputEvent event) => switch (event) {
    KeyCodeEvent(:final down) => !down,
    _ => false,
  };

  static ScreenDisplay? _findDisplay(List<ScreenDisplay> displays, int id) {
    for (final d in displays) {
      if (d.id == id) return d;
    }
    return null;
  }
}
