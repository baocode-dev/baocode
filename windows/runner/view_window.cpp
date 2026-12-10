#include "view_window.h"

#include <windows.h>
#include <windowsx.h>

#include <cstdio>
#include <initializer_list>
#include <optional>
#include <string>
#include <utility>

namespace {

// The point the hit test at |window| names, in the window's own pixels (the
// hit test names the screen; the mouse messages already name the client).
POINT ClientPointOf(HWND window, LPARAM lparam) {
  POINT point = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
  ::ScreenToClient(window, &point);
  return point;
}

// The loop that resizes the window from |part| of its frame (what WindowPart
// answers with), or nullopt for everything that is not the frame.
std::optional<WPARAM> SizeCommand(LRESULT part) {
  switch (part) {
    case HTLEFT:
      return SC_SIZE | WMSZ_LEFT;
    case HTRIGHT:
      return SC_SIZE | WMSZ_RIGHT;
    case HTTOP:
      return SC_SIZE | WMSZ_TOP;
    case HTTOPLEFT:
      return SC_SIZE | WMSZ_TOPLEFT;
    case HTTOPRIGHT:
      return SC_SIZE | WMSZ_TOPRIGHT;
    case HTBOTTOM:
      return SC_SIZE | WMSZ_BOTTOM;
    case HTBOTTOMLEFT:
      return SC_SIZE | WMSZ_BOTTOMLEFT;
    case HTBOTTOMRIGHT:
      return SC_SIZE | WMSZ_BOTTOMRIGHT;
    default:
      return std::nullopt;
  }
}

// The cursor the pointer shows over |part| of the window's frame: the one the
// system shows over its own, since this window's frame is drawn by the app
// (the system would answer for a frame of its own to point at).
LPCWSTR CursorFor(LRESULT part) {
  switch (part) {
    case HTLEFT:
    case HTRIGHT:
      return IDC_SIZEWE;
    case HTTOP:
    case HTBOTTOM:
      return IDC_SIZENS;
    case HTTOPLEFT:
    case HTBOTTOMRIGHT:
      return IDC_SIZENWSE;
    case HTTOPRIGHT:
    case HTBOTTOMLEFT:
      return IDC_SIZENESW;
    default:
      return nullptr;
  }
}

// Whether |part| (what WindowPart answers with) is one of the window's
// buttons.
bool IsButton(LRESULT part) {
  return part == HTMINBUTTON || part == HTMAXBUTTON || part == HTCLOSE;
}

// The command one of the window's buttons stands for, run as a press on it
// is let go.
std::optional<WPARAM> CommandForButton(HWND window, LRESULT part) {
  switch (part) {
    case HTMINBUTTON:
      return SC_MINIMIZE;
    case HTMAXBUTTON:
      return ::IsZoomed(window) ? SC_RESTORE : SC_MAXIMIZE;
    case HTCLOSE:
      return SC_CLOSE;
    default:
      return std::nullopt;
  }
}

// Tells the engine behind |view| of modifier keys let go while another window
// had the keyboard. The engine brings Shift and Control in line with every
// pointer event, but Alt and Win only with the next key — and its
// KeyboardKeyEmbedderHandler::SynchronizeCriticalPressedStates reads the
// thread's cached GetKeyState() table, NOT GetAsyncKeyState(). If a modifier
// (commonly VK_LWIN after Win+V / Win+Shift+S / Win+Space) stayed marked
// pressed in the thread's keyboard state table, a synthetic WM_KEYUP alone
// would not clear GetKeyState(), so the very next key event (even the next
// synthetic WM_KEYUP in this loop) would make the engine re-synthesize a key
// down for it (R5EXWM9N). Clear the stale high bit in GetKeyboardState()
// first, then tell the engine the keys are up.
//
// An Alt's own is a WM_SYSKEYUP, and it must be: the engine hands a WM_KEYUP
// the framework leaves alone back to the view, whose default procedure takes
// a lone Alt let go for the window menu's — the window would sit in menu
// mode, its next key lost and its frames stalled until a click. A
// WM_SYSKEYUP the engine neither hands back nor lets reach the default
// procedure.
struct StaleWinKeyDiag {
  const char* source = nullptr;
  UINT message = 0;
  WPARAM wparam = 0;
  uint16_t lwin_pre = 0;
  uint16_t lwin_post = 0;
  uint16_t rwin_pre = 0;
  uint16_t rwin_post = 0;
  bool set_called = false;
  bool set_ok = false;
  DWORD set_err = 0;
  uint32_t hits = 0;
};

StaleWinKeyDiag g_last_stale_win_diag = {};

uint16_t KeyStateBits(SHORT value) {
  return static_cast<uint16_t>(value);
}

// Checks both bit 15 (MSDN high-order bit) and bit 7 (Flutter's
// KeyboardKeyEmbedderHandler::kStateMaskPressed) on GetKeyState().
bool IsKeyStateDown(int key) {
  return (::GetKeyState(key) & 0x8080) != 0;
}

void RecordStaleWinAttempt(const char* source, UINT message, WPARAM wparam,
                           uint16_t lwin_pre, uint16_t rwin_pre,
                           bool set_called, bool set_ok, DWORD set_err) {
  g_last_stale_win_diag.source = source;
  g_last_stale_win_diag.message = message;
  g_last_stale_win_diag.wparam = wparam;
  g_last_stale_win_diag.lwin_pre = lwin_pre;
  g_last_stale_win_diag.lwin_post = KeyStateBits(::GetKeyState(VK_LWIN));
  g_last_stale_win_diag.rwin_pre = rwin_pre;
  g_last_stale_win_diag.rwin_post = KeyStateBits(::GetKeyState(VK_RWIN));
  g_last_stale_win_diag.set_called = set_called;
  g_last_stale_win_diag.set_ok = set_ok;
  g_last_stale_win_diag.set_err = set_err;
  g_last_stale_win_diag.hits += 1;
}

void SyncThreadModifierKeyboardState() {
  const uint16_t lwin_async = KeyStateBits(::GetAsyncKeyState(VK_LWIN));
  const uint16_t lwin_pre = KeyStateBits(::GetKeyState(VK_LWIN));
  const uint16_t rwin_async = KeyStateBits(::GetAsyncKeyState(VK_RWIN));
  const uint16_t rwin_pre = KeyStateBits(::GetKeyState(VK_RWIN));
  const bool win_stale =
      ((lwin_async & 0x8000) == 0 && (lwin_pre & 0x8080) != 0) ||
      ((rwin_async & 0x8000) == 0 && (rwin_pre & 0x8080) != 0);

  BYTE state[256] = {};
  if (!::GetKeyboardState(state)) {
    if (win_stale) {
      RecordStaleWinAttempt("sync", 0, 0, lwin_pre, rwin_pre, false, false,
                            ::GetLastError());
    }
    return;
  }
  bool changed = false;
  const auto clear_if_up = [&](int key) {
    if ((::GetAsyncKeyState(key) & 0x8000) == 0 && (state[key] & 0x80) != 0) {
      state[key] &= static_cast<BYTE>(~0x80);
      changed = true;
    }
  };
  for (const int key : {VK_LSHIFT, VK_RSHIFT, VK_LCONTROL, VK_RCONTROL,
                        VK_LMENU, VK_RMENU, VK_LWIN, VK_RWIN}) {
    clear_if_up(key);
  }
  const auto sync_generic = [&](int generic_key, int left, int right) {
    const bool down =
        ((::GetAsyncKeyState(left) | ::GetAsyncKeyState(right)) & 0x8000) != 0;
    if (!down && (state[generic_key] & 0x80) != 0) {
      state[generic_key] &= static_cast<BYTE>(~0x80);
      changed = true;
    }
  };
  sync_generic(VK_SHIFT, VK_LSHIFT, VK_RSHIFT);
  sync_generic(VK_CONTROL, VK_LCONTROL, VK_RCONTROL);
  sync_generic(VK_MENU, VK_LMENU, VK_RMENU);
  if (changed) {
    const BOOL ok = ::SetKeyboardState(state);
    const DWORD err = ok ? 0 : ::GetLastError();
    if (win_stale) {
      RecordStaleWinAttempt("sync", 0, 0, lwin_pre, rwin_pre, true, ok != FALSE,
                            err);
    }
  } else if (win_stale) {
    RecordStaleWinAttempt("sync", 0, 0, lwin_pre, rwin_pre, false, false, 0);
  }
}

// Fast path before any non-Win key or char message reaches Flutter's
// KeyboardKeyEmbedderHandler: if GetKeyState() still has VK_LWIN/VK_RWIN stuck
// pressed while the hardware key is up, clear it right before the engine's
// SynchronizeCriticalPressedStates runs so the very first Backspace/Ctrl+V
// succeeds (#1444, R5EXWM9N). Shift and Control are left untouched here so
// SendInput paste bursts (Win+V, Ditto) keep their queued modifier state
// intact.
void ClearStaleWinKeyState(UINT message, WPARAM wparam) {
  const uint16_t lwin_async = KeyStateBits(::GetAsyncKeyState(VK_LWIN));
  const uint16_t lwin_pre = KeyStateBits(::GetKeyState(VK_LWIN));
  const uint16_t rwin_async = KeyStateBits(::GetAsyncKeyState(VK_RWIN));
  const uint16_t rwin_pre = KeyStateBits(::GetKeyState(VK_RWIN));
  const bool left_stale =
      (lwin_async & 0x8000) == 0 && (lwin_pre & 0x8080) != 0;
  const bool right_stale =
      (rwin_async & 0x8000) == 0 && (rwin_pre & 0x8080) != 0;
  if (!left_stale && !right_stale) {
    return;
  }
  BYTE state[256] = {};
  if (!::GetKeyboardState(state)) {
    RecordStaleWinAttempt("view", message, wparam, lwin_pre, rwin_pre, false,
                          false, ::GetLastError());
    return;
  }
  if (left_stale) {
    state[VK_LWIN] &= static_cast<BYTE>(~0x80);
  }
  if (right_stale) {
    state[VK_RWIN] &= static_cast<BYTE>(~0x80);
  }
  const BOOL ok = ::SetKeyboardState(state);
  const DWORD err = ok ? 0 : ::GetLastError();
  RecordStaleWinAttempt("view", message, wparam, lwin_pre, rwin_pre, true,
                        ok != FALSE, err);
}

// The bits of a key or character message's lparam that name the key: its
// scancode (16-23) and whether it is an extended one (24).
constexpr LPARAM kScancodeBits = 0x01FF0000;

// Canonical extended scancode bits for the left and right Windows keys
// (PS/2 Set 1: 0xE05B / 0xE05C). Hardcoded alongside MapVirtualKeyW so a
// missing extended flag in injected messages (or in MapVirtualKeyW) never
// produces Windows-plane physical keys 0x160000005b / 0x160000005c (#1444).
constexpr LPARAM kLeftWinScancodeBits = (0x5Bu << 16) | (1u << 24);
constexpr LPARAM kRightWinScancodeBits = (0x5Cu << 16) | (1u << 24);

bool IsKeyMessage(UINT message) {
  return message == WM_KEYDOWN || message == WM_SYSKEYDOWN ||
         message == WM_KEYUP || message == WM_SYSKEYUP;
}

bool IsCharMessage(UINT message) {
  return message == WM_CHAR || message == WM_SYSCHAR ||
         message == WM_DEADCHAR || message == WM_SYSDEADCHAR;
}

// The scancode bits a keyboard would have given the key message of
// |virtual_key|; none for a key with no scancode.
LPARAM ScancodeBitsOf(WPARAM virtual_key) {
  const UINT scancode =
      ::MapVirtualKeyW(static_cast<UINT>(virtual_key), MAPVK_VK_TO_VSC_EX);
  if ((scancode & 0xFF) == 0) {
    return 0;
  }
  const bool extended = (scancode & 0xFF00) == 0xE000;
  return static_cast<LPARAM>(((scancode & 0xFF) << 16) |
                             (extended ? 1u << 24 : 0u));
}

// The timer that tells the window's frame once it settles (see
// WindowObserver::WindowFrameChanged), and how long it waits.
constexpr UINT_PTR kFrameTimer = 0x4241;
constexpr UINT kFrameSettleMilliseconds = 300;

}  // namespace

