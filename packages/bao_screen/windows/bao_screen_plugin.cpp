#include "bao_screen_plugin.h"

#include <shellapi.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>

#include "mf_h264_encoder.h"
#include "secure_capture_client.h"

namespace bao_screen {

namespace {

constexpr char kControlChannelName[] = "dev.baocode.bao_screen/control";
constexpr char kEncodedFramesChannelName[] =
    "dev.baocode.bao_screen/encoded_frames";
constexpr char kDecodeFrameChannelName[] =
    "dev.baocode.bao_screen/decode_frame";

constexpr UINT kWmDrainEncodedFrames = WM_APP + 0x201;
constexpr UINT kWmLocalInputYield = WM_APP + 0x202;
constexpr UINT kWmRunUiCallbacks = WM_APP + 0x203;
constexpr UINT_PTR kTimerLocalYieldCheck = 0xBA01;
constexpr uint64_t kLocalYieldDurationMs = 3000;
constexpr int32_t kMouseMoveThresholdPx = 20;
constexpr uint64_t kMouseMoveWindowMs = 300;
constexpr wchar_t kMsgWindowClassName[] = L"BaoScreenMsgWindowClass";
constexpr size_t kMaxPendingFrames = 4;

void LogCaptureState(const std::string& message) {
  SYSTEMTIME now;
  GetLocalTime(&now);
  char stamp[40];
  std::snprintf(stamp, sizeof(stamp), "%04u-%02u-%02u %02u:%02u:%02u ",
                now.wYear, now.wMonth, now.wDay, now.wHour, now.wMinute,
                now.wSecond);
  const std::string line = std::string(stamp) + message + "\r\n";
  OutputDebugStringA(line.c_str());
  wchar_t local_app_data[MAX_PATH];
  const DWORD length = GetEnvironmentVariableW(
      L"LOCALAPPDATA", local_app_data, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) return;
  const std::wstring directory = std::wstring(local_app_data) + L"\\BaoCode";
  CreateDirectoryW(directory.c_str(), nullptr);
  const std::wstring path = directory + L"\\remote-screen-native.log";
  HANDLE file = CreateFileW(path.c_str(), FILE_APPEND_DATA,
                            FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                            OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return;
  DWORD written = 0;
  WriteFile(file, line.data(), static_cast<DWORD>(line.size()), &written,
            nullptr);
  CloseHandle(file);
}

#ifndef LLMHF_INJECTED
#define LLMHF_INJECTED 0x00000001
#endif
#ifndef LLMHF_LOWER_IL_INJECTED
#define LLMHF_LOWER_IL_INJECTED 0x00000002
#endif
#ifndef LLKHF_INJECTED
#define LLKHF_INJECTED 0x00000010
#endif
#ifndef LLKHF_LOWER_IL_INJECTED
#define LLKHF_LOWER_IL_INJECTED 0x00000002
#endif

// Filter out synthetic/firmware ghost virtual keys (e.g. keep-awake tools or
// laptop/peripheral HID status reports) that do not represent physical typing.
bool IsPhysicalUserKey(DWORD vk) {
  if (vk == 0 || vk == 0xFF || vk == VK_PACKET) return false;
  // F13-F24 are commonly emitted by keep-awake utilities and HID drivers.
  if (vk >= VK_F13 && vk <= VK_F24) return false;
  return true;
}

std::atomic<BaoScreenPlugin*> g_active_hook_owner{nullptr};

int32_t GetIntArg(const flutter::EncodableMap& map,
                  const char* key,
                  int32_t fallback) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (const auto* v32 = std::get_if<int32_t>(&it->second)) {
    return *v32;
  }
  if (const auto* v64 = std::get_if<int64_t>(&it->second)) {
    return static_cast<int32_t>(*v64);
  }
  return fallback;
}

bool HasKey(const flutter::EncodableMap& map, const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  return it != map.end() && !it->second.IsNull();
}

bool GetBoolArg(const flutter::EncodableMap& map,
                const char* key,
                bool fallback) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (const auto* b = std::get_if<bool>(&it->second)) {
    return *b;
  }
  return fallback;
}

std::string GetStringArg(const flutter::EncodableMap& map,
                         const char* key,
                         const std::string& fallback) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (const auto* s = std::get_if<std::string>(&it->second)) {
    return *s;
  }
  return fallback;
}

uint16_t ReadU16LE(const uint8_t* p) {
  return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

uint32_t ReadU32LE(const uint8_t* p) {
  return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) |
         (static_cast<uint32_t>(p[2]) << 16) |
         (static_cast<uint32_t>(p[3]) << 24);
}

void WriteU16LE(uint8_t* p, uint16_t v) {
  p[0] = static_cast<uint8_t>(v & 0xFF);
  p[1] = static_cast<uint8_t>((v >> 8) & 0xFF);
}

void WriteU32LE(uint8_t* p, uint32_t v) {
  p[0] = static_cast<uint8_t>(v & 0xFF);
  p[1] = static_cast<uint8_t>((v >> 8) & 0xFF);
  p[2] = static_cast<uint8_t>((v >> 16) & 0xFF);
  p[3] = static_cast<uint8_t>((v >> 24) & 0xFF);
}

flutter::EncodableMap MakePermissionsMap() {
  flutter::EncodableMap m;
  m[flutter::EncodableValue("screen")] = flutter::EncodableValue(true);
  m[flutter::EncodableValue("input")] = flutter::EncodableValue(true);
  m[flutter::EncodableValue("platform")] = flutter::EncodableValue("windows");
  return m;
}

}  // namespace

void BaoScreenPlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar) {
  auto plugin = std::make_unique<BaoScreenPlugin>(registrar);
  registrar->AddPlugin(std::move(plugin));
}

BaoScreenPlugin::BaoScreenPlugin(flutter::PluginRegistrarWindows* registrar)
    : registrar_(registrar), messenger_(registrar->messenger()) {
  CreateMessageWindow();

  control_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger_, kControlChannelName,
          &flutter::StandardMethodCodec::GetInstance());

  control_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleMethodCall(call, std::move(result));
      });

  messenger_->SetMessageHandler(
      kDecodeFrameChannelName,
      [this](const uint8_t* message, size_t message_size,
             flutter::BinaryReply reply) {
        HandleDecodeFrameMessage(message, message_size, std::move(reply));
      });
}

