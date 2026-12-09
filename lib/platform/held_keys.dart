import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../workspace/window_controls.dart';
import 'app_platform.dart';
import 'event_log.dart';

/// The modifier keys held, as the system has them: to make the app's own
/// ([HardwareKeyboard]) right.
///
/// The app's can keep one held after it went up, its key up lost (the
/// app out of front then, an input method or a system shortcut taking it).
/// The engine checks the system's modifiers at each mouse event, but
/// against what it has itself, not against the app's (macOS); on Windows
/// only Shift and Ctrl, as the pointer moves. Till the key was pressed
/// again, a click was then taken as ⌘- or Ctrl-clicked, a key typed as a
/// shortcut (1 typing nothing, N2S9TV9F).
///
/// So the system is asked: as the app comes in front, at a press while the
/// app has one held, and before a click is taken as one with ⌘ or Ctrl
/// ([commandOrControl]). One the app has held and the system has not is
/// let go, and written to the event log (under `keys`).
abstract final class HeldKeys {
  /// Each modifier the system tells of, by its name there (see the windows'
  /// `heldModifiers`), and its keys, on either side.
  static const _modifiers = {
    'shift': [LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.shiftRight],
    'control': [
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.controlRight,
    ],
    'alt': [LogicalKeyboardKey.altLeft, LogicalKeyboardKey.altRight],
    'meta': [LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.metaRight],
  };

  static bool _started = false;
  static bool _syncing = false;
  static DateTime? _lastKeySync;
  static ui.KeyDataCallback? _innerOnKeyData;
  static bool _keyDataFilterInstalled = false;
  static DateTime? _lastDropLog;
  static int _droppedMetaCount = 0;

  /// How long the system is waited for: then the app's taken as it is.
  static const _patience = Duration(milliseconds: 300);

  /// Minimum interval between key-triggered modifier checks.
  static const _keySyncGap = Duration(milliseconds: 200);

  /// Minimum interval between dropped synthesized-Meta diagnostic logs.
  static const _dropLogGap = Duration(seconds: 2);

  /// The system asked, from the app's start: on the desktop.
  static void start() {
    if (_started) return;
    _started = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute((event) {
      if (event is PointerDownEvent && _anyHeld) unawaited(sync('a press'));
    });
    HardwareKeyboard.instance.addHandler(_handleKey);
    AppLifecycleListener(onResume: () => unawaited(sync('back in front')));
    if (AppPlatform.isWindows) {
      _installWindowsKeyDataFilter();
    }
  }

  /// Wraps [ui.PlatformDispatcher.onKeyData] on Windows once Flutter's
  /// `ServicesBinding._initKeyboard` has installed `KeyEventManager.handleKeyData`,
  /// dropping phantom engine-synthesized Meta (Win) key downs before they can
  /// poison [HardwareKeyboard] (#1444).
  static void _installWindowsKeyDataFilter({int remainingAttempts = 20}) {
    if (_keyDataFilterInstalled) return;
    final dispatcher = ui.PlatformDispatcher.instance;
    final current = dispatcher.onKeyData;
    if (current == null) {
      if (remainingAttempts <= 0) return;
      Future<void>.delayed(const Duration(milliseconds: 50), () {
        _installWindowsKeyDataFilter(remainingAttempts: remainingAttempts - 1);
      });
      return;
    }
    if (identical(current, _handleWindowsKeyData)) {
      _keyDataFilterInstalled = true;
      return;
    }
    _innerOnKeyData = current;
    _keyDataFilterInstalled = true;
    dispatcher.onKeyData = _handleWindowsKeyData;
  }

  static bool _isMetaKeyData(ui.KeyData data) =>
      data.logical == LogicalKeyboardKey.metaLeft.keyId ||
      data.logical == LogicalKeyboardKey.metaRight.keyId ||
      data.physical == PhysicalKeyboardKey.metaLeft.usbHidUsage ||
      data.physical == PhysicalKeyboardKey.metaRight.usbHidUsage;