void ReleaseModifiersLetGoElsewhere(HWND view) {
  SyncThreadModifierKeyboardState();
  if (view == nullptr) {
    return;
  }
  for (const int key : {VK_LSHIFT, VK_RSHIFT, VK_LCONTROL, VK_RCONTROL,
                        VK_LMENU, VK_RMENU, VK_LWIN, VK_RWIN}) {
    // Only synthesize WM_KEYUP when both the hardware state and thread
    // GetKeyState() agree the key is up; if GetKeyState() is still stuck down
    // despite SyncThreadModifierKeyboardState(), sending WM_KEYUP for one key
    // followed by another would make Flutter's SynchronizeCriticalPressedStates
    // immediately re-synthesize a KeyDown for the stuck key (#1444).
    if ((::GetAsyncKeyState(key) & 0x8000) != 0 || IsKeyStateDown(key)) {
      continue;
    }
    // 0xE0 in the high byte for the extended keys (the right Control, right
    // Alt, and Windows keys), which is how the engine tells the sides apart.
    const UINT scancode =
        ::MapVirtualKeyW(static_cast<UINT>(key), MAPVK_VK_TO_VSC_EX);
    if ((scancode & 0xFF) == 0) {
      continue;
    }
    const bool extended = (scancode & 0xFF00) == 0xE000 ||
                          key == VK_RCONTROL || key == VK_RMENU ||
                          key == VK_LWIN || key == VK_RWIN;
    const LPARAM lparam = static_cast<LPARAM>(
        1 /* repeat count */ | ((scancode & 0xFF) << 16) |
        (extended ? 1u << 24 : 0u) | (1u << 30) /* was down */ |
        (1u << 31) /* going up */);
    const bool alt = key == VK_LMENU || key == VK_RMENU;
    WPARAM wparam = static_cast<WPARAM>(key);
    if (key == VK_LSHIFT || key == VK_RSHIFT) {
      wparam = VK_SHIFT;
    } else if (key == VK_LCONTROL || key == VK_RCONTROL) {
      wparam = VK_CONTROL;
    } else if (alt) {
      wparam = VK_MENU;
    }
    ::SendMessageW(view, alt ? WM_SYSKEYUP : WM_KEYUP, wparam, lparam);
  }
}