BaoScreenPlugin::~BaoScreenPlugin() {
  {
    std::lock_guard<std::mutex> lock(ui_dispatch_->mutex);
    ui_dispatch_->alive = false;
    ui_dispatch_->msg_hwnd = nullptr;
    ui_dispatch_->callbacks.clear();
  }
  // On Windows, PluginRegistrarWindows destroys registered plugins during
  // FlutterDesktopViewControllerDestroy after the engine has already torn down
  // its messenger and texture registrar. Do not call SetMessageHandler,
  // SetMethodCallHandler, InvokeMethod, or UnregisterTexture here: calling
  // FlutterDesktopMessengerSetCallback on the shut-down messenger dereferences
  // a null engine pointer (flutter_windows.dll+0x1551f, 0xc0000005).
  messenger_ = nullptr;
  registrar_ = nullptr;

  StopLocalInputMonitor(/*notify_dart=*/false);
  StopCaptureInternal(/*notify_dart=*/false);

  {
    std::lock_guard<std::mutex> lock(viewers_mutex_);
    for (auto& kv : viewers_) {
      if (kv.second) {
        kv.second->Dispose(/*unregister_texture=*/false);
      }
    }
    viewers_.clear();
  }

  DestroyMessageWindow();
}

HWND BaoScreenPlugin::GetFlutterViewHwnd() const {
  if (!registrar_) return nullptr;
  flutter::FlutterView* view = registrar_->GetView();
  if (!view) return nullptr;
  return view->GetNativeWindow();
}

bool BaoScreenPlugin::CreateMessageWindow() {
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  WNDCLASSEXW wc = {};
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = &BaoScreenPlugin::MessageWndProc;
  wc.hInstance = hinst;
  wc.lpszClassName = kMsgWindowClassName;
  RegisterClassExW(&wc);

  msg_hwnd_ = CreateWindowExW(0, kMsgWindowClassName, L"", 0, 0, 0, 0, 0,
                              HWND_MESSAGE, nullptr, hinst, this);
  {
    std::lock_guard<std::mutex> lock(ui_dispatch_->mutex);
    ui_dispatch_->msg_hwnd = msg_hwnd_;
  }
  return msg_hwnd_ != nullptr;
}

void BaoScreenPlugin::DestroyMessageWindow() {
  {
    std::lock_guard<std::mutex> lock(ui_dispatch_->mutex);
    ui_dispatch_->msg_hwnd = nullptr;
  }
  if (msg_hwnd_) {
    DestroyWindow(msg_hwnd_);
    msg_hwnd_ = nullptr;
  }
}

LRESULT CALLBACK BaoScreenPlugin::MessageWndProc(HWND hwnd,
                                                 UINT msg,
                                                 WPARAM wparam,
                                                 LPARAM lparam) {
  if (msg == WM_NCCREATE) {
    auto* cs = reinterpret_cast<CREATESTRUCTW*>(lparam);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                      reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
    return DefWindowProcW(hwnd, msg, wparam, lparam);
  }

  auto* self = reinterpret_cast<BaoScreenPlugin*>(
      GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  if (self && msg == kWmDrainEncodedFrames) {
    self->DrainEncodedFramesOnUiThread();
    return 0;
  }
  if (self && msg == kWmRunUiCallbacks) {
    self->DrainUiCallbacksOnUiThread();
    return 0;
  }
  if (self && msg == kWmLocalInputYield) {
    self->OnLocalYieldMessage(wparam != 0);
    return 0;
  }
  if (self && msg == WM_TIMER && wparam == kTimerLocalYieldCheck) {
    self->OnLocalYieldTimer();
    return 0;
  }
  return DefWindowProcW(hwnd, msg, wparam, lparam);
}

LRESULT CALLBACK BaoScreenPlugin::LowLevelMouseProc(int n_code,
                                                    WPARAM wparam,
                                                    LPARAM lparam) {
  if (n_code == HC_ACTION && lparam != 0) {
    auto* self = g_active_hook_owner.load(std::memory_order_acquire);
    if (self) {
      const auto* info = reinterpret_cast<const MSLLHOOKSTRUCT*>(lparam);
      const bool is_injected =
          info->dwExtraInfo == static_cast<ULONG_PTR>(kBaoInjectExtraInfo) ||
          (info->flags & (LLMHF_INJECTED | LLMHF_LOWER_IL_INJECTED)) != 0;
      if (is_injected) {
        // Ignore all software-injected mouse events (our own SendInput,
        // re-injected events whose dwExtraInfo was stripped by another hook,
        // keep-awake jigglers, IME/utility tools, etc.) and invalidate the
        // physical move anchor so coordinate/DPI differences between injected
        // and physical events never look like a local mouse jump.
        self->hook_anchor_valid_.store(false, std::memory_order_release);
      } else {
        if (wparam == WM_MOUSEMOVE) {
          const uint64_t now = GetTickCount64();
          const int32_t px = static_cast<int32_t>(info->pt.x);
          const int32_t py = static_cast<int32_t>(info->pt.y);
          const bool valid =
              self->hook_anchor_valid_.load(std::memory_order_acquire);
          const uint64_t anchor_ms =
              self->hook_anchor_ms_.load(std::memory_order_relaxed);
          if (!valid || now < anchor_ms ||
              (now - anchor_ms) > kMouseMoveWindowMs) {
            self->hook_anchor_x_.store(px, std::memory_order_relaxed);
            self->hook_anchor_y_.store(py, std::memory_order_relaxed);
            self->hook_anchor_ms_.store(now, std::memory_order_relaxed);
            self->hook_anchor_valid_.store(true, std::memory_order_release);
          } else {
            const int32_t dx = std::abs(
                px - self->hook_anchor_x_.load(std::memory_order_relaxed));
            const int32_t dy = std::abs(
                py - self->hook_anchor_y_.load(std::memory_order_relaxed));
            if (dx >= kMouseMoveThresholdPx || dy >= kMouseMoveThresholdPx) {
              self->hook_anchor_x_.store(px, std::memory_order_relaxed);
              self->hook_anchor_y_.store(py, std::memory_order_relaxed);
              self->hook_anchor_ms_.store(now, std::memory_order_relaxed);
              self->OnLocalInputDetectedFromHook();
            }
          }
        } else if (wparam == WM_LBUTTONDOWN || wparam == WM_RBUTTONDOWN ||
                   wparam == WM_MBUTTONDOWN || wparam == WM_XBUTTONDOWN ||
                   wparam == WM_MOUSEWHEEL || wparam == WM_MOUSEHWHEEL) {
          self->OnLocalInputDetectedFromHook();
        }
      }
    }
  }
  return CallNextHookEx(nullptr, n_code, wparam, lparam);
}

LRESULT CALLBACK BaoScreenPlugin::LowLevelKeyboardProc(int n_code,
                                                       WPARAM wparam,
                                                       LPARAM lparam) {
  if (n_code == HC_ACTION && lparam != 0 &&
      (wparam == WM_KEYDOWN || wparam == WM_SYSKEYDOWN)) {
    auto* self = g_active_hook_owner.load(std::memory_order_acquire);
    if (self) {
      const auto* info = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lparam);
      const bool is_injected =
          info->dwExtraInfo == static_cast<ULONG_PTR>(kBaoInjectExtraInfo) ||
          (info->flags & (LLKHF_INJECTED | LLKHF_LOWER_IL_INJECTED)) != 0;
      if (!is_injected && IsPhysicalUserKey(info->vkCode)) {
        self->OnLocalInputDetectedFromHook();
      }
    }
  }
  return CallNextHookEx(nullptr, n_code, wparam, lparam);
}

