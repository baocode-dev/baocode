#include "vdd_client.h"

#include <windows.h>
#include <cfgmgr32.h>
#include <setupapi.h>
#include <shellapi.h>

#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace bao_screen {

namespace {

constexpr wchar_t kPipeName[] = L"\\\\.\\pipe\\BaoCodeVddControl";
constexpr wchar_t kHelperExeName[] = L"baocode-vdd-helper.exe";

constexpr GUID kDisplayClassGuid = {
    0x4d36e968,
    0xe325,
    0x11ce,
    {0xbf, 0xc1, 0x08, 0x00, 0x2b, 0xe1, 0x03, 0x18}};

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return {};
  int len = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return {};
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      out.data(), len);
  return out;
}

bool ContainsCaseInsensitive(const std::wstring& hay, const wchar_t* needle) {
  std::wstring h = hay;
  std::wstring n(needle);
  for (auto& ch : h) ch = static_cast<wchar_t>(towlower(ch));
  for (auto& ch : n) ch = static_cast<wchar_t>(towlower(ch));
  return h.find(n) != std::wstring::npos;
}

bool QueryReadOnlyPnpStatus(bool* installed_out, bool* enabled_out) {
  *installed_out = false;
  *enabled_out = false;

  GUID guid = kDisplayClassGuid;
  HDEVINFO dev_info = SetupDiGetClassDevsW(&guid, nullptr, nullptr, 0);
  if (dev_info == INVALID_HANDLE_VALUE) return false;

  SP_DEVINFO_DATA dev_data = {};
  dev_data.cbSize = sizeof(dev_data);
  for (DWORD idx = 0; SetupDiEnumDeviceInfo(dev_info, idx, &dev_data); ++idx) {
    DWORD reg_type = 0;
    DWORD needed = 0;
    SetupDiGetDeviceRegistryPropertyW(dev_info, &dev_data, SPDRP_HARDWAREID,
                                      &reg_type, nullptr, 0, &needed);
    if (needed == 0) continue;
    std::vector<wchar_t> buf(needed / sizeof(wchar_t) + 2, L'\0');
    if (!SetupDiGetDeviceRegistryPropertyW(
            dev_info, &dev_data, SPDRP_HARDWAREID, &reg_type,
            reinterpret_cast<PBYTE>(buf.data()),
            static_cast<DWORD>(buf.size() * sizeof(wchar_t)), nullptr)) {
      continue;
    }
    const wchar_t* p = buf.data();
    bool match = false;
    while (*p != L'\0') {
      std::wstring id(p);
      if (ContainsCaseInsensitive(id, L"mttvdd")) {
        match = true;
        break;
      }
      p += id.size() + 1;
    }
    if (!match) continue;

    *installed_out = true;
    ULONG status = 0;
    ULONG problem = 0;
    if (CM_Get_DevNode_Status(&status, &problem, dev_data.DevInst, 0) ==
        CR_SUCCESS) {
      *enabled_out = (problem != CM_PROB_DISABLED);
    }
    break;
  }

  SetupDiDestroyDeviceInfoList(dev_info);
  return true;
}

bool SendPipeCommand(const std::string& cmd,
                     std::string* response_out,
                     std::string* error_out) {
  if (!WaitNamedPipeW(kPipeName, 600)) {
    if (error_out) *error_out = "service_unavailable";
    return false;
  }

  HANDLE pipe = CreateFileW(kPipeName, GENERIC_READ | GENERIC_WRITE, 0, nullptr,
                            OPEN_EXISTING, 0, nullptr);
  if (pipe == INVALID_HANDLE_VALUE) {
    if (error_out) *error_out = "pipe_open_failed";
    return false;
  }

  DWORD mode = PIPE_READMODE_MESSAGE;
  SetNamedPipeHandleState(pipe, &mode, nullptr, nullptr);

  std::string line = cmd + "\n";
  DWORD written = 0;
  bool ok = WriteFile(pipe, line.data(), static_cast<DWORD>(line.size()),
                      &written, nullptr) != FALSE;
  if (ok) {
    char buf[256] = {};
    DWORD read_bytes = 0;
    ok = ReadFile(pipe, buf, sizeof(buf) - 1, &read_bytes, nullptr) != FALSE;
    if (ok && response_out) {
      response_out->assign(buf, read_bytes);
    }
  }

  if (!ok && error_out) {
    *error_out = "pipe_io_failed";
  }
  CloseHandle(pipe);
  return ok;
}