std::string ModifierKeyDiagnostics() {
  const uint16_t lwin_async = KeyStateBits(::GetAsyncKeyState(VK_LWIN));
  const uint16_t lwin_key = KeyStateBits(::GetKeyState(VK_LWIN));
  const uint16_t rwin_async = KeyStateBits(::GetAsyncKeyState(VK_RWIN));
  const uint16_t rwin_key = KeyStateBits(::GetKeyState(VK_RWIN));

  char buf[256] = {};
  int written = std::snprintf(
      buf, sizeof(buf), "lwin(a=0x%x,k=0x%x) rwin(a=0x%x,k=0x%x)",
      static_cast<unsigned>(lwin_async), static_cast<unsigned>(lwin_key),
      static_cast<unsigned>(rwin_async), static_cast<unsigned>(rwin_key));
  if (written < 0) {
    return {};
  }
  if (g_last_stale_win_diag.hits > 0 &&
      static_cast<size_t>(written) < sizeof(buf)) {
    const StaleWinKeyDiag& d = g_last_stale_win_diag;
    std::snprintf(
        buf + written, sizeof(buf) - static_cast<size_t>(written),
        " last(%s msg=0x%x vk=0x%x lwin=%x->%x rwin=%x->%x set=%d/%d err=%lu "
        "n=%u)",
        d.source != nullptr ? d.source : "?",
        static_cast<unsigned>(d.message),
        static_cast<unsigned>(d.wparam),
        static_cast<unsigned>(d.lwin_pre),
        static_cast<unsigned>(d.lwin_post),
        static_cast<unsigned>(d.rwin_pre),
        static_cast<unsigned>(d.rwin_post),
        d.set_called ? 1 : 0, d.set_ok ? 1 : 0,
        static_cast<unsigned long>(d.set_err),
        static_cast<unsigned>(d.hits));
  }
  return std::string(buf);
}

