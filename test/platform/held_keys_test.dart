import 'dart:async';
import 'dart:ui' as ui;

import 'package:baocode/chat/panels/reply_suggestion_bar.dart';
import 'package:baocode/platform/held_keys.dart';
import 'package:baocode/workspace/window_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const channel = MethodChannel('baocode/window');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// The system's answer: [held] the modifiers held, the others not.
  void system(Set<String> held, {Future<void>? after}) =>
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'heldModifiers');
        await after;
        return {
          for (final name in ['shift', 'control', 'alt', 'meta'])
            name: held.contains(name),
        };
      });

  tearDown(() {
    WindowControls.activeViewId = 0;
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('baocode/window.2'),
      null,
    );
  });

  testWidgets('a modifier the app missed going up is let go', (tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    // Up where the app did not hear: still held for it.
    system({'shift'});
    expect(await HeldKeys.commandOrControl(), isFalse);
    expect(HardwareKeyboard.instance.isMetaPressed, isFalse);
    // One the system has held stays.
    expect(HardwareKeyboard.instance.isShiftPressed, isTrue);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  });

  testWidgets('one held for both stays held', (tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    system({'control'});
    expect(await HeldKeys.commandOrControl(), isTrue);
    expect(HardwareKeyboard.instance.isControlPressed, isTrue);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  });

  testWidgets('the system not answering: as the app has it', (tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect(await HeldKeys.commandOrControl(), isTrue);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    // Nothing held: not asked.
    var asked = false;
    messenger.setMockMethodCallHandler(channel, (_) async => asked = true);
    expect(await HeldKeys.commandOrControl(), isFalse);
    expect(asked, isFalse);
  });

  testWidgets('a key meanwhile: the answer left, maybe old', (tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    final answer = Completer<void>();
    system(const {}, after: answer.future);
    final held = HeldKeys.commandOrControl();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
    answer.complete();
    expect(await held, isTrue);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  });

  testWidgets('a suggested reply clicked with ⌘ held only for the app: '
      'put in, not picked beside the others', (tester) async {
    final picked = <String>[];
    final toggled = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReplySuggestionBar(
            suggestions: const ['one', 'two'],
            onPick: picked.add,
            onToggle: toggled.add,
            onSend: (_) {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    system(const {});
    await tester.tap(find.text('one'));
    await tester.pump();
    expect(picked, ['one']);
    expect(toggled, isEmpty);

    // Held for both: picked beside them.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    system({'meta'});
    await tester.tap(find.text('two'));
    await tester.pump();
    expect(toggled, ['two']);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  });

  testWidgets('a non-modifier key up triggers sync when a modifier is stuck', (
    tester,
  ) async {
    HeldKeys.debugReset();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    system(const {});
    // Simulates Backspace pressed and released while Meta Left is stuck in
    // HardwareKeyboard (R5EXWM9N).
    await tester.sendKeyDownEvent(LogicalKeyboardKey.backspace);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.backspace);
    final handled = HeldKeys.handleKeyForTest(
      const KeyUpEvent(
        physicalKey: PhysicalKeyboardKey.backspace,
        logicalKey: LogicalKeyboardKey.backspace,
        timeStamp: Duration.zero,
      ),
    );
    expect(handled, isFalse);
    await tester.pump();
    expect(HardwareKeyboard.instance.isMetaPressed, isFalse);
  });

  testWidgets('Windows onKeyData filter drops synthesized Meta down and '
      'orphan Meta up/repeat while preserving real input and transit probe', (
    tester,
  ) async {
    // Empty transit-mode probe must always pass through.
    expect(
      HeldKeys.shouldDropWindowsKeyData(
        const ui.KeyData(
          timeStamp: Duration.zero,
          type: ui.KeyEventType.down,
          physical: 0,
          logical: 0,
          character: null,
          synthesized: false,
        ),
      ),
      isFalse,
    );

    // Engine-synthesized Meta Left/Right down (e.g. SynchronizeCriticalPressedStates
    // with stale GetKeyState(VK_LWIN)) must be dropped.
    expect(
      HeldKeys.shouldDropWindowsKeyData(
        ui.KeyData(
          timeStamp: Duration.zero,
          type: ui.KeyEventType.down,
          physical: PhysicalKeyboardKey.metaLeft.usbHidUsage,
          logical: LogicalKeyboardKey.metaLeft.keyId,
          character: null,
          synthesized: true,
        ),
      ),
      isTrue,
    );
    expect(
      HeldKeys.shouldDropWindowsKeyData(
        ui.KeyData(
          timeStamp: Duration.zero,
          type: ui.KeyEventType.down,
          physical: 0x160000005b, // Windows-plane fallback physical key
          logical: LogicalKeyboardKey.metaRight.keyId,
          character: null,
          synthesized: true,
        ),
      ),
      isTrue,
    );

    // Synthesized Shift/Control down must NOT be dropped.
    expect(
      HeldKeys.shouldDropWindowsKeyData(
        ui.KeyData(
          timeStamp: Duration.zero,
          type: ui.KeyEventType.down,
          physical: PhysicalKeyboardKey.controlLeft.usbHidUsage,
          logical: LogicalKeyboardKey.controlLeft.keyId,
          character: null,
          synthesized: true,
        ),
      ),
      isFalse,
    );

    // Orphan Meta up/repeat when not pressed in HardwareKeyboard must be dropped.
    expect(
      HeldKeys.shouldDropWindowsKeyData(
        ui.KeyData(
          timeStamp: Duration.zero,
          type: ui.KeyEventType.up,
          physical: PhysicalKeyboardKey.metaLeft.usbHidUsage,
          logical: LogicalKeyboardKey.metaLeft.keyId,
          character: null,
          synthesized: true,
        ),
      ),
      isTrue,
    );
    expect(
      HeldKeys.shouldDropWindowsKeyData(
        ui.KeyData(
          timeStamp: Duration.zero,
          type: ui.KeyEventType.repeat,
          physical: PhysicalKeyboardKey.metaLeft.usbHidUsage,
          logical: LogicalKeyboardKey.metaLeft.keyId,
          character: null,
          synthesized: false,
        ),
      ),
      isTrue,
    );

    // Real (non-synthesized) Meta down and matching up while pressed pass through.
    expect(
      HeldKeys.shouldDropWindowsKeyData(
        ui.KeyData(
          timeStamp: Duration.zero,
          type: ui.KeyEventType.down,
          physical: PhysicalKeyboardKey.metaLeft.usbHidUsage,
          logical: LogicalKeyboardKey.metaLeft.keyId,
          character: null,
          synthesized: false,
        ),
      ),
      isFalse,
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    expect(
      HeldKeys.shouldDropWindowsKeyData(
        ui.KeyData(
          timeStamp: Duration.zero,
          type: ui.KeyEventType.up,
          physical: PhysicalKeyboardKey.metaLeft.usbHidUsage,
          logical: LogicalKeyboardKey.metaLeft.keyId,
          character: null,
          synthesized: false,
        ),
      ),
      isFalse,
    );
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  });

  testWidgets('sync queries active window channel, handles diag payload, and '
      'falls back to main channel on MissingPluginException', (tester) async {
    const secondary = MethodChannel('baocode/window.2');
    var secondaryCalls = 0;
    messenger.setMockMethodCallHandler(secondary, (call) async {
      expect(call.method, 'heldModifiers');
      secondaryCalls++;
      return <String, Object?>{
        'shift': false,
        'control': false,
        'alt': false,
        'meta': false,
        'diag': 'lwin(a=0x0,k=0x0) rwin(a=0x0,k=0x0)',
      };
    });

    WindowControls.activeViewId = 2;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await HeldKeys.sync('test secondary');
    expect(secondaryCalls, 1);
    expect(HardwareKeyboard.instance.isMetaPressed, isFalse);

    // When the active view has no handler, fall back to the main channel (0).
    messenger.setMockMethodCallHandler(
      secondary,
      (_) async => throw MissingPluginException(),
    );
    var mainCalls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'heldModifiers');
      mainCalls++;
      return <String, Object?>{
        'shift': false,
        'control': false,
        'alt': false,
        'meta': false,
      };
    });
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await HeldKeys.sync('test fallback');
    expect(mainCalls, 1);
    expect(HardwareKeyboard.instance.isMetaPressed, isFalse);
  });

  testWidgets(
    'letGo clears stale Windows-plane Meta Left from RawKeyboard too',
    (tester) async {
      // Reproduces #1444: VK_LWIN arriving without the extended bit produces
      // physical key 0x160000005b in RawKeyboard, which RawKeyboard's own
      // _synchronizeModifiers never clears.
      // ignore: deprecated_member_use
      final raw = RawKeyboard.instance;
      // ignore: deprecated_member_use
      addTearDown(raw.clearKeysPressed);
      // ignore: deprecated_member_use
      raw.handleRawKeyEvent(
        // ignore: deprecated_member_use
        const RawKeyDownEvent(
          // ignore: deprecated_member_use
          data: RawKeyEventDataWindows(keyCode: 0x5b, scanCode: 0x5b),
        ),
      );
      // ignore: deprecated_member_use
      expect(
        raw.physicalKeysPressed,
        contains(const PhysicalKeyboardKey(0x160000005b)),
      );

      HeldKeys.letGo(const {
        'shift': false,
        'control': false,
        'alt': false,
        'meta': false,
      }, 'test raw stale');

      // ignore: deprecated_member_use
      expect(raw.physicalKeysPressed, isEmpty);
    },
  );
}