void BaoScreenPlugin::OnLocalInputDetectedFromHook() {
  last_local_input_ms_.store(GetTickCount64(), std::memory_order_release);
  if (!local_yield_active_.exchange(true, std::memory_order_acq_rel)) {
    if (msg_hwnd_) {
      PostMessageW(msg_hwnd_, kWmLocalInputYield, 1, 0);
    }
  }
}

void BaoScreenPlugin::StartLocalInputMonitor() {
  StopLocalInputMonitor();

  hook_anchor_valid_.store(false, std::memory_order_release);
  hook_anchor_ms_.store(0, std::memory_order_relaxed);
  last_local_input_ms_.store(0, std::memory_order_release);
  local_yield_active_.store(false, std::memory_order_release);
  local_yield_notified_ = false;
  g_active_hook_owner.store(this, std::memory_order_release);

  std::mutex ready_mu;
  std::condition_variable ready_cv;
  bool ready = false;

  input_hook_thread_ = std::thread([this, &ready_mu, &ready_cv, &ready]() {
    MSG msg = {};
    // Force message queue creation before signaling thread readiness.
    PeekMessageW(&msg, nullptr, WM_USER, WM_USER, PM_NOREMOVE);
    input_hook_thread_id_.store(GetCurrentThreadId(),
                                std::memory_order_release);

    HHOOK mouse_hook = SetWindowsHookExW(
        WH_MOUSE_LL, &BaoScreenPlugin::LowLevelMouseProc, nullptr, 0);
    HHOOK kb_hook = SetWindowsHookExW(
        WH_KEYBOARD_LL, &BaoScreenPlugin::LowLevelKeyboardProc, nullptr, 0);

    {
      std::lock_guard<std::mutex> lk(ready_mu);
      ready = true;
    }
    ready_cv.notify_one();

    if (mouse_hook || kb_hook) {
      while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
      }
    }

    if (mouse_hook) UnhookWindowsHookEx(mouse_hook);
    if (kb_hook) UnhookWindowsHookEx(kb_hook);
  });

  std::unique_lock<std::mutex> lk(ready_mu);
  ready_cv.wait(lk, [&]() { return ready; });
}

void BaoScreenPlugin::StopLocalInputMonitor(bool notify_dart) {
  BaoScreenPlugin* expected = this;
  g_active_hook_owner.compare_exchange_strong(expected, nullptr,
                                              std::memory_order_acq_rel);

  const DWORD tid = input_hook_thread_id_.exchange(0, std::memory_order_acq_rel);
  if (tid != 0) {
    PostThreadMessageW(tid, WM_QUIT, 0, 0);
  }
  if (input_hook_thread_.joinable()) {
    input_hook_thread_.join();
  }
  if (msg_hwnd_) {
    KillTimer(msg_hwnd_, kTimerLocalYieldCheck);
  }
  ReleaseRemoteInput();
  local_yield_active_.store(false, std::memory_order_release);
  last_local_input_ms_.store(0, std::memory_order_release);
  hook_anchor_valid_.store(false, std::memory_order_release);
  hook_anchor_ms_.store(0, std::memory_order_relaxed);
  if (local_yield_notified_) {
    local_yield_notified_ = false;
    if (notify_dart) {
      NotifyLocalInputYieldToDart(false);
    }
  }
}

bool BaoScreenPlugin::IsLocalInputYielding() const {
  if (!local_yield_active_.load(std::memory_order_acquire)) {
    return false;
  }
  const uint64_t last = last_local_input_ms_.load(std::memory_order_acquire);
  const uint64_t now = GetTickCount64();
  return now >= last && (now - last) < kLocalYieldDurationMs;
}

void BaoScreenPlugin::ReleaseRemoteInput() {
  input_injector_.ReleaseHeldButtons();
  std::shared_ptr<SecureCaptureClient> secure;
  {
    std::lock_guard<std::mutex> lock(secure_input_mutex_);
    secure = secure_input_client_;
  }
  if (secure) secure->ReleaseInput();
}

void BaoScreenPlugin::OnLocalYieldMessage(bool active) {
  if (!capture_running_.load()) return;
  if (active) {
    ReleaseRemoteInput();
    if (msg_hwnd_) {
      SetTimer(msg_hwnd_, kTimerLocalYieldCheck, 400, nullptr);
    }
    if (!local_yield_notified_) {
      local_yield_notified_ = true;
      NotifyLocalInputYieldToDart(true);
    }
  }
}

void BaoScreenPlugin::OnLocalYieldTimer() {
  if (!capture_running_.load()) {
    if (msg_hwnd_) KillTimer(msg_hwnd_, kTimerLocalYieldCheck);
    local_yield_active_.store(false, std::memory_order_release);
    if (local_yield_notified_) {
      local_yield_notified_ = false;
      NotifyLocalInputYieldToDart(false);
    }
    return;
  }

  const uint64_t now = GetTickCount64();
  const uint64_t last = last_local_input_ms_.load(std::memory_order_acquire);
  if (now >= last && (now - last) < kLocalYieldDurationMs) {
    return;
  }

  // Clear yield flag and re-check to close any race with a concurrent hook
  // event arriving right at expiration.
  local_yield_active_.store(false, std::memory_order_release);
  const uint64_t recheck =
      last_local_input_ms_.load(std::memory_order_acquire);
  const uint64_t now2 = GetTickCount64();
  if (recheck != last && now2 >= recheck &&
      (now2 - recheck) < kLocalYieldDurationMs) {
    local_yield_active_.store(true, std::memory_order_release);
    return;
  }

  if (msg_hwnd_) {
    KillTimer(msg_hwnd_, kTimerLocalYieldCheck);
  }
  if (local_yield_notified_) {
    local_yield_notified_ = false;
    NotifyLocalInputYieldToDart(false);
  }
}

