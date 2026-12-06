#include "win_input.h"

#include <windows.h>

#include <algorithm>
#include <cmath>
#include <cstring>

namespace bao_screen {

namespace {

uint16_t ReadU16LE(const uint8_t* p) {
  return static_cast<uint16_t>(p[0]) |
         (static_cast<uint16_t>(p[1]) << 8);
}

uint32_t ReadU32LE(const uint8_t* p) {
  return static_cast<uint32_t>(p[0]) |
         (static_cast<uint32_t>(p[1]) << 8) |
         (static_cast<uint32_t>(p[2]) << 16) |
         (static_cast<uint32_t>(p[3]) << 24);
}

float ReadF32LE(const uint8_t* p) {
  uint32_t bits = ReadU32LE(p);
  float v = 0.0f;
  std::memcpy(&v, &bits, sizeof(float));
  return v;
}

struct VkMapping {
  uint16_t vk;
  bool extended;
};

// Complete USB HID Usage Page 0x07 (Keyboard/Keypad) -> Win32 Virtual Key.
VkMapping HidUsageToVk(uint32_t hid) {
  // Letters A-Z (0x04..0x1D)
  if (hid >= 0x04 && hid <= 0x1D) {
    return {static_cast<uint16_t>('A' + (hid - 0x04)), false};
  }
  // Digits 1-9 (0x1E..0x26), 0 (0x27)
  if (hid >= 0x1E && hid <= 0x26) {
    return {static_cast<uint16_t>('1' + (hid - 0x1E)), false};
  }
  if (hid == 0x27) return {'0', false};

  // F1-F12 (0x3A..0x45)
  if (hid >= 0x3A && hid <= 0x45) {
    return {static_cast<uint16_t>(VK_F1 + (hid - 0x3A)), false};
  }
  // F13-F24 (0x68..0x73)
  if (hid >= 0x68 && hid <= 0x73) {
    return {static_cast<uint16_t>(VK_F13 + (hid - 0x68)), false};
  }

  switch (hid) {
    case 0x28: return {VK_RETURN, false};
    case 0x29: return {VK_ESCAPE, false};
    case 0x2A: return {VK_BACK, false};
    case 0x2B: return {VK_TAB, false};
    case 0x2C: return {VK_SPACE, false};
    case 0x2D: return {VK_OEM_MINUS, false};
    case 0x2E: return {VK_OEM_PLUS, false};
    case 0x2F: return {VK_OEM_4, false};       // [
    case 0x30: return {VK_OEM_6, false};       // ]
    case 0x31: return {VK_OEM_5, false};       // backslash
    case 0x32: return {VK_OEM_5, false};       // non-US #
    case 0x33: return {VK_OEM_1, false};       // ;
    case 0x34: return {VK_OEM_7, false};       // '
    case 0x35: return {VK_OEM_3, false};       // `
    case 0x36: return {VK_OEM_COMMA, false};   // ,
    case 0x37: return {VK_OEM_PERIOD, false};  // .
    case 0x38: return {VK_OEM_2, false};       // /
    case 0x39: return {VK_CAPITAL, false};     // CapsLock

    case 0x46: return {VK_SNAPSHOT, true};     // PrintScreen
    case 0x47: return {VK_SCROLL, false};      // ScrollLock
    case 0x48: return {VK_PAUSE, false};       // Pause
    case 0x49: return {VK_INSERT, true};
    case 0x4A: return {VK_HOME, true};
    case 0x4B: return {VK_PRIOR, true};        // PageUp
    case 0x4C: return {VK_DELETE, true};
    case 0x4D: return {VK_END, true};
    case 0x4E: return {VK_NEXT, true};         // PageDown
    case 0x4F: return {VK_RIGHT, true};
    case 0x50: return {VK_LEFT, true};
    case 0x51: return {VK_DOWN, true};
    case 0x52: return {VK_UP, true};

    case 0x53: return {VK_NUMLOCK, true};
    case 0x54: return {VK_DIVIDE, true};
    case 0x55: return {VK_MULTIPLY, false};
    case 0x56: return {VK_SUBTRACT, false};
    case 0x57: return {VK_ADD, false};
    case 0x58: return {VK_RETURN, true};       // Numpad Enter
    case 0x59: return {VK_NUMPAD1, false};
    case 0x5A: return {VK_NUMPAD2, false};
    case 0x5B: return {VK_NUMPAD3, false};
    case 0x5C: return {VK_NUMPAD4, false};
    case 0x5D: return {VK_NUMPAD5, false};
    case 0x5E: return {VK_NUMPAD6, false};
    case 0x5F: return {VK_NUMPAD7, false};
    case 0x60: return {VK_NUMPAD8, false};
    case 0x61: return {VK_NUMPAD9, false};
    case 0x62: return {VK_NUMPAD0, false};
    case 0x63: return {VK_DECIMAL, false};
    case 0x64: return {VK_OEM_102, false};
    case 0x65: return {VK_APPS, true};         // Context Menu

    // Modifiers (0xE0..0xE7)
    case 0xE0: return {VK_LCONTROL, false};
    case 0xE1: return {VK_LSHIFT, false};
    case 0xE2: return {VK_LMENU, false};
    case 0xE3: return {VK_LWIN, true};
    case 0xE4: return {VK_RCONTROL, true};
    case 0xE5: return {VK_RSHIFT, false};
    case 0xE6: return {VK_RMENU, true};
    case 0xE7: return {VK_RWIN, true};

    default: return {0, false};
  }
}

INPUT KeyInput(uint16_t vk, bool extended, bool down) {
  INPUT input = {};
  input.type = INPUT_KEYBOARD;
  input.ki.wVk = vk;
  input.ki.wScan = static_cast<WORD>(MapVirtualKeyW(vk, MAPVK_VK_TO_VSC));
  input.ki.dwFlags = (extended ? KEYEVENTF_EXTENDEDKEY : 0) |
                     (down ? 0 : KEYEVENTF_KEYUP);
  input.ki.dwExtraInfo = static_cast<ULONG_PTR>(kBaoInjectExtraInfo);
  return input;
}

bool IsModifierKey(uint16_t vk) {
  return vk == VK_SHIFT || vk == VK_CONTROL || vk == VK_MENU ||
         vk == VK_LWIN || vk == VK_RWIN ||
         (vk >= VK_LSHIFT && vk <= VK_RMENU);
}

}  // namespace

bool WinInputInjector::Fail(uint32_t error) {
  if (last_result_.error == ERROR_SUCCESS) {
    last_result_.error = error == ERROR_SUCCESS ? ERROR_GEN_FAILURE : error;
  }
  return false;
}

bool WinInputInjector::SendEvents(INPUT* inputs, uint32_t count) {
  if (count == 0) return true;
  last_result_.stage = InputInjectionStage::kSendInput;
  last_result_.requested += count;
  SetLastError(ERROR_SUCCESS);
  const UINT sent = SendInput(count, inputs, sizeof(INPUT));
  const DWORD error = GetLastError();
  last_result_.sent += sent;
  for (UINT i = 0; i < sent; ++i) {
    const INPUT& input = inputs[i];
    if (input.type == INPUT_KEYBOARD) {
      const bool down = (input.ki.dwFlags & KEYEVENTF_KEYUP) == 0;
      if (input.ki.dwFlags & KEYEVENTF_UNICODE) {
        if (down) {
          held_unicode_scan_ = input.ki.wScan;
          held_unicode_ = true;
        } else if (held_unicode_ && held_unicode_scan_ == input.ki.wScan) {
          held_unicode_scan_ = 0;
          held_unicode_ = false;
        }
      } else if (input.ki.wVk < 256) {
        const size_t index = input.ki.wVk +
            ((input.ki.dwFlags & KEYEVENTF_EXTENDEDKEY) ? 256 : 0);
        held_keys_[index] = down;
      }
    } else if (input.type == INPUT_MOUSE) {
      const DWORD flags = input.mi.dwFlags;
      if (flags & MOUSEEVENTF_LEFTDOWN) held_buttons_mask_ |= 0x01;
      if (flags & MOUSEEVENTF_RIGHTDOWN) held_buttons_mask_ |= 0x02;
      if (flags & MOUSEEVENTF_MIDDLEDOWN) held_buttons_mask_ |= 0x04;
      if (flags & MOUSEEVENTF_LEFTUP) held_buttons_mask_ &= ~0x01;
      if (flags & MOUSEEVENTF_RIGHTUP) held_buttons_mask_ &= ~0x02;
      if (flags & MOUSEEVENTF_MIDDLEUP) held_buttons_mask_ &= ~0x04;
    }
  }
  return sent == count || Fail(error);
}

const WinDisplayInfo* WinInputInjector::FindDisplay(
    uint16_t display_id,
    const std::vector<WinDisplayInfo>& displays) const {
  if (displays.empty()) return nullptr;
  if (display_id != 0) {
    for (const auto& d : displays) {
      if (d.id == static_cast<int32_t>(display_id)) {
        return &d;
      }
    }
  }
  for (const auto& d : displays) {
    if (d.active) return &d;
  }
  for (const auto& d : displays) {
    if (d.primary) return &d;
  }
  return &displays[0];
}

bool WinInputInjector::MoveAbsolutePixel(int32_t px, int32_t py) {
  const int32_t vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
  const int32_t vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
  const int32_t vw = std::max<int32_t>(1, GetSystemMetrics(SM_CXVIRTUALSCREEN));
  const int32_t vh = std::max<int32_t>(1, GetSystemMetrics(SM_CYVIRTUALSCREEN));

  const double nx =
      (static_cast<double>(px - vx) * 65535.0) /
      static_cast<double>(std::max<int32_t>(1, vw - 1));
  const double ny =
      (static_cast<double>(py - vy) * 65535.0) /
      static_cast<double>(std::max<int32_t>(1, vh - 1));

  INPUT input = {};
  input.type = INPUT_MOUSE;
  input.mi.dx = static_cast<LONG>(std::lround(std::clamp(nx, 0.0, 65535.0)));
  input.mi.dy = static_cast<LONG>(std::lround(std::clamp(ny, 0.0, 65535.0)));
  input.mi.dwFlags =
      MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK;
  input.mi.dwExtraInfo = static_cast<ULONG_PTR>(kBaoInjectExtraInfo);
  return SendEvents(&input, 1);
}

bool WinInputInjector::SendKeyEvent(uint16_t vk, bool extended, bool down) {
  if (vk == 0) return false;
  INPUT input = KeyInput(vk, extended, down);
  return SendEvents(&input, 1);
}

bool WinInputInjector::SendCombo(uint16_t modifier_vk,
                                 uint16_t key_vk,
                                 bool extended) {
  INPUT inputs[] = {KeyInput(modifier_vk, false, true),
                    KeyInput(key_vk, extended, true),
                    KeyInput(key_vk, extended, false),
                    KeyInput(modifier_vk, false, false)};
  return SendEvents(inputs, 4);
}

bool WinInputInjector::InjectUnicodeText(const char* utf8, size_t len) {
  if (!utf8 || len == 0) return true;
  const int wide_len = MultiByteToWideChar(
      CP_UTF8, 0, utf8, static_cast<int>(len), nullptr, 0);
  if (wide_len <= 0) return Fail(GetLastError());

  std::wstring wide(static_cast<size_t>(wide_len), L'\0');
  if (MultiByteToWideChar(CP_UTF8, 0, utf8, static_cast<int>(len), wide.data(),
                          wide_len) != wide_len) return Fail(GetLastError());

  std::vector<INPUT> inputs;
  inputs.reserve(wide.size() * 2);
  for (wchar_t ch : wide) {
    if (ch == L'\n') {
      INPUT down = {};
      down.type = INPUT_KEYBOARD;
      down.ki.wVk = VK_RETURN;
      down.ki.wScan = static_cast<WORD>(MapVirtualKeyW(VK_RETURN, MAPVK_VK_TO_VSC));
      down.ki.dwExtraInfo = static_cast<ULONG_PTR>(kBaoInjectExtraInfo);
      INPUT up = down;
      up.ki.dwFlags = KEYEVENTF_KEYUP;
      inputs.push_back(down);
      inputs.push_back(up);
      continue;
    }
    INPUT down = {};
    down.type = INPUT_KEYBOARD;
    down.ki.wVk = 0;
    down.ki.wScan = static_cast<WORD>(ch);
    down.ki.dwFlags = KEYEVENTF_UNICODE;
    down.ki.dwExtraInfo = static_cast<ULONG_PTR>(kBaoInjectExtraInfo);
    INPUT up = down;
    up.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
    inputs.push_back(down);
    inputs.push_back(up);
  }
  if (inputs.empty()) return true;
  return SendEvents(inputs.data(), static_cast<uint32_t>(inputs.size()));
}

bool WinInputInjector::InjectShortcut(uint8_t shortcut_id) {
  auto tap = [this](uint16_t vk, bool ext) -> bool {
    bool ok1 = SendKeyEvent(vk, ext, true);
    bool ok2 = SendKeyEvent(vk, ext, false);
    return ok1 && ok2;
  };
  switch (shortcut_id) {
    case 1:  return SendCombo(VK_CONTROL, 'C', false);        // copy
    case 2:  return SendCombo(VK_CONTROL, 'V', false);        // paste
    case 3:  return SendCombo(VK_CONTROL, 'X', false);        // cut
    case 4:  return SendCombo(VK_CONTROL, 'Z', false);        // undo
    case 5:  return SendCombo(VK_CONTROL, 'Y', false);        // redo
    case 6:  return SendCombo(VK_CONTROL, 'A', false);        // selectAll
    case 7:  return tap(VK_ESCAPE, false);                    // escape
    case 8:  return tap(VK_TAB, false);                       // tab
    case 9:  return tap(VK_RETURN, false);                    // enter
    case 10: return tap(VK_BACK, false);                      // backspace
    case 11: return tap(VK_DELETE, true);                     // delete
    case 12: return tap(VK_UP, true);                         // arrowUp
    case 13: return tap(VK_DOWN, true);                       // arrowDown
    case 14: return tap(VK_LEFT, true);                       // arrowLeft
    case 15: return tap(VK_RIGHT, true);                      // arrowRight
    default: return false;
  }
}

void WinInputInjector::ReleaseHeldButtons() {
  last_result_ = {};
  ReleaseHeldInputs();
}

void WinInputInjector::ReleaseHeldInputs() {
  const uint8_t mask = held_buttons_mask_;
  std::vector<INPUT> inputs;
  inputs.reserve(held_keys_.size() + 4);
  auto push_up = [&](DWORD flag) {
    INPUT in = {};
    in.type = INPUT_MOUSE;
    in.mi.dwFlags = flag;
    in.mi.dwExtraInfo = static_cast<ULONG_PTR>(kBaoInjectExtraInfo);
    inputs.push_back(in);
  };
  if (mask & 0x01) push_up(MOUSEEVENTF_LEFTUP);
  if (mask & 0x02) push_up(MOUSEEVENTF_RIGHTUP);
  if (mask & 0x04) push_up(MOUSEEVENTF_MIDDLEUP);
  if (held_unicode_) {
    INPUT input = {};
    input.type = INPUT_KEYBOARD;
    input.ki.wScan = held_unicode_scan_;
    input.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
    input.ki.dwExtraInfo = static_cast<ULONG_PTR>(kBaoInjectExtraInfo);
    inputs.push_back(input);
  }
  // Release ordinary keys before modifiers, retaining unsuccessful releases.
  for (bool modifiers : {false, true}) {
    for (size_t index = 0; index < held_keys_.size(); ++index) {
      const auto vk = static_cast<uint16_t>(index % 256);
      if (held_keys_[index] && IsModifierKey(vk) == modifiers) {
        inputs.push_back(KeyInput(vk, index >= 256, false));
      }
    }
  }
  SendEvents(inputs.data(), static_cast<uint32_t>(inputs.size()));
}

bool WinInputInjector::Inject(const uint8_t* payload,
                              size_t length,
                              const std::vector<WinDisplayInfo>& displays,
                              bool local_yielding) {
  last_result_ = {};
  const bool ok = InjectInternal(payload, length, displays, local_yielding);
  if (!ok && last_result_.error == ERROR_SUCCESS) Fail(ERROR_INVALID_PARAMETER);
  return ok && last_result_.error == ERROR_SUCCESS;
}

bool WinInputInjector::InjectInternal(
    const uint8_t* payload, size_t length,
    const std::vector<WinDisplayInfo>& displays, bool local_yielding) {
  if (!payload || length < 1) return false;
  const uint8_t kind = payload[0];

  if (local_yielding) {
    ReleaseHeldInputs();
    // While yielding to the local user, suppress all active pointer/keyboard
    // input. Only allow key-up events through so held remote keys never stick.
    const bool is_key_up = (kind == 5 && length >= 7 && payload[5] == 0);
    if (!is_key_up) {
      return Fail(ERROR_BUSY);
    }
  }

  switch (kind) {
    case 1: {  // PointerMoveAbs: [1][displayId:u16][x:f32][y:f32]
      if (length < 11) return false;
      const uint16_t display_id = ReadU16LE(payload + 1);
      const float nx = std::clamp(ReadF32LE(payload + 3), 0.0f, 1.0f);
      const float ny = std::clamp(ReadF32LE(payload + 7), 0.0f, 1.0f);
      const WinDisplayInfo* d = FindDisplay(display_id, displays);
      if (!d) return false;
      const int32_t px =
          d->x + static_cast<int32_t>(std::lround(nx * std::max<int32_t>(1, d->width - 1)));
      const int32_t py =
          d->y + static_cast<int32_t>(std::lround(ny * std::max<int32_t>(1, d->height - 1)));
      return MoveAbsolutePixel(px, py);
    }

    case 2: {  // PointerMoveRel: [2][displayId:u16][dx:f32][dy:f32]
      if (length < 11) return false;
      const uint16_t display_id = ReadU16LE(payload + 1);
      const float dx = ReadF32LE(payload + 3);
      const float dy = ReadF32LE(payload + 7);
      const WinDisplayInfo* d = FindDisplay(display_id, displays);
      if (!d) return false;
      POINT pt = {};
      last_result_.stage = InputInjectionStage::kGetCursorPos;
      SetLastError(ERROR_SUCCESS);
      if (!GetCursorPos(&pt)) return Fail(GetLastError());
      const int32_t nx = std::clamp<int32_t>(
          pt.x + static_cast<int32_t>(std::lround(dx * static_cast<float>(d->width))),
          d->x, d->x + std::max<int32_t>(1, d->width) - 1);
      const int32_t ny = std::clamp<int32_t>(
          pt.y + static_cast<int32_t>(std::lround(dy * static_cast<float>(d->height))),
          d->y, d->y + std::max<int32_t>(1, d->height) - 1);
      return MoveAbsolutePixel(nx, ny);
    }

    case 3: {  // PointerButton: [3][displayId:u16][button:u8][down:u8][x:f32][y:f32]
      if (length < 13) return false;
      const uint16_t display_id = ReadU16LE(payload + 1);
      const uint8_t button = payload[3];
      const bool down = payload[4] != 0;
      const float x = ReadF32LE(payload + 5);
      const float y = ReadF32LE(payload + 9);

      if (x >= 0.0f && y >= 0.0f) {
        const WinDisplayInfo* d = FindDisplay(display_id, displays);
        if (d) {
          const float cx = std::clamp(x, 0.0f, 1.0f);
          const float cy = std::clamp(y, 0.0f, 1.0f);
          const int32_t px =
              d->x + static_cast<int32_t>(std::lround(cx * std::max<int32_t>(1, d->width - 1)));
          const int32_t py =
              d->y + static_cast<int32_t>(std::lround(cy * std::max<int32_t>(1, d->height - 1)));
          MoveAbsolutePixel(px, py);
        }
      }

      DWORD flag = 0;
      if (button == 0) {
        flag = down ? MOUSEEVENTF_LEFTDOWN : MOUSEEVENTF_LEFTUP;
      } else if (button == 1) {
        flag = down ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_RIGHTUP;
      } else if (button == 2) {
        flag = down ? MOUSEEVENTF_MIDDLEDOWN : MOUSEEVENTF_MIDDLEUP;
      } else {
        return false;
      }
      INPUT input = {};
      input.type = INPUT_MOUSE;
      input.mi.dwFlags = flag;
      input.mi.dwExtraInfo = static_cast<ULONG_PTR>(kBaoInjectExtraInfo);
      return SendEvents(&input, 1);
    }

    case 4: {  // PointerScroll: [4][displayId:u16][dx:f32][dy:f32] (or legacy [4][dx:f32][dy:f32])
      float dx = 0.0f;
      float dy = 0.0f;
      if (length >= 11) {
        dx = ReadF32LE(payload + 3);
        dy = ReadF32LE(payload + 7);
      } else if (length >= 9) {
        dx = ReadF32LE(payload + 1);
        dy = ReadF32LE(payload + 5);
      } else {
        return false;
      }

      bool sent = false;
      if (std::fabs(dy) > 0.001f) {
        INPUT in = {};
        in.type = INPUT_MOUSE;
        in.mi.dwFlags = MOUSEEVENTF_WHEEL;
        in.mi.mouseData = static_cast<DWORD>(
            static_cast<int32_t>(std::lround(dy * static_cast<float>(WHEEL_DELTA))));
        in.mi.dwExtraInfo = static_cast<ULONG_PTR>(kBaoInjectExtraInfo);
        sent = SendEvents(&in, 1) || sent;
      }
      if (std::fabs(dx) > 0.001f) {
        INPUT in = {};
        in.type = INPUT_MOUSE;
        in.mi.dwFlags = MOUSEEVENTF_HWHEEL;
        in.mi.mouseData = static_cast<DWORD>(
            static_cast<int32_t>(std::lround(dx * static_cast<float>(WHEEL_DELTA))));
        in.mi.dwExtraInfo = static_cast<ULONG_PTR>(kBaoInjectExtraInfo);
        sent = SendEvents(&in, 1) || sent;
      }
      return sent || (std::fabs(dx) <= 0.001f && std::fabs(dy) <= 0.001f);
    }

    case 5: {  // KeyCode: [5][hidUsage:u32][down:u8][modifiers:u8]
      if (length < 7) return false;
      const uint32_t hid = ReadU32LE(payload + 1);
      const bool down = payload[5] != 0;
      const uint8_t modifiers = payload[6];
      const VkMapping map = HidUsageToVk(hid);
      if (map.vk == 0) return false;

      const bool is_mod_key = (hid >= 0xE0 && hid <= 0xE7);
      if (down && modifiers != 0 && !is_mod_key) {
        if (modifiers & 0x01) SendKeyEvent(VK_LCONTROL, false, true);
        if (modifiers & 0x02) SendKeyEvent(VK_LSHIFT, false, true);
        if (modifiers & 0x04) SendKeyEvent(VK_LMENU, false, true);
        if (modifiers & 0x08) SendKeyEvent(VK_LWIN, true, true);
      }

      const bool ok = SendKeyEvent(map.vk, map.extended, down);

      if (!down && modifiers != 0 && !is_mod_key) {
        if (modifiers & 0x08) SendKeyEvent(VK_LWIN, true, false);
        if (modifiers & 0x04) SendKeyEvent(VK_LMENU, false, false);
        if (modifiers & 0x02) SendKeyEvent(VK_LSHIFT, false, false);
        if (modifiers & 0x01) SendKeyEvent(VK_LCONTROL, false, false);
      }
      return ok;
    }

    case 6: {  // UnicodeText: [6][utf8Len:u16][utf8Bytes...]
      if (length < 3) return false;
      const uint16_t utf8_len = ReadU16LE(payload + 1);
      if (length < static_cast<size_t>(3 + utf8_len)) return false;
      return InjectUnicodeText(reinterpret_cast<const char*>(payload + 3),
                               utf8_len);
    }

    case 7: {  // Shortcut: [7][shortcutId:u8]
      if (length < 2) return false;
      return InjectShortcut(payload[1]);
    }

    default:
      return false;
  }
}

std::optional<std::string> WinInputInjector::ReadClipboard() {
  if (!OpenClipboard(nullptr)) {
    return std::nullopt;
  }
  struct ClipGuard {
    ~ClipGuard() { CloseClipboard(); }
  } guard;

  HANDLE handle = GetClipboardData(CF_UNICODETEXT);
  if (!handle) {
    return std::nullopt;
  }
  const wchar_t* wstr = static_cast<const wchar_t*>(GlobalLock(handle));
  if (!wstr) {
    return std::nullopt;
  }

  int len = WideCharToMultiByte(CP_UTF8, 0, wstr, -1, nullptr, 0, nullptr,
                                nullptr);
  std::string result;
  if (len > 1) {
    result.resize(static_cast<size_t>(len - 1));
    WideCharToMultiByte(CP_UTF8, 0, wstr, -1, result.data(), len, nullptr,
                        nullptr);
  }
  GlobalUnlock(handle);
  return result;
}

bool WinInputInjector::WriteClipboard(const std::string& text) {
  const int wide_len =
      MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                          nullptr, 0);
  if (wide_len < 0) {
    return false;
  }

  HGLOBAL hmem = GlobalAlloc(
      GMEM_MOVEABLE, static_cast<size_t>(wide_len + 1) * sizeof(wchar_t));
  if (!hmem) {
    return false;
  }

  wchar_t* dst = static_cast<wchar_t*>(GlobalLock(hmem));
  if (!dst) {
    GlobalFree(hmem);
    return false;
  }
  if (wide_len > 0) {
    MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                        dst, wide_len);
  }
  dst[wide_len] = L'\0';
  GlobalUnlock(hmem);

  if (!OpenClipboard(nullptr)) {
    GlobalFree(hmem);
    return false;
  }
  EmptyClipboard();
  if (!SetClipboardData(CF_UNICODETEXT, hmem)) {
    CloseClipboard();
    GlobalFree(hmem);
    return false;
  }
  CloseClipboard();
  return true;
}

}  // namespace bao_screen
