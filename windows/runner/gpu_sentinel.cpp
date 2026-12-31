#include "gpu_sentinel.h"

#include <windows.h>

#include <d3d11.h>
#include <dxgi.h>
#include <wrl/client.h>

#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "hang_watchdog.h"
#include "log_folder.h"
#include "utils.h"
#include "win32_window.h"

#ifndef DXGI_ERROR_DEVICE_REMOVED
#define DXGI_ERROR_DEVICE_REMOVED static_cast<HRESULT>(0x887A0005L)
#endif
#ifndef DXGI_ERROR_DEVICE_HUNG
#define DXGI_ERROR_DEVICE_HUNG static_cast<HRESULT>(0x887A0006L)
#endif
#ifndef DXGI_ERROR_DEVICE_RESET
#define DXGI_ERROR_DEVICE_RESET static_cast<HRESULT>(0x887A0007L)
#endif
#ifndef DXGI_ERROR_DRIVER_INTERNAL_ERROR
#define DXGI_ERROR_DRIVER_INTERNAL_ERROR static_cast<HRESULT>(0x887A0020L)
#endif
#ifndef DXGI_ERROR_ACCESS_LOST
#define DXGI_ERROR_ACCESS_LOST static_cast<HRESULT>(0x887A0026L)
#endif
#ifndef DXGI_ERROR_SESSION_DISCONNECTED
#define DXGI_ERROR_SESSION_DISCONNECTED static_cast<HRESULT>(0x887A0028L)
#endif

namespace gpu_sentinel {
namespace {

using Microsoft::WRL::ComPtr;
using CreateDXGIFactory1Proc = HRESULT(WINAPI*)(REFIID riid, void** ppFactory);

// Minimum interval between non-forced probes so frequent WM_ACTIVATE bursts
// do not hammer the driver.
constexpr ULONGLONG kMinProbeGapMilliseconds = 2000;
// Minimum interval between sentinel rebuild attempts after a prior ready
// device lost its handle transiently (e.g. driver restart in progress).
constexpr ULONGLONG kMinRebuildGapMilliseconds = 10000;
// Minimum interval between DXGI topology rebuild + Dart notify + resync waves
// when IsCurrent() stays false continuously.
constexpr ULONGLONG kTopologyCooldownMilliseconds = 30000;
// Cap adapter name length in the native recovery dialog to keep layout tidy.
constexpr size_t kMaxDialogAdapterChars = 96;
// Cap trigger text length in the native recovery dialog.
constexpr size_t kMaxDialogReasonChars = 160;

// Locks state without std::mutex (see log_folder.cpp).
SRWLOCK g_state_lock = SRWLOCK_INIT;

class Locked {
 public:
  explicit Locked(SRWLOCK* lock) : lock_(lock) {
    ::AcquireSRWLockExclusive(lock_);
  }
  ~Locked() { ::ReleaseSRWLockExclusive(lock_); }
  Locked(const Locked&) = delete;
  Locked& operator=(const Locked&) = delete;

