#ifndef BAO_SCREEN_WINDOWS_BAO_SCREEN_PLUGIN_H_
#define BAO_SCREEN_WINDOWS_BAO_SCREEN_PLUGIN_H_

#include <flutter/binary_messenger.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <atomic>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#include "dxgi_capture.h"
#include "mf_h264_decoder.h"
#include "privacy_screen.h"
#include "vdd_client.h"
#include "win_input.h"

namespace bao_screen {

class BaoScreenPlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);

  explicit BaoScreenPlugin(flutter::PluginRegistrarWindows* registrar);
  ~BaoScreenPlugin() override;

  BaoScreenPlugin(const BaoScreenPlugin&) = delete;
  BaoScreenPlugin& operator=(const BaoScreenPlugin&) = delete;

 private:
  struct CaptureConfig {
    int32_t display_id = 0;
    int32_t max_width = 1280;
    int32_t max_height = 720;
    int32_t fps = 15;
    int32_t bitrate_kbps = 1500;
  };

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandleDecodeFrameMessage(const uint8_t* message,
                                size_t message_size,
                                flutter::BinaryReply reply);

  bool StartCaptureInternal(const CaptureConfig& cfg,
                            int32_t* out_width,
                            int32_t* out_height,
                            std::string* error_out);
  void StopCaptureInternal(bool notify_dart = true);
  void CaptureLoop(CaptureConfig cfg, WinDisplayInfo target_display);

  void PostEncodedFrameToUiThread(std::vector<uint8_t> packet, bool is_idr);
  void DrainEncodedFramesOnUiThread();
  struct UiDispatchState {
    std::mutex mutex;
    bool alive = true;
    HWND msg_hwnd = nullptr;
    std::deque<std::function<void()>> callbacks;
  };

  static void PostUiCallback(const std::shared_ptr<UiDispatchState>& dispatch,
                             std::function<void()> fn);
  void DrainUiCallbacksOnUiThread();

  bool CreateMessageWindow();
  void DestroyMessageWindow();
  static LRESULT CALLBACK MessageWndProc(HWND hwnd,
                                         UINT msg,
                                         WPARAM wparam,
                                         LPARAM lparam);

  void StartLocalInputMonitor();
  void StopLocalInputMonitor(bool notify_dart = true);
  bool IsLocalInputYielding() const;
  void OnLocalInputDetectedFromHook();
  void OnLocalYieldMessage(bool active);
  void OnLocalYieldTimer();
  void NotifyLocalInputYieldToDart(bool active);
  void OnPrivacyScreenDismissedOnUiThread();
  void NotifyPrivacyScreenDismissedToDart();
  static LRESULT CALLBACK LowLevelMouseProc(int n_code,
                                            WPARAM wparam,
                                            LPARAM lparam);
  static LRESULT CALLBACK LowLevelKeyboardProc(int n_code,
                                               WPARAM wparam,
                                               LPARAM lparam);

  HWND GetFlutterViewHwnd() const;

  flutter::PluginRegistrarWindows* registrar_ = nullptr;
  flutter::BinaryMessenger* messenger_ = nullptr;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      control_channel_;

  HWND msg_hwnd_ = nullptr;
  std::shared_ptr<UiDispatchState> ui_dispatch_ =
      std::make_shared<UiDispatchState>();
  std::mutex queue_mutex_;
  std::deque<std::vector<uint8_t>> pending_frames_;

  std::mutex capture_mutex_;
  std::thread capture_thread_;
  std::atomic<bool> capture_running_{false};
  std::atomic<bool> force_idr_{false};
  std::atomic<int32_t> target_fps_{15};
  std::atomic<int32_t> target_bitrate_kbps_{1500};
  std::atomic<bool> bitrate_dirty_{false};
  CaptureConfig active_config_;

  // Local-first input yield monitor (runs only while capture is active).
  std::thread input_hook_thread_;
  std::atomic<DWORD> input_hook_thread_id_{0};
  std::atomic<uint64_t> last_local_input_ms_{0};
  std::atomic<bool> local_yield_active_{false};
  std::atomic<bool> hook_anchor_valid_{false};
  std::atomic<int32_t> hook_anchor_x_{0};
  std::atomic<int32_t> hook_anchor_y_{0};
  std::atomic<uint64_t> hook_anchor_ms_{0};
  bool local_yield_notified_ = false;

  std::mutex displays_mutex_;
  std::vector<WinDisplayInfo> cached_displays_;
  WinInputInjector input_injector_;

  PrivacyScreenOverlay privacy_screen_;
  std::atomic<bool> privacy_screen_active_{false};
  std::atomic<uint64_t> esc_press_1_ms_{0};
  std::atomic<uint64_t> esc_press_2_ms_{0};

  std::mutex viewers_mutex_;
  uint32_t next_viewer_id_ = 1;
  std::unordered_map<uint32_t, std::unique_ptr<MfH264Viewer>> viewers_;
};

}  // namespace bao_screen

#endif  // BAO_SCREEN_WINDOWS_BAO_SCREEN_PLUGIN_H_
