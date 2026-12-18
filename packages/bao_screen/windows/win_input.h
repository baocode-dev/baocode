#ifndef BAO_SCREEN_WINDOWS_WIN_INPUT_H_
#define BAO_SCREEN_WINDOWS_WIN_INPUT_H_

#include <array>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

#include "dxgi_capture.h"

namespace bao_screen {

// Tag written into INPUT.mi.dwExtraInfo / INPUT.ki.dwExtraInfo on every
// BaoCode-injected event so the low-level local input monitor can distinguish
// our synthetic input from physical user input. Keep it 32-bit because Windows
// truncates mouse SendInput dwExtraInfo to the low 32 bits in WH_MOUSE_LL.
inline constexpr uintptr_t kBaoInjectExtraInfo =
    static_cast<uintptr_t>(0x42414F31UL);

enum class InputInjectionStage : uint32_t { kNone, kGetCursorPos, kSendInput };

struct InputInjectionResult {
  uint32_t requested = 0;
  uint32_t sent = 0;
  uint32_t error = 0;
  InputInjectionStage stage = InputInjectionStage::kNone;
};

class WinInputInjector {
 public:
  WinInputInjector() = default;

  // Injects a remote input event. When |local_yielding| is true (local user
  // recently moved the mouse or pressed a key), active pointer/keyboard input
  // is suppressed so BaoCode never fights the local user, while key-up events
  // are still allowed through and any held remote buttons/keys are released.
  // Use one instance serially on its owning input-desktop thread.
  bool Inject(const uint8_t* payload,
              size_t length,
              const std::vector<WinDisplayInfo>& displays,
              bool local_yielding = false);

  // Immediately releases remote-held mouse buttons and keyboard keys. Failed
  // releases remain tracked so the owning thread can retry before it exits.
  void ReleaseHeldButtons();

  // Aggregates every SendInput call made by the last Inject/ReleaseHeldButtons.
  // Contains counts and an error code only, never input text or key values.
  // A short SendInput with no Win32 error is reported as ERROR_GEN_FAILURE.
  InputInjectionResult LastResult() const { return last_result_; }

  static std::optional<std::string> ReadClipboard();
  static bool WriteClipboard(const std::string& text);

 private:
  bool InjectInternal(const uint8_t* payload,
                      size_t length,
                      const std::vector<WinDisplayInfo>& displays,
                      bool local_yielding);
  bool SendEvents(INPUT* inputs, uint32_t count);
  void ReleaseHeldInputs();
  bool Fail(uint32_t error);
  const WinDisplayInfo* FindDisplay(uint16_t display_id,
                                    const std::vector<WinDisplayInfo>& displays) const;
  bool MoveAbsolutePixel(int32_t px, int32_t py);
  bool SendKeyEvent(uint16_t vk, bool extended, bool down);
  bool SendCombo(uint16_t modifier_vk, uint16_t key_vk, bool extended);
  bool InjectUnicodeText(const char* utf8, size_t len);
  bool InjectShortcut(uint8_t shortcut_id);

  // Bitmask of remote-held buttons: bit 0 = left, bit 1 = right, bit 2 = middle.
  uint8_t held_buttons_mask_ = 0;
  // Index is the virtual key plus 256 for KEYEVENTF_EXTENDEDKEY.
  std::array<bool, 512> held_keys_ = {};
  // A partial Unicode batch can leave its final code unit waiting for key-up.
  uint16_t held_unicode_scan_ = 0;
  bool held_unicode_ = false;
  InputInjectionResult last_result_;
};

}  // namespace bao_screen

#endif  // BAO_SCREEN_WINDOWS_WIN_INPUT_H_
