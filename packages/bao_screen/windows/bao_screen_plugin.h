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
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#include "dxgi_capture.h"
#include "mf_h264_decoder.h"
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
  void StopCaptureInternal();
  void CaptureLoop(CaptureConfig cfg,
                   uint32_t adapter_index,
                   uint32_t output_index);

  void PostEncodedFrameToUiThread(std::vector<uint8_t> packet, bool is_idr);
  void DrainEncodedFramesOnUiThread();

  bool CreateMessageWindow();
  void DestroyMessageWindow();
  static LRESULT CALLBACK MessageWndProc(HWND hwnd,
                                         UINT msg,
                                         WPARAM wparam,
                                         LPARAM lparam);

  HWND GetFlutterViewHwnd() const;

  flutter::PluginRegistrarWindows* registrar_ = nullptr;
  flutter::BinaryMessenger* messenger_ = nullptr;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      control_channel_;

  HWND msg_hwnd_ = nullptr;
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

  std::mutex displays_mutex_;
  std::vector<WinDisplayInfo> cached_displays_;
  WinInputInjector input_injector_;

  std::mutex viewers_mutex_;
  uint32_t next_viewer_id_ = 1;
  std::unordered_map<uint32_t, std::unique_ptr<MfH264Viewer>> viewers_;
};

}  // namespace bao_screen

#endif  // BAO_SCREEN_WINDOWS_BAO_SCREEN_PLUGIN_H_