ViewWindow::ViewWindow() {}

ViewWindow::~ViewWindow() {}

void ViewWindow::SetObserver(WindowObserver* observer, int64_t view_id) {
  observer_ = observer;
  view_id_ = view_id;
}

void ViewWindow::HostView(flutter::BinaryMessenger* messenger, HWND view,
                          const std::string& window_channel,
                          const std::string& drop_channel) {
  // The view covers the whole client area, and the cursor's hit test goes to
  // the window under it — the view, which would answer "the client" for every
  // pixel of the window. Its own procedure is what hands up the parts that
  // are this window's own (see ViewProc and WindowPart).
  view_ = view;
  view_proc_ = reinterpret_cast<WNDPROC>(
      ::SetWindowLongPtrW(view_, GWLP_WNDPROC,
                          reinterpret_cast<LONG_PTR>(&ViewWindow::ViewProc)));

  // Register channels before SetChildContent (MoveWindow can pump Dart tasks).
  // Window controls the Flutter side asks for (see window_controls.dart).
  window_channel_ =
      std::make_unique<WindowChannel>(messenger, GetHandle(), view,
                                      window_channel);

  // Files dragged onto the view from other apps (see file_drop.dart).
  drop_target_ = new DropTarget(messenger, view_, drop_channel);
  ::RegisterDragDrop(view_, drop_target_);

  SetChildContent(view);
}

