// Standalone privileged helper & Windows Service for managing the signed
// Virtual Display Driver (MttVDD, Root\MttVDD).
//
// Modes:
//   baocode-vdd-helper.exe --install "<driver_dir>"
//   baocode-vdd-helper.exe --uninstall
//   baocode-vdd-helper.exe --service
//   baocode-vdd-helper.exe --authorize-capture "<canonical-host-exe>"
//
// In --service mode, runs as LocalSystem Windows Service "BaoCodeVdd" and
// serves local-only commands over \\.\pipe\BaoCodeVddControl (rejecting remote
// clients). Only Root\MttVDD display nodes can be enabled/disabled, and if the
// client process that requested ENABLE exits unexpectedly, the watchdog
// automatically disables the virtual display so no ghost monitor is left behind.

#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif

#include <windows.h>
#include "secure_capture_broker.h"
#include <cfgmgr32.h>
#include <newdev.h>
#include <sddl.h>
#include <setupapi.h>
#include <softpub.h>
#include <wincrypt.h>
#include <wintrust.h>
#include <wtsapi32.h>

#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#ifndef CM_DISABLE_PERSIST
#define CM_DISABLE_PERSIST 0x00000008
#endif

namespace {

constexpr wchar_t kServiceName[] = L"BaoCodeVdd";
constexpr wchar_t kServiceDisplayName[] = L"BaoCode Virtual Display Service";
constexpr wchar_t kServiceDescription[] =
    L"Automatically enables and disables the BaoCode virtual display when "
    L"remote screen sessions connect to a headless Windows PC.";
constexpr wchar_t kPipeName[] = L"\\\\.\\pipe\\BaoCodeVddControl";
constexpr wchar_t kVddDir[] = L"C:\\VirtualDisplayDriver";
constexpr wchar_t kVddHardwareId[] = L"Root\\MttVDD";
constexpr wchar_t kVddInfName[] = L"MttVDD.inf";
constexpr wchar_t kVddCatName[] = L"mttvdd.cat";

// GUID_DEVCLASS_DISPLAY = {4D36E968-E325-11CE-BFC1-08002BE10318}
constexpr GUID kDisplayClassGuid = {
    0x4d36e968,
    0xe325,
    0x11ce,
    {0xbf, 0xc1, 0x08, 0x00, 0x2b, 0xe1, 0x03, 0x18}};

struct VddNodeInfo {
  DEVINST dev_inst = 0;
  std::wstring instance_id;
  bool disabled = false;
  bool started = false;
};

bool ContainsCaseInsensitive(const std::wstring& hay, const wchar_t* needle) {
  if (!needle || !needle[0]) return false;
  std::wstring h = hay;
  std::wstring n(needle);
  for (auto& ch : h) ch = static_cast<wchar_t>(towlower(ch));
  for (auto& ch : n) ch = static_cast<wchar_t>(towlower(ch));
  return h.find(n) != std::wstring::npos;
}

bool HasMttVddHardwareId(HDEVINFO dev_info, SP_DEVINFO_DATA* dev_data) {
  DWORD reg_type = 0;
  DWORD needed = 0;
  SetupDiGetDeviceRegistryPropertyW(dev_info, dev_data, SPDRP_HARDWAREID,
                                    &reg_type, nullptr, 0, &needed);
  if (needed == 0) return false;
  std::vector<wchar_t> buf(needed / sizeof(wchar_t) + 2, L'\0');
  if (!SetupDiGetDeviceRegistryPropertyW(
          dev_info, dev_data, SPDRP_HARDWAREID, &reg_type,
          reinterpret_cast<PBYTE>(buf.data()),
          static_cast<DWORD>(buf.size() * sizeof(wchar_t)), nullptr)) {
    return false;
  }
  const wchar_t* p = buf.data();
  while (*p != L'\0') {
    std::wstring id(p);
    if (ContainsCaseInsensitive(id, L"mttvdd")) {
      return true;
    }
    p += id.size() + 1;
  }
  return false;
}

std::vector<VddNodeInfo> FindMttVddNodes() {
  std::vector<VddNodeInfo> nodes;
  GUID guid = kDisplayClassGuid;
  HDEVINFO dev_info = SetupDiGetClassDevsW(&guid, nullptr, nullptr, 0);
  if (dev_info == INVALID_HANDLE_VALUE) return nodes;

  SP_DEVINFO_DATA dev_data = {};
  dev_data.cbSize = sizeof(dev_data);
  for (DWORD idx = 0; SetupDiEnumDeviceInfo(dev_info, idx, &dev_data); ++idx) {
    if (!HasMttVddHardwareId(dev_info, &dev_data)) continue;

    VddNodeInfo info;
    info.dev_inst = dev_data.DevInst;

    wchar_t id_buf[512] = {};
    if (SetupDiGetDeviceInstanceIdW(dev_info, &dev_data, id_buf,
                                    static_cast<DWORD>(std::size(id_buf)),
                                    nullptr)) {
      info.instance_id = id_buf;
    }

    ULONG status = 0;
    ULONG problem = 0;
    if (CM_Get_DevNode_Status(&status, &problem, dev_data.DevInst, 0) ==
        CR_SUCCESS) {
      info.disabled = (problem == CM_PROB_DISABLED);
      info.started = (status & DN_STARTED) != 0 && !info.disabled;
    }
    nodes.push_back(std::move(info));
  }

  SetupDiDestroyDeviceInfoList(dev_info);
  return nodes;
}

bool EnableVddNode() {
  auto nodes = FindMttVddNodes();
  if (nodes.empty()) return false;
  // Keep only the first node enabled to avoid duplicate virtual monitors.
  CONFIGRET cr = CM_Enable_DevNode(nodes[0].dev_inst, 0);
  return cr == CR_SUCCESS;
}

bool DisableAllVddNodes() {
  auto nodes = FindMttVddNodes();
  if (nodes.empty()) return true;
  bool ok = true;
  for (const auto& node : nodes) {
    // Persist the disabled state across reboots; without CM_DISABLE_PERSIST
    // Windows automatically re-enables Root\MttVDD on the next boot.
    CONFIGRET cr = CM_Disable_DevNode(
        node.dev_inst, CM_DISABLE_UI_NOT_OK | CM_DISABLE_PERSIST);
    if (cr == CR_INVALID_FLAG) {
      cr = CM_Disable_DevNode(node.dev_inst, CM_DISABLE_UI_NOT_OK);
    }
    if (cr != CR_SUCCESS) ok = false;
  }
  return ok;
}

bool VerifyAndTrustCatalogCert(const std::wstring& cat_path) {
  // 1. Verify Authenticode signature on the driver catalog via WinVerifyTrust.
  WINTRUST_FILE_INFO file_info = {};
  file_info.cbStruct = sizeof(file_info);
  file_info.pcwszFilePath = cat_path.c_str();

  WINTRUST_DATA wt_data = {};
  wt_data.cbStruct = sizeof(wt_data);
  wt_data.dwUIChoice = WTD_UI_NONE;
  wt_data.fdwRevocationChecks = WTD_REVOKE_NONE;
  wt_data.dwUnionChoice = WTD_CHOICE_FILE;
  wt_data.pFile = &file_info;
  wt_data.dwStateAction = WTD_STATEACTION_VERIFY;
  wt_data.dwProvFlags = WTD_CACHE_ONLY_URL_RETRIEVAL;

  GUID action = WINTRUST_ACTION_GENERIC_VERIFY_V2;
  LONG trust = WinVerifyTrust(nullptr, &action, &wt_data);
  wt_data.dwStateAction = WTD_STATEACTION_CLOSE;
  WinVerifyTrust(nullptr, &action, &wt_data);
  if (trust != ERROR_SUCCESS) {
    return false;
  }

  // 2. Extract the publisher certificate and add it to TrustedPublisher so
  //    unattended PnP installation succeeds without interactive prompts.
  HCERTSTORE msg_store = nullptr;
  HCRYPTMSG crypt_msg = nullptr;
  DWORD encoding = 0;
  DWORD content_type = 0;
  DWORD format_type = 0;
  if (!CryptQueryObject(CERT_QUERY_OBJECT_FILE, cat_path.c_str(),
                        CERT_QUERY_CONTENT_FLAG_PKCS7_SIGNED_EMBED,
                        CERT_QUERY_FORMAT_FLAG_BINARY, 0, &encoding,
                        &content_type, &format_type, &msg_store, &crypt_msg,
                        nullptr)) {
    return false;
  }

  bool added = false;
  DWORD signer_size = 0;
  if (CryptMsgGetParam(crypt_msg, CMSG_SIGNER_INFO_PARAM, 0, nullptr,
                       &signer_size) &&
      signer_size > 0) {
    std::vector<BYTE> signer_buf(signer_size);
    if (CryptMsgGetParam(crypt_msg, CMSG_SIGNER_INFO_PARAM, 0,
                         signer_buf.data(), &signer_size)) {
      const auto* signer =
          reinterpret_cast<const CMSG_SIGNER_INFO*>(signer_buf.data());
      CERT_INFO cert_info = {};
      cert_info.Issuer = signer->Issuer;
      cert_info.SerialNumber = signer->SerialNumber;
      PCCERT_CONTEXT cert = CertFindCertificateInStore(
          msg_store, X509_ASN_ENCODING | PKCS_7_ASN_ENCODING, 0,
          CERT_FIND_SUBJECT_CERT, &cert_info, nullptr);
      if (cert) {
        HCERTSTORE pub_store = CertOpenStore(
            CERT_STORE_PROV_SYSTEM_W, 0, 0,
            CERT_SYSTEM_STORE_LOCAL_MACHINE | CERT_STORE_OPEN_EXISTING_FLAG,
            L"TrustedPublisher");
        if (pub_store) {
          if (CertAddCertificateContextToStore(
                  pub_store, cert, CERT_STORE_ADD_REPLACE_EXISTING, nullptr)) {
            added = true;
          }
          CertCloseStore(pub_store, 0);
        }
        CertFreeCertificateContext(cert);
      }
    }
  }

  if (crypt_msg) CryptMsgClose(crypt_msg);
  if (msg_store) CertCloseStore(msg_store, 0);
  return added;
}

bool CopyDriverFiles(const std::wstring& src_dir) {
  CreateDirectoryW(kVddDir, nullptr);
  const wchar_t* files[] = {L"MttVDD.inf", L"MttVDD.dll", L"mttvdd.cat",
                            L"vdd_settings.xml"};
  for (const wchar_t* name : files) {
    std::wstring src = src_dir;
    if (!src.empty() && src.back() != L'\\' && src.back() != L'/') {
      src += L'\\';
    }
    src += name;
    std::wstring dst = std::wstring(kVddDir) + L"\\" + name;
    if (_wcsicmp(src.c_str(), dst.c_str()) == 0) continue;
    if (!CopyFileW(src.c_str(), dst.c_str(), FALSE)) {
      return false;
    }
  }
  return true;
}

bool RemoveExtraVddNodes(bool remove_all) {
  GUID guid = kDisplayClassGuid;
  HDEVINFO dev_info = SetupDiGetClassDevsW(&guid, nullptr, nullptr, 0);
  if (dev_info == INVALID_HANDLE_VALUE) return false;

  bool kept_one = false;
  SP_DEVINFO_DATA dev_data = {};
  dev_data.cbSize = sizeof(dev_data);
  for (DWORD idx = 0; SetupDiEnumDeviceInfo(dev_info, idx, &dev_data); ++idx) {
    if (!HasMttVddHardwareId(dev_info, &dev_data)) continue;
    if (!remove_all && !kept_one) {
      kept_one = true;
      continue;
    }
    SetupDiCallClassInstaller(DIF_REMOVE, dev_info, &dev_data);
  }
  SetupDiDestroyDeviceInfoList(dev_info);
  return true;
}

bool InstallOrUpdateVddDevice(const std::wstring& inf_path) {
  // Stage driver package in Windows Driver Store.
  wchar_t dest_inf[MAX_PATH] = {};
  SetupCopyOEMInfW(inf_path.c_str(), kVddDir, SPOST_PATH, 0, dest_inf, MAX_PATH,
                   nullptr, nullptr);

  auto existing = FindMttVddNodes();
  if (existing.empty()) {
    GUID guid = kDisplayClassGuid;
    HDEVINFO dev_info = SetupDiCreateDeviceInfoList(&guid, nullptr);
    if (dev_info == INVALID_HANDLE_VALUE) return false;

    SP_DEVINFO_DATA dev_data = {};
    dev_data.cbSize = sizeof(dev_data);
    bool ok = false;
    if (SetupDiCreateDeviceInfoW(dev_info, L"Display", &guid,
                                 L"Virtual Display Driver", nullptr,
                                 DICD_GENERATE_ID, &dev_data)) {
      // Multi-SZ hardware ID: "Root\MttVDD\0\0"
      std::wstring hwid(kVddHardwareId);
      hwid.push_back(L'\0');
      hwid.push_back(L'\0');
      if (SetupDiSetDeviceRegistryPropertyW(
              dev_info, &dev_data, SPDRP_HARDWAREID,
              reinterpret_cast<const BYTE*>(hwid.data()),
              static_cast<DWORD>(hwid.size() * sizeof(wchar_t))) &&
          SetupDiCallClassInstaller(DIF_REGISTERDEVICE, dev_info, &dev_data)) {
        ok = true;
      }
    }
    SetupDiDestroyDeviceInfoList(dev_info);
    if (!ok) return false;
  }

  BOOL reboot = FALSE;
  if (!UpdateDriverForPlugAndPlayDevicesW(nullptr, kVddHardwareId,
                                          inf_path.c_str(), INSTALLFLAG_FORCE,
                                          &reboot)) {
    return false;
  }

  // Deduplicate if multiple Root\MttVDD nodes somehow exist.
  RemoveExtraVddNodes(/*remove_all=*/false);
  return true;
}

std::wstring GetSelfExePath() {
  wchar_t buf[MAX_PATH] = {};
  DWORD len = GetModuleFileNameW(nullptr, buf, MAX_PATH);
  return std::wstring(buf, len);
}

bool StopAndDeleteService() {
  SC_HANDLE scm = OpenSCManagerW(nullptr, nullptr, SC_MANAGER_ALL_ACCESS);
  if (!scm) return false;

  SC_HANDLE svc = OpenServiceW(scm, kServiceName, SERVICE_ALL_ACCESS);
  if (svc) {
    SERVICE_STATUS status = {};
    ControlService(svc, SERVICE_CONTROL_STOP, &status);
    for (int i = 0; i < 30; ++i) {
      if (!QueryServiceStatus(svc, &status) ||
          status.dwCurrentState == SERVICE_STOPPED) {
        break;
      }
      Sleep(100);
    }
    DeleteService(svc);
    CloseServiceHandle(svc);
  }

  CloseServiceHandle(scm);
  return true;
}

void StopServiceIfRunning(SC_HANDLE svc) {
  if (!svc) return;
  SERVICE_STATUS status = {};
  if (!QueryServiceStatus(svc, &status) ||
      status.dwCurrentState == SERVICE_STOPPED) {
    return;
  }
  ControlService(svc, SERVICE_CONTROL_STOP, &status);
  for (int i = 0; i < 40; ++i) {
    if (!QueryServiceStatus(svc, &status) ||
        status.dwCurrentState == SERVICE_STOPPED) {
      break;
    }
    Sleep(100);
  }
}

bool InstallAndStartService() {
  const std::wstring self_exe = GetSelfExePath();
  if (self_exe.empty()) return false;

  SC_HANDLE scm = OpenSCManagerW(nullptr, nullptr, SC_MANAGER_ALL_ACCESS);
  if (!scm) return false;

  SC_HANDLE svc = OpenServiceW(scm, kServiceName, SERVICE_ALL_ACCESS);
  if (svc) {
    StopServiceIfRunning(svc);
  }

  // A SYSTEM service never executes binaries from an ordinary user's folder.
  // The adjacent worker and helper must both stage successfully; no fallback.
  std::wstring service_exe;
  const DWORD stage_error = bao_screen::StageSecureCaptureServiceBinaries(
      self_exe, &service_exe);
  if (stage_error != ERROR_SUCCESS) {
    if (svc) CloseServiceHandle(svc);
    CloseServiceHandle(scm);
    SetLastError(stage_error);
    return false;
  }
  const std::wstring bin_path = L"\"" + service_exe + L"\" --service";

  if (svc) {
    if (!ChangeServiceConfigW(svc, SERVICE_WIN32_OWN_PROCESS, SERVICE_AUTO_START,
                              SERVICE_ERROR_NORMAL, bin_path.c_str(), nullptr,
                              nullptr, nullptr, L"LocalSystem", nullptr,
                              kServiceDisplayName)) {
      CloseServiceHandle(svc);
      CloseServiceHandle(scm);
      return false;
    }
  } else {
    svc = CreateServiceW(scm, kServiceName, kServiceDisplayName,
                         SERVICE_ALL_ACCESS, SERVICE_WIN32_OWN_PROCESS,
                         SERVICE_AUTO_START, SERVICE_ERROR_NORMAL,
                         bin_path.c_str(), nullptr, nullptr, nullptr,
                         L"LocalSystem", nullptr);
  }

  if (!svc) {
    CloseServiceHandle(scm);
    return false;
  }

  SERVICE_DESCRIPTIONW desc = {};
  desc.lpDescription = const_cast<LPWSTR>(kServiceDescription);
  ChangeServiceConfig2W(svc, SERVICE_CONFIG_DESCRIPTION, &desc);

  // Start the service cleanly with the newly staged binary.
  SERVICE_STATUS status = {};
  bool running = QueryServiceStatus(svc, &status) &&
                 status.dwCurrentState == SERVICE_RUNNING;
  if (!running) {
    if (StartServiceW(svc, 0, nullptr) ||
        GetLastError() == ERROR_SERVICE_ALREADY_RUNNING) {
      for (int i = 0; i < 40; ++i) {
        if (QueryServiceStatus(svc, &status) &&
            status.dwCurrentState == SERVICE_RUNNING) {
          running = true;
          break;
        }
        Sleep(100);
      }
    }
  }

  CloseServiceHandle(svc);
  CloseServiceHandle(scm);
  return running;
}

int RunInstall(const std::wstring& src_dir) {
  std::wstring cat_path = src_dir;
  if (!cat_path.empty() && cat_path.back() != L'\\' &&
      cat_path.back() != L'/') {
    cat_path += L'\\';
  }
  cat_path += kVddCatName;

  if (!VerifyAndTrustCatalogCert(cat_path)) {
    return 10;
  }
  // Disable any running instance before overwriting driver files.
  if (!FindMttVddNodes().empty()) {
    DisableAllVddNodes();
    Sleep(300);
  }
  if (!CopyDriverFiles(src_dir)) {
    return 11;
  }
  const std::wstring inf_path = std::wstring(kVddDir) + L"\\" + kVddInfName;
  if (!InstallOrUpdateVddDevice(inf_path)) {
    return 12;
  }
  // Start disabled by default so physical-display users never get a ghost
  // secondary monitor; BaoCode enables it on demand when 0 displays exist.
  DisableAllVddNodes();

  if (!InstallAndStartService()) {
    return 13;
  }
  return 0;
}

int RunUninstall() {
  StopAndDeleteService();
  DisableAllVddNodes();
  RemoveExtraVddNodes(/*remove_all=*/true);

  const wchar_t* files[] = {L"MttVDD.inf", L"MttVDD.dll", L"mttvdd.cat",
                            L"vdd_settings.xml", L"baocode-vdd-helper.exe"};
  for (const wchar_t* name : files) {
    std::wstring p = std::wstring(kVddDir) + L"\\" + name;
    DeleteFileW(p.c_str());
  }
  RemoveDirectoryW(kVddDir);
  bao_screen::RemoveSecureCaptureServiceFiles();
  return 0;
}

// ============================================================================
// Windows Service implementation (--service)
// ============================================================================

SERVICE_STATUS_HANDLE g_status_handle = nullptr;
SERVICE_STATUS g_service_status = {};
HANDLE g_stop_event = nullptr;
std::mutex g_owner_mu;
DWORD g_owner_pid = 0;
HANDLE g_owner_proc = nullptr;
HANDLE g_owner_changed_event = nullptr;

void ReportServiceState(DWORD state, DWORD exit_code = NO_ERROR,
                        DWORD wait_hint = 0) {
  if (!g_status_handle) return;
  g_service_status.dwServiceType = SERVICE_WIN32_OWN_PROCESS;
  g_service_status.dwCurrentState = state;
  g_service_status.dwWin32ExitCode = exit_code;
  g_service_status.dwWaitHint = wait_hint;
  g_service_status.dwControlsAccepted =
      (state == SERVICE_RUNNING)
          ? (SERVICE_ACCEPT_STOP | SERVICE_ACCEPT_SHUTDOWN)
          : 0;
  SetServiceStatus(g_status_handle, &g_service_status);
}

void ClearOwnerLocked() {
  g_owner_pid = 0;
  if (g_owner_proc) {
    CloseHandle(g_owner_proc);
    g_owner_proc = nullptr;
  }
}

void SetOwnerPid(DWORD pid) {
  std::lock_guard<std::mutex> lk(g_owner_mu);
  ClearOwnerLocked();
  if (pid != 0) {
    HANDLE h = OpenProcess(SYNCHRONIZE, FALSE, pid);
    if (h) {
      g_owner_pid = pid;
      g_owner_proc = h;
    }
  }
  if (g_owner_changed_event) {
    SetEvent(g_owner_changed_event);
  }
}

void OwnerWatchdogLoop() {
  while (true) {
    HANDLE proc = nullptr;
    {
      std::lock_guard<std::mutex> lk(g_owner_mu);
      if (g_owner_proc) {
        DuplicateHandle(GetCurrentProcess(), g_owner_proc, GetCurrentProcess(),
                        &proc, SYNCHRONIZE, FALSE, 0);
      }
    }

    HANDLE handles[3] = {g_stop_event, g_owner_changed_event, proc};
    DWORD count = proc ? 3 : 2;
    DWORD wr = WaitForMultipleObjects(count, handles, FALSE, INFINITE);
    if (proc) CloseHandle(proc);

    if (wr == WAIT_OBJECT_0) {
      // Service stopping: disable virtual display if we own it.
      bool owned = false;
      {
        std::lock_guard<std::mutex> lk(g_owner_mu);
        owned = (g_owner_pid != 0);
        ClearOwnerLocked();
      }
      if (owned) {
        DisableAllVddNodes();
      }
      break;
    }
    if (wr == WAIT_OBJECT_0 + 1) {
      // Owner changed; loop to wait on new handle.
      continue;
    }
    if (proc && wr == WAIT_OBJECT_0 + 2) {
      // The client process that enabled the virtual display exited or crashed.
      bool should_disable = false;
      {
        std::lock_guard<std::mutex> lk(g_owner_mu);
        if (g_owner_pid != 0) {
          ClearOwnerLocked();
          should_disable = true;
        }
      }
      if (should_disable) {
        DisableAllVddNodes();
      }
    }
  }
}

// If the BaoCode client is running inside a disconnected RDP session (e.g. the
// user closed their RDP window on a headless PC), enabling the virtual display
// attaches the monitor to the console session while the user's session stays
// detached. Reattach that disconnected session to the console when no other
// user is logged in on the console.
void ReattachDisconnectedSessionToConsole(DWORD client_pid) {
  if (client_pid == 0) return;

  DWORD client_session = 0;
  if (!ProcessIdToSessionId(client_pid, &client_session) ||
      client_session == 0) {
    return;
  }

  LPWSTR state_buf = nullptr;
  DWORD state_bytes = 0;
  if (!WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, client_session,
                                   WTSConnectState, &state_buf, &state_bytes) ||
      !state_buf || state_bytes < sizeof(WTS_CONNECTSTATE_CLASS)) {
    if (state_buf) WTSFreeMemory(state_buf);
    return;
  }
  const auto state =
      *reinterpret_cast<const WTS_CONNECTSTATE_CLASS*>(state_buf);
  WTSFreeMemory(state_buf);
  if (state != WTSDisconnected) return;

