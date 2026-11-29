import 'package:flutter/services.dart';

/// Modifier bitmask used in `KeyCodeEvent.modifiers`.
abstract final class KeyModifiers {
  static const int none = 0x00;
  static const int ctrl = 0x01;
  static const int shift = 0x02;
  static const int alt = 0x04;
  static const int meta = 0x08;
}

/// USB HID Usage Page 0x07 (Keyboard/Keypad) key codes shared across macOS,
/// Windows, and Linux native input injectors.
abstract final class HidKeys {
  // Letters A-Z (0x04..0x1D).
  static const int a = 0x04;
  static const int b = 0x05;
  static const int c = 0x06;
  static const int d = 0x07;
  static const int e = 0x08;
  static const int f = 0x09;
  static const int g = 0x0A;
  static const int h = 0x0B;
  static const int i = 0x0C;
  static const int j = 0x0D;
  static const int k = 0x0E;
  static const int l = 0x0F;
  static const int m = 0x10;
  static const int n = 0x11;
  static const int o = 0x12;
  static const int p = 0x13;
  static const int q = 0x14;
  static const int r = 0x15;
  static const int s = 0x16;
  static const int t = 0x17;
  static const int u = 0x18;
  static const int v = 0x19;
  static const int w = 0x1A;
  static const int x = 0x1B;
  static const int y = 0x1C;
  static const int z = 0x1D;

  // Top-row digits 1-9, 0 (0x1E..0x27).
  static const int digit1 = 0x1E;
  static const int digit2 = 0x1F;
  static const int digit3 = 0x20;
  static const int digit4 = 0x21;
  static const int digit5 = 0x22;
  static const int digit6 = 0x23;
  static const int digit7 = 0x24;
  static const int digit8 = 0x25;
  static const int digit9 = 0x26;
  static const int digit0 = 0x27;

  // Control & whitespace keys.
  static const int enter = 0x28;
  static const int escape = 0x29;
  static const int backspace = 0x2A;
  static const int tab = 0x2B;
  static const int space = 0x2C;

  // Punctuation.
  static const int minus = 0x2D;
  static const int equal = 0x2E;
  static const int bracketLeft = 0x2F;
  static const int bracketRight = 0x30;
  static const int backslash = 0x31;
  static const int semicolon = 0x33;
  static const int quote = 0x34;
  static const int backquote = 0x35;
  static const int comma = 0x36;
  static const int period = 0x37;
  static const int slash = 0x38;
  static const int capsLock = 0x39;

  // Function keys F1-F12 (0x3A..0x45).
  static const int f1 = 0x3A;
  static const int f2 = 0x3B;
  static const int f3 = 0x3C;
  static const int f4 = 0x3D;
  static const int f5 = 0x3E;
  static const int f6 = 0x3F;
  static const int f7 = 0x40;
  static const int f8 = 0x41;
  static const int f9 = 0x42;
  static const int f10 = 0x43;
  static const int f11 = 0x44;
  static const int f12 = 0x45;

  // System & navigation cluster (0x46..0x52).
  static const int printScreen = 0x46;
  static const int scrollLock = 0x47;
  static const int pause = 0x48;
  static const int insert = 0x49;
  static const int home = 0x4A;
  static const int pageUp = 0x4B;
  static const int delete = 0x4C;
  static const int end = 0x4D;
  static const int pageDown = 0x4E;
  static const int arrowRight = 0x4F;
  static const int arrowLeft = 0x50;
  static const int arrowDown = 0x51;
  static const int arrowUp = 0x52;

  // Modifier keys (0xE0..0xE7).
  static const int controlLeft = 0xE0;
  static const int shiftLeft = 0xE1;
  static const int altLeft = 0xE2;
  static const int metaLeft = 0xE3;
  static const int controlRight = 0xE4;
  static const int shiftRight = 0xE5;
  static const int altRight = 0xE6;
  static const int metaRight = 0xE7;

  static const int _keyboardUsagePageMask = 0xFFFF0000;
  static const int _keyboardUsagePage = 0x00070000;

  /// Extracts a USB HID Usage Page 0x07 key code from a Flutter
  /// [PhysicalKeyboardKey], returning `null` if the key is not on page 0x07.
  static int? fromPhysicalKey(PhysicalKeyboardKey key) {
    final full = key.usbHidUsage;
    if ((full & _keyboardUsagePageMask) != _keyboardUsagePage) {
      return null;
    }
    return full & 0xFFFF;
  }

  /// Maps a Flutter [LogicalKeyboardKey] to a USB HID Usage Page 0x07 key code,
  /// returning `null` if no standard HID mapping exists.
  static int? fromLogicalKey(LogicalKeyboardKey key) => _logicalToHid[key];

