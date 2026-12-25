#ifndef BAO_SCREEN_LINUX_X11_CAPTURE_H_
#define BAO_SCREEN_LINUX_X11_CAPTURE_H_

#include <cstddef>
#include <cstdint>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

namespace bao_screen {

struct LinuxDisplayInfo {
  int32_t id = 0;
  std::string name;
  int32_t width = 0;
  int32_t height = 0;
  double scale = 1.0;
  int32_t x = 0;
  int32_t y = 0;
  bool primary = false;
  bool active = false;
};

// Enumerates X11 displays via XRandR (falls back to default screen if XRandR
// has no active CRTCs, e.g. headless Xvfb).
std::vector<LinuxDisplayInfo> EnumerateX11Displays(int32_t active_x,
                                                   int32_t active_y);

class X11Capture {
 public:
  X11Capture() = default;
  ~X11Capture();

  X11Capture(const X11Capture&) = delete;
  X11Capture& operator=(const X11Capture&) = delete;

  bool Initialize(const LinuxDisplayInfo& display,
                  int32_t max_width,
                  int32_t max_height,
                  std::string* error_out);

  void Shutdown();

  // Grabs a frame when damaged (or when |force_grab| is true) and converts it
  // to scaled even-sized I420.
  bool GrabFrameI420(int32_t timeout_ms,
                     bool force_grab,
                     std::vector<uint8_t>* out_i420,
                     bool* had_update,
                     std::string* error_out);

  int32_t output_width() const { return out_width_; }
  int32_t output_height() const { return out_height_; }

 private:
  struct Impl;
  Impl* impl_ = nullptr;
  int32_t out_width_ = 0;
  int32_t out_height_ = 0;
};

class X11InputInjector {
 public:
  using ClipboardPasteFn = std::function<bool(const std::string& utf8)>;

  X11InputInjector() = default;
  ~X11InputInjector();

  X11InputInjector(const X11InputInjector&) = delete;
  X11InputInjector& operator=(const X11InputInjector&) = delete;

  bool Inject(const uint8_t* payload,
              size_t length,
              const std::vector<LinuxDisplayInfo>& displays,
              const ClipboardPasteFn& set_clipboard_fn);

 private:
  struct Impl;
  std::mutex mutex_;
  Impl* impl_ = nullptr;

  bool EnsureDisplayLocked();
};

}  // namespace bao_screen

#endif  // BAO_SCREEN_LINUX_X11_CAPTURE_H_
