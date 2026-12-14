#ifndef BAO_SCREEN_LINUX_WAYLAND_PORTAL_H_
#define BAO_SCREEN_LINUX_WAYLAND_PORTAL_H_

#include <cstddef>
#include <cstdint>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

#include "x11_capture.h"

namespace bao_screen {

// Returns true when running inside a Wayland session (WAYLAND_DISPLAY set or
// XDG_SESSION_TYPE=wayland).
bool IsWaylandSession();

// Wayland xdg-desktop-portal (ScreenCast + RemoteDesktop) + dynamically loaded
// PipeWire (dlopen("libpipewire-0.3.so.0")) capture and input session.
// On pure X11 systems without PipeWire, libpipewire is never loaded.
class WaylandPortalSession {
 public:
  using FrameCallback = std::function<void(const uint8_t* i420_data,
                                           size_t i420_size,
                                           int32_t width,
                                           int32_t height)>;

  WaylandPortalSession() = default;
  ~WaylandPortalSession();

  WaylandPortalSession(const WaylandPortalSession&) = delete;
  WaylandPortalSession& operator=(const WaylandPortalSession&) = delete;

  static bool IsPipeWireRuntimeAvailable();

  // Starts (or reuses) a portal session via org.freedesktop.portal.ScreenCast
  // and org.freedesktop.portal.RemoteDesktop with persist_mode=2 restore token.
  bool Start(int32_t max_width,
             int32_t max_height,
             FrameCallback on_frame,
             int32_t* out_width,
             int32_t* out_height,
             std::string* error_out);

  void Stop();

  bool is_active() const { return active_; }
  bool has_remote_desktop() const { return has_remote_desktop_; }

  std::vector<LinuxDisplayInfo> GetDisplays() const;

  // Injects remote input via org.freedesktop.portal.RemoteDesktop when active.
  bool InjectInput(const uint8_t* payload, size_t length);

  struct Impl;

 private:
  std::mutex mutex_;
  Impl* impl_ = nullptr;
  bool active_ = false;
  bool has_remote_desktop_ = false;
};

}  // namespace bao_screen

#endif  // BAO_SCREEN_LINUX_WAYLAND_PORTAL_H_
