#ifndef BAO_SCREEN_WINDOWS_SECURE_CAPTURE_PROTOCOL_H_
#define BAO_SCREEN_WINDOWS_SECURE_CAPTURE_PROTOCOL_H_

#include <windows.h>

#include <cstdint>

namespace bao_screen {

constexpr wchar_t kSecureCaptureControlPipe[] =
    L"\\\\.\\pipe\\BaoCodeSecureCaptureControl";
constexpr wchar_t kSecureCaptureFramePipePrefix[] =
    L"\\\\.\\pipe\\BaoCodeSecureCaptureFrame-";
constexpr uint32_t kSecureCaptureVersion = 2;
constexpr uint32_t kSecureCaptureControlMagic = 0x31435342;
constexpr uint32_t kSecureCaptureFrameMagic = 0x31465342;
constexpr uint32_t kSecureCaptureMaxDimension = 8192;
constexpr uint32_t kSecureCaptureMaxPayload =
    kSecureCaptureMaxDimension * kSecureCaptureMaxDimension * 3 / 2;
constexpr uint32_t kSecureFrameDesktopChanged = 0x01;
constexpr uint32_t kSecureFrameError = 0x02;
constexpr wchar_t kSecureInputPipeSuffix[] = L"-input";
constexpr uint32_t kSecureInputMagic = 0x31495342;
constexpr uint32_t kSecureInputMaxPayload = 65538;
constexpr uint32_t kSecureInputLocalYielding = 0x01;

enum class SecureCaptureCommand : uint32_t { kStart = 1, kStop = 2 };

struct SecureCaptureRequest {
  uint32_t magic = kSecureCaptureControlMagic;
  uint32_t version = kSecureCaptureVersion;
  SecureCaptureCommand command = SecureCaptureCommand::kStart;
  uint32_t max_width = 1280;
  uint32_t max_height = 720;
  uint32_t frame_rate = 60;
  wchar_t device_name[32] = {};
};

struct SecureCaptureReply {
  uint32_t magic = kSecureCaptureControlMagic;
  uint32_t version = kSecureCaptureVersion;
  uint32_t error_code = ERROR_SUCCESS;
  uint32_t worker_pid = 0;
  wchar_t frame_pipe[128] = {};
};

// The local pipe carries this fixed header followed by tightly packed NV12.
// capture_tick_ms shares the host's GetTickCount64 clock, not video timestamps.
struct SecureCaptureFrameHeader {
  uint32_t magic = kSecureCaptureFrameMagic;
  uint32_t version = kSecureCaptureVersion;
  uint32_t header_size = sizeof(SecureCaptureFrameHeader);
  uint32_t flags = 0;
  int32_t width = 0;
  int32_t height = 0;
  uint32_t payload_size = 0;
  uint32_t error_code = ERROR_SUCCESS;
  uint64_t sequence = 0;
  uint64_t desktop_generation = 0;
  uint64_t capture_tick_ms = 0;
};

// Input uses a separate authenticated duplex connection to the same worker.
// Never put keystrokes into the broker's capture lifecycle command stream.
enum class SecureInputCommand : uint32_t {
  kInject = 1, kReleaseAll = 2, kInspect = 3
};

// Operational stages only; never include input contents in diagnostics.
enum class SecureInputStage : uint32_t {
  kNone, kOpenDesktop, kDesktopName, kSetDesktop, kRelease, kPayload,
  kLoadDisplay, kGeneration, kVerifyDesktop, kInject, kGetCursorPos, kSendInput
};

struct SecureInputRequest {
  uint32_t magic = kSecureInputMagic;
  uint32_t version = kSecureCaptureVersion;
  SecureInputCommand command = SecureInputCommand::kInject;
  uint32_t payload_size = 0;
  uint64_t sequence = 0;
  uint64_t desktop_generation = 0;
  uint64_t issued_tick_ms = 0;
  uint32_t flags = 0;
  uint32_t reserved = 0;
};

// Read-only metadata from the input thread. Contains no input or credentials.
struct SecureInputDiagnostics {
  uint32_t version = 1;
  uint32_t token_error = 0;
  uint32_t has_thread_token = 0;
  uint32_t integrity_rid = 0;
  uint32_t ui_access = 0;
  uint32_t restricted = 0;
  uint32_t session_id = 0;
  uint32_t desktop_is_input = 0;
  uint32_t desktop_error = 0;
  uint32_t desktop_access = 0;
  int32_t desktop_query_status = 0;
  uint32_t station_access = 0;
  int32_t station_query_status = 0;
  uint32_t station_flags = 0;
  uint32_t station_error = 0;
  uint32_t thread_id = 0;
};

struct SecureInputReply {
  uint32_t magic = kSecureInputMagic;
  uint32_t version = kSecureCaptureVersion;
  uint32_t error_code = ERROR_SUCCESS;
  uint32_t requested = 0;
  uint32_t sent = 0;
  uint32_t accepted = 0;
  uint64_t sequence = 0;
  uint64_t desktop_generation = 0;
  SecureInputStage stage = SecureInputStage::kNone;
  SecureInputDiagnostics diagnostics;
  uint32_t reserved = 0;
};

static_assert(sizeof(SecureCaptureRequest) == 88, "Unexpected request layout");
static_assert(sizeof(SecureCaptureReply) == 272, "Unexpected reply layout");
static_assert(sizeof(SecureCaptureFrameHeader) == 56, "Unexpected frame layout");
static_assert(sizeof(SecureInputRequest) == 48, "Unexpected input request layout");
static_assert(sizeof(SecureInputDiagnostics) == 64, "Unexpected diagnostics layout");
static_assert(sizeof(SecureInputReply) == 112, "Unexpected input reply layout");

}  // namespace bao_screen

#endif  // BAO_SCREEN_WINDOWS_SECURE_CAPTURE_PROTOCOL_H_
