import 'dart:async';

import 'package:flutter/foundation.dart';

import '../platform/event_log.dart';

/// Availability mode of this desktop host peer, mirroring `HostRunState` in
/// `packages/bao_proto/proto/baocode/v3/handshake.proto`.
///
/// Phase 1 (#1130) runs [onlineHeadless] inside the desktop app hidden behind
/// the macOS menu bar or Windows system tray; Phase 2 will extract a
/// standalone `baocode-hostd` daemon sharing the same state values.
enum HostRunState {
  /// At least one app window is visible for direct user interaction.
  onlineInteractive(1),

  /// All windows are hidden to the menu bar / system tray while background
  /// Mesh and remote services remain active.
  onlineHeadless(2),

  /// The operating system is entering or currently in sleep/suspend.
  sleeping(3),

  /// The user explicitly quit the application.
  offline(4);

  const HostRunState(this.protoValue);

  /// Wire enum value matching `baocode.v3.HostRunState`.
  final int protoValue;
}

/// Reason a graceful offline notification is emitted before sleep or shutdown,
/// mirroring `OfflineReason` in `packages/bao_proto/proto/baocode/v3/mesh.proto`.
enum GoingOfflineReason {
  /// System is suspending (`NSWorkspace.willSleepNotification` / `PBT_APMSUSPEND`).
  sleep(1),

  /// User explicitly requested application quit.
  quit(2),

  /// Process is restarting (e.g. update apply).
  restarting(3),

  /// Network connectivity was lost unexpectedly.
  networkLost(4);

  const GoingOfflineReason(this.protoValue);

  /// Wire enum value matching `baocode.v3.OfflineReason`.
  final int protoValue;
}

/// Decision returned by [BackgroundHostController.handleCloseLastWindow].
enum CloseLastWindowAction {
  /// Hide the last window into the menu bar / system tray and stay online.
  hideToTray,

  /// Keep the window on the taskbar (minimized) because no tray icon could be
  /// ensured to bring it back (#1107).
  minimizeFallback,

  /// Proceed with the normal quit flow (`keepAliveInBackground` is off or the
  /// host is already shutting down).
  quit,
}

/// Logical action identifiers for background-host tray menu entries.
enum BackgroundTrayMenuAction {
  /// Disabled status header showing current mode and connected device count.
  status,

  /// Brings the app window back to the foreground.
  openWindow,

  /// Pauses or resumes background peer connections without quitting.
  toggleBackground,

  /// Requests a full application exit.
  quit,
}

/// A single menu item descriptor derived from [BackgroundTraySnapshot].
@immutable
class BackgroundTrayMenuItem {
  const BackgroundTrayMenuItem({
    required this.action,
    required this.label,
    required this.enabled,
  });

  final BackgroundTrayMenuAction action;
  final String label;
  final bool enabled;

  /// Stable identifier suitable for platform menu bridges.
  String get id => action.name;

  @override
  bool operator ==(Object other) =>
      other is BackgroundTrayMenuItem &&
      other.action == action &&
      other.label == label &&
      other.enabled == enabled;

  @override
  int get hashCode => Object.hash(action, label, enabled);

  @override
  String toString() =>
      'BackgroundTrayMenuItem($id, "$label", enabled: $enabled)';
}

/// Localized label and formatter set for [BackgroundTraySnapshot].
///
/// Defaults use concise English strings; callers can override them with
/// `AppLocalizations` values when binding to the desktop UI.
@immutable
class BackgroundTrayLabels {
  const BackgroundTrayLabels({
    this.openWindow = 'Open Window',
    this.pauseBackground = 'Pause Background Connections',
    this.resumeBackground = 'Resume Background Connections',
    this.quit = 'Quit BaoCode',
    this.interactiveStatus = _defaultInteractiveStatus,
    this.backgroundStatus = _defaultBackgroundStatus,
    this.pausedStatus = 'Background connections paused',
    this.sleepingStatus = 'Sleeping',
    this.offlineStatus = 'Offline',
  });

  static const defaults = BackgroundTrayLabels();

  final String openWindow;
  final String pauseBackground;
  final String resumeBackground;
  final String quit;
  final String Function(int connectedDevices) interactiveStatus;
  final String Function(int connectedDevices) backgroundStatus;
  final String pausedStatus;
  final String sleepingStatus;
  final String offlineStatus;