void ViewWindow::ReleaseView() {
  // The view goes after this: its own procedure is put back first, so that
  // what is left of its life is not spent in ViewProc (which would look for
  // a window that is on its way out).
  if (drop_target_ != nullptr) {
    if (view_ != nullptr) {
      ::RevokeDragDrop(view_);
    }
    drop_target_->Detach();
    drop_target_->Release();
    drop_target_ = nullptr;
  }
  if (view_ != nullptr && view_proc_ != nullptr) {
    ::SetWindowLongPtrW(view_, GWLP_WNDPROC,
                        reinterpret_cast<LONG_PTR>(view_proc_));
  }
  view_ = nullptr;
  view_proc_ = nullptr;
  window_channel_ = nullptr;
  if (const HWND window = GetHandle()) {
    ::KillTimer(window, kFrameTimer);
  }
}

LRESULT CALLBACK ViewWindow::ViewProc(HWND hwnd, UINT const message,
                                         WPARAM const wparam,
                                         LPARAM const lparam) noexcept {
  auto* that =
      static_cast<ViewWindow*>(GetThisFromHandle(::GetParent(hwnd)));

  // Other apps asking for the view's accessibility objects (screen readers,
  // and input methods, translators and the like that read what is on screen)
  // get the system's plain answer for a window, not the engine's. The engine
  // turns Flutter's semantics on at the first such question and keeps them on,
  // which costs every frame (PipelineOwner.flushSemantics), and its hit test
  // over that tree crashes on a child it has no node for
  // (FlutterPlatformNodeDelegateWindows::HitTestSync, flutter/flutter#195653).
  // The app makes no claim to work with screen readers.
  if (message == WM_GETOBJECT) {
    return ::DefWindowProcW(hwnd, message, wparam, lparam);
  }

  // The cursor's position, over the parts of the window that are the
  // window's own, is this window's to answer — its buttons, and the strip
  // Flutter draws the header in. The view is a child window over the whole
  // client area, and the system asks it, so its own answer would be "the
  // client" for every pixel: the strip would never drag anything, and the
  // buttons would never be the system's. HTTRANSPARENT is how the view is
  // asked to put the question to this window instead, and only for those
  // parts: every other pixel stays the view's, which is what keeps Flutter's
  // own controls working — and what leaves the window's frame to the view to
  // take (below).
  if (message == WM_NCHITTEST) {
    if (that != nullptr) {
      const POINT point = ClientPointOf(hwnd, lparam);
      if (const std::optional<LRESULT> part = that->WindowPart(point)) {
        if (SizeCommand(*part) == std::nullopt) {
          return HTTRANSPARENT;
        }
      }
    }
    return HTCLIENT;
  }

  // A press on the top edge, the one part of the window's frame inside the
  // view (the app draws the window's whole top, see NonClientSize) — every
  // edge, where the border is inside (see frame_inside_). The view
  // keeps those pixels (see above), and the system sizes a window by a frame
  // of its own to press, so the loop that sizes it is the window's to start —
  // from the press, and at the pointer, which is where the loop takes the
  // window's edge from.
  if (message == WM_LBUTTONDOWN) {
    if (that != nullptr) {
      const POINT point = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
      if (const std::optional<LRESULT> part = that->WindowPart(point)) {
        if (const std::optional<WPARAM> command = SizeCommand(*part)) {
          POINT at = point;
          ::ClientToScreen(hwnd, &at);
          ::ReleaseCapture();
          ::SendMessageW(::GetParent(hwnd), WM_SYSCOMMAND, *command,
                         MAKELPARAM(at.x, at.y));
          return 0;
        }
      }
    }
  }

  // The cursor over the frame is the system's to show, and it shows it for a
  // frame of its own that it can see; this is the frame to point at here.
  if (message == WM_SETCURSOR && LOWORD(lparam) == HTCLIENT) {
    if (that != nullptr) {
      POINT point = {};
      ::GetCursorPos(&point);
      ::ScreenToClient(hwnd, &point);
      if (const std::optional<LRESULT> part = that->WindowPart(point)) {
        if (const LPCWSTR cursor = CursorFor(*part)) {
          ::SetCursor(::LoadCursorW(nullptr, cursor));
          return TRUE;
        }
      }
    }
  }

  // Keys another app sends with SendInput may come without a scancode — the
  // Control+V the clipboard history (Win+V) pastes an entry with, those of
  // remote desktops and of key remappers. The engine tells keys apart by
  // their scancode, so to it Control and V were one key: V down, while
  // Control was, read as Control let go first, and what reached Flutter was
  // a plain V, which pasted nothing. They are given the scancode a keyboard
  // would have, before the engine sees them; a character message, whose
  // scancode the engine takes for the key down before it, that of the key
  // down. VK_PACKET (text sent as such) has none, and the engine leaves it
  // to the character it comes with.
  LPARAM key_lparam = lparam;
  if (that != nullptr &&
      ((IsKeyMessage(message) && wparam != VK_LWIN && wparam != VK_RWIN) ||
       IsCharMessage(message))) {
    ClearStaleWinKeyState(message, wparam);
  }
  if (that != nullptr && IsKeyMessage(message) &&
      (wparam == VK_LWIN || wparam == VK_RWIN)) {
    // Normalize VK_LWIN/VK_RWIN to canonical extended scancodes (0xE05B /
    // 0xE05C). Injected messages omitting the extended bit resolve to
    // Windows-plane physical keys (0x160000005b / 0x160000005c) which neither
    // the engine's SynchronizeCriticalPressedStates nor RawKeyboard's
    // _synchronizeModifiers can release (#1444, cf. flutter/flutter#181907).
    const LPARAM canonical =
        wparam == VK_LWIN ? kLeftWinScancodeBits : kRightWinScancodeBits;
    key_lparam = (lparam & ~kScancodeBits) | canonical;
  } else if (that != nullptr && IsKeyMessage(message) &&
             (lparam & kScancodeBits) == 0 && wparam != VK_PACKET) {
    key_lparam = lparam | ScancodeBitsOf(wparam);
  }
  if (that != nullptr &&
      (message == WM_KEYDOWN || message == WM_SYSKEYDOWN)) {
    that->key_down_scancode_bits_ = key_lparam & kScancodeBits;
  }
  if (that != nullptr && IsCharMessage(message) &&
      (lparam & kScancodeBits) == 0) {
    key_lparam = lparam | that->key_down_scancode_bits_;
  }

  if (that == nullptr || that->view_proc_ == nullptr) {
    return ::DefWindowProcW(hwnd, message, wparam, lparam);
  }

  if (message == WM_MOUSEWHEEL || message == WM_MOUSEHWHEEL) {
    if (that != nullptr) {
      that->handling_wheel_ = true;
    }
    LRESULT result = ::CallWindowProcW(that->view_proc_, hwnd, message, wparam,
                                       key_lparam);
    if (that != nullptr) {
      that->handling_wheel_ = false;
    }
    return result;
  }

  return ::CallWindowProcW(that->view_proc_, hwnd, message, wparam,
                           key_lparam);
}