std::wstring ResolveHelperPath() {
  wchar_t exe_buf[MAX_PATH] = {};
  DWORD len = GetModuleFileNameW(nullptr, exe_buf, MAX_PATH);
  if (len == 0 || len >= MAX_PATH) return {};
  std::wstring path(exe_buf, len);
  const size_t slash = path.find_last_of(L"\\/");
  if (slash == std::wstring::npos) return {};
  return path.substr(0, slash + 1) + kHelperExeName;
}

VirtualDisplayActionResult RunElevatedHelper(const std::wstring& args) {
  const std::wstring helper = ResolveHelperPath();
  if (helper.empty() || GetFileAttributesW(helper.c_str()) == INVALID_FILE_ATTRIBUTES) {
    return {false, "helper_not_found"};
  }

  SHELLEXECUTEINFOW sei = {};
  sei.cbSize = sizeof(sei);
  sei.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC;
  sei.lpVerb = L"runas";
  sei.lpFile = helper.c_str();
  sei.lpParameters = args.c_str();
  sei.nShow = SW_HIDE;

  if (!ShellExecuteExW(&sei)) {
    const DWORD err = GetLastError();
    if (err == ERROR_CANCELLED) {
      return {false, "uac_cancelled"};
    }
    return {false, "launch_failed_" + std::to_string(err)};
  }

  if (!sei.hProcess) {
    return {false, "no_process_handle"};
  }

  DWORD wait = WaitForSingleObject(sei.hProcess, 60000);
  DWORD exit_code = 1;
  if (wait == WAIT_OBJECT_0) {
    GetExitCodeProcess(sei.hProcess, &exit_code);
  }
  CloseHandle(sei.hProcess);

  if (wait != WAIT_OBJECT_0) {
    return {false, "helper_timeout"};
  }
  if (exit_code != 0) {
    return {false, "helper_exit_" + std::to_string(exit_code)};
  }
  return {true, {}};
}

}  // namespace

VirtualDisplayStatus VddClient::GetStatus() {
  VirtualDisplayStatus st;
  std::string resp;
  if (SendPipeCommand("STATUS", &resp, nullptr) && resp.rfind("OK ", 0) == 0) {
    st.service_running = true;
    st.installed = resp.find("installed=1") != std::string::npos;
    st.enabled = resp.find("enabled=1") != std::string::npos;
    return st;
  }

  st.service_running = false;
  QueryReadOnlyPnpStatus(&st.installed, &st.enabled);
  return st;
}

VirtualDisplayActionResult VddClient::SetEnabled(bool enabled) {
  std::string resp;
  std::string err;
  if (!SendPipeCommand(enabled ? "ENABLE" : "DISABLE", &resp, &err)) {
    return {false, err.empty() ? "service_unavailable" : err};
  }
  if (resp.rfind("OK ", 0) == 0) {
    return {true, {}};
  }
  while (!resp.empty() && (resp.back() == '\r' || resp.back() == '\n')) {
    resp.pop_back();
  }
  return {false, resp.empty() ? "vdd_toggle_failed" : resp};
}

VirtualDisplayActionResult VddClient::Install(const std::string& driver_dir_utf8) {
  const std::wstring dir = Utf8ToWide(driver_dir_utf8);
  if (dir.empty()) {
    return {false, "invalid_driver_dir"};
  }
  return RunElevatedHelper(L"--install \"" + dir + L"\"");
}

VirtualDisplayActionResult VddClient::Uninstall() {
  return RunElevatedHelper(L"--uninstall");
}

}  // namespace bao_screen