  static String _defaultInteractiveStatus(int count) =>
      count > 0 ? 'Online ($count connected)' : 'Online';

  static String _defaultBackgroundStatus(int count) =>
      'Running in background ($count connected)';
}

/// Snapshot of the tray status line, tooltip, and menu items reflecting the
/// current [BackgroundHostController] state.
@immutable
class BackgroundTraySnapshot {
  const BackgroundTraySnapshot({
    required this.runState,
    required this.keepAliveInBackground,
    required this.backgroundPaused,
    required this.connectedDeviceCount,
    required this.statusLabel,
    required this.tooltip,
    required this.menuItems,
  });

  final HostRunState runState;
  final bool keepAliveInBackground;
  final bool backgroundPaused;
  final int connectedDeviceCount;
  final String statusLabel;
  final String tooltip;
  final List<BackgroundTrayMenuItem> menuItems;

  /// Label dictionary ready to merge into `TrayState.labels`.
  Map<String, String> toTrayLabels() => {
    for (final item in menuItems) item.id: item.label,
  };

  @override
  bool operator ==(Object other) =>
      other is BackgroundTraySnapshot &&
      other.runState == runState &&
      other.keepAliveInBackground == keepAliveInBackground &&
      other.backgroundPaused == backgroundPaused &&
      other.connectedDeviceCount == connectedDeviceCount &&
      other.statusLabel == statusLabel &&
      other.tooltip == tooltip &&
      listEquals(other.menuItems, menuItems);

  @override
  int get hashCode => Object.hash(
    runState,
    keepAliveInBackground,
    backgroundPaused,
    connectedDeviceCount,
    statusLabel,
    tooltip,
    Object.hashAll(menuItems),
  );
}

/// Coordinates Phase 1 (#1130) headless desktop keep-alive via the existing
/// macOS menu bar / Windows system tray.
///
/// Responsibilities:
/// - Tracks [HostRunState] (`onlineInteractive`, `onlineHeadless`, `sleeping`,
///   `offline`).
/// - Intercepts closing the last window when [keepAliveInBackground] is on,
///   ensuring a tray icon exists before hiding and pausing redundant UI frame
///   rendering via [onRenderPaused].
/// - Runs a bounded [onGoingOffline] hook (default 300 ms) before OS sleep or
///   explicit quit so OS suspend/shutdown is never stalled.
/// - Restores the pre-sleep state (interactive or headless) and fires
///   [onDidWake] when the system wakes.
/// - Produces dynamic [BackgroundTraySnapshot] descriptors reflecting connected
///   device count and one-click Open Window / Pause Background / Quit actions.
///
/// To receive native sleep/wake notifications from `baocode/attention`, bind:
/// ```dart
/// ChannelAttentionHost.instance.onWillSleep =
///     () => unawaited(controller.notifySystemWillSleep());
/// ChannelAttentionHost.instance.onDidWake =
///     () => unawaited(controller.notifySystemDidWake());
/// ```
class BackgroundHostController extends ChangeNotifier {
  BackgroundHostController({
    this._keepAliveInBackground = false,
    HostRunState initialState = HostRunState.onlineInteractive,
    int connectedDeviceCount = 0,
    this._backgroundPaused = false,
    this.goingOfflineTimeout = defaultGoingOfflineTimeout,
    this.labels = BackgroundTrayLabels.defaults,
    this.ensureTray,
    this.onRenderPaused,
    this.onGoingOffline,
    this.onDidWake,
    this.onBackgroundPausedChanged,
    this.onTraySnapshotChanged,
  }) : _runState = initialState,
       _connectedDeviceCount = connectedDeviceCount < 0
           ? 0
           : connectedDeviceCount,
       _renderPaused = initialState == HostRunState.onlineHeadless {
    _lastSnapshot = _buildSnapshot();
  }

  /// Upper bound for [onGoingOffline] so sleep or quit is never blocked.
  static const Duration defaultGoingOfflineTimeout = Duration(
    milliseconds: 300,
  );

  /// Maximum time allowed for [onGoingOffline] to finish before proceeding.
  final Duration goingOfflineTimeout;

  /// Labels and formatters used to compose [traySnapshot].
  final BackgroundTrayLabels labels;

