#include "x11_capture.h"

#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/extensions/XTest.h>
#include <X11/extensions/XShm.h>
#include <X11/extensions/Xdamage.h>
#include <X11/extensions/Xfixes.h>
#include <X11/extensions/Xrandr.h>
#include <X11/keysym.h>
#include <poll.h>
#include <sys/ipc.h>
#include <sys/shm.h>

#include <algorithm>
#include <climits>
#include <cmath>
#include <cstring>

#include "h264_codec.h"

namespace bao_screen {

namespace {

uint16_t ReadU16LE(const uint8_t* p) {
  return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

uint32_t ReadU32LE(const uint8_t* p) {
  return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) |
         (static_cast<uint32_t>(p[2]) << 16) |
         (static_cast<uint32_t>(p[3]) << 24);
}

float ReadF32LE(const uint8_t* p) {
  uint32_t bits = ReadU32LE(p);
  float v = 0.0f;
  std::memcpy(&v, &bits, sizeof(float));
  return v;
}

void ComputeEvenScaledSize(int32_t src_w,
                           int32_t src_h,
                           int32_t max_w,
                           int32_t max_h,
                           int32_t* out_w,
                           int32_t* out_h) {
  int32_t w = src_w;
  int32_t h = src_h;
  if (max_w > 0 && max_h > 0 && (w > max_w || h > max_h)) {
    const double sx = static_cast<double>(max_w) / static_cast<double>(w);
    const double sy = static_cast<double>(max_h) / static_cast<double>(h);
    const double s = std::min(sx, sy);
    w = static_cast<int32_t>(std::lround(static_cast<double>(w) * s));
    h = static_cast<int32_t>(std::lround(static_cast<double>(h) * s));
  }
  *out_w = std::max<int32_t>(2, w & ~1);
  *out_h = std::max<int32_t>(2, h & ~1);
}

// USB HID Usage Page 0x07 -> X11 KeySym mapping.
KeySym HidUsageToKeySym(uint32_t hid) {
  if (hid >= 0x04 && hid <= 0x1D) {
    return static_cast<KeySym>(XK_a + (hid - 0x04));
  }
  if (hid >= 0x1E && hid <= 0x26) {
    return static_cast<KeySym>(XK_1 + (hid - 0x1E));
  }
  if (hid == 0x27) return XK_0;
  if (hid >= 0x3A && hid <= 0x45) {
    return static_cast<KeySym>(XK_F1 + (hid - 0x3A));
  }

  switch (hid) {
    case 0x28: return XK_Return;
    case 0x29: return XK_Escape;
    case 0x2A: return XK_BackSpace;
    case 0x2B: return XK_Tab;
    case 0x2C: return XK_space;
    case 0x2D: return XK_minus;
    case 0x2E: return XK_equal;
    case 0x2F: return XK_bracketleft;
    case 0x30: return XK_bracketright;
    case 0x31: return XK_backslash;
    case 0x32: return XK_numbersign;
    case 0x33: return XK_semicolon;
    case 0x34: return XK_apostrophe;
    case 0x35: return XK_grave;
    case 0x36: return XK_comma;
    case 0x37: return XK_period;
    case 0x38: return XK_slash;
    case 0x39: return XK_Caps_Lock;

    case 0x46: return XK_Print;
    case 0x47: return XK_Scroll_Lock;
    case 0x48: return XK_Pause;
    case 0x49: return XK_Insert;
    case 0x4A: return XK_Home;
    case 0x4B: return XK_Page_Up;
    case 0x4C: return XK_Delete;
    case 0x4D: return XK_End;
    case 0x4E: return XK_Page_Down;
    case 0x4F: return XK_Right;
    case 0x50: return XK_Left;
    case 0x51: return XK_Down;
    case 0x52: return XK_Up;

    case 0x53: return XK_Num_Lock;
    case 0x54: return XK_KP_Divide;
    case 0x55: return XK_KP_Multiply;
    case 0x56: return XK_KP_Subtract;
    case 0x57: return XK_KP_Add;
    case 0x58: return XK_KP_Enter;
    case 0x59: return XK_KP_1;
    case 0x5A: return XK_KP_2;
    case 0x5B: return XK_KP_3;
    case 0x5C: return XK_KP_4;
    case 0x5D: return XK_KP_5;
    case 0x5E: return XK_KP_6;
    case 0x5F: return XK_KP_7;
    case 0x60: return XK_KP_8;
    case 0x61: return XK_KP_9;
    case 0x62: return XK_KP_0;
    case 0x63: return XK_KP_Decimal;
    case 0x65: return XK_Menu;

    case 0xE0: return XK_Control_L;
    case 0xE1: return XK_Shift_L;
    case 0xE2: return XK_Alt_L;
    case 0xE3: return XK_Super_L;
    case 0xE4: return XK_Control_R;
    case 0xE5: return XK_Shift_R;
    case 0xE6: return XK_Alt_R;
    case 0xE7: return XK_Super_R;

    default: return NoSymbol;
  }
}

const LinuxDisplayInfo* FindDisplay(
    uint16_t display_id,
    const std::vector<LinuxDisplayInfo>& displays) {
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

void SendXKeySym(Display* dpy, KeySym sym, bool down) {
  if (!dpy || sym == NoSymbol) return;
  KeyCode kc = XKeysymToKeycode(dpy, sym);
  if (kc != 0) {
    XTestFakeKeyEvent(dpy, kc, down ? True : False, CurrentTime);
  }
}

void TapXKeySym(Display* dpy, KeySym sym) {
  SendXKeySym(dpy, sym, true);
  SendXKeySym(dpy, sym, false);
}

void SendXCombo(Display* dpy, KeySym mod1, KeySym mod2, KeySym key) {
  if (mod1 != NoSymbol) SendXKeySym(dpy, mod1, true);
  if (mod2 != NoSymbol) SendXKeySym(dpy, mod2, true);
  TapXKeySym(dpy, key);
  if (mod2 != NoSymbol) SendXKeySym(dpy, mod2, false);
  if (mod1 != NoSymbol) SendXKeySym(dpy, mod1, false);
}

}  // namespace

std::vector<LinuxDisplayInfo> EnumerateX11Displays(int32_t active_x,
                                                   int32_t active_y) {
  std::vector<LinuxDisplayInfo> displays;
  Display* dpy = XOpenDisplay(nullptr);
  if (!dpy) {
    return displays;
  }

  Window root = DefaultRootWindow(dpy);
  int rr_event = 0;
  int rr_error = 0;
  bool any_active = false;
  int32_t next_id = 1;

  if (XRRQueryExtension(dpy, &rr_event, &rr_error)) {
    XRRScreenResources* res = XRRGetScreenResourcesCurrent(dpy, root);
    if (!res) {
      res = XRRGetScreenResources(dpy, root);
    }
    if (res) {
      RROutput primary_output = XRRGetOutputPrimary(dpy, root);
      for (int i = 0; i < res->noutput; ++i) {
        XRROutputInfo* out_info = XRRGetOutputInfo(dpy, res, res->outputs[i]);
        if (!out_info) continue;
        if (out_info->connection == RR_Connected && out_info->crtc != None) {
          XRRCrtcInfo* crtc = XRRGetCrtcInfo(dpy, res, out_info->crtc);
          if (crtc) {
            if (crtc->width > 0 && crtc->height > 0) {
              LinuxDisplayInfo d;
              d.id = next_id++;
              d.name = (out_info->name && out_info->nameLen > 0)
                           ? std::string(out_info->name,
                                         static_cast<size_t>(out_info->nameLen))
                           : ("Display " + std::to_string(d.id));
              d.x = crtc->x;
              d.y = crtc->y;
              d.width = static_cast<int32_t>(crtc->width);
              d.height = static_cast<int32_t>(crtc->height);
              d.scale = 1.0;
              d.primary = (res->outputs[i] == primary_output);
              if (active_x >= d.x && active_x < d.x + d.width &&
                  active_y >= d.y && active_y < d.y + d.height) {
                d.active = true;
                any_active = true;
              }
              displays.push_back(std::move(d));
            }
            XRRFreeCrtcInfo(crtc);
          }
        }
        XRRFreeOutputInfo(out_info);
      }
      XRRFreeScreenResources(res);
    }
  }

  if (displays.empty()) {
    Screen* scr = DefaultScreenOfDisplay(dpy);
    if (scr && WidthOfScreen(scr) > 0 && HeightOfScreen(scr) > 0) {
      LinuxDisplayInfo d;
      d.id = 1;
      d.name = "Display 1";
      d.x = 0;
      d.y = 0;
      d.width = WidthOfScreen(scr);
      d.height = HeightOfScreen(scr);
      d.scale = 1.0;
      d.primary = true;
      d.active = true;
      displays.push_back(std::move(d));
      any_active = true;
    }
  }

  if (!any_active && !displays.empty()) {
    bool marked = false;
    for (auto& d : displays) {
      if (d.primary) {
        d.active = true;
        marked = true;
        break;
      }
    }
    if (!marked) {
      displays[0].active = true;
    }
  }

  XCloseDisplay(dpy);
  return displays;
}

struct X11Capture::Impl {
  Display* dpy = nullptr;
  Window root = None;
  int32_t cap_x = 0;
  int32_t cap_y = 0;
  int32_t cap_w = 0;
  int32_t cap_h = 0;