  const DWORD console_session = WTSGetActiveConsoleSessionId();
  if (console_session == 0xFFFFFFFF || console_session == client_session) {
    return;
  }

  // Never evict another logged-in user from the active console.
  LPWSTR user_buf = nullptr;
  DWORD user_bytes = 0;
  if (WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, console_session,
                                  WTSUserName, &user_buf, &user_bytes) &&
      user_buf) {
    const bool console_occupied = (user_buf[0] != L'\0');
    WTSFreeMemory(user_buf);
    if (console_occupied) return;
  }

  // Wait briefly for the newly enabled MttVDD node to finish starting before
  // switching the session onto console.
  Sleep(250);
  wchar_t empty_pw[1] = {L'\0'};
  WTSConnectSessionW(client_session, console_session, empty_pw, TRUE);
}

std::string HandlePipeCommand(const std::string& cmd, DWORD client_pid) {
  if (cmd == "STATUS") {
    auto nodes = FindMttVddNodes();
    const bool installed = !nodes.empty();
    const bool enabled = installed && !nodes[0].disabled;
    const bool started = installed && nodes[0].started;
    return std::string("OK installed=") + (installed ? "1" : "0") +
           " enabled=" + (enabled ? "1" : "0") +
           " started=" + (started ? "1" : "0") + "\n";
  }
  if (cmd == "ENABLE") {
    if (EnableVddNode()) {
      SetOwnerPid(client_pid);
      ReattachDisconnectedSessionToConsole(client_pid);
      return "OK enabled=1\n";
    }
    return "ERR enable_failed\n";
  }
  if (cmd == "DISABLE") {
    SetOwnerPid(0);
    if (DisableAllVddNodes()) {
      return "OK enabled=0\n";
    }
    return "ERR disable_failed\n";
  }
  return "ERR unknown_command\n";
}