  /// Ensures the native menu bar / system tray icon is present before hiding
  /// the last window. When omitted, defaults to assuming a tray icon exists.
  final Future<bool> Function()? ensureTray;

  /// Invoked when UI frame rendering should be paused (`true`) after hiding
  /// to tray, or resumed (`false`) when returning to interactive mode.
  final void Function(bool paused)? onRenderPaused;

  /// Invoked before entering [HostRunState.sleeping] or [HostRunState.offline].
  /// Bounded by [goingOfflineTimeout]; errors and timeouts are logged and never
  /// rethrown.
  final Future<void> Function(GoingOfflineReason reason)? onGoingOffline;

  /// Invoked after waking from [HostRunState.sleeping] so networking layers
  /// can call `networkChanged()` and broadcast updated presence.
  final FutureOr<void> Function()? onDidWake;

  /// Invoked when the user toggles pausing/resuming background connections.
  final void Function(bool paused)? onBackgroundPausedChanged;

  /// Invoked whenever [traySnapshot] changes.
  final void Function(BackgroundTraySnapshot snapshot)? onTraySnapshotChanged;

  HostRunState _runState;
  HostRunState? _stateBeforeSleep;
  bool _keepAliveInBackground;
  int _connectedDeviceCount;
  bool _backgroundPaused;
  bool _renderPaused;
  int _transitionSeq = 0;
  Future<void>? _pendingSleep;
  Future<void>? _pendingQuit;
  bool _disposed = false;
  late BackgroundTraySnapshot _lastSnapshot;

  /// Current host availability mode.
  HostRunState get runState => _runState;

  /// Whether closing the last window hides into the tray instead of quitting.
  bool get keepAliveInBackground => _keepAliveInBackground;

  /// Number of currently connected peer devices shown in the tray status.
  int get connectedDeviceCount => _connectedDeviceCount;

  /// Whether background peer connections are temporarily paused from the tray.
  bool get backgroundPaused => _backgroundPaused;

  /// Whether UI rendering is currently paused (headless mode).
  bool get isRenderPaused => _renderPaused;

  /// Current derived tray status text, tooltip, and menu items.
  BackgroundTraySnapshot get traySnapshot => _lastSnapshot;

  /// Updates whether closing the last window keeps the host running in the
  /// background behind the menu bar / system tray.
  void setKeepAliveInBackground(bool value) {
    if (_keepAliveInBackground == value) return;
    _keepAliveInBackground = value;
    _emitChange();
  }

  /// Updates the number of connected remote devices displayed in the tray.
  void setConnectedDeviceCount(int count) {
    final normalized = count < 0 ? 0 : count;
    if (_connectedDeviceCount == normalized) return;
    _connectedDeviceCount = normalized;
    _emitChange();
  }

  /// Sets whether background peer connections are paused.
  void setBackgroundPaused(bool paused) {
    if (_backgroundPaused == paused) return;
    _backgroundPaused = paused;
    try {
      onBackgroundPausedChanged?.call(paused);
    } catch (error) {
      appEvent('tray', 'onBackgroundPausedChanged($paused) failed: $error');
    }
    _emitChange();
  }

  /// Toggles pausing/resuming background peer connections from the tray menu.
  void toggleBackgroundPaused() => setBackgroundPaused(!_backgroundPaused);

  /// Intercepts closing the last visible window.
  ///
  /// Returns [CloseLastWindowAction.hideToTray] and switches to
  /// [HostRunState.onlineHeadless] (pausing UI rendering) when
  /// [keepAliveInBackground] is enabled and the tray icon is available.
  Future<CloseLastWindowAction> handleCloseLastWindow() async {
    if (_runState == HostRunState.offline ||
        _pendingQuit != null ||
        !_keepAliveInBackground) {
      return CloseLastWindowAction.quit;
    }
    if (_runState == HostRunState.onlineHeadless && _pendingSleep == null) {
      return CloseLastWindowAction.hideToTray;
    }
    final trayReady = await _checkTrayAvailable();
    if (!trayReady) {
      appEvent('tray', 'keep-alive close without tray icon: minimizing');
      return CloseLastWindowAction.minimizeFallback;
    }
    if (_runState == HostRunState.offline ||
        _pendingQuit != null ||
        !_keepAliveInBackground) {
      return CloseLastWindowAction.quit;
    }
    if (_runState == HostRunState.sleeping || _pendingSleep != null) {
      _stateBeforeSleep = HostRunState.onlineHeadless;
      return CloseLastWindowAction.hideToTray;
    }
    _transitionSeq++;
    _runState = HostRunState.onlineHeadless;
    _setRenderPaused(true);
    _emitChange();
    return CloseLastWindowAction.hideToTray;
  }