 private:
  SRWLOCK* lock_;
};

// Tracked main window and method channel (cleared by Stop()).
HWND g_main_window = nullptr;
flutter::MethodChannel<flutter::EncodableValue>* g_channel = nullptr;

// Dynamically loaded system modules and entry points.
HMODULE g_dxgi_module = nullptr;
HMODULE g_d3d11_module = nullptr;
CreateDXGIFactory1Proc g_create_factory = nullptr;
PFN_D3D11_CREATE_DEVICE g_create_device = nullptr;

// Sentinel COM state (owned by the main thread; released before FreeLibrary).
ComPtr<IDXGIFactory1> g_factory;
ComPtr<ID3D11Device> g_device;
std::string g_adapter_name;
std::wstring g_adapter_name_wide;
UINT g_vendor_id = 0;
UINT g_device_id = 0;

// Lifecycle / edge-deduplication state.
std::atomic<bool> g_active{false};
enum class InitState {
  kNotStarted,
  kReady,
  kDisabled,
};
InitState g_init_state = InitState::kNotStarted;
bool g_ever_ready = false;
bool g_init_retry_logged = false;
bool g_has_rebuild_attempt = false;
ULONGLONG g_last_rebuild_ms = 0;
bool g_device_lost_notified = false;
HRESULT g_last_logged_hr = S_OK;
bool g_has_logged_hr = false;
bool g_topology_logged = false;
bool g_has_topology_event = false;
ULONGLONG g_last_topology_ms = 0;
ULONGLONG g_last_probe_ms = 0;
bool g_has_probed = false;

// Recovery prompt deduplication across threads.
std::atomic<bool> g_prompt_shown{false};

// Single-instance mutex ownership for safe self-restart.
SRWLOCK g_mutex_lock = SRWLOCK_INIT;
HANDLE g_single_instance = nullptr;
std::wstring g_mutex_name;

ULONGLONG NowMs() {
  ULONGLONG hundreds_of_ns = 0;
  ::QueryUnbiasedInterruptTime(&hundreds_of_ns);
  return hundreds_of_ns / 10000;
}

void LogGpu(const char* text) {
  log_folder::AppendEvent("gpu", text);
}

const char* HResultName(HRESULT hr) {
  switch (hr) {
    case S_OK:
      return "S_OK";
    case DXGI_ERROR_DEVICE_REMOVED:
      return "DXGI_ERROR_DEVICE_REMOVED";
    case DXGI_ERROR_DEVICE_HUNG:
      return "DXGI_ERROR_DEVICE_HUNG";
    case DXGI_ERROR_DEVICE_RESET:
      return "DXGI_ERROR_DEVICE_RESET";
    case DXGI_ERROR_DRIVER_INTERNAL_ERROR:
      return "DXGI_ERROR_DRIVER_INTERNAL_ERROR";
    case DXGI_ERROR_ACCESS_LOST:
      return "DXGI_ERROR_ACCESS_LOST";
    case DXGI_ERROR_SESSION_DISCONNECTED:
      return "DXGI_ERROR_SESSION_DISCONNECTED";
    case DXGI_ERROR_NOT_FOUND:
      return "DXGI_ERROR_NOT_FOUND";
    default:
      return "HRESULT";
  }
}

bool IsPermanentDeviceLost(HRESULT hr) {
  return hr == DXGI_ERROR_DEVICE_REMOVED || hr == DXGI_ERROR_DEVICE_HUNG ||
         hr == DXGI_ERROR_DEVICE_RESET ||
         hr == DXGI_ERROR_DRIVER_INTERNAL_ERROR;
}

bool IsTransientDeviceError(HRESULT hr) {
  return hr == DXGI_ERROR_ACCESS_LOST || hr == DXGI_ERROR_SESSION_DISCONNECTED;
}

void ResetComObjects() {
  g_device.Reset();
  g_factory.Reset();
}

void UnloadLibraries() {
  ResetComObjects();
  g_create_factory = nullptr;
  g_create_device = nullptr;
  if (g_d3d11_module != nullptr) {
    ::FreeLibrary(g_d3d11_module);
    g_d3d11_module = nullptr;
  }
  if (g_dxgi_module != nullptr) {
    ::FreeLibrary(g_dxgi_module);
    g_dxgi_module = nullptr;
  }
}

bool LoadLibraries() {
  if (g_create_factory != nullptr && g_create_device != nullptr) {
    return true;
  }
  g_dxgi_module = ::LoadLibraryW(L"dxgi.dll");
  g_d3d11_module = ::LoadLibraryW(L"d3d11.dll");
  if (g_dxgi_module == nullptr || g_d3d11_module == nullptr) {
    LogGpu("sentinel disabled: dxgi.dll or d3d11.dll unavailable");
    UnloadLibraries();
    return false;
  }
  g_create_factory = reinterpret_cast<CreateDXGIFactory1Proc>(
      ::GetProcAddress(g_dxgi_module, "CreateDXGIFactory1"));
  g_create_device = reinterpret_cast<PFN_D3D11_CREATE_DEVICE>(
      ::GetProcAddress(g_d3d11_module, "D3D11CreateDevice"));
  if (g_create_factory == nullptr || g_create_device == nullptr) {
    LogGpu("sentinel disabled: required D3D11/DXGI entry points missing");
    UnloadLibraries();
    return false;
  }
  return true;
}

void HandleInitFailure(const char* text) {
  if (!g_ever_ready) {
    LogGpu(text);
    g_init_state = InitState::kDisabled;
    return;
  }
  // Once a hardware GPU was observed earlier, keep the sentinel eligible to
  // retry instead of blinding the session permanently during a driver restart
  // or transient software fallback.
  if (!g_init_retry_logged) {
    LogGpu(text);
    g_init_retry_logged = true;
  }
  g_init_state = InitState::kReady;
}

// Creates a minimal hardware D3D11 device with no swap chain so we can observe
// WDDM TDR / device-removed transitions and DXGI factory invalidation without
// touching Flutter's own rendering context.
bool InitializeDevice(bool log_success, HRESULT* out_error = nullptr) {
  if (out_error != nullptr) {
    *out_error = S_OK;
  }
  ResetComObjects();
  if (!LoadLibraries()) {
    HandleInitFailure(
        !g_ever_ready
            ? "sentinel disabled: dxgi.dll or d3d11.dll unavailable"
            : "sentinel rebuild deferred: dxgi.dll or d3d11.dll unavailable");
    return false;
  }
  ComPtr<IDXGIFactory1> factory;
  HRESULT hr = g_create_factory(
      __uuidof(IDXGIFactory1),
      reinterpret_cast<void**>(factory.GetAddressOf()));
  if (FAILED(hr) || !factory) {
    if (out_error != nullptr) {
      *out_error = FAILED(hr) ? hr : E_FAIL;
    }
    char msg[192];
    std::snprintf(msg, sizeof(msg),
                  "%s: CreateDXGIFactory1 failed (%s 0x%08lX)",
                  !g_ever_ready ? "sentinel disabled"
                                : "sentinel rebuild deferred",
                  HResultName(hr), static_cast<unsigned long>(hr));
    HandleInitFailure(msg);
    return false;
  }

  // Pick the first non-software adapter; RDP / Server 2019 software-only
  // adapters (Microsoft Basic Render Driver) do not undergo hardware TDR.
  ComPtr<IDXGIAdapter1> hardware_adapter;
  DXGI_ADAPTER_DESC1 desc = {};
  for (UINT index = 0;; ++index) {
    ComPtr<IDXGIAdapter1> candidate;
    hr = factory->EnumAdapters1(index, candidate.GetAddressOf());
    if (hr == DXGI_ERROR_NOT_FOUND || !candidate) {
      break;
    }
    if (FAILED(hr)) {
      continue;
    }
    DXGI_ADAPTER_DESC1 candidate_desc = {};
    if (SUCCEEDED(candidate->GetDesc1(&candidate_desc))) {
      if ((candidate_desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) != 0) {
        continue;
      }
      hardware_adapter = candidate;
      desc = candidate_desc;
      break;
    }
  }

  if (!hardware_adapter) {
    HandleInitFailure(
        !g_ever_ready
            ? "sentinel disabled: no hardware DXGI adapter (software/RDP only)"
            : "sentinel rebuild deferred: no hardware DXGI adapter yet");
    return false;
  }

  const D3D_FEATURE_LEVEL levels[] = {
      D3D_FEATURE_LEVEL_11_0,
      D3D_FEATURE_LEVEL_10_1,
      D3D_FEATURE_LEVEL_10_0,
  };
  D3D_FEATURE_LEVEL chosen = D3D_FEATURE_LEVEL_11_0;
  ComPtr<ID3D11Device> device;
  ComPtr<ID3D11DeviceContext> context;
  // DriverType must be D3D_DRIVER_TYPE_UNKNOWN when passing an explicit adapter.
  hr = g_create_device(hardware_adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr,
                       0, levels, static_cast<UINT>(ARRAYSIZE(levels)),
                       D3D11_SDK_VERSION, device.GetAddressOf(), &chosen,
                       context.GetAddressOf());
  if (FAILED(hr) || !device) {
    if (out_error != nullptr) {
      *out_error = FAILED(hr) ? hr : E_FAIL;
    }
    char msg[200];
    std::snprintf(msg, sizeof(msg),
                  "%s: D3D11CreateDevice failed (%s 0x%08lX)",
                  !g_ever_ready ? "sentinel disabled"
                                : "sentinel rebuild deferred",
                  HResultName(hr), static_cast<unsigned long>(hr));
    HandleInitFailure(msg);
    return false;
  }

  g_factory = factory;
  g_device = device;
  g_vendor_id = desc.VendorId;
  g_device_id = desc.DeviceId;
  g_adapter_name_wide.assign(
      desc.Description, wcsnlen(desc.Description, ARRAYSIZE(desc.Description)));
  if (g_adapter_name_wide.empty()) {
    g_adapter_name_wide = L"unknown adapter";
  }
  g_adapter_name = Utf8FromUtf16(g_adapter_name_wide.c_str());
  if (g_adapter_name.empty()) {
    g_adapter_name = "unknown adapter";
  }
  g_ever_ready = true;
  g_init_retry_logged = false;
  g_init_state = InitState::kReady;

  if (log_success) {
    char msg[320];
    std::snprintf(msg, sizeof(msg),
                  "sentinel ready: %s (vendor 0x%04X, device 0x%04X, "
                  "feature 0x%X)",
                  g_adapter_name.c_str(), static_cast<unsigned>(g_vendor_id),
                  static_cast<unsigned>(g_device_id),
                  static_cast<unsigned>(chosen));
    LogGpu(msg);
  }
  return true;
}

void NotifyDart(const char* method, const flutter::EncodableMap& args) {
  // Never hold a non-recursive SRWLOCK while calling into Flutter's
  // MethodChannel; Start/Stop/Probe/NotifyDart all run on the platform thread.
  flutter::MethodChannel<flutter::EncodableValue>* channel = nullptr;
  {
    Locked locked(&g_state_lock);
    channel = g_channel;
  }
  if (channel == nullptr) {
    return;
  }
  channel->InvokeMethod(method,
                        std::make_unique<flutter::EncodableValue>(args));
}

struct PromptPayload {
  std::wstring message;
};

// Runs on a dedicated detached thread with a null owner HWND so the native
// Win32 confirmation dialog renders via GDI/DWM even when Flutter's D3D11
// SwapChain is dead and never deadlocks the UI thread.
DWORD WINAPI RecoveryPromptThread(LPVOID param) {
  std::unique_ptr<PromptPayload> payload(static_cast<PromptPayload*>(param));
  const int choice = ::MessageBoxW(
      nullptr, payload->message.c_str(), L"BaoCode - Graphics Recovery",
      MB_YESNO | MB_ICONWARNING | MB_TOPMOST | MB_SETFOREGROUND |
          MB_SYSTEMMODAL);
  if (choice == IDYES) {
    HWND target = nullptr;
    {
      Locked locked(&g_state_lock);
      target = g_main_window;
    }
    if (target != nullptr) {
      ::PostMessageW(target, kRestartMessage, 0, 0);
    }
  }
  return 0;
}

std::wstring TruncateWide(const std::wstring& value, size_t max_chars) {
  if (value.size() <= max_chars) {
    return value;
  }
  return value.substr(0, max_chars) + L"\u2026";
}

std::wstring SafeAsciiWide(const char* text, size_t max_chars) {
  if (text == nullptr || text[0] == '\0') {
    return std::wstring();
  }
  std::wstring out;
  out.reserve(max_chars);
  size_t i = 0;
  for (; i < max_chars && text[i] != '\0'; ++i) {
    const unsigned char ch = static_cast<unsigned char>(text[i]);
    if (ch >= 0x20 && ch <= 0x7E) {
      out.push_back(static_cast<wchar_t>(ch));
    } else {
      out.push_back(L'?');
    }
  }
  if (text[i] != '\0') {
    out.push_back(L'\u2026');
  }
  return out;
}

void ShowRecoveryPromptOnce(HRESULT hr, const char* reason) {
  if (g_prompt_shown.exchange(true)) {
    return;
  }
  wchar_t hr_hex[16] = {};
  std::swprintf(hr_hex, ARRAYSIZE(hr_hex), L"0x%08lX",
                static_cast<unsigned long>(hr));
  const std::wstring code = SafeAsciiWide(HResultName(hr), 64);
  const std::wstring adapter = g_adapter_name_wide.empty()
                                   ? L"the active GPU"
                                   : TruncateWide(g_adapter_name_wide,
                                                  kMaxDialogAdapterChars);
  std::wstring message =
      L"BaoCode detected that the graphics driver reset or lost the GPU "
      L"device (" +
      code + L", " + hr_hex + L") on " + adapter +
      L".\n\n"
      L"The window image can no longer update in this session, although "
      L"background tasks may still be running.\n\n"
      L"Restart BaoCode now to restore display?\n"
      L"(Choose No to keep running until your tasks finish.)";
  const std::wstring trigger = SafeAsciiWide(reason, kMaxDialogReasonChars);
  if (!trigger.empty()) {
    message.append(L"\n\nTrigger: ");
    message.append(trigger);
  }
  auto* payload = new PromptPayload{std::move(message)};
  const HANDLE thread = ::CreateThread(nullptr, 0, RecoveryPromptThread,
                                       payload, 0, nullptr);
  if (thread == nullptr) {
    delete payload;
    g_prompt_shown.store(false);
    return;
  }
  ::CloseHandle(thread);
}

void HandleConfirmedDeviceLost(HRESULT hr, const char* trigger) {
  char msg[512];
  std::snprintf(msg, sizeof(msg),
                "device lost (%s 0x%08lX) on %s (vendor 0x%04X, device "
                "0x%04X); trigger: %s",
                HResultName(hr), static_cast<unsigned long>(hr),
                g_adapter_name.c_str(), static_cast<unsigned>(g_vendor_id),
                static_cast<unsigned>(g_device_id),
                trigger != nullptr ? trigger : "unknown");
  if (!g_device_lost_notified || !g_has_logged_hr || g_last_logged_hr != hr) {
    LogGpu(msg);
    g_has_logged_hr = true;
    g_last_logged_hr = hr;
  }

  if (!g_device_lost_notified) {
    g_device_lost_notified = true;
    hang_watchdog::ReportGpuLost(msg);
    flutter::EncodableMap args;
    args[flutter::EncodableValue("hresult")] =
        flutter::EncodableValue(static_cast<int64_t>(
            static_cast<uint32_t>(hr)));
    args[flutter::EncodableValue("code")] =
        flutter::EncodableValue(std::string(HResultName(hr)));
    args[flutter::EncodableValue("adapter")] =
        flutter::EncodableValue(g_adapter_name);
    args[flutter::EncodableValue("reason")] =
        flutter::EncodableValue(std::string(trigger != nullptr ? trigger : ""));
    NotifyDart("gpuDeviceLost", args);
  }

  ShowRecoveryPromptOnce(hr, trigger);
}

std::wstring CurrentExecutablePath() {
  std::vector<wchar_t> buffer(MAX_PATH, L'\0');
  for (;;) {
    const DWORD len = ::GetModuleFileNameW(
        nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (len == 0) {
      return std::wstring();
    }
    if (len < buffer.size()) {
      return std::wstring(buffer.data(), len);
    }
    if (buffer.size() >= 32768) {
      return std::wstring();
    }
    buffer.resize(buffer.size() * 2, L'\0');
  }
}

const wchar_t* SkipFirstArg(const wchar_t* command_line) {
  if (command_line == nullptr) {
    return L"";
  }
  const wchar_t* p = command_line;
  while (*p == L' ' || *p == L'\t') {
    ++p;
  }
  bool in_quotes = false;
  while (*p != L'\0') {
    if (*p == L'"') {
      in_quotes = !in_quotes;
    } else if ((*p == L' ' || *p == L'\t') && !in_quotes) {
      while (*p == L' ' || *p == L'\t') {
        ++p;
      }
      return p;
    }
    ++p;
  }
  return L"";
}

}  // namespace

const char* StatusName(Status status) {
  switch (status) {
    case Status::kOk:
      return "ok";
    case Status::kUnavailable:
      return "unavailable";
    case Status::kTopologyChanged:
      return "topology_changed";
    case Status::kTransientError:
      return "transient_error";
    case Status::kDeviceLost:
      return "device_lost";
    default:
      return "unknown";
  }
}

void Start(HWND main_window,
           flutter::MethodChannel<flutter::EncodableValue>* channel) {
  {
    Locked locked(&g_state_lock);
    g_main_window = main_window;
    g_channel = channel;
  }
  g_active.store(true);
  if (main_window != nullptr) {
    ::SetTimer(main_window, kProbeTimer, kProbeIntervalMilliseconds, nullptr);
  }
}

void Stop() {
  g_active.store(false);
  HWND hwnd = nullptr;
  {
    Locked locked(&g_state_lock);
    hwnd = g_main_window;
    g_main_window = nullptr;
    g_channel = nullptr;
  }
  if (hwnd != nullptr) {
    ::KillTimer(hwnd, kProbeTimer);
  }
  UnloadLibraries();
  g_adapter_name.clear();
  g_adapter_name_wide.clear();
  g_vendor_id = 0;
  g_device_id = 0;
  g_init_state = InitState::kNotStarted;
  g_ever_ready = false;
  g_init_retry_logged = false;
  g_has_rebuild_attempt = false;
  g_last_rebuild_ms = 0;
  g_device_lost_notified = false;
  g_has_logged_hr = false;
  g_last_logged_hr = S_OK;
  g_topology_logged = false;
  g_has_topology_event = false;
  g_last_topology_ms = 0;
  g_has_probed = false;
  g_last_probe_ms = 0;
}

Status Probe(const char* reason, bool force) {
  if (!g_active.load()) {
    return Status::kUnavailable;
  }
  if (g_device_lost_notified) {
    return Status::kDeviceLost;
  }
  if (g_init_state == InitState::kDisabled) {
    return Status::kUnavailable;
  }

  const ULONGLONG now = NowMs();
  if (!force && g_has_probed && now >= g_last_probe_ms &&
      now - g_last_probe_ms < kMinProbeGapMilliseconds) {
    return Status::kOk;
  }
  g_has_probed = true;
  g_last_probe_ms = now;

  if (g_init_state == InitState::kNotStarted) {
    if (!InitializeDevice(/*log_success=*/true)) {
      return Status::kUnavailable;
    }
  }
  if (!g_device || !g_factory) {
    if (g_has_rebuild_attempt && now >= g_last_rebuild_ms &&
        now - g_last_rebuild_ms < kMinRebuildGapMilliseconds) {
      return Status::kTransientError;
    }
    g_has_rebuild_attempt = true;
    g_last_rebuild_ms = now;
    HRESULT rebuild_hr = S_OK;
    if (!InitializeDevice(/*log_success=*/false, &rebuild_hr)) {
      if (FAILED(rebuild_hr) && IsPermanentDeviceLost(rebuild_hr)) {
        HandleConfirmedDeviceLost(rebuild_hr, reason);
        return Status::kDeviceLost;
      }
      return Status::kTransientError;
    }
  }

  const HRESULT hr = g_device->GetDeviceRemovedReason();
  if (FAILED(hr)) {
    if (IsPermanentDeviceLost(hr)) {
      HandleConfirmedDeviceLost(hr, reason);
      return Status::kDeviceLost;
    }
    if (IsTransientDeviceError(hr)) {
      if (!g_has_logged_hr || g_last_logged_hr != hr) {
        char msg[256];
        std::snprintf(msg, sizeof(msg),
                      "transient device error (%s 0x%08lX); trigger: %s",
                      HResultName(hr), static_cast<unsigned long>(hr),
                      reason != nullptr ? reason : "unknown");
        LogGpu(msg);
        g_has_logged_hr = true;
        g_last_logged_hr = hr;
      }
      ResetComObjects();
      if (hr == DXGI_ERROR_ACCESS_LOST) {
        Win32Window::RequestResyncAllVisible("dxgi access lost", false);
      }
      return Status::kTransientError;
    }
    // Unknown failure: log once and try recreating the sentinel once before
    // concluding hardware loss.
    if (!g_has_logged_hr || g_last_logged_hr != hr) {
      char msg[256];
      std::snprintf(msg, sizeof(msg),
                    "unexpected device status (%s 0x%08lX); rebuilding "
                    "sentinel (trigger: %s)",
                    HResultName(hr), static_cast<unsigned long>(hr),
                    reason != nullptr ? reason : "unknown");
      LogGpu(msg);
      g_has_logged_hr = true;
      g_last_logged_hr = hr;
    }
    g_has_rebuild_attempt = true;
    g_last_rebuild_ms = now;
    HRESULT rebuild_hr = S_OK;
    if (!InitializeDevice(/*log_success=*/false, &rebuild_hr)) {
      if (FAILED(rebuild_hr) && IsPermanentDeviceLost(rebuild_hr)) {
        HandleConfirmedDeviceLost(rebuild_hr, reason);
        return Status::kDeviceLost;
      }
      return Status::kTransientError;
    }
    const HRESULT recheck = g_device->GetDeviceRemovedReason();
    if (FAILED(recheck) && IsPermanentDeviceLost(recheck)) {
      HandleConfirmedDeviceLost(recheck, reason);
      return Status::kDeviceLost;
    }
    return Status::kTransientError;
  }

  // Device itself is healthy; clear prior transient error edge marker.
  g_has_logged_hr = false;
  g_last_logged_hr = S_OK;

  if (!g_factory->IsCurrent()) {
    if (g_has_topology_event && now >= g_last_topology_ms &&
        now - g_last_topology_ms < kTopologyCooldownMilliseconds) {
      return Status::kTopologyChanged;
    }
    g_has_topology_event = true;
    g_last_topology_ms = now;
    g_has_rebuild_attempt = true;
    g_last_rebuild_ms = now;

    HRESULT rebuild_hr = S_OK;
    if (!InitializeDevice(/*log_success=*/false, &rebuild_hr)) {
      if (FAILED(rebuild_hr) && IsPermanentDeviceLost(rebuild_hr)) {
        HandleConfirmedDeviceLost(rebuild_hr, reason);
        return Status::kDeviceLost;
      }
      return Status::kTransientError;
    }
    if (!g_factory || !g_factory->IsCurrent()) {
      if (!g_topology_logged) {
        char msg[256];
        std::snprintf(msg, sizeof(msg),
                      "display/driver topology stayed non-current after "
                      "rebuild; deferring resync (trigger: %s)",
                      reason != nullptr ? reason : "unknown");
        LogGpu(msg);
        g_topology_logged = true;
      }
      return Status::kTopologyChanged;
    }
    if (!g_topology_logged) {
      char msg[256];
      std::snprintf(msg, sizeof(msg),
                    "display/driver topology changed (!IsCurrent); rebuilt "
                    "sentinel and resyncing visible windows (trigger: %s)",
                    reason != nullptr ? reason : "unknown");
      LogGpu(msg);
      g_topology_logged = true;
    }
    flutter::EncodableMap args;
    args[flutter::EncodableValue("adapter")] =
        flutter::EncodableValue(g_adapter_name);
    args[flutter::EncodableValue("reason")] =
        flutter::EncodableValue(std::string(reason != nullptr ? reason : ""));
    NotifyDart("gpuTopologyChanged", args);
    Win32Window::RequestResyncAllVisible("dxgi topology changed", false);
    return Status::kTopologyChanged;
  }

  g_topology_logged = false;
  return Status::kOk;
}

void SetSingleInstanceHandle(HANDLE mutex, const wchar_t* mutex_name) {
  Locked locked(&g_mutex_lock);
  if (g_single_instance != nullptr && g_single_instance != mutex) {
    ::CloseHandle(g_single_instance);
  }
  g_single_instance = mutex;
  g_mutex_name = mutex_name != nullptr ? mutex_name : L"";
}

void ReleaseSingleInstanceHandle() {
  HANDLE to_close = nullptr;
  {
    Locked locked(&g_mutex_lock);
    to_close = g_single_instance;
    g_single_instance = nullptr;
  }
  if (to_close != nullptr) {
    ::CloseHandle(to_close);
  }
}

bool RestartProcess() {
  const std::wstring exe_path = CurrentExecutablePath();
  if (exe_path.empty()) {
    LogGpu("restart aborted: GetModuleFileNameW failed");
    return false;
  }
  const wchar_t* args = SkipFirstArg(::GetCommandLineW());
  std::wstring command_line = L"\"" + exe_path + L"\"";
  if (args != nullptr && args[0] != L'\0') {
    command_line.push_back(L' ');
    command_line.append(args);
  }
  std::vector<wchar_t> mutable_cmd(command_line.begin(), command_line.end());
  mutable_cmd.push_back(L'\0');

  std::wstring mutex_name;
  {
    Locked locked(&g_mutex_lock);
    mutex_name = g_mutex_name;
  }
  // Release the single-instance mutex before spawning so the new instance does
  // not treat this exiting copy as already running and quit immediately.
  ReleaseSingleInstanceHandle();

  STARTUPINFOW startup = {};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION info = {};
  const BOOL ok = ::CreateProcessW(
      exe_path.c_str(), mutable_cmd.data(), nullptr, nullptr, FALSE, 0, nullptr,
      nullptr, &startup, &info);
  if (!ok) {
    const DWORD error = ::GetLastError();
    char msg[160];
    std::snprintf(msg, sizeof(msg),
                  "restart failed: CreateProcessW error %lu",
                  static_cast<unsigned long>(error));
    LogGpu(msg);
    if (!mutex_name.empty()) {
      const HANDLE restored = ::CreateMutexW(nullptr, FALSE, mutex_name.c_str());
      if (restored != nullptr) {
        SetSingleInstanceHandle(restored, mutex_name.c_str());
      }
    }
    ::MessageBoxW(
        nullptr,
        L"BaoCode could not restart automatically. Please close and reopen "
        L"BaoCode manually to restore display.",
        L"BaoCode - Restart Failed", MB_OK | MB_ICONERROR | MB_TOPMOST);
    return false;
  }

  ::CloseHandle(info.hThread);
  ::CloseHandle(info.hProcess);
  log_folder::AppendExit("restarting after GPU device lost");
  return true;
}

}  // namespace gpu_sentinel