DWORD WINAPI ServiceCtrlHandler(DWORD ctrl, DWORD /*event_type*/,
                                LPVOID /*event_data*/, LPVOID /*ctx*/) {
  if (ctrl == SERVICE_CONTROL_STOP || ctrl == SERVICE_CONTROL_SHUTDOWN) {
    ReportServiceState(SERVICE_STOP_PENDING, NO_ERROR, 3000);
    if (g_stop_event) SetEvent(g_stop_event);
    return NO_ERROR;
  }
  return ERROR_CALL_NOT_IMPLEMENTED;
}

void WINAPI ServiceMain(DWORD /*argc*/, LPWSTR* /*argv*/) {
  g_status_handle =
      RegisterServiceCtrlHandlerExW(kServiceName, ServiceCtrlHandler, nullptr);
  if (!g_status_handle) return;

  ReportServiceState(SERVICE_START_PENDING, NO_ERROR, 3000);

  g_stop_event = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  g_owner_changed_event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
  if (!g_stop_event || !g_owner_changed_event) {
    ReportServiceState(SERVICE_STOPPED, GetLastError());
    return;
  }

  // Allow local authenticated users (AU), LocalSystem (SY), and local
  // Administrators (BA) to talk to the control pipe; reject remote clients.
  SECURITY_ATTRIBUTES sa = {};
  sa.nLength = sizeof(sa);
  sa.bInheritHandle = FALSE;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
          L"D:(A;;GRGW;;;AU)(A;;GA;;;SY)(A;;GA;;;BA)", SDDL_REVISION_1,
          &sa.lpSecurityDescriptor, nullptr)) {
    ReportServiceState(SERVICE_STOPPED, GetLastError());
    return;
  }

  // Never leave a ghost virtual monitor enabled across reboots, crashes, or
  // upgrades from an older helper that disabled without CM_DISABLE_PERSIST.
  DisableAllVddNodes();

  std::thread watchdog(OwnerWatchdogLoop);
  std::thread capture_broker(bao_screen::RunSecureCaptureBroker, g_stop_event);
  ReportServiceState(SERVICE_RUNNING);

  while (WaitForSingleObject(g_stop_event, 0) != WAIT_OBJECT_0) {
    HANDLE pipe = CreateNamedPipeW(
        kPipeName, PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED,
        PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE | PIPE_WAIT |
            PIPE_REJECT_REMOTE_CLIENTS,
        PIPE_UNLIMITED_INSTANCES, 512, 512, 0, &sa);
    if (pipe == INVALID_HANDLE_VALUE) {
      Sleep(200);
      continue;
    }

    OVERLAPPED ov = {};
    ov.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    BOOL connected = ConnectNamedPipe(pipe, &ov);
    bool ready = false;
    if (connected) {
      ready = true;
    } else {
      DWORD err = GetLastError();
      if (err == ERROR_PIPE_CONNECTED) {
        ready = true;
      } else if (err == ERROR_IO_PENDING) {
        HANDLE waits[2] = {g_stop_event, ov.hEvent};
        DWORD wr = WaitForMultipleObjects(2, waits, FALSE, INFINITE);
        if (wr == WAIT_OBJECT_0 + 1) {
          DWORD dummy = 0;
          ready = GetOverlappedResult(pipe, &ov, &dummy, FALSE) != FALSE;
        } else {
          CancelIoEx(pipe, &ov);
        }
      }
    }
    if (ov.hEvent) CloseHandle(ov.hEvent);

    if (ready) {
      DWORD client_pid = 0;
      GetNamedPipeClientProcessId(pipe, &client_pid);

      char req[128] = {};
      DWORD read_bytes = 0;
      OVERLAPPED rov = {};
      rov.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
      BOOL ok = ReadFile(pipe, req, sizeof(req) - 1, &read_bytes, &rov);
      if (!ok && GetLastError() == ERROR_IO_PENDING) {
        HANDLE waits[2] = {g_stop_event, rov.hEvent};
        if (WaitForMultipleObjects(2, waits, FALSE, 2000) ==
            WAIT_OBJECT_0 + 1) {
          ok = GetOverlappedResult(pipe, &rov, &read_bytes, FALSE);
        } else {
          CancelIoEx(pipe, &rov);
        }
      }
      if (rov.hEvent) CloseHandle(rov.hEvent);

      if (ok && read_bytes > 0) {
        std::string cmd(req, read_bytes);
        while (!cmd.empty() && (cmd.back() == '\r' || cmd.back() == '\n' ||
                                cmd.back() == ' ')) {
          cmd.pop_back();
        }
        std::string resp = HandlePipeCommand(cmd, client_pid);
        DWORD written = 0;
        OVERLAPPED wov = {};
        wov.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
        BOOL wok = WriteFile(pipe, resp.data(),
                             static_cast<DWORD>(resp.size()), &written, &wov);
        if (!wok && GetLastError() == ERROR_IO_PENDING) {
          if (WaitForSingleObject(wov.hEvent, 2000) == WAIT_OBJECT_0) {
            GetOverlappedResult(pipe, &wov, &written, FALSE);
          } else {
            CancelIoEx(pipe, &wov);
          }
        }
        if (wov.hEvent) CloseHandle(wov.hEvent);
        FlushFileBuffers(pipe);
      }
      DisconnectNamedPipe(pipe);
    }
    CloseHandle(pipe);
  }

  if (capture_broker.joinable()) capture_broker.join();
  if (watchdog.joinable()) watchdog.join();
  LocalFree(sa.lpSecurityDescriptor);
  CloseHandle(g_owner_changed_event);
  CloseHandle(g_stop_event);
  g_owner_changed_event = nullptr;
  g_stop_event = nullptr;
  ReportServiceState(SERVICE_STOPPED);
}

int RunService() {
  SERVICE_TABLE_ENTRYW table[] = {
      {const_cast<LPWSTR>(kServiceName), ServiceMain},
      {nullptr, nullptr},
  };
  return StartServiceCtrlDispatcherW(table) ? 0 : 1;
}

}  // namespace

int wmain(int argc, wchar_t* argv[]) {
  if (argc >= 2) {
    std::wstring mode(argv[1]);
    if (mode == L"--service") {
      return RunService();
    }
    if (mode == L"--install" && argc >= 3) {
      return RunInstall(argv[2]);
    }
    if (mode == L"--uninstall") {
      return RunUninstall();
    }
    if (mode == L"--authorize-capture" && argc == 3) {
      const DWORD error = bao_screen::AuthorizeSecureCaptureHost(argv[2]);
      if (error != ERROR_SUCCESS) {
        fwprintf(stderr, L"Secure capture authorization failed: %lu\n", error);
        return 30;
      }
      if (!InstallAndStartService()) {
        fwprintf(stderr, L"Secure capture service installation failed: %lu\n",
                 GetLastError());
        return 31;
      }
      return 0;
    }
  }
  return 2;
}