  /// Handles clicking "Open Window" in the tray menu or clicking the system
  /// icon. Restores [HostRunState.onlineInteractive] and resumes rendering.
  void handleOpenWindow() {
    if (_runState == HostRunState.offline || _pendingQuit != null) return;
    if (_runState == HostRunState.sleeping || _pendingSleep != null) {
      _stateBeforeSleep = HostRunState.onlineInteractive;
      return;
    }
    if (_runState == HostRunState.onlineInteractive) return;
    _transitionSeq++;
    _runState = HostRunState.onlineInteractive;
    _setRenderPaused(false);
    _emitChange();
  }

  /// Dispatches a tray menu action selected by the user.
  Future<void> handleTrayMenuAction(BackgroundTrayMenuAction action) async {
    switch (action) {
      case BackgroundTrayMenuAction.status:
        return;
      case BackgroundTrayMenuAction.openWindow:
        handleOpenWindow();
      case BackgroundTrayMenuAction.toggleBackground:
        toggleBackgroundPaused();
      case BackgroundTrayMenuAction.quit:
        await notifyAppWillQuit();
    }
  }

  /// Called when the OS notifies that the machine is about to sleep.
  ///
  /// Invokes [onGoingOffline] with [GoingOfflineReason.sleep] bounded by
  /// [goingOfflineTimeout], then transitions to [HostRunState.sleeping].
  Future<void> notifySystemWillSleep() {
    if (_runState == HostRunState.offline ||
        _runState == HostRunState.sleeping ||
        _pendingQuit != null) {
      return Future<void>.value();
    }
    final inFlight = _pendingSleep;
    if (inFlight != null) return inFlight;

    final seq = ++_transitionSeq;
    _stateBeforeSleep = _runState;
    late final Future<void> operation;
    operation = _completeSleep(seq).whenComplete(() {
      if (identical(_pendingSleep, operation)) {
        _pendingSleep = null;
      }
    });
    _pendingSleep = operation;
    return operation;
  }

  Future<void> _completeSleep(int seq) async {
    await _runGoingOffline(GoingOfflineReason.sleep);
    // Wake or quit may have superseded this sleep transition while awaiting.
    if (seq != _transitionSeq ||
        _runState == HostRunState.offline ||
        _pendingQuit != null) {
      return;
    }
    _runState = HostRunState.sleeping;
    _emitChange();
  }

  /// Called when the OS notifies that the machine has woken from sleep.
  ///
  /// Restores the pre-sleep state ([HostRunState.onlineHeadless] if hidden,
  /// [HostRunState.onlineInteractive] if visible) and invokes [onDidWake].
  /// Safe and idempotent against duplicate wake notifications.
  Future<void> notifySystemDidWake() async {
    if (_runState == HostRunState.offline || _pendingQuit != null) return;
    final wasSleepInFlight = _pendingSleep != null;
    if (_runState != HostRunState.sleeping && !wasSleepInFlight) return;

    _transitionSeq++;
    _pendingSleep = null;
    final restored = _stateBeforeSleep ?? HostRunState.onlineInteractive;
    _stateBeforeSleep = null;

    final stateChanged = _runState != restored;
    _runState = restored;
    _setRenderPaused(restored == HostRunState.onlineHeadless);
    if (stateChanged) {
      _emitChange();
    }
    await _invokeOnDidWake();
  }

  /// Called before explicit application exit (e.g. tray "Quit BaoCode" or
  /// confirmed Cmd+Q / Alt+F4).
  ///
  /// Invokes [onGoingOffline] with [GoingOfflineReason.quit] bounded by
  /// [goingOfflineTimeout], transitions to [HostRunState.offline], and returns
  /// so the caller can proceed with termination.
  Future<void> notifyAppWillQuit() {
    if (_runState == HostRunState.offline) return Future<void>.value();
    final inFlight = _pendingQuit;
    if (inFlight != null) return inFlight;

    _transitionSeq++;
    _pendingSleep = null;
    _stateBeforeSleep = null;
    late final Future<void> operation;
    operation = _completeQuit().whenComplete(() {
      if (identical(_pendingQuit, operation)) {
        _pendingQuit = null;
      }
    });
    _pendingQuit = operation;
    return operation;
  }