LRESULT
ViewWindow::MessageHandler(HWND hwnd, UINT const message,
                           WPARAM const wparam,
                           LPARAM const lparam) noexcept {
  // Work the window channel did in the background, to finish on this thread.
  if (message == WindowChannel::kRunMessage) {
    WindowChannel::Run(lparam, window_channel_.get());
    return 0;
  }

  // What each part of the window is, and what it is around what the app
  // paints, are this window's own answers (the header is Flutter's; see
  // lib/workspace/window_header/), and they come before the engine, which
  // would otherwise have the window keep a frame and take the hit test.
  if (message == WM_NCCALCSIZE) {
    if (const std::optional<LRESULT> size = NonClientSize(wparam, lparam)) {
      return *size;
    }
  }
  if (message == WM_NCHITTEST) {
    POINT point = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
    ::ScreenToClient(hwnd, &point);
    if (const std::optional<LRESULT> part = WindowPart(point)) {
      return *part;
    }
  }

  // A press on a part of the window that is not the client (see WindowPart):
  // where it has a caption of its own to press, the system runs these
  // itself, and this window has none (see NonClientSize). The same commands
  // are run
  // here — the move as its modal loop; the buttons as the press is let go
  // over the one pressed (below), so that sliding off one takes it back. The
  // frame's edges are the system's own, and go on to it.
  if (message == WM_NCLBUTTONDOWN || message == WM_NCLBUTTONDBLCLK) {
    const LRESULT part = static_cast<LRESULT>(wparam);
    if (IsButton(part)) {
      pressed_button_ = part;
      return 0;
    }
    if (part == HTCAPTION && IsFullScreen()) {
      // Full screen, the window stays where it is.
      return 0;
    }
    if (part == HTCAPTION) {
      // In front of every other window as it is pressed, as a caption the
      // system runs brings it: the press activates the window only if it
      // was not already, and an active window can be under another that
      // came up without taking the keyboard (a chat app's new message).
      ::SetWindowPos(hwnd, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE);
      // A double click on the strip is the system's own shortcut for
      // maximizing, and its other way round again.
      const WPARAM command =
          message == WM_NCLBUTTONDBLCLK
              ? (::IsZoomed(hwnd) ? SC_RESTORE : SC_MAXIMIZE)
              : SC_MOVE | HTCAPTION;
      ::SendMessageW(hwnd, WM_SYSCOMMAND, command, lparam);
      return 0;
    }
  }
  if (message == WM_NCLBUTTONUP) {
    const LRESULT part = static_cast<LRESULT>(wparam);
    const std::optional<LRESULT> pressed = pressed_button_;
    pressed_button_ = std::nullopt;
    if (IsButton(part)) {
      if (pressed == part && part == HTMAXBUTTON && IsFullScreen()) {
        // Out of full screen, as the window was before.
        SetFullScreen(false);
      } else if (pressed == part) {
        if (const std::optional<WPARAM> command =
                CommandForButton(hwnd, part)) {
          ::SendMessageW(hwnd, WM_SYSCOMMAND, *command, lparam);
        }
      }
      return 0;
    }
  }

  // The app's own windows: the app decides about closing them (see
  // AppWindows), before the engine, which would quit with the last.
  if (message == WM_CLOSE && observer_ != nullptr &&
      observer_->WindowCloseRequested(view_id_)) {
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (const std::optional<LRESULT> result =
          EngineMessage(hwnd, message, wparam, lparam)) {
    return *result;
  }

  switch (message) {
    // The system hit-tests the window's own buttons, so Flutter hears
    // nothing of the pointer over them: this is how its header knows which
    // one to paint as hovered. Tracking is what makes the leave message come
    // once the pointer goes elsewhere.
    case WM_NCMOUSEMOVE: {
      if (window_channel_ == nullptr) {
        break;
      }
      window_channel_->ReportHover(static_cast<LRESULT>(wparam));
      TRACKMOUSEEVENT track = {};
      track.cbSize = sizeof(track);
      track.dwFlags = TME_LEAVE | TME_NONCLIENT;
      track.hwndTrack = hwnd;
      ::TrackMouseEvent(&track);
      break;
    }

    case WM_NCMOUSELEAVE:
      // Let go outside the window, the press is not heard of again.
      pressed_button_ = std::nullopt;
      if (window_channel_ != nullptr) {
        window_channel_->ReportHover(HTNOWHERE);
      }
      break;

    case WM_SIZE:
      if (window_channel_ != nullptr) {
        window_channel_->ReportMaximized(
            wparam == static_cast<WPARAM>(SIZE_MAXIMIZED));
      }
      [[fallthrough]];
    case WM_MOVE:
      // Told once it settles: a drag moves it many times.
      if (observer_ != nullptr) {
        ::SetTimer(hwnd, kFrameTimer, kFrameSettleMilliseconds, nullptr);
      }
      break;

    case WM_TIMER:
      if (wparam == kFrameTimer) {
        ::KillTimer(hwnd, kFrameTimer);
        if (observer_ != nullptr) {
          observer_->WindowFrameChanged(view_id_);
        }
        return 0;
      }
      break;

    case WM_MOUSEWHEEL:
    case WM_MOUSEHWHEEL:
      if (handling_wheel_) {
        return 0;
      }
      if (view_ != nullptr) {
        return ::SendMessageW(view_, message, wparam, lparam);
      }
      break;

    case WM_ACTIVATE:
      if (LOWORD(wparam) != WA_INACTIVE) {
        if (view_ != nullptr) {
          ReleaseModifiersLetGoElsewhere(view_);
          POINT pt = {};
          if (::GetCursorPos(&pt) && ::ScreenToClient(view_, &pt)) {
            RECT client_rect = {};
            if (::GetClientRect(view_, &client_rect) &&
                ::PtInRect(&client_rect, pt)) {
              ::PostMessageW(view_, WM_MOUSEMOVE, 0, MAKELPARAM(pt.x, pt.y));
            }
          }
        }
        if (observer_ != nullptr) {
          observer_->WindowActivated(view_id_);
        }
      }
      break;

    case WM_FONTCHANGE:
      ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

std::optional<LRESULT> ViewWindow::WindowPart(POINT point) const {
  if (window_channel_ == nullptr) {
    return std::nullopt;
  }
  // The window's own buttons first: they sit in the header's top right,
  // where the corner would otherwise resize.
  if (const std::optional<LRESULT> button = window_channel_->ButtonAt(point)) {
    return *button;
  }
  if (const std::optional<LRESULT> edge = ResizeHitTest(point)) {
    return *edge;
  }
  // The controls Flutter kept in the header are Flutter's: the strip is the
  // window's only where they are not.
  if (window_channel_->IsHeaderControl(point)) {
    return std::nullopt;
  }
  if (window_channel_->IsInHeader(point)) {
    return HTCAPTION;
  }
  return std::nullopt;
}
