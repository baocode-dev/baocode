#ifndef BAO_SCREEN_WINDOWS_VDD_CLIENT_H_
#define BAO_SCREEN_WINDOWS_VDD_CLIENT_H_

#include <string>

namespace bao_screen {

struct VirtualDisplayStatus {
  bool supported = true;
  bool installed = false;
  bool service_running = false;
  bool enabled = false;
};

struct VirtualDisplayActionResult {
  bool ok = false;
  std::string error;
};

// Unprivileged client for querying and controlling the BaoCode virtual display
// driver (Root\MttVDD) via \\.\pipe\BaoCodeVddControl, and launching the
// elevated helper baocode-vdd-helper.exe for one-time install/uninstall.
class VddClient {
 public:
  static VirtualDisplayStatus GetStatus();
  static VirtualDisplayActionResult SetEnabled(bool enabled);
  static VirtualDisplayActionResult Install(const std::string& driver_dir_utf8);
  static VirtualDisplayActionResult Uninstall();
};

}  // namespace bao_screen

#endif  // BAO_SCREEN_WINDOWS_VDD_CLIENT_H_