  /// Whether [data] from the Windows embedder should be dropped before
  /// [HardwareKeyboard] processes it (#1444).
  ///
  /// Drops engine-synthesized Meta (Win) `down` events produced by
  /// `KeyboardKeyEmbedderHandler::SynchronizeCriticalPressedStates` when Win32
  /// `GetKeyState(VK_LWIN/VK_RWIN)` is stale, and drops any orphan Meta `up` or
  /// `repeat` whose physical key is not currently pressed in [HardwareKeyboard]
  /// so skipping a synthesized `down` never triggers framework key-state
  /// assertions later. Always preserves Flutter's empty `(0, 0)` transit-mode
  /// probe packet.
  @visibleForTesting
  static bool shouldDropWindowsKeyData(
    ui.KeyData data, {
    HardwareKeyboard? keyboard,
  }) {
    if (data.physical == 0 && data.logical == 0) return false;
    if (!_isMetaKeyData(data)) return false;

    if (data.synthesized && data.type == ui.KeyEventType.down) {
      return true;
    }
    if (data.type == ui.KeyEventType.up ||
        data.type == ui.KeyEventType.repeat) {
      final state = keyboard ?? HardwareKeyboard.instance;
      if (!state.isPhysicalKeyPressed(PhysicalKeyboardKey(data.physical))) {
        return true;
      }
    }
    return false;
  }

  static bool _handleWindowsKeyData(ui.KeyData data) {
    if (shouldDropWindowsKeyData(data)) {
      _logDroppedWindowsMeta(data);
      return false;
    }
    return _innerOnKeyData?.call(data) ?? false;
  }

  static void _logDroppedWindowsMeta(ui.KeyData data) {
    if (!data.synthesized || data.type != ui.KeyEventType.down) return;
    _droppedMetaCount += 1;
    final now = DateTime.now();
    final last = _lastDropLog;
    if (last != null && now.difference(last) < _dropLogGap) return;
    final count = _droppedMetaCount;
    _droppedMetaCount = 0;
    _lastDropLog = now;
    final label = data.logical == LogicalKeyboardKey.metaRight.keyId
        ? 'Meta Right'
        : 'Meta Left';
    final countNote = count > 1 ? ' (x$count)' : '';
    appEvent(
      'keys',
      'dropped synthesized $label down$countNote '
          '(physical=0x${data.physical.toRadixString(16)}, '
          'logical=0x${data.logical.toRadixString(16)})',
    );
  }

  /// Checks with the system after a non-modifier key goes up while a modifier
  /// still appears held (e.g. Backspace or Ctrl+X ignored while Meta Left is
  /// stuck, without the user clicking the mouse, R5EXWM9N).
  @visibleForTesting
  static bool handleKeyForTest(KeyEvent event) => _handleKey(event);

  static bool _handleKey(KeyEvent event) {
    if (event is! KeyUpEvent || !_anyHeld || _isModifier(event.logicalKey)) {
      return false;
    }
    if (_syncing) return false;
    final now = DateTime.now();
    final last = _lastKeySync;
    if (last != null && now.difference(last) < _keySyncGap) return false;
    _lastKeySync = now;
    unawaited(sync('a key'));
    return false;
  }

  static bool _isModifier(LogicalKeyboardKey key) {
    for (final keys in _modifiers.values) {
      if (keys.contains(key)) return true;
    }
    return false;
  }

  @visibleForTesting
  static void debugReset() {
    _lastKeySync = null;
    _lastDropLog = null;
    _droppedMetaCount = 0;
  }

  static Future<Map<String, Object?>?> _queryHeldModifiers() async {
    final viewId = WindowControls.activeViewId;
    try {
      return await WindowControls.channelFor(viewId)
          .invokeMapMethod<String, Object?>('heldModifiers')
          .timeout(_patience);
    } on MissingPluginException {
      if (viewId == 0) rethrow;
      return await WindowControls.channelFor(0)
          .invokeMapMethod<String, Object?>('heldModifiers')
          .timeout(_patience);
    }
  }

  /// Whether ⌘ or Ctrl is held, either on any platform, for a click now:
  /// the app's, made right by the system's first when the app has one held.
  /// As the app has it where the system cannot be asked.
  static Future<bool> commandOrControl() async {
    final keyboard = HardwareKeyboard.instance;
    if (!keyboard.isMetaPressed && !keyboard.isControlPressed) return false;
    await sync('a click with ⌘ or Ctrl');
    return keyboard.isMetaPressed || keyboard.isControlPressed;
  }