  static final Map<LogicalKeyboardKey, int> _logicalToHid = {
    LogicalKeyboardKey.keyA: a,
    LogicalKeyboardKey.keyB: b,
    LogicalKeyboardKey.keyC: c,
    LogicalKeyboardKey.keyD: d,
    LogicalKeyboardKey.keyE: e,
    LogicalKeyboardKey.keyF: f,
    LogicalKeyboardKey.keyG: g,
    LogicalKeyboardKey.keyH: h,
    LogicalKeyboardKey.keyI: i,
    LogicalKeyboardKey.keyJ: j,
    LogicalKeyboardKey.keyK: k,
    LogicalKeyboardKey.keyL: l,
    LogicalKeyboardKey.keyM: m,
    LogicalKeyboardKey.keyN: n,
    LogicalKeyboardKey.keyO: o,
    LogicalKeyboardKey.keyP: p,
    LogicalKeyboardKey.keyQ: q,
    LogicalKeyboardKey.keyR: r,
    LogicalKeyboardKey.keyS: s,
    LogicalKeyboardKey.keyT: t,
    LogicalKeyboardKey.keyU: u,
    LogicalKeyboardKey.keyV: v,
    LogicalKeyboardKey.keyW: w,
    LogicalKeyboardKey.keyX: x,
    LogicalKeyboardKey.keyY: y,
    LogicalKeyboardKey.keyZ: z,
    LogicalKeyboardKey.digit1: digit1,
    LogicalKeyboardKey.digit2: digit2,
    LogicalKeyboardKey.digit3: digit3,
    LogicalKeyboardKey.digit4: digit4,
    LogicalKeyboardKey.digit5: digit5,
    LogicalKeyboardKey.digit6: digit6,
    LogicalKeyboardKey.digit7: digit7,
    LogicalKeyboardKey.digit8: digit8,
    LogicalKeyboardKey.digit9: digit9,
    LogicalKeyboardKey.digit0: digit0,
    LogicalKeyboardKey.enter: enter,
    LogicalKeyboardKey.numpadEnter: enter,
    LogicalKeyboardKey.escape: escape,
    LogicalKeyboardKey.backspace: backspace,
    LogicalKeyboardKey.tab: tab,
    LogicalKeyboardKey.space: space,
    LogicalKeyboardKey.minus: minus,
    LogicalKeyboardKey.equal: equal,
    LogicalKeyboardKey.bracketLeft: bracketLeft,
    LogicalKeyboardKey.bracketRight: bracketRight,
    LogicalKeyboardKey.backslash: backslash,
    LogicalKeyboardKey.semicolon: semicolon,
    LogicalKeyboardKey.quoteSingle: quote,
    LogicalKeyboardKey.backquote: backquote,
    LogicalKeyboardKey.comma: comma,
    LogicalKeyboardKey.period: period,
    LogicalKeyboardKey.slash: slash,
    LogicalKeyboardKey.capsLock: capsLock,
    LogicalKeyboardKey.f1: f1,
    LogicalKeyboardKey.f2: f2,
    LogicalKeyboardKey.f3: f3,
    LogicalKeyboardKey.f4: f4,
    LogicalKeyboardKey.f5: f5,
    LogicalKeyboardKey.f6: f6,
    LogicalKeyboardKey.f7: f7,
    LogicalKeyboardKey.f8: f8,
    LogicalKeyboardKey.f9: f9,
    LogicalKeyboardKey.f10: f10,
    LogicalKeyboardKey.f11: f11,
    LogicalKeyboardKey.f12: f12,
    LogicalKeyboardKey.printScreen: printScreen,
    LogicalKeyboardKey.scrollLock: scrollLock,
    LogicalKeyboardKey.pause: pause,
    LogicalKeyboardKey.insert: insert,
    LogicalKeyboardKey.home: home,
    LogicalKeyboardKey.pageUp: pageUp,
    LogicalKeyboardKey.delete: delete,
    LogicalKeyboardKey.end: end,
    LogicalKeyboardKey.pageDown: pageDown,
    LogicalKeyboardKey.arrowRight: arrowRight,
    LogicalKeyboardKey.arrowLeft: arrowLeft,
    LogicalKeyboardKey.arrowDown: arrowDown,
    LogicalKeyboardKey.arrowUp: arrowUp,
    LogicalKeyboardKey.controlLeft: controlLeft,
    LogicalKeyboardKey.control: controlLeft,
    LogicalKeyboardKey.shiftLeft: shiftLeft,
    LogicalKeyboardKey.shift: shiftLeft,
    LogicalKeyboardKey.altLeft: altLeft,
    LogicalKeyboardKey.alt: altLeft,
    LogicalKeyboardKey.metaLeft: metaLeft,
    LogicalKeyboardKey.meta: metaLeft,
    LogicalKeyboardKey.controlRight: controlRight,
    LogicalKeyboardKey.shiftRight: shiftRight,
    LogicalKeyboardKey.altRight: altRight,
    LogicalKeyboardKey.metaRight: metaRight,
  };
}