  bool use_shm = false;
  XImage* shm_image = nullptr;
  XShmSegmentInfo shm_info = {};
  bool shm_attached = false;

  bool use_damage = false;
  int damage_event_base = 0;
  Damage damage = None;
  bool use_xfixes = false;
  int xfixes_event_base = 0;
  int last_cursor_x = INT_MIN;
  int last_cursor_y = INT_MIN;
  bool first_frame = true;
};

namespace {

bool CursorNearCapture(int x,
                       int y,
                       int32_t cap_x,
                       int32_t cap_y,
                       int32_t cap_w,
                       int32_t cap_h) {
  constexpr int kMargin = 96;
  return x >= cap_x - kMargin && x < cap_x + cap_w + kMargin &&
         y >= cap_y - kMargin && y < cap_y + cap_h + kMargin;
}

bool QueryRootPointer(Display* dpy, Window root, int* out_x, int* out_y) {
  Window root_ret = None;
  Window child_ret = None;
  int rx = 0;
  int ry = 0;
  int wx = 0;
  int wy = 0;
  unsigned int mask = 0;
  if (!XQueryPointer(dpy, root, &root_ret, &child_ret, &rx, &ry, &wx, &wy,
                     &mask)) {
    return false;
  }
  *out_x = rx;
  *out_y = ry;
  return true;
}

void DrawFallbackArrowCursor(XImage* img,
                             int rel_x,
                             int rel_y,
                             bool swap_rb) {
  // 12x18 standard pointer bitmap: '#' = black outline, 'W' = white fill.
  static constexpr const char* kArrow[] = {
      "#...........",
      "##..........",
      "#W#.........",
      "#WW#........",
      "#WWW#.......",
      "#WWWW#......",
      "#WWWWW#.....",
      "#WWWWWW#....",
      "#WWWWWWW#...",
      "#WWWWWWWW#..",
      "#WWWWWW####.",
      "#WWW#WW#....",
      "#WW#.#WW#...",
      "#W#..#WW#...",
      "##....#WW#..",
      "......#WW#..",
      ".......##...",
      "............",
  };
  constexpr int kH = static_cast<int>(sizeof(kArrow) / sizeof(kArrow[0]));
  constexpr int kW = 12;

  auto* base = reinterpret_cast<uint8_t*>(img->data);
  const int stride = img->bytes_per_line;
  for (int cy = 0; cy < kH; ++cy) {
    const int dy = rel_y + cy;
    if (dy < 0 || dy >= img->height) continue;
    uint8_t* row = base + static_cast<size_t>(dy) * static_cast<size_t>(stride);
    const char* line = kArrow[cy];
    for (int cx = 0; cx < kW; ++cx) {
      const char ch = line[cx];
      if (ch == '.') continue;
      const int dx = rel_x + cx;
      if (dx < 0 || dx >= img->width) continue;
      const uint8_t v = (ch == 'W') ? 255 : 0;
      uint8_t* px = row + static_cast<size_t>(dx) * 4;
      px[0] = v;
      px[1] = v;
      px[2] = v;
      (void)swap_rb;
    }
  }
}

void CompositeCursorOntoImage(Display* dpy,
                              Window root,
                              bool use_xfixes,
                              int32_t cap_x,
                              int32_t cap_y,
                              XImage* img,
                              bool swap_rb,
                              int* last_cursor_x,
                              int* last_cursor_y) {
  if (!dpy || !img || !img->data || img->bits_per_pixel != 32) return;

  if (use_xfixes) {
    XFixesCursorImage* cur = XFixesGetCursorImage(dpy);
    if (cur) {
      *last_cursor_x = cur->x;
      *last_cursor_y = cur->y;

      bool drew_pixels = false;
      if (cur->pixels && cur->width > 0 && cur->height > 0) {
        const int dst_x0 =
            static_cast<int>(cur->x) - static_cast<int>(cur->xhot) - cap_x;
        const int dst_y0 =
            static_cast<int>(cur->y) - static_cast<int>(cur->yhot) - cap_y;
        const int cw = static_cast<int>(cur->width);
        const int ch = static_cast<int>(cur->height);

        const int start_x = std::max(0, -dst_x0);
        const int start_y = std::max(0, -dst_y0);
        const int end_x = std::min(cw, img->width - dst_x0);
        const int end_y = std::min(ch, img->height - dst_y0);

        auto* base = reinterpret_cast<uint8_t*>(img->data);
        const int stride = img->bytes_per_line;

        for (int cy = start_y; cy < end_y; ++cy) {
          uint8_t* row = base + static_cast<size_t>(dst_y0 + cy) *
                                    static_cast<size_t>(stride);
          const unsigned long* src_row = cur->pixels + static_cast<size_t>(cy) *
                                                           static_cast<size_t>(cw);
          for (int cx = start_x; cx < end_x; ++cx) {
            const uint32_t argb =
                static_cast<uint32_t>(src_row[cx] & 0xFFFFFFFFUL);
            const uint32_t a = (argb >> 24) & 0xFFU;
            if (a == 0) continue;
            drew_pixels = true;
            const uint32_t sr = (argb >> 16) & 0xFFU;
            const uint32_t sg = (argb >> 8) & 0xFFU;
            const uint32_t sb = argb & 0xFFU;

            uint8_t* dst = row + static_cast<size_t>(dst_x0 + cx) * 4;
            if (a == 255) {
              if (!swap_rb) {
                dst[0] = static_cast<uint8_t>(sb);
                dst[1] = static_cast<uint8_t>(sg);
                dst[2] = static_cast<uint8_t>(sr);
              } else {
                dst[0] = static_cast<uint8_t>(sr);
                dst[1] = static_cast<uint8_t>(sg);
                dst[2] = static_cast<uint8_t>(sb);
              }
            } else {
              // XFixes cursor pixels are premultiplied ARGB.
              const uint32_t inv_a = 255U - a;
              const uint32_t db = swap_rb ? dst[2] : dst[0];
              const uint32_t dg = dst[1];
              const uint32_t dr = swap_rb ? dst[0] : dst[2];
              const uint32_t out_r =
                  std::min<uint32_t>(255U, sr + (dr * inv_a + 127U) / 255U);
              const uint32_t out_g =
                  std::min<uint32_t>(255U, sg + (dg * inv_a + 127U) / 255U);
              const uint32_t out_b =
                  std::min<uint32_t>(255U, sb + (db * inv_a + 127U) / 255U);
              if (!swap_rb) {
                dst[0] = static_cast<uint8_t>(out_b);
                dst[1] = static_cast<uint8_t>(out_g);
                dst[2] = static_cast<uint8_t>(out_r);
              } else {
                dst[0] = static_cast<uint8_t>(out_r);
                dst[1] = static_cast<uint8_t>(out_g);
                dst[2] = static_cast<uint8_t>(out_b);
              }
            }
          }
        }
      }
      XFree(cur);
      if (drew_pixels) return;
      // Cursor existed in XFixes (might be outside capture bounds or blank);
      // only draw fallback when cursor is inside bounds and completely empty.
      if (*last_cursor_x >= cap_x && *last_cursor_x < cap_x + img->width &&
          *last_cursor_y >= cap_y && *last_cursor_y < cap_y + img->height) {
        // Check if cursor sprite was genuinely empty/invisible; if so, still
        // keep pointer visible for remote control usability.
        DrawFallbackArrowCursor(img, *last_cursor_x - cap_x,
                                *last_cursor_y - cap_y, swap_rb);
      }
      return;
    }
  }

  // Fallback when XFixes is unavailable or returned null.
  int rx = 0;
  int ry = 0;
  if (QueryRootPointer(dpy, root, &rx, &ry)) {
    *last_cursor_x = rx;
    *last_cursor_y = ry;
    DrawFallbackArrowCursor(img, rx - cap_x, ry - cap_y, swap_rb);
  }
}

}  // namespace

X11Capture::~X11Capture() { Shutdown(); }

void X11Capture::Shutdown() {
  if (!impl_) return;
  if (impl_->dpy) {
    if (impl_->damage != None) {
      XDamageDestroy(impl_->dpy, impl_->damage);
      impl_->damage = None;
    }
    if (impl_->shm_attached) {
      XShmDetach(impl_->dpy, &impl_->shm_info);
      impl_->shm_attached = false;
    }
    if (impl_->shm_image) {
      impl_->shm_image->data = nullptr;
      XDestroyImage(impl_->shm_image);
      impl_->shm_image = nullptr;
    }
    if (impl_->shm_info.shmaddr &&
        impl_->shm_info.shmaddr != reinterpret_cast<char*>(-1)) {
      shmdt(impl_->shm_info.shmaddr);
      impl_->shm_info.shmaddr = nullptr;
    }
    if (impl_->shm_info.shmid >= 0) {
      shmctl(impl_->shm_info.shmid, IPC_RMID, nullptr);
      impl_->shm_info.shmid = -1;
    }
    XCloseDisplay(impl_->dpy);
    impl_->dpy = nullptr;
  }
  delete impl_;
  impl_ = nullptr;
  out_width_ = 0;
  out_height_ = 0;
}

bool X11Capture::Initialize(const LinuxDisplayInfo& display,
                            int32_t max_width,
                            int32_t max_height,
                            std::string* error_out) {
  Shutdown();

  auto* impl = new Impl();
  impl->shm_info.shmid = -1;
  impl->dpy = XOpenDisplay(nullptr);
  if (!impl->dpy) {
    delete impl;
    if (error_out) *error_out = "XOpenDisplay failed";
    return false;
  }

  const int screen = DefaultScreen(impl->dpy);
  impl->root = RootWindow(impl->dpy, screen);
  impl->cap_x = display.x;
  impl->cap_y = display.y;
  impl->cap_w = display.width;
  impl->cap_h = display.height;

  // Clamp capture rect inside root window bounds.
  const int root_w = DisplayWidth(impl->dpy, screen);
  const int root_h = DisplayHeight(impl->dpy, screen);
  if (impl->cap_x < 0) impl->cap_x = 0;
  if (impl->cap_y < 0) impl->cap_y = 0;
  if (impl->cap_x + impl->cap_w > root_w) {
    impl->cap_w = std::max(2, root_w - impl->cap_x);
  }
  if (impl->cap_y + impl->cap_h > root_h) {
    impl->cap_h = std::max(2, root_h - impl->cap_y);
  }

  ComputeEvenScaledSize(impl->cap_w, impl->cap_h, max_width, max_height,
                        &out_width_, &out_height_);

  // Try XShm for fast zero-copy capture.
  if (XShmQueryExtension(impl->dpy)) {
    XImage* img = XShmCreateImage(
        impl->dpy, DefaultVisual(impl->dpy, screen),
        static_cast<unsigned int>(DefaultDepth(impl->dpy, screen)), ZPixmap,
        nullptr, &impl->shm_info, static_cast<unsigned int>(impl->cap_w),
        static_cast<unsigned int>(impl->cap_h));
    if (img && img->bits_per_pixel == 32) {
      const size_t bytes =
          static_cast<size_t>(img->bytes_per_line) * static_cast<size_t>(img->height);
      impl->shm_info.shmid = shmget(IPC_PRIVATE, bytes, IPC_CREAT | 0600);
      if (impl->shm_info.shmid >= 0) {
        impl->shm_info.shmaddr =
            static_cast<char*>(shmat(impl->shm_info.shmid, nullptr, 0));
        if (impl->shm_info.shmaddr != reinterpret_cast<char*>(-1)) {
          img->data = impl->shm_info.shmaddr;
          impl->shm_info.readOnly = False;
          if (XShmAttach(impl->dpy, &impl->shm_info)) {
            XSync(impl->dpy, False);
            // Mark for automatic cleanup once detached.
            shmctl(impl->shm_info.shmid, IPC_RMID, nullptr);
            impl->shm_info.shmid = -1;
            impl->shm_image = img;
            impl->shm_attached = true;
            impl->use_shm = true;
          } else {
            shmdt(impl->shm_info.shmaddr);
            impl->shm_info.shmaddr = nullptr;
            shmctl(impl->shm_info.shmid, IPC_RMID, nullptr);
            impl->shm_info.shmid = -1;
            img->data = nullptr;
            XDestroyImage(img);
          }
        } else {
          impl->shm_info.shmaddr = nullptr;
          shmctl(impl->shm_info.shmid, IPC_RMID, nullptr);
          impl->shm_info.shmid = -1;
          XDestroyImage(img);
        }
      } else {
        XDestroyImage(img);
      }
    } else if (img) {
      XDestroyImage(img);
    }
  }

  // Try XDamage for dirty-frame detection (0 fps on static desktop).
  int dmg_err = 0;
  if (XDamageQueryExtension(impl->dpy, &impl->damage_event_base, &dmg_err)) {
    impl->damage = XDamageCreate(impl->dpy, impl->root, XDamageReportNonEmpty);
    if (impl->damage != None) {
      impl->use_damage = true;
      XFlush(impl->dpy);
    }
  }

  // Try XFixes for real hardware cursor compositing and shape-change events.
  int xfixes_err = 0;
  if (XFixesQueryExtension(impl->dpy, &impl->xfixes_event_base, &xfixes_err)) {
    impl->use_xfixes = true;
    XFixesSelectCursorInput(impl->dpy, impl->root,
                            XFixesDisplayCursorNotifyMask);
    XFlush(impl->dpy);
  }

  impl->first_frame = true;
  impl_ = impl;
  return true;
}

bool X11Capture::GrabFrameI420(int32_t timeout_ms,
                               bool force_grab,
                               std::vector<uint8_t>* out_i420,
                               bool* had_update,
                               std::string* error_out) {
  *had_update = false;
  if (!impl_ || !impl_->dpy) {
    if (error_out) *error_out = "X11Capture not initialized";
    return false;
  }

  if (impl_->use_damage && !impl_->first_frame && !force_grab) {
    bool damaged = false;
    bool had_x_damage = false;

    auto drain_events = [&]() {
      while (XPending(impl_->dpy) > 0) {
        XEvent ev;
        XNextEvent(impl_->dpy, &ev);
        if (ev.type == impl_->damage_event_base + XDamageNotify) {
          damaged = true;
          had_x_damage = true;
        } else if (impl_->use_xfixes &&
                   ev.type == impl_->xfixes_event_base + XFixesCursorNotify) {
          damaged = true;
        }
      }
    };

    auto check_cursor_moved = [&]() -> bool {
      int rx = 0;
      int ry = 0;
      if (!QueryRootPointer(impl_->dpy, impl_->root, &rx, &ry)) {
        return false;
      }
      if (rx == impl_->last_cursor_x && ry == impl_->last_cursor_y) {
        return false;
      }
      return CursorNearCapture(rx, ry, impl_->cap_x, impl_->cap_y, impl_->cap_w,
                               impl_->cap_h) ||
             CursorNearCapture(impl_->last_cursor_x, impl_->last_cursor_y,
                               impl_->cap_x, impl_->cap_y, impl_->cap_w,
                               impl_->cap_h);
    };

    drain_events();
    if (!damaged && check_cursor_moved()) {
      damaged = true;
    }

    if (!damaged && timeout_ms > 0) {
      pollfd pfd = {};
      pfd.fd = ConnectionNumber(impl_->dpy);
      pfd.events = POLLIN;
      if (poll(&pfd, 1, timeout_ms) > 0 && (pfd.revents & POLLIN)) {
        drain_events();
      }
      if (!damaged && check_cursor_moved()) {
        damaged = true;
      }
    }

    if (!damaged) {
      return true;
    }
    if (had_x_damage) {
      XDamageSubtract(impl_->dpy, impl_->damage, None, None);
      XFlush(impl_->dpy);
    }
  } else if (impl_->use_damage) {
    while (XPending(impl_->dpy) > 0) {
      XEvent ev;
      XNextEvent(impl_->dpy, &ev);
    }
    XDamageSubtract(impl_->dpy, impl_->damage, None, None);
  }

  XImage* img = nullptr;
  bool owned_img = false;

  if (impl_->use_shm && impl_->shm_image) {
    if (!XShmGetImage(impl_->dpy, impl_->root, impl_->shm_image, impl_->cap_x,
                      impl_->cap_y, AllPlanes)) {
      if (error_out) *error_out = "XShmGetImage failed";
      return false;
    }
    img = impl_->shm_image;
  } else {
    img = XGetImage(impl_->dpy, impl_->root, impl_->cap_x, impl_->cap_y,
                    static_cast<unsigned int>(impl_->cap_w),
                    static_cast<unsigned int>(impl_->cap_h), AllPlanes, ZPixmap);
    if (!img) {
      if (error_out) *error_out = "XGetImage failed";
      return false;
    }
    owned_img = true;
  }

  if (img->bits_per_pixel != 32 || !img->data) {
    if (owned_img) XDestroyImage(img);
    if (error_out) *error_out = "Unsupported X11 pixel depth";
    return false;
  }

  // On little-endian X11, red_mask == 0x00FF0000 is BGRX (swap_rb=false),
  // red_mask == 0x000000FF is RGBX (swap_rb=true).
  const bool swap_rb = (img->red_mask == 0x000000FFUL);
  CompositeCursorOntoImage(impl_->dpy, impl_->root, impl_->use_xfixes,
                           impl_->cap_x, impl_->cap_y, img, swap_rb,
                           &impl_->last_cursor_x, &impl_->last_cursor_y);

  ScaleAndConvertBgraToI420(reinterpret_cast<const uint8_t*>(img->data),
                            img->width, img->height, img->bytes_per_line,
                            swap_rb, out_width_, out_height_, out_i420);

  if (owned_img) {
    XDestroyImage(img);
  }

  impl_->first_frame = false;
  *had_update = true;
  return true;
}

struct X11InputInjector::Impl {
  Display* dpy = nullptr;
};

X11InputInjector::~X11InputInjector() {
  std::lock_guard<std::mutex> lock(mutex_);
  if (impl_) {
    if (impl_->dpy) {
      XCloseDisplay(impl_->dpy);
    }
    delete impl_;
    impl_ = nullptr;
  }
}

bool X11InputInjector::EnsureDisplayLocked() {
  if (!impl_) {
    impl_ = new Impl();
  }
  if (!impl_->dpy) {
    impl_->dpy = XOpenDisplay(nullptr);
  }
  return impl_->dpy != nullptr;
}

bool X11InputInjector::Inject(const uint8_t* payload,
                              size_t length,
                              const std::vector<LinuxDisplayInfo>& displays,
                              const ClipboardPasteFn& set_clipboard_fn) {
  if (!payload || length < 1) return false;

  std::lock_guard<std::mutex> lock(mutex_);
  if (!EnsureDisplayLocked()) return false;
  Display* dpy = impl_->dpy;

  const uint8_t kind = payload[0];
  switch (kind) {
    case 1: {  // PointerMoveAbs: [1][displayId:u16][x:f32][y:f32]
      if (length < 11) return false;
      const uint16_t display_id = ReadU16LE(payload + 1);
      const float nx = std::clamp(ReadF32LE(payload + 3), 0.0f, 1.0f);
      const float ny = std::clamp(ReadF32LE(payload + 7), 0.0f, 1.0f);
      const LinuxDisplayInfo* d = FindDisplay(display_id, displays);
      if (!d) return false;
      const int px =
          d->x + static_cast<int>(std::lround(nx * std::max<int32_t>(1, d->width - 1)));
      const int py =
          d->y + static_cast<int>(std::lround(ny * std::max<int32_t>(1, d->height - 1)));
      XTestFakeMotionEvent(dpy, -1, px, py, CurrentTime);
      XFlush(dpy);
      return true;
    }

    case 2: {  // PointerMoveRel: [2][displayId:u16][dx:f32][dy:f32]
      if (length < 11) return false;
      const uint16_t display_id = ReadU16LE(payload + 1);
      const float dx = ReadF32LE(payload + 3);
      const float dy = ReadF32LE(payload + 7);
      const LinuxDisplayInfo* d = FindDisplay(display_id, displays);
      if (!d) return false;
      Window root_ret = None;
      Window child_ret = None;
      int rx = 0;
      int ry = 0;
      int wx = 0;
      int wy = 0;
      unsigned int mask = 0;
      if (!XQueryPointer(dpy, DefaultRootWindow(dpy), &root_ret, &child_ret,
                         &rx, &ry, &wx, &wy, &mask)) {
        return false;
      }
      const int nx = std::clamp(
          rx + static_cast<int>(std::lround(dx * static_cast<float>(d->width))),
          d->x, d->x + std::max<int32_t>(1, d->width) - 1);
      const int ny = std::clamp(
          ry + static_cast<int>(std::lround(dy * static_cast<float>(d->height))),
          d->y, d->y + std::max<int32_t>(1, d->height) - 1);
      XTestFakeMotionEvent(dpy, -1, nx, ny, CurrentTime);
      XFlush(dpy);
      return true;
    }

    case 3: {  // PointerButton: [3][displayId:u16][button:u8][down:u8][x:f32][y:f32]
      if (length < 13) return false;
      const uint16_t display_id = ReadU16LE(payload + 1);
      const uint8_t button = payload[3];
      const bool down = payload[4] != 0;
      const float x = ReadF32LE(payload + 5);
      const float y = ReadF32LE(payload + 9);

      if (x >= 0.0f && y >= 0.0f) {
        const LinuxDisplayInfo* d = FindDisplay(display_id, displays);
        if (d) {
          const int px =
              d->x + static_cast<int>(std::lround(
                         std::clamp(x, 0.0f, 1.0f) *
                         std::max<int32_t>(1, d->width - 1)));
          const int py =
              d->y + static_cast<int>(std::lround(
                         std::clamp(y, 0.0f, 1.0f) *
                         std::max<int32_t>(1, d->height - 1)));
          XTestFakeMotionEvent(dpy, -1, px, py, CurrentTime);
        }
      }

      unsigned int xbtn = 0;
      if (button == 0) {
        xbtn = 1;  // Left
      } else if (button == 1) {
        xbtn = 3;  // Right
      } else if (button == 2) {
        xbtn = 2;  // Middle
      } else {
        return false;
      }
      XTestFakeButtonEvent(dpy, xbtn, down ? True : False, CurrentTime);
      XFlush(dpy);
      return true;
    }

    case 4: {  // PointerScroll: [4][displayId:u16][dx:f32][dy:f32] (or 9-byte fallback)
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

      if (std::fabs(dy) > 0.001f) {
        const unsigned int btn = (dy > 0.0f) ? 4U : 5U;
        const int ticks = std::clamp(static_cast<int>(std::lround(std::fabs(dy))), 1, 10);
        for (int i = 0; i < ticks; ++i) {
          XTestFakeButtonEvent(dpy, btn, True, CurrentTime);
          XTestFakeButtonEvent(dpy, btn, False, CurrentTime);
        }
      }
      if (std::fabs(dx) > 0.001f) {
        const unsigned int btn = (dx < 0.0f) ? 6U : 7U;
        const int ticks = std::clamp(static_cast<int>(std::lround(std::fabs(dx))), 1, 10);
        for (int i = 0; i < ticks; ++i) {
          XTestFakeButtonEvent(dpy, btn, True, CurrentTime);
          XTestFakeButtonEvent(dpy, btn, False, CurrentTime);
        }
      }
      XFlush(dpy);
      return true;
    }

    case 5: {  // KeyCode: [5][hidUsage:u32][down:u8][modifiers:u8]
      if (length < 7) return false;
      const uint32_t hid = ReadU32LE(payload + 1);
      const bool down = payload[5] != 0;
      const uint8_t modifiers = payload[6];
      const KeySym sym = HidUsageToKeySym(hid);
      if (sym == NoSymbol) return false;

      const bool is_mod = (hid >= 0xE0 && hid <= 0xE7);
      if (down && modifiers != 0 && !is_mod) {
        if (modifiers & 0x01) SendXKeySym(dpy, XK_Control_L, true);
        if (modifiers & 0x02) SendXKeySym(dpy, XK_Shift_L, true);
        if (modifiers & 0x04) SendXKeySym(dpy, XK_Alt_L, true);
        if (modifiers & 0x08) SendXKeySym(dpy, XK_Super_L, true);
      }

      SendXKeySym(dpy, sym, down);

      if (!down && modifiers != 0 && !is_mod) {
        if (modifiers & 0x08) SendXKeySym(dpy, XK_Super_L, false);
        if (modifiers & 0x04) SendXKeySym(dpy, XK_Alt_L, false);
        if (modifiers & 0x02) SendXKeySym(dpy, XK_Shift_L, false);
        if (modifiers & 0x01) SendXKeySym(dpy, XK_Control_L, false);
      }
      XFlush(dpy);
      return true;
    }

    case 6: {  // UnicodeText: [6][utf8Len:u16][utf8Bytes...]
      if (length < 3) return false;
      const uint16_t utf8_len = ReadU16LE(payload + 1);
      if (length < static_cast<size_t>(3 + utf8_len)) return false;
      const std::string text(reinterpret_cast<const char*>(payload + 3), utf8_len);
      if (text.empty()) return true;

      // Check if pure printable ASCII so simple typing does not clobber clipboard.
      bool pure_ascii = true;
      for (unsigned char ch : text) {
        if (ch < 0x20 || ch > 0x7E) {
          pure_ascii = false;
          break;
        }
      }

      if (pure_ascii) {
        for (unsigned char ch : text) {
          KeySym sym = static_cast<KeySym>(ch);
          KeyCode kc = XKeysymToKeycode(dpy, sym);
          if (kc == 0) continue;
          int syms_per_kc = 0;
          KeySym* map = XGetKeyboardMapping(dpy, kc, 1, &syms_per_kc);
          bool need_shift = false;
          if (map && syms_per_kc >= 2 && map[0] != sym && map[1] == sym) {
            need_shift = true;
          }
          if (map) XFree(map);
          if (need_shift) SendXKeySym(dpy, XK_Shift_L, true);
          XTestFakeKeyEvent(dpy, kc, True, CurrentTime);
          XTestFakeKeyEvent(dpy, kc, False, CurrentTime);
          if (need_shift) SendXKeySym(dpy, XK_Shift_L, false);
        }
        XFlush(dpy);
        return true;
      }

      // Non-ASCII UTF-8 (Chinese, Japanese, emoji, etc.): set clipboard and
      // trigger Ctrl+V via XTest.
      if (set_clipboard_fn && set_clipboard_fn(text)) {
        SendXCombo(dpy, XK_Control_L, NoSymbol, XK_v);
        XFlush(dpy);
        return true;
      }
      return false;
    }

    case 7: {  // Shortcut: [7][shortcutId:u8]
      if (length < 2) return false;
      switch (payload[1]) {
        case 1:  SendXCombo(dpy, XK_Control_L, NoSymbol, XK_c); break;      // copy
        case 2:  SendXCombo(dpy, XK_Control_L, NoSymbol, XK_v); break;      // paste
        case 3:  SendXCombo(dpy, XK_Control_L, NoSymbol, XK_x); break;      // cut
        case 4:  SendXCombo(dpy, XK_Control_L, NoSymbol, XK_z); break;      // undo
        case 5:  SendXCombo(dpy, XK_Control_L, XK_Shift_L, XK_z); break;    // redo
        case 6:  SendXCombo(dpy, XK_Control_L, NoSymbol, XK_a); break;      // selectAll
        case 7:  TapXKeySym(dpy, XK_Escape); break;
        case 8:  TapXKeySym(dpy, XK_Tab); break;
        case 9:  TapXKeySym(dpy, XK_Return); break;
        case 10: TapXKeySym(dpy, XK_BackSpace); break;
        case 11: TapXKeySym(dpy, XK_Delete); break;
        case 12: TapXKeySym(dpy, XK_Up); break;
        case 13: TapXKeySym(dpy, XK_Down); break;
        case 14: TapXKeySym(dpy, XK_Left); break;
        case 15: TapXKeySym(dpy, XK_Right); break;
        default: return false;
      }
      XFlush(dpy);
      return true;
    }

    default:
      return false;
  }
}

}  // namespace bao_screen