void BaoScreenPlugin::NotifyLocalInputYieldToDart(bool active) {
  if (!messenger_ || !control_channel_) return;
  flutter::EncodableMap args;
  args[flutter::EncodableValue("active")] = flutter::EncodableValue(active);
  control_channel_->InvokeMethod(
      "onLocalInputYield",
      std::make_unique<flutter::EncodableValue>(std::move(args)));
}

void BaoScreenPlugin::PostEncodedFrameToUiThread(std::vector<uint8_t> packet,
                                                 bool is_idr) {
  bool should_post = false;
  {
    std::lock_guard<std::mutex> lock(queue_mutex_);
    if (pending_frames_.size() >= kMaxPendingFrames) {
      if (is_idr) {
        pending_frames_.clear();
      } else {
        // Drop stale non-IDR frame under UI thread backpressure.
        return;
      }
    }
    should_post = pending_frames_.empty();
    pending_frames_.push_back(std::move(packet));
  }
  if (should_post && msg_hwnd_) {
    PostMessageW(msg_hwnd_, kWmDrainEncodedFrames, 0, 0);
  }
}

void BaoScreenPlugin::DrainEncodedFramesOnUiThread() {
  std::deque<std::vector<uint8_t>> batch;
  {
    std::lock_guard<std::mutex> lock(queue_mutex_);
    batch.swap(pending_frames_);
  }
  if (!messenger_) return;
  for (const auto& pkt : batch) {
    if (!pkt.empty()) {
      messenger_->Send(kEncodedFramesChannelName, pkt.data(), pkt.size());
    }
  }
}

void BaoScreenPlugin::PostUiCallback(
    const std::shared_ptr<UiDispatchState>& dispatch,
    std::function<void()> fn) {
  HWND hwnd = nullptr;
  bool should_post = false;
  {
    std::lock_guard<std::mutex> lock(dispatch->mutex);
    if (!dispatch->alive || !dispatch->msg_hwnd) return;
    should_post = dispatch->callbacks.empty();
    dispatch->callbacks.push_back(std::move(fn));
    hwnd = dispatch->msg_hwnd;
  }
  if (should_post && hwnd) {
    PostMessageW(hwnd, kWmRunUiCallbacks, 0, 0);
  }
}

void BaoScreenPlugin::DrainUiCallbacksOnUiThread() {
  std::deque<std::function<void()>> batch;
  {
    std::lock_guard<std::mutex> lock(ui_dispatch_->mutex);
    if (!ui_dispatch_->alive) return;
    batch.swap(ui_dispatch_->callbacks);
  }
  for (auto& fn : batch) {
    if (fn) fn();
  }
}

void BaoScreenPlugin::HandleDecodeFrameMessage(const uint8_t* message,
                                               size_t message_size,
                                               flutter::BinaryReply reply) {
  // Header: [viewerId:u32][flags:u8][width:u16][height:u16][tsMs:u32][nal...]
  if (message && message_size > 13) {
    const uint32_t viewer_id = ReadU32LE(message);
    const uint8_t flags = message[4];
    const uint16_t width = ReadU16LE(message + 5);
    const uint16_t height = ReadU16LE(message + 7);
    const uint32_t ts_ms = ReadU32LE(message + 9);

    MfH264Viewer* viewer = nullptr;
    {
      std::lock_guard<std::mutex> lock(viewers_mutex_);
      auto it = viewers_.find(viewer_id);
      if (it != viewers_.end()) {
        viewer = it->second.get();
      }
    }
    if (viewer) {
      viewer->DecodeFrame(message + 13, message_size - 13, flags, width, height,
                          ts_ms);
    }
  }
  if (reply) {
    reply(nullptr, 0);
  }
}

bool BaoScreenPlugin::StartCaptureInternal(const CaptureConfig& cfg,
                                           int32_t* out_width,
                                           int32_t* out_height,
                                           std::string* error_out) {
  StopCaptureInternal();

  auto displays = EnumerateDisplays(GetFlutterViewHwnd());
  {
    std::lock_guard<std::mutex> lock(displays_mutex_);
    cached_displays_ = displays;
  }
  if (displays.empty()) {
    if (error_out) *error_out = "No displays available";
    return false;
  }

  const WinDisplayInfo* target = nullptr;
  if (cfg.display_id > 0) {
    for (const auto& d : displays) {
      if (d.id == cfg.display_id) {
        target = &d;
        break;
      }
    }
  }
  if (!target) {
    for (const auto& d : displays) {
      if (d.active) {
        target = &d;
        break;
      }
    }
  }
  if (!target) {
    target = &displays[0];
  }

  // Probe capture dimensions synchronously so startCapture returns accurate
  // width/height immediately.
  int32_t w = target->width;
  int32_t h = target->height;
  if (cfg.max_width > 0 && cfg.max_height > 0 &&
      (w > cfg.max_width || h > cfg.max_height)) {
    const double sx = static_cast<double>(cfg.max_width) / static_cast<double>(w);
    const double sy =
        static_cast<double>(cfg.max_height) / static_cast<double>(h);
    const double s = std::min(sx, sy);
    w = static_cast<int32_t>(std::lround(static_cast<double>(w) * s));
    h = static_cast<int32_t>(std::lround(static_cast<double>(h) * s));
  }
  w = std::max<int32_t>(2, w & ~1);
  h = std::max<int32_t>(2, h & ~1);

  *out_width = w;
  *out_height = h;

  CaptureConfig resolved = cfg;
  resolved.display_id = target->id;
  resolved.fps = std::clamp<int32_t>(cfg.fps, 1, 60);
  resolved.bitrate_kbps = std::clamp<int32_t>(cfg.bitrate_kbps, 150, 20000);

  active_config_ = resolved;
  target_fps_.store(resolved.fps);
  target_bitrate_kbps_.store(resolved.bitrate_kbps);
  bitrate_dirty_.store(false);
  force_idr_.store(true);
  capture_running_.store(true);

  const WinDisplayInfo target_display = *target;

  // Keep the display awake while a remote screen session is active, and nudge
  // a sleeping physical monitor awake with a zero-delta synthetic move.
  SetThreadExecutionState(ES_CONTINUOUS | ES_DISPLAY_REQUIRED |
                          ES_SYSTEM_REQUIRED);
  {
    INPUT wake = {};
    wake.type = INPUT_MOUSE;
    wake.mi.dwFlags = MOUSEEVENTF_MOVE;
    wake.mi.dwExtraInfo = static_cast<ULONG_PTR>(kBaoInjectExtraInfo);
    SendInput(1, &wake, sizeof(INPUT));
  }

  StartLocalInputMonitor();

  std::lock_guard<std::mutex> lock(capture_mutex_);
  capture_thread_ = std::thread([this, resolved, target_display]() {
    CaptureLoop(resolved, target_display);
  });
  return true;
}

