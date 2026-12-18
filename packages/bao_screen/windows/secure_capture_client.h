#ifndef BAO_SCREEN_WINDOWS_SECURE_CAPTURE_CLIENT_H_
#define BAO_SCREEN_WINDOWS_SECURE_CAPTURE_CLIENT_H_

#include <windows.h>

#include <cstdint>
#include <cstddef>
#include <atomic>
#include <mutex>
#include <string>
#include <vector>

#include "dxgi_capture.h"
#include "secure_capture_protocol.h"

namespace bao_screen {

class SecureCaptureClient {
 public:
  SecureCaptureClient() = default;
  ~SecureCaptureClient();
  SecureCaptureClient(const SecureCaptureClient&) = delete;
  SecureCaptureClient& operator=(const SecureCaptureClient&) = delete;

  bool Start(const WinDisplayInfo& display, int32_t max_width,
             int32_t max_height, std::string* error_out);
  void Stop();
  bool InjectInput(const uint8_t* payload, size_t length, bool local_yielding,
                   SecureInputReply* reply, std::string* error_out);
  bool ReleaseInput(std::string* error_out = nullptr);
  bool InspectInput(SecureInputDiagnostics* diagnostics, std::string* error_out);
  bool AcquireFrameNV12(uint32_t timeout_ms, std::vector<uint8_t>* out_nv12,
                        bool* had_update, bool* desktop_changed,
                        std::string* error_out);
  int32_t output_width() const { return width_; }
  int32_t output_height() const { return height_; }

 private:
  void CloseFrameLocked();
  bool InputRequestLocked(SecureInputCommand command, const uint8_t* payload,
                          size_t length, bool local_yielding,
                          SecureInputReply* reply, std::string* error_out);
  void CloseInputLocked();
  std::mutex input_mutex_;
  HANDLE input_pipe_ = INVALID_HANDLE_VALUE;
  uint64_t input_sequence_ = 0;
  std::atomic<uint64_t> input_generation_{0};
  std::atomic<bool> input_fault_{false};
  std::mutex frame_mutex_;
  HANDLE read_event_ = nullptr;
  OVERLAPPED read_operation_ = {};
  bool read_pending_ = false;
  bool reading_payload_ = false;
  size_t header_bytes_ = 0;
  size_t payload_bytes_ = 0;
  SecureCaptureFrameHeader read_header_ = {};
  std::vector<uint8_t> pending_frame_;
  uint32_t configured_max_width_ = 0;
  uint32_t configured_max_height_ = 0;
  HANDLE frame_pipe_ = INVALID_HANDLE_VALUE;
  uint32_t worker_pid_ = 0;
  int32_t width_ = 0;
  int32_t height_ = 0;
  uint64_t desktop_generation_ = 0;
  uint64_t last_sequence_ = 0;
};

}  // namespace bao_screen

#endif  // BAO_SCREEN_WINDOWS_SECURE_CAPTURE_CLIENT_H_
