#include "log_folder.h"

#include <flutter/standard_method_codec.h>
#include <shlobj.h>
#include <windows.h>

#include <cstdint>
#include <cstdio>
#include <vector>

#include "crash_report.h"
#include "gpu_sentinel.h"
#include "hang_watchdog.h"
#include "utils.h"
#include "win32_window.h"

namespace log_folder {
namespace {

constexpr wchar_t kSettingsKey[] = L"Software\\BaoCode";
constexpr wchar_t kFolderValue[] = L"LogsFolder";

// Windows' own lock, not std::mutex: built with MSVC 14.40 or later, a
// std::mutex is constexpr-constructed and crashes in msvcp140.dll's
// _Mtx_lock where the VC++ runtime installed is older — which is most
// machines, the app not carrying its own. Path() runs as the app starts
// (the hang watchdog's folder), so every launch crashed before a window
// showed.
SRWLOCK g_lock = SRWLOCK_INIT;

// g_lock held for as long as it is in scope.
class Locked {
 public:
  Locked() { ::AcquireSRWLockExclusive(&g_lock); }
  ~Locked() { ::ReleaseSRWLockExclusive(&g_lock); }
  Locked(const Locked&) = delete;
  Locked& operator=(const Locked&) = delete;
};

// The folder Flutter named this run; empty until it does.
std::wstring g_folder;

// The folder kept by the run before; empty if none.
std::wstring KeptFolder() {
  DWORD size = 0;
  if (::RegGetValueW(HKEY_CURRENT_USER, kSettingsKey, kFolderValue,
                     RRF_RT_REG_SZ, nullptr, nullptr,
                     &size) != ERROR_SUCCESS ||
      size < sizeof(wchar_t)) {
    return std::wstring();
  }
  std::vector<wchar_t> folder(size / sizeof(wchar_t) + 1, L'\0');
  size = static_cast<DWORD>(folder.size() * sizeof(wchar_t));
  if (::RegGetValueW(HKEY_CURRENT_USER, kSettingsKey, kFolderValue,
                     RRF_RT_REG_SZ, nullptr, folder.data(),
                     &size) != ERROR_SUCCESS) {
    return std::wstring();
  }
  return std::wstring(folder.data());
}

// %APPDATA%\baocode\logs; empty if there is no %APPDATA%.
std::wstring DefaultFolder() {
  wchar_t app_data[MAX_PATH];
  const DWORD length =
      ::GetEnvironmentVariableW(L"APPDATA", app_data, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) {
    return std::wstring();
  }
  return std::wstring(app_data) + L"\\baocode\\logs";
}

// Whether |folder| is there, made if need be — with the folders above it:
// the data folder may not be there yet.
bool Made(const std::wstring& folder) {
  const int made = ::SHCreateDirectoryExW(nullptr, folder.c_str(), nullptr);
  return made == ERROR_SUCCESS || made == ERROR_ALREADY_EXISTS ||
         made == ERROR_FILE_EXISTS;
}

void SetFolder(const std::wstring& folder) {
  {
    Locked locked;
    g_folder = folder;
  }
  hang_watchdog::LogsFolderNamed(folder);
  ::RegSetKeyValueW(HKEY_CURRENT_USER, kSettingsKey, kFolderValue, REG_SZ,
                    folder.c_str(),
                    static_cast<DWORD>((folder.size() + 1) * sizeof(wchar_t)));
}

}  // namespace

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> Listen(
    flutter::BinaryMessenger* messenger) {
  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "baocode/logs", &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "setFolder") {
          const auto* path = call.arguments() == nullptr
                                 ? nullptr
                                 : std::get_if<std::string>(call.arguments());
          if (path != nullptr && !path->empty()) {
            SetFolder(Utf16FromUtf8(*path));
          }
          result->Success();
          return;
        }
        if (call.method_name() == "presentStall") {
          double seconds = 0.0;
          int64_t frames = 0;
          if (const auto* map =
                  call.arguments() == nullptr
                      ? nullptr
                      : std::get_if<flutter::EncodableMap>(call.arguments())) {
            if (const auto it = map->find(flutter::EncodableValue("seconds"));
                it != map->end()) {
              if (const auto* d = std::get_if<double>(&it->second)) {
                seconds = *d;
              } else if (const auto* i = std::get_if<int32_t>(&it->second)) {
                seconds = static_cast<double>(*i);
              } else if (const auto* i64 = std::get_if<int64_t>(&it->second)) {
                seconds = static_cast<double>(*i64);
              }
            }
            if (const auto it = map->find(flutter::EncodableValue("frames"));
                it != map->end()) {
              if (const auto* i = std::get_if<int32_t>(&it->second)) {
                frames = *i;
              } else if (const auto* i64 = std::get_if<int64_t>(&it->second)) {
                frames = *i64;
              }
            }
          }
          char reason[256];
          std::snprintf(
              reason, sizeof(reason),
              "Presentation stalled: no frame timings for %.1f s after %lld "
              "submitted frames.",
              seconds, static_cast<long long>(frames));
          const gpu_sentinel::Status gpu_status =
              gpu_sentinel::Probe("present stall", /*force=*/true);
          const bool started = hang_watchdog::ReportPresentStall(reason);
          // A MoveWindow resync cannot revive a permanently removed D3D11
          // device; gpu_sentinel handles confirmed device loss separately.
          if (gpu_status != gpu_sentinel::Status::kDeviceLost) {
            Win32Window::RequestResyncAllVisible("present stall",
                                                 /*from_stall=*/true);
          }
          result->Success(flutter::EncodableValue(started));
          return;
        }
        if (call.method_name() == "cancelResync") {
          const auto* reason = call.arguments() == nullptr
                                   ? nullptr
                                   : std::get_if<std::string>(call.arguments());
          Win32Window::CancelResyncAll(
              (reason != nullptr && !reason->empty())
                  ? reason->c_str()
                  : "frame timings resumed");
          result->Success();
          return;
        }
        if (call.method_name() == "probeGpu") {
          std::string reason = "dart probe";
          if (const auto* map =
                  call.arguments() == nullptr
                      ? nullptr
                      : std::get_if<flutter::EncodableMap>(call.arguments())) {
            if (const auto it = map->find(flutter::EncodableValue("reason"));
                it != map->end()) {
              if (const auto* s = std::get_if<std::string>(&it->second)) {
                if (!s->empty()) {
                  reason = *s;
                }
              }
            }
          }
          const gpu_sentinel::Status status =
              gpu_sentinel::Probe(reason.c_str(), /*force=*/true);
          result->Success(
              flutter::EncodableValue(std::string(gpu_sentinel::StatusName(
                  status))));
          return;
        }
        result->NotImplemented();
      });
  return channel;
}

std::wstring Path() {
  std::wstring named;
  {
    Locked locked;
    named = g_folder;
  }
  if (named.empty()) {
    named = KeptFolder();
  }
  if (!named.empty() && Made(named)) {
    return named;
  }
  // None named yet, or the one named is out of reach (a drive gone).
  const std::wstring fallback = DefaultFolder();
  if (!fallback.empty() && fallback != named && Made(fallback)) {
    return fallback;
  }
  return std::wstring();
}

void AppendEvent(const char* tag, const char* text) {
  crash_report::AppendEvent(Path(), tag, text);
}

void AppendExit(const char* how) {
  crash_report::AppendExit(Path(), how);
}

}  // namespace log_folder