void BaoScreenPlugin::StopCaptureInternal(bool notify_dart) {
  capture_running_.store(false);
  SetThreadExecutionState(ES_CONTINUOUS);
  StopLocalInputMonitor(notify_dart);
  std::thread to_join;
  {
    std::lock_guard<std::mutex> lock(capture_mutex_);
    if (capture_thread_.joinable()) {
      to_join = std::move(capture_thread_);
    }
  }
  if (to_join.joinable()) {
    to_join.join();
  }
  std::lock_guard<std::mutex> qlock(queue_mutex_);
  pending_frames_.clear();
}

void BaoScreenPlugin::CaptureLoop(CaptureConfig cfg,
                                  WinDisplayInfo target_display) {
  CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  struct CoGuard {
    ~CoGuard() { CoUninitialize(); }
  } co_guard;

  DxgiCapture capture;
  auto secure = std::make_shared<SecureCaptureClient>();
  SecureCaptureClient& secure_capture = *secure;
  MfH264Encoder encoder;
  std::vector<uint8_t> nv12_buf;
  std::vector<uint8_t> annexb_buf;

  const auto start_tp = std::chrono::steady_clock::now();
  bool force_gdi = target_display.use_gdi;
  int consecutive_dxgi_failures = 0;
  int64_t last_ts_ms = -1;
  std::string last_capture_state;
  const auto report_capture = [&last_capture_state](const std::string& state) {
    if (state == last_capture_state) return;
    LogCaptureState(state);
    last_capture_state = state;
  };

  while (capture_running_.load()) {
    std::string err;
    nv12_buf.clear();
    annexb_buf.clear();
    {
      std::lock_guard<std::mutex> lock(queue_mutex_);
      pending_frames_.clear();
    }
    const bool secure_mode = secure_capture.Start(
        target_display, cfg.max_width, cfg.max_height, &err);
    {
      std::lock_guard<std::mutex> lock(secure_input_mutex_);
      secure_input_client_ = secure_mode ? secure : nullptr;
    }
    if (secure_mode && !err.empty())
      LogCaptureState("mode=secure input_unavailable error=" + err);
    bool prefetched_frame = false;
    if (secure_mode) {
      const auto deadline = std::chrono::steady_clock::now() +
                            std::chrono::seconds(5);
      while (capture_running_.load() &&
             std::chrono::steady_clock::now() < deadline) {
        bool desktop_changed = false;
        if (!secure_capture.AcquireFrameNV12(100, &nv12_buf,
                                             &prefetched_frame,
                                             &desktop_changed, &err)) {
          break;
        }
        if (prefetched_frame) break;
      }
      if (!prefetched_frame) {
        if (err.empty()) err = "secure_initial_frame_timeout_1460";
        report_capture("mode=secure no_initial_frame error=" + err);
        secure_capture.Stop();
        for (int i = 0; i < 20 && capture_running_.load(); ++i) Sleep(25);
        continue;
      }
    } else {
      report_capture("mode=local secure_start_failed error=" + err);
      if (!capture.Initialize(target_display, cfg.max_width,
                              cfg.max_height, force_gdi, &err)) {
        report_capture("mode=local initialize_failed error=" + err);
        if (!force_gdi) {
          ++consecutive_dxgi_failures;
          if (consecutive_dxgi_failures >= 3) {
            force_gdi = true;
          }
        }
        // Wait briefly before retrying (e.g. during UAC/lock screen transition).
        for (int i = 0; i < 20 && capture_running_.load(); ++i) {
          Sleep(25);
        }
        continue;
      }
    }

    int32_t enc_w = secure_mode ? secure_capture.output_width()
                                : capture.output_width();
    int32_t enc_h = secure_mode ? secure_capture.output_height()
                                : capture.output_height();
    if (!encoder.Initialize(enc_w, enc_h, target_fps_.load(),
                            target_bitrate_kbps_.load(), &err)) {
      secure_capture.Stop();
      capture.Shutdown();
      for (int i = 0; i < 20 && capture_running_.load(); ++i) {
        Sleep(25);
      }
      continue;
    }
    report_capture(std::string("mode=") + (secure_mode ? "secure" : "local") +
                   " encoder_ready width=" + std::to_string(enc_w) +
                   " height=" + std::to_string(enc_h));

    force_idr_.store(true);
    bool emitted_first_idr = false;

    auto last_frame_tp = std::chrono::steady_clock::now() -
                         std::chrono::seconds(1);

    while (capture_running_.load()) {
      const int32_t fps = std::clamp<int32_t>(target_fps_.load(), 1, 60);
      const auto frame_interval = std::chrono::milliseconds(1000 / fps);
      const auto now = std::chrono::steady_clock::now();
      if (now - last_frame_tp < frame_interval) {
        const auto wait_ms =
            std::chrono::duration_cast<std::chrono::milliseconds>(
                frame_interval - (now - last_frame_tp))
                .count();
        if (wait_ms > 0) {
          Sleep(static_cast<DWORD>(std::min<int64_t>(wait_ms, 50)));
        }
        continue;
      }

      if (bitrate_dirty_.exchange(false)) {
        encoder.SetBitrate(target_bitrate_kbps_.load());
      }

      bool had_update = prefetched_frame;
      bool desktop_changed = false;
      bool access_lost = false;
      const uint32_t timeout_ms =
          static_cast<uint32_t>(std::clamp<int32_t>(1000 / fps, 16, 100));
      if (prefetched_frame) {
        prefetched_frame = false;
      } else if (secure_mode) {
        if (!secure_capture.AcquireFrameNV12(timeout_ms, &nv12_buf,
                                             &had_update, &desktop_changed,
                                             &err)) {
          report_capture("mode=secure acquire_failed error=" + err);
          break;
        }
      } else if (!capture.AcquireFrameNV12(timeout_ms, &nv12_buf, &had_update,
                                           &access_lost, &err)) {
        report_capture("mode=local acquire_failed error=" + err);
        if (access_lost) {
          if (!capture.is_gdi()) {
            ++consecutive_dxgi_failures;
            if (consecutive_dxgi_failures >= 3) {
              force_gdi = true;
            }
          }
          break;  // Break inner loop to cleanly recreate capture.
        }
        Sleep(50);
        continue;
      }

      if (secure_mode && had_update &&
          (desktop_changed || enc_w != secure_capture.output_width() ||
           enc_h != secure_capture.output_height())) {
        // Discard queued pixels and delayed encoder output from the old desktop.
        {
          std::lock_guard<std::mutex> lock(queue_mutex_);
          pending_frames_.clear();
        }
        encoder.Shutdown();
        annexb_buf.clear();
        enc_w = secure_capture.output_width();
        enc_h = secure_capture.output_height();
        if (!encoder.Initialize(enc_w, enc_h, target_fps_.load(),
                                target_bitrate_kbps_.load(), &err)) {
          break;
        }
        force_idr_.store(true);
        emitted_first_idr = false;
      }

      if (had_update) {
        consecutive_dxgi_failures = 0;
      } else {
        // Static desktop: emit nothing once initial IDR is out, unless a new
        // IDR was explicitly requested and we have a cached NV12 frame.
        if ((!force_idr_.load() && emitted_first_idr) || nv12_buf.empty()) {
          if (secure_mode || capture.is_gdi()) {
            last_frame_tp = std::chrono::steady_clock::now();
          }
          continue;
        }
      }

      last_frame_tp = std::chrono::steady_clock::now();
      int64_t ts_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                          last_frame_tp - start_tp)
                          .count();
      if (ts_ms <= last_ts_ms) {
        ts_ms = last_ts_ms + 1;
      }

      const bool want_idr = force_idr_.exchange(false) || !emitted_first_idr;
      bool is_idr = false;
      bool has_sps_pps = false;
      bool encode_ok = true;
      const int max_attempts = (want_idr || !emitted_first_idr) ? 9 : 1;
      const int64_t prime_step_ms = std::max<int64_t>(16, 1000 / fps);

      for (int attempt = 0; attempt < max_attempts; ++attempt) {
        if (attempt > 0) {
          ts_ms += prime_step_ms;
          Sleep(10);
          if (!capture_running_.load()) break;
        }
        last_ts_ms = ts_ms;
        const bool frame_force_idr = (attempt == 0) && want_idr;
        if (!encoder.EncodeNV12(nv12_buf.data(), nv12_buf.size(), ts_ms,
                                frame_force_idr, &annexb_buf, &is_idr,
                                &has_sps_pps, &err)) {
          encode_ok = false;
          break;
        }
        if (!annexb_buf.empty() && (!want_idr || is_idr)) {
          break;
        }
      }

      if (!encode_ok) {
        break;  // Re-initialize encoder/capture on error.
      }
      if (annexb_buf.empty()) {
        if (want_idr || !emitted_first_idr) {
          force_idr_.store(true);
        }
        continue;
      }

      if (is_idr) {
        emitted_first_idr = true;
      } else if (want_idr || !emitted_first_idr) {
        force_idr_.store(true);
      }

      // BinaryChannel payload:
      // [flags:u8][width:u16][height:u16][tsMs:u32][annexBH264Bytes...]
      std::vector<uint8_t> packet(9 + annexb_buf.size());
      uint8_t flags = 0;
      if (is_idr) flags |= 0x01;
      if (has_sps_pps) flags |= 0x02;
      packet[0] = flags;
      WriteU16LE(packet.data() + 1, static_cast<uint16_t>(enc_w));
      WriteU16LE(packet.data() + 3, static_cast<uint16_t>(enc_h));
      WriteU32LE(packet.data() + 5, static_cast<uint32_t>(ts_ms));
      std::memcpy(packet.data() + 9, annexb_buf.data(), annexb_buf.size());

      PostEncodedFrameToUiThread(std::move(packet), is_idr);
    }

    encoder.Shutdown();
    secure_capture.Stop();
    capture.Shutdown();
  }
  {
    std::lock_guard<std::mutex> lock(secure_input_mutex_);
    if (secure_input_client_ == secure) secure_input_client_.reset();
  }
}