  /// Lets go of the modifiers the app has held and the system has not;
  /// [why], for the log.
  static Future<void> sync(String why) async {
    if (!_anyHeld) return;
    _syncing = true;
    final keyboard = HardwareKeyboard.instance;
    final before = keyboard.physicalKeysPressed.toSet();
    final Map<String, Object?> raw;
    try {
      raw = await _queryHeldModifiers() ?? const {};
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    } on TimeoutException {
      return;
    } finally {
      _syncing = false;
    }
    final system = <String, bool>{
      for (final name in _modifiers.keys)
        if (raw[name] is bool) name: raw[name]! as bool,
    };
    final diag = raw['diag'] is String ? raw['diag']! as String : null;
    // A key pressed or let go meanwhile: what was answered may be old.
    final after = keyboard.physicalKeysPressed;
    if (system.isEmpty ||
        after.length != before.length ||
        !before.containsAll(after)) {
      return;
    }
    letGo(system, why, diag: diag);
  }

  /// Lets go of the modifiers the app has held that [system] (each by its
  /// name, held or not) has not: as their key up would.
  @visibleForTesting
  static void letGo(Map<String, bool> system, String why, {String? diag}) {
    final keyboard = HardwareKeyboard.instance;
    final stale = <PhysicalKeyboardKey, LogicalKeyboardKey>{};
    for (final physical in keyboard.physicalKeysPressed) {
      final logical = keyboard.lookUpLayout(physical);
      if (logical == null) continue;
      for (final MapEntry(key: name, value: keys) in _modifiers.entries) {
        if (keys.contains(logical) && system[name] == false) {
          stale[physical] = logical;
        }
      }
    }
    // Check deprecated RawKeyboard too: if KeyEventManager ever entered legacy
    // rawKeyData transit mode, _convertRawEventAndStore copies stale keys from
    // RawKeyboard back into HardwareKeyboard on every subsequent keystroke
    // (#1444).
    // ignore: deprecated_member_use
    final raw = RawKeyboard.instance;
    final staleRaw = <PhysicalKeyboardKey, LogicalKeyboardKey>{};
    // ignore: deprecated_member_use
    for (final physical in raw.physicalKeysPressed) {
      // ignore: deprecated_member_use
      final logical = raw.lookUpLayout(physical);
      if (logical == null) continue;
      for (final MapEntry(key: name, value: keys) in _modifiers.entries) {
        if (keys.contains(logical) && system[name] == false) {
          staleRaw[physical] = logical;
        }
      }
    }
    if (stale.isEmpty && staleRaw.isEmpty) return;
    if (staleRaw.isNotEmpty) {
      // RawKeyboard has no per-key remove API; clearKeysPressed() wipes stale
      // Windows-plane modifiers (like 0x160000005b) that _synchronizeModifiers
      // ignores.
      // ignore: deprecated_member_use, invalid_use_of_visible_for_testing_member
      raw.clearKeysPressed();
    }
    for (final MapEntry(key: physical, value: logical) in stale.entries) {
      keyboard.handleKeyEvent(
        KeyUpEvent(
          physicalKey: physical,
          logicalKey: logical,
          timeStamp: Duration.zero,
          synthesized: true,
        ),
      );
    }
    final reported = stale.isNotEmpty ? stale : staleRaw;
    final names = reported.entries
        .map(
          (entry) =>
              '${entry.value.keyLabel} '
              '(0x${entry.key.usbHidUsage.toRadixString(16)})',
        )
        .join(', ');
    final rawNote = staleRaw.isNotEmpty
        ? ' | raw=${staleRaw.keys.map((k) => '0x${k.usbHidUsage.toRadixString(16)}').join(',')}'
        : '';
    final diagNote = diag != null && diag.isNotEmpty ? ' | $diag' : '';
    appEvent(
      'keys',
      'held for the app, not the system ($why): $names; let go$rawNote$diagNote',
    );
  }

  static bool get _anyHeld {
    final keyboard = HardwareKeyboard.instance;
    return keyboard.isShiftPressed ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed;
  }
}
