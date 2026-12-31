#ifndef BAO_SCREEN_WINDOWS_PRIVACY_SCREEN_H_
#define BAO_SCREEN_WINDOWS_PRIVACY_SCREEN_H_

#include <windows.h>

#include <functional>
#include <string>
#include <vector>

namespace bao_screen {

struct PrivacyScreenOptions {
  std::string mode = "builtin";  // "builtin" | "image" | "html"
  std::string image_path;
  std::string fit = "cover";  // "cover" | "contain"
  std::string title;
  std::string subtitle;
  std::string escape_hint;
  bool preview = false;
};

/// Full-screen local privacy overlay for Windows 10 2004+ (build 19041+).
///
/// Uses `SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE)` so physical
/// monitors display the privacy curtain while DXGI Desktop Duplication and GDI
/// capture continue streaming the real desktop underneath.
class PrivacyScreenOverlay {
 public:
  PrivacyScreenOverlay();
  ~PrivacyScreenOverlay();

  PrivacyScreenOverlay(const PrivacyScreenOverlay&) = delete;
  PrivacyScreenOverlay& operator=(const PrivacyScreenOverlay&) = delete;

  static bool IsSupported();

  bool Show(const PrivacyScreenOptions& options,
            std::function<void()> on_preview_dismissed);
  void Hide();
  bool IsActive() const { return !windows_.empty(); }

 private:
  static LRESULT CALLBACK OverlayWndProc(HWND hwnd,
                                         UINT msg,
                                         WPARAM wparam,
                                         LPARAM lparam);
  void PaintWindow(HWND hwnd);
  bool LoadImageBitmap(const std::string& utf8_path);
  void ClearImageBitmap();

  bool class_registered_ = false;
  std::vector<HWND> windows_;
  PrivacyScreenOptions options_;
  std::function<void()> on_preview_dismissed_;

  HBITMAP image_bitmap_ = nullptr;
  int image_width_ = 0;
  int image_height_ = 0;
};

}  // namespace bao_screen

#endif  // BAO_SCREEN_WINDOWS_PRIVACY_SCREEN_H_