void BaoScreenPlugin::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = method_call.method_name();

  if (method == "checkPermissions" || method == "requestPermissions") {
    result->Success(flutter::EncodableValue(MakePermissionsMap()));
    return;
  }

  if (method == "openPermissionSettings") {
    ShellExecuteW(nullptr, L"open", L"ms-settings:privacy", nullptr, nullptr,
                  SW_SHOWNORMAL);
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "listDisplays") {
    auto displays = EnumerateDisplays(GetFlutterViewHwnd());
    {
      std::lock_guard<std::mutex> lock(displays_mutex_);
      cached_displays_ = displays;
    }
    flutter::EncodableList list;
    list.reserve(displays.size());
    for (const auto& d : displays) {
      flutter::EncodableMap item;
      item[flutter::EncodableValue("id")] = flutter::EncodableValue(d.id);
      item[flutter::EncodableValue("name")] = flutter::EncodableValue(d.name);
      item[flutter::EncodableValue("width")] = flutter::EncodableValue(d.width);
      item[flutter::EncodableValue("height")] =
          flutter::EncodableValue(d.height);
      item[flutter::EncodableValue("scale")] = flutter::EncodableValue(d.scale);
      item[flutter::EncodableValue("x")] = flutter::EncodableValue(d.x);
      item[flutter::EncodableValue("y")] = flutter::EncodableValue(d.y);
      item[flutter::EncodableValue("primary")] =
          flutter::EncodableValue(d.primary);
      item[flutter::EncodableValue("active")] =
          flutter::EncodableValue(d.active);
      list.push_back(flutter::EncodableValue(std::move(item)));
    }
    result->Success(flutter::EncodableValue(std::move(list)));
    return;
  }

  if (method == "listDisplayModes") {
    int32_t display_id = 0;
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(method_call.arguments())) {
      display_id = GetIntArg(*args, "displayId", 0);
    }
    auto displays = EnumerateDisplays(GetFlutterViewHwnd());
    {
      std::lock_guard<std::mutex> lock(displays_mutex_);
      cached_displays_ = displays;
    }
    const WinDisplayInfo* target = nullptr;
    for (const auto& d : displays) {
      if (d.id == display_id) {
        target = &d;
        break;
      }
    }
    if (!target && !displays.empty()) {
      target = &displays.front();
    }
    flutter::EncodableList list;
    if (target) {
      const auto modes = ListDisplayModes(*target);
      list.reserve(modes.size());
      for (const auto& m : modes) {
        flutter::EncodableMap item;
        item[flutter::EncodableValue("width")] =
            flutter::EncodableValue(m.width);
        item[flutter::EncodableValue("height")] =
            flutter::EncodableValue(m.height);
        item[flutter::EncodableValue("scale")] =
            flutter::EncodableValue(m.scale);
        item[flutter::EncodableValue("refreshHz")] =
            flutter::EncodableValue(m.refresh_hz);
        item[flutter::EncodableValue("current")] =
            flutter::EncodableValue(m.current);
        list.push_back(flutter::EncodableValue(std::move(item)));
      }
    }
    result->Success(flutter::EncodableValue(std::move(list)));
    return;
  }

  if (method == "setDisplayResolution") {
    int32_t display_id = 0;
    int32_t width = 0;
    int32_t height = 0;
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(method_call.arguments())) {
      display_id = GetIntArg(*args, "displayId", 0);
      width = GetIntArg(*args, "width", 0);
      height = GetIntArg(*args, "height", 0);
    }
    auto displays = EnumerateDisplays(GetFlutterViewHwnd());
    const WinDisplayInfo* target = nullptr;
    for (const auto& d : displays) {
      if (d.id == display_id) {
        target = &d;
        break;
      }
    }
    if (!target && !displays.empty()) {
      target = &displays.front();
    }
    const bool ok =
        target ? SetDisplayResolution(*target, width, height) : false;
    if (ok) {
      auto refreshed = EnumerateDisplays(GetFlutterViewHwnd());
      std::lock_guard<std::mutex> lock(displays_mutex_);
      cached_displays_ = std::move(refreshed);
    }
    result->Success(flutter::EncodableValue(ok));
    return;
  }

  if (method == "startCapture") {
    CaptureConfig cfg;
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(method_call.arguments())) {
      cfg.display_id = GetIntArg(*args, "displayId", 0);
      cfg.max_width = GetIntArg(*args, "maxWidth", 1280);
      cfg.max_height = GetIntArg(*args, "maxHeight", 720);
      cfg.fps = GetIntArg(*args, "fps", 15);
      cfg.bitrate_kbps = GetIntArg(*args, "bitrateKbps", 1500);
    }

    int32_t out_w = 0;
    int32_t out_h = 0;
    std::string err;
    const bool ok = StartCaptureInternal(cfg, &out_w, &out_h, &err);

    flutter::EncodableMap resp;
    resp[flutter::EncodableValue("ok")] = flutter::EncodableValue(ok);
    resp[flutter::EncodableValue("width")] = flutter::EncodableValue(out_w);
    resp[flutter::EncodableValue("height")] = flutter::EncodableValue(out_h);
    if (!ok && !err.empty()) {
      resp[flutter::EncodableValue("error")] = flutter::EncodableValue(err);
    }
    result->Success(flutter::EncodableValue(std::move(resp)));
    return;
  }

  if (method == "updateCapture") {
    if (!capture_running_.load()) {
      result->Success(flutter::EncodableValue(false));
      return;
    }

    CaptureConfig next = active_config_;
    bool need_restart = false;
    bool want_idr = false;

    if (const auto* args =
            std::get_if<flutter::EncodableMap>(method_call.arguments())) {
      if (HasKey(*args, "displayId")) {
        int32_t v = GetIntArg(*args, "displayId", next.display_id);
        if (v != next.display_id) {
          next.display_id = v;
          need_restart = true;
        }
      }
      if (HasKey(*args, "maxWidth")) {
        int32_t v = GetIntArg(*args, "maxWidth", next.max_width);
        if (v != next.max_width) {
          next.max_width = v;
          need_restart = true;
        }
      }
      if (HasKey(*args, "maxHeight")) {
        int32_t v = GetIntArg(*args, "maxHeight", next.max_height);
        if (v != next.max_height) {
          next.max_height = v;
          need_restart = true;
        }
      }
      if (HasKey(*args, "fps")) {
        next.fps = std::clamp<int32_t>(GetIntArg(*args, "fps", next.fps), 1, 60);
        target_fps_.store(next.fps);
      }
      if (HasKey(*args, "bitrateKbps")) {
        next.bitrate_kbps = std::clamp<int32_t>(
            GetIntArg(*args, "bitrateKbps", next.bitrate_kbps), 150, 20000);
        target_bitrate_kbps_.store(next.bitrate_kbps);
        bitrate_dirty_.store(true);
      }
      if (GetBoolArg(*args, "forceIdr", false)) {
        want_idr = true;
      }
    }

    if (need_restart) {
      int32_t w = 0;
      int32_t h = 0;
      std::string err;
      const bool ok = StartCaptureInternal(next, &w, &h, &err);
      result->Success(flutter::EncodableValue(ok));
      return;
    }

    active_config_.fps = next.fps;
    active_config_.bitrate_kbps = next.bitrate_kbps;
    if (want_idr) {
      force_idr_.store(true);
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "stopCapture") {
    StopCaptureInternal();
    result->Success();
    return;
  }

  if (method == "injectInput") {
    const auto* bytes =
        std::get_if<std::vector<uint8_t>>(method_call.arguments());
    if (!bytes || bytes->empty()) {
      result->Success(flutter::EncodableValue(false));
      return;
    }

    std::shared_ptr<SecureCaptureClient> secure;
    {
      std::lock_guard<std::mutex> lock(secure_input_mutex_);
      secure = secure_input_client_;
    }
    if (secure) {
      SecureInputReply reply;
      std::string error;
      const bool ok = secure->InjectInput(bytes->data(), bytes->size(),
          IsLocalInputYielding(), &reply, &error);
      const uint64_t now = GetTickCount64();
      if (now - last_input_log_ms_ >= (ok ? 2000u : 500u)) {
        // Deliberately omit key codes, Unicode text and pointer coordinates.
        LogCaptureState("input=secure kind=" + std::to_string((*bytes)[0]) +
            " bytes=" + std::to_string(bytes->size()) +
            " requested=" + std::to_string(reply.requested) +
            " sent=" + std::to_string(reply.sent) +
            " error=" + std::to_string(reply.error_code) +
            " stage=" + std::to_string(static_cast<uint32_t>(reply.stage)) +
            " generation=" + std::to_string(reply.desktop_generation));
        last_input_log_ms_ = now;
      }
      result->Success(flutter::EncodableValue(ok));
      return;
    }

    std::vector<WinDisplayInfo> displays;
    {
      std::lock_guard<std::mutex> lock(displays_mutex_);
      displays = cached_displays_;
    }
    if (displays.empty()) {
      displays = EnumerateDisplays(GetFlutterViewHwnd());
      std::lock_guard<std::mutex> lock(displays_mutex_);
      cached_displays_ = displays;
    }

    const bool ok = input_injector_.Inject(
        bytes->data(), bytes->size(), displays, IsLocalInputYielding());
    result->Success(flutter::EncodableValue(ok));
    return;
  }

  if (method == "readClipboard") {
    auto text = WinInputInjector::ReadClipboard();
    if (text.has_value()) {
      result->Success(flutter::EncodableValue(*text));
    } else {
      result->Success();
    }
    return;
  }

  if (method == "writeClipboard") {
    std::string text;
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(method_call.arguments())) {
      text = GetStringArg(*args, "text", "");
    }
    const bool ok = WinInputInjector::WriteClipboard(text);
    result->Success(flutter::EncodableValue(ok));
    return;
  }

  if (method == "getVirtualDisplayStatus") {
    auto shared_result = std::shared_ptr<
        flutter::MethodResult<flutter::EncodableValue>>(std::move(result));
    auto dispatch = ui_dispatch_;
    std::thread([dispatch, shared_result]() {
      const VirtualDisplayStatus st = VddClient::GetStatus();
      PostUiCallback(dispatch, [shared_result, st]() {
        flutter::EncodableMap resp;
        resp[flutter::EncodableValue("supported")] =
            flutter::EncodableValue(st.supported);
        resp[flutter::EncodableValue("installed")] =
            flutter::EncodableValue(st.installed);
        resp[flutter::EncodableValue("serviceRunning")] =
            flutter::EncodableValue(st.service_running);
        resp[flutter::EncodableValue("enabled")] =
            flutter::EncodableValue(st.enabled);
        shared_result->Success(flutter::EncodableValue(std::move(resp)));
      });
    }).detach();
    return;
  }

  if (method == "installVirtualDisplay") {
    std::string driver_dir;
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(method_call.arguments())) {
      driver_dir = GetStringArg(*args, "driverDir", "");
    }
    auto shared_result = std::shared_ptr<
        flutter::MethodResult<flutter::EncodableValue>>(std::move(result));
    auto dispatch = ui_dispatch_;
    std::thread([dispatch, shared_result, driver_dir]() {
      const VirtualDisplayActionResult res = VddClient::Install(driver_dir);
      PostUiCallback(dispatch, [shared_result, res]() {
        flutter::EncodableMap resp;
        resp[flutter::EncodableValue("ok")] = flutter::EncodableValue(res.ok);
        if (!res.error.empty()) {
          resp[flutter::EncodableValue("error")] =
              flutter::EncodableValue(res.error);
        }
        shared_result->Success(flutter::EncodableValue(std::move(resp)));
      });
    }).detach();
    return;
  }

  if (method == "uninstallVirtualDisplay") {
    auto shared_result = std::shared_ptr<
        flutter::MethodResult<flutter::EncodableValue>>(std::move(result));
    auto dispatch = ui_dispatch_;
    std::thread([dispatch, shared_result]() {
      const VirtualDisplayActionResult res = VddClient::Uninstall();
      PostUiCallback(dispatch, [shared_result, res]() {
        flutter::EncodableMap resp;
        resp[flutter::EncodableValue("ok")] = flutter::EncodableValue(res.ok);
        if (!res.error.empty()) {
          resp[flutter::EncodableValue("error")] =
              flutter::EncodableValue(res.error);
        }
        shared_result->Success(flutter::EncodableValue(std::move(resp)));
      });
    }).detach();
    return;
  }

  if (method == "setVirtualDisplayEnabled") {
    bool enabled = false;
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(method_call.arguments())) {
      enabled = GetBoolArg(*args, "enabled", false);
    }
    auto shared_result = std::shared_ptr<
        flutter::MethodResult<flutter::EncodableValue>>(std::move(result));
    auto dispatch = ui_dispatch_;
    std::thread([dispatch, shared_result, enabled]() {
      const VirtualDisplayActionResult res = VddClient::SetEnabled(enabled);
      PostUiCallback(dispatch, [shared_result, res]() {
        flutter::EncodableMap resp;
        resp[flutter::EncodableValue("ok")] = flutter::EncodableValue(res.ok);
        if (!res.error.empty()) {
          resp[flutter::EncodableValue("error")] =
              flutter::EncodableValue(res.error);
        }
        shared_result->Success(flutter::EncodableValue(std::move(resp)));
      });
    }).detach();
    return;
  }

  if (method == "createViewer") {
    flutter::TextureRegistrar* tex_reg =
        registrar_ ? registrar_->texture_registrar() : nullptr;
    if (!tex_reg) {
      result->Error("unavailable", "TextureRegistrar unavailable");
      return;
    }

    uint32_t viewer_id = 0;
    {
      std::lock_guard<std::mutex> lock(viewers_mutex_);
      viewer_id = next_viewer_id_++;
    }
    auto viewer = std::make_unique<MfH264Viewer>(viewer_id, tex_reg);
    if (!viewer->Initialize()) {
      result->Error("viewer_init_failed", "Failed to register Flutter texture");
      return;
    }
    const int64_t texture_id = viewer->texture_id();
    {
      std::lock_guard<std::mutex> lock(viewers_mutex_);
      viewers_.emplace(viewer_id, std::move(viewer));
    }

    flutter::EncodableMap resp;
    resp[flutter::EncodableValue("viewerId")] =
        flutter::EncodableValue(static_cast<int32_t>(viewer_id));
    resp[flutter::EncodableValue("textureId")] =
        flutter::EncodableValue(texture_id);
    result->Success(flutter::EncodableValue(std::move(resp)));
    return;
  }

  if (method == "disposeViewer") {
    uint32_t viewer_id = 0;
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(method_call.arguments())) {
      viewer_id = static_cast<uint32_t>(GetIntArg(*args, "viewerId", 0));
    }
    std::unique_ptr<MfH264Viewer> to_dispose;
    {
      std::lock_guard<std::mutex> lock(viewers_mutex_);
      auto it = viewers_.find(viewer_id);
      if (it != viewers_.end()) {
        to_dispose = std::move(it->second);
        viewers_.erase(it);
      }
    }
    if (to_dispose) {
      to_dispose->Dispose();
    }
    result->Success();
    return;
  }

  result->NotImplemented();
}

}  // namespace bao_screen