  Future<void> _completeQuit() async {
    await _runGoingOffline(GoingOfflineReason.quit);
    _runState = HostRunState.offline;
    _emitChange();
  }

  Future<bool> _checkTrayAvailable() async {
    final checker = ensureTray;
    if (checker == null) return true;
    try {
      return await checker();
    } catch (error) {
      appEvent('tray', 'ensureTray failed: $error');
      return false;
    }
  }

  void _setRenderPaused(bool paused) {
    if (_renderPaused == paused) return;
    _renderPaused = paused;
    try {
      onRenderPaused?.call(paused);
    } catch (error) {
      appEvent('tray', 'onRenderPaused($paused) failed: $error');
    }
  }

  Future<void> _runGoingOffline(GoingOfflineReason reason) async {
    final callback = onGoingOffline;
    if (callback == null) return;
    var logged = false;
    void logFailure(Object error) {
      if (logged) return;
      logged = true;
      appEvent('tray', 'onGoingOffline(${reason.name}) failed: $error');
    }

    try {
      final task = callback(reason);
      // Prevent unhandled async errors if the task fails after timeout.
      unawaited(
        task.catchError((Object error, StackTrace _) => logFailure(error)),
      );
      await task.timeout(goingOfflineTimeout);
    } on TimeoutException {
      appEvent(
        'tray',
        'onGoingOffline(${reason.name}) timed out after '
            '${goingOfflineTimeout.inMilliseconds}ms',
      );
    } catch (error) {
      logFailure(error);
    }
  }

  Future<void> _invokeOnDidWake() async {
    final callback = onDidWake;
    if (callback == null) return;
    try {
      await callback();
    } catch (error) {
      appEvent('tray', 'onDidWake failed: $error');
    }
  }

  BackgroundTraySnapshot _buildSnapshot() {
    final statusLabel = switch (_runState) {
      HostRunState.offline => labels.offlineStatus,
      HostRunState.sleeping => labels.sleepingStatus,
      HostRunState.onlineHeadless when _backgroundPaused => labels.pausedStatus,
      HostRunState.onlineHeadless => labels.backgroundStatus(
        _connectedDeviceCount,
      ),
      HostRunState.onlineInteractive when _backgroundPaused =>
        labels.pausedStatus,
      HostRunState.onlineInteractive => labels.interactiveStatus(
        _connectedDeviceCount,
      ),
    };
    final tooltip = 'BaoCode · $statusLabel';
    final menuItems = <BackgroundTrayMenuItem>[
      BackgroundTrayMenuItem(
        action: BackgroundTrayMenuAction.status,
        label: statusLabel,
        enabled: false,
      ),
      BackgroundTrayMenuItem(
        action: BackgroundTrayMenuAction.openWindow,
        label: labels.openWindow,
        enabled: _runState != HostRunState.offline,
      ),
      BackgroundTrayMenuItem(
        action: BackgroundTrayMenuAction.toggleBackground,
        label: _backgroundPaused
            ? labels.resumeBackground
            : labels.pauseBackground,
        enabled: _runState != HostRunState.offline,
      ),
      BackgroundTrayMenuItem(
        action: BackgroundTrayMenuAction.quit,
        label: labels.quit,
        enabled: _runState != HostRunState.offline,
      ),
    ];
    return BackgroundTraySnapshot(
      runState: _runState,
      keepAliveInBackground: _keepAliveInBackground,
      backgroundPaused: _backgroundPaused,
      connectedDeviceCount: _connectedDeviceCount,
      statusLabel: statusLabel,
      tooltip: tooltip,
      menuItems: menuItems,
    );
  }

  void _emitChange() {
    if (_disposed) return;
    final next = _buildSnapshot();
    final snapshotChanged = next != _lastSnapshot;
    _lastSnapshot = next;
    if (snapshotChanged) {
      try {
        onTraySnapshotChanged?.call(next);
      } catch (error) {
        appEvent('tray', 'onTraySnapshotChanged failed: $error');
      }
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
