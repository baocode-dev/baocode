#ifndef BAO_SCREEN_WINDOWS_WIN_INPUT_H_
#define BAO_SCREEN_WINDOWS_WIN_INPUT_H_

#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

#include "dxgi_capture.h"

namespace bao_screen {

class WinInputInjector {
 public:
  WinInputInjector() = default;

  bool Inject(const uint8_t* payload,
              size_t length,
              const std::vector<WinDisplayInfo>& displays);

  static std::optional<std::string> ReadClipboard();
  static bool WriteClipboard(const std::string& text);

 private:
  const WinDisplayInfo* FindDisplay(uint16_t display_id,
                                    const std::vector<WinDisplayInfo>& displays) const;
  bool MoveAbsolutePixel(int32_t px, int32_t py);
  bool SendKeyEvent(uint16_t vk, bool extended, bool down);
  bool SendCombo(uint16_t modifier_vk, uint16_t key_vk, bool extended);
  bool InjectUnicodeText(const char* utf8, size_t len);
  bool InjectShortcut(uint8_t shortcut_id);
};

}  // namespace bao_screen

#endif  // BAO_SCREEN_WINDOWS_WIN_INPUT_H_
