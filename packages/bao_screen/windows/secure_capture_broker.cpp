#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include "secure_capture_broker.h"
#include "secure_capture_protocol.h"

#include <aclapi.h>
#include <bcrypt.h>
#include <rpc.h>
#include <sddl.h>
#include <userenv.h>
#include <wtsapi32.h>

#include <algorithm>
#include <array>
#include <cstddef>
#include <cstring>
#include <cwchar>
#include <memory>
#include <iterator>
#include <utility>
#include <vector>

namespace bao_screen {
namespace {

constexpr wchar_t kApprovalFile[] = L"capture-authorization.bin";
constexpr DWORD kApprovalMagic = 0x31414342;
constexpr size_t kPathCapacity = 32768;
constexpr size_t kSidCapacity = 184;

class Handle {
 public:
  explicit Handle(HANDLE value = nullptr) : value_(value) {}
  ~Handle() { reset(); }
  Handle(const Handle&) = delete;
  Handle& operator=(const Handle&) = delete;
  Handle(Handle&& other) noexcept : value_(other.release()) {}
  Handle& operator=(Handle&& other) noexcept {
    if (this != &other) reset(other.release());
    return *this;
  }
  HANDLE get() const { return value_; }
  explicit operator bool() const {
    return value_ && value_ != INVALID_HANDLE_VALUE;
  }
  HANDLE release() { HANDLE result = value_; value_ = nullptr; return result; }
  void reset(HANDLE value = nullptr) {
    if (*this) CloseHandle(value_);
    value_ = value;
  }
 private:
  HANDLE value_;
};

struct Approval {
  DWORD magic = kApprovalMagic;
  DWORD version = kSecureCaptureVersion;
  wchar_t sid[kSidCapacity] = {};
  wchar_t path[kPathCapacity] = {};
  UCHAR sha256[32] = {};
};

struct Identity {
  std::wstring sid;
  std::wstring logon_sid;
  LUID logon = {};
  DWORD session = 0;
};

struct Caller {
  DWORD pid = 0;
  Identity identity;
  Handle process;
  Handle image;
};

struct Worker {
  DWORD host_pid = 0;
  DWORD session = 0;
  std::wstring frame_pipe;
  Handle owner;
  Handle host_image;
  Handle process;
  Handle worker_image;
  Handle job;
};

DWORD ErrorOr(DWORD fallback) {
  const DWORD error = GetLastError();
  return error == ERROR_SUCCESS ? fallback : error;
}

std::wstring ServiceDirectory() {
  wchar_t windows[MAX_PATH] = {};
  const UINT length = GetSystemWindowsDirectoryW(windows, MAX_PATH);
  if (!length || length >= MAX_PATH) return {};
  return std::wstring(windows, length) + L"\\System32\\" +
         kSecureCaptureServiceDirectory;
}

bool IsAdministrator() {
  Handle token;
  HANDLE raw = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &raw)) return false;
  token.reset(raw);
  TOKEN_ELEVATION elevation = {};
  DWORD size = 0;
  if (!GetTokenInformation(token.get(), TokenElevation, &elevation,
                           sizeof(elevation), &size) ||
      !elevation.TokenIsElevated) {
    SetLastError(ERROR_ELEVATION_REQUIRED);
    return false;
  }
  BYTE sid[SECURITY_MAX_SID_SIZE] = {};
  DWORD sid_size = sizeof(sid);
  BOOL member = FALSE;
  if (!CreateWellKnownSid(WinBuiltinAdministratorsSid, nullptr, sid, &sid_size) ||
      !CheckTokenMembership(nullptr, sid, &member) || !member) {
    SetLastError(ERROR_ACCESS_DENIED);
    return false;
  }
  return true;
}

bool IsRegularFile(HANDLE file) {
  FILE_ATTRIBUTE_TAG_INFO info = {};
  return GetFileType(file) == FILE_TYPE_DISK &&
         GetFileInformationByHandleEx(file, FileAttributeTagInfo, &info,
                                      sizeof(info)) &&
         !(info.FileAttributes &
           (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY));
}

bool CanonicalPath(HANDLE file, std::wstring* path) {
  std::vector<wchar_t> buffer(kPathCapacity);
  const DWORD length = GetFinalPathNameByHandleW(
      file, buffer.data(), static_cast<DWORD>(buffer.size()),
      FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
  if (!length || length >= buffer.size()) return false;
  path->assign(buffer.data(), length);
  // Do not approve UNC paths, device paths or removable/network volumes.
  if (path->size() < 7 || path->compare(0, 4, L"\\\\?\\") != 0 ||
      (*path)[5] != L':' || (*path)[6] != L'\\') {
    SetLastError(ERROR_BAD_PATHNAME);
    return false;
  }
  const wchar_t root[] = {(*path)[4], L':', L'\\', L'\0'};
  if (GetDriveTypeW(root) != DRIVE_FIXED) {
    SetLastError(ERROR_BAD_PATHNAME);
    return false;
  }
  return true;
}

bool OpenImage(const std::wstring& path, Handle* image,
               std::wstring* canonical) {
  image->reset(CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                           OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, nullptr));
  if (!*image) return false;
  if (!IsRegularFile(image->get()) || !CanonicalPath(image->get(), canonical)) {
    SetLastError(ERROR_BAD_EXE_FORMAT);
    return false;
  }
  return true;
}

bool Sha256(HANDLE file, UCHAR (&digest)[32]) {
  BCRYPT_ALG_HANDLE algorithm = nullptr;
  BCRYPT_HASH_HANDLE hash = nullptr;
  if (BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM,
                                  nullptr, 0) < 0) {
    SetLastError(ERROR_GEN_FAILURE);
    return false;
  }
  DWORD object_size = 0;
  DWORD returned = 0;
  bool ok = BCryptGetProperty(algorithm, BCRYPT_OBJECT_LENGTH,
                              reinterpret_cast<PUCHAR>(&object_size),
                              sizeof(object_size), &returned, 0) >= 0;
  std::vector<UCHAR> object(ok ? object_size : 0);
  if (ok) {
    ok = BCryptCreateHash(algorithm, &hash, object.data(), object_size,
                           nullptr, 0, 0) >= 0;
  }
  LARGE_INTEGER start = {};
  if (ok) ok = SetFilePointerEx(file, start, nullptr, FILE_BEGIN) != FALSE;
  std::array<UCHAR, 65536> buffer;
  while (ok) {
    DWORD read = 0;
    if (!ReadFile(file, buffer.data(), static_cast<DWORD>(buffer.size()),
                   &read, nullptr)) {
      ok = false;
      break;
    }
    if (!read) break;
    ok = BCryptHashData(hash, buffer.data(), read, 0) >= 0;
  }
  if (ok) ok = BCryptFinishHash(hash, digest, sizeof(digest), 0) >= 0;
  if (hash) BCryptDestroyHash(hash);
  BCryptCloseAlgorithmProvider(algorithm, 0);
  if (!ok) SetLastError(ERROR_CRC);
  return ok;
}

bool Protect(HANDLE object, bool directory) {
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  const wchar_t* sddl = directory
      ? L"O:BAG:SYD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;GRGX;;;BU)"
      : L"O:BAG:SYD:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;GRGX;;;BU)";
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
          sddl, SDDL_REVISION_1, &descriptor, nullptr)) return false;
  PSID owner = nullptr;
  PACL dacl = nullptr;
  BOOL defaulted = FALSE;
  BOOL present = FALSE;
  bool ok = GetSecurityDescriptorOwner(descriptor, &owner, &defaulted) &&
            GetSecurityDescriptorDacl(descriptor, &present, &dacl, &defaulted);
  DWORD error = ERROR_INVALID_SECURITY_DESCR;
  if (ok) {
    error = SetSecurityInfo(object, SE_FILE_OBJECT,
        OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION |
            PROTECTED_DACL_SECURITY_INFORMATION,
        owner, nullptr, dacl, nullptr);
    ok = error == ERROR_SUCCESS;
  }
  LocalFree(descriptor);
  if (!ok) SetLastError(error);
  return ok;
}

bool EnsureServiceDirectory(std::wstring* directory) {
  *directory = ServiceDirectory();
  if (directory->empty()) return false;
  PSECURITY_DESCRIPTOR sd = nullptr;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
          L"O:BAG:SYD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;GRGX;;;BU)",
          SDDL_REVISION_1, &sd, nullptr)) return false;
  SECURITY_ATTRIBUTES sa = {sizeof(sa), sd, FALSE};
  const BOOL created = CreateDirectoryW(directory->c_str(), &sa);
  const DWORD error = created ? ERROR_SUCCESS : GetLastError();
  LocalFree(sd);
  if (error != ERROR_SUCCESS && error != ERROR_ALREADY_EXISTS) {
    SetLastError(error);
    return false;
  }
  Handle dir(CreateFileW(directory->c_str(), READ_CONTROL | WRITE_DAC |
                         WRITE_OWNER | FILE_READ_ATTRIBUTES,
                         FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                         OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS |
                         FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
  FILE_ATTRIBUTE_TAG_INFO info = {};
  if (!dir || !GetFileInformationByHandleEx(dir.get(), FileAttributeTagInfo,
                                           &info, sizeof(info)) ||
      !(info.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) ||
      (info.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)) {
    SetLastError(ERROR_ACCESS_DENIED);
    return false;
  }
  return Protect(dir.get(), true);
}

bool CreateProtectedFile(const std::wstring& path, Handle* file) {
  PSECURITY_DESCRIPTOR sd = nullptr;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
          L"O:BAG:SYD:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;GRGX;;;BU)",
          SDDL_REVISION_1, &sd, nullptr)) return false;
  SECURITY_ATTRIBUTES sa = {sizeof(sa), sd, FALSE};
  file->reset(CreateFileW(path.c_str(), GENERIC_WRITE | READ_CONTROL |
                          WRITE_DAC | WRITE_OWNER, 0, &sa, OPEN_ALWAYS,
                          FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT,
                          nullptr));
  const DWORD error = GetLastError();
  LocalFree(sd);
  if (!*file) { SetLastError(error); return false; }
  if (!IsRegularFile(file->get()) || !Protect(file->get(), false)) return false;
  LARGE_INTEGER start = {};
  return SetFilePointerEx(file->get(), start, nullptr, FILE_BEGIN) &&
         SetEndOfFile(file->get());
}

bool CopyProtected(const std::wstring& source, const std::wstring& destination) {
  Handle input;
  std::wstring canonical;
  if (!OpenImage(source, &input, &canonical)) return false;
  if (_wcsicmp(canonical.c_str(), (L"\\\\?\\" + destination).c_str()) == 0) {
    Handle same(CreateFileW(destination.c_str(), READ_CONTROL | WRITE_DAC |
                            WRITE_OWNER, FILE_SHARE_READ, nullptr,
                            OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
    return same && IsRegularFile(same.get()) && Protect(same.get(), false);
  }
  Handle output;
  if (!CreateProtectedFile(destination, &output)) return false;
  std::array<BYTE, 65536> buffer;
  for (;;) {
    DWORD read = 0;
    if (!ReadFile(input.get(), buffer.data(), static_cast<DWORD>(buffer.size()),
                   &read, nullptr)) return false;
    if (!read) break;
    DWORD written = 0;
    if (!WriteFile(output.get(), buffer.data(), read, &written, nullptr) ||
        written != read) return false;
  }
  return FlushFileBuffers(output.get()) != FALSE;
}

bool TokenData(HANDLE token, TOKEN_INFORMATION_CLASS kind,
               std::vector<BYTE>* bytes) {
  DWORD size = 0;
  GetTokenInformation(token, kind, nullptr, 0, &size);
  if (!size || size > 1024 * 1024) return false;
  bytes->resize(size);
  return GetTokenInformation(token, kind, bytes->data(), size, &size) != FALSE;
}

std::wstring SidString(PSID sid) {
  LPWSTR text = nullptr;
  if (!IsValidSid(sid) || !ConvertSidToStringSidW(sid, &text)) return {};
  const std::wstring result(text);
  LocalFree(text);
  return result;
}

bool ReadIdentity(HANDLE token, Identity* identity) {
  std::vector<BYTE> user;
  std::vector<BYTE> groups;
  TOKEN_STATISTICS statistics = {};
  DWORD size = 0;
  if (!TokenData(token, TokenUser, &user) ||
      !TokenData(token, TokenGroups, &groups) ||
      !GetTokenInformation(token, TokenStatistics, &statistics,
                            sizeof(statistics), &size) ||
      !GetTokenInformation(token, TokenSessionId, &identity->session,
                            sizeof(identity->session), &size)) return false;
  identity->sid = SidString(reinterpret_cast<TOKEN_USER*>(user.data())->User.Sid);
  identity->logon = statistics.AuthenticationId;
  const TOKEN_GROUPS* token_groups =
      reinterpret_cast<const TOKEN_GROUPS*>(groups.data());
  for (DWORD i = 0; i < token_groups->GroupCount; ++i) {
    const auto& group = token_groups->Groups[i];
    if ((group.Attributes & SE_GROUP_LOGON_ID) == SE_GROUP_LOGON_ID) {
      identity->logon_sid = SidString(group.Sid);
      break;
    }
  }
  return !identity->sid.empty() && !identity->logon_sid.empty();
}

bool SameIdentity(const Identity& a, const Identity& b) {
  return a.session == b.session && a.sid == b.sid &&
         a.logon_sid == b.logon_sid && a.logon.LowPart == b.logon.LowPart &&
         a.logon.HighPart == b.logon.HighPart;
}

bool ConsoleSid(std::wstring* sid) {
  const DWORD session = WTSGetActiveConsoleSessionId();
  if (!session || session == 0xffffffff) return false;
  HANDLE raw = nullptr;
  Handle token;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &raw)) return false;
  token.reset(raw);
  DWORD token_session = 0;
  DWORD size = 0;
  if (!GetTokenInformation(token.get(), TokenSessionId, &token_session,
                            sizeof(token_session), &size) ||
      token_session != session) {
    SetLastError(ERROR_CTX_WINSTATION_ACCESS_DENIED);
    return false;
  }
  LPWSTR user = nullptr;
  LPWSTR domain = nullptr;
  DWORD bytes = 0;
  if (!WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, session,
                                   WTSUserName, &user, &bytes)) return false;
  const std::wstring username(user ? user : L"");
  if (user) WTSFreeMemory(user);
  if (username.empty()) { SetLastError(ERROR_NO_SUCH_LOGON_SESSION); return false; }
  if (!WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, session,
                                   WTSDomainName, &domain, &bytes)) return false;
  const std::wstring domain_name(domain ? domain : L"");
  if (domain) WTSFreeMemory(domain);
  const std::wstring account = domain_name.empty() ? username :
                              domain_name + L"\\" + username;
  DWORD sid_size = 0;
  DWORD domain_size = 0;
  SID_NAME_USE use = SidTypeUnknown;
  LookupAccountNameW(nullptr, account.c_str(), nullptr, &sid_size, nullptr,
                     &domain_size, &use);
  if (!sid_size || sid_size > SECURITY_MAX_SID_SIZE || !domain_size) return false;
  std::vector<BYTE> sid_bytes(sid_size);
  std::vector<wchar_t> domain_buffer(domain_size);
  if (!LookupAccountNameW(nullptr, account.c_str(), sid_bytes.data(), &sid_size,
                          domain_buffer.data(), &domain_size, &use) ||
      use != SidTypeUser) return false;
  *sid = SidString(sid_bytes.data());
  return !sid->empty();
}

bool LoadApproval(Approval* approval) {
  const std::wstring directory = ServiceDirectory();
  if (directory.empty()) return false;
  Handle file(CreateFileW((directory + L"\\" + kApprovalFile).c_str(),
      GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING,
      FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
  if (!file || !IsRegularFile(file.get())) return false;
  LARGE_INTEGER size = {};
  DWORD read = 0;
  if (!GetFileSizeEx(file.get(), &size) || size.QuadPart != sizeof(*approval) ||
      !ReadFile(file.get(), approval, sizeof(*approval), &read, nullptr) ||
      read != sizeof(*approval) || approval->magic != kApprovalMagic ||
      approval->version != kSecureCaptureVersion ||
      !wmemchr(approval->sid, L'\0', kSidCapacity) ||
      !wmemchr(approval->path, L'\0', kPathCapacity) ||
      !approval->sid[0] || !approval->path[0]) return false;
  PSID sid = nullptr;
  if (!ConvertStringSidToSidW(approval->sid, &sid)) return false;
  const bool valid = IsValidSid(sid) != FALSE;
  LocalFree(sid);
  return valid;
}

bool EnablePrivilege(const wchar_t* name) {
  HANDLE raw = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY,
                         &raw)) return false;
  Handle token(raw);
  TOKEN_PRIVILEGES privileges = {};
  privileges.PrivilegeCount = 1;
  if (!LookupPrivilegeValueW(nullptr, name, &privileges.Privileges[0].Luid))
    return false;
  privileges.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
  SetLastError(ERROR_SUCCESS);
  return AdjustTokenPrivileges(token.get(), FALSE, &privileges, 0, nullptr,
                                nullptr) && GetLastError() == ERROR_SUCCESS;
}

DWORD AuthenticateCaller(HANDLE pipe, const Approval& approval, Caller* caller) {
  ULONG pid = 0;
  ULONG pipe_session = 0;
  const DWORD console = WTSGetActiveConsoleSessionId();
  if (!console || console == 0xffffffff ||
      !GetNamedPipeClientProcessId(pipe, &pid) || !pid ||
      !GetNamedPipeClientSessionId(pipe, &pipe_session) ||
      pipe_session != console) return ERROR_ACCESS_DENIED;
  caller->pid = pid;
  caller->process.reset(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION |
                                    SYNCHRONIZE, FALSE, pid));
  if (!caller->process ||
      WaitForSingleObject(caller->process.get(), 0) != WAIT_TIMEOUT)
    return ERROR_ACCESS_DENIED;
  HANDLE raw = nullptr;
  if (!OpenProcessToken(caller->process.get(), TOKEN_QUERY, &raw))
    return ERROR_ACCESS_DENIED;
  Handle token(raw);
  if (!ReadIdentity(token.get(), &caller->identity) ||
      caller->identity.session != console ||
      caller->identity.sid != approval.sid) return ERROR_ACCESS_DENIED;

  // Bind the last pipe message to the same process token and interactive logon.
  if (!ImpersonateNamedPipeClient(pipe)) return ERROR_ACCESS_DENIED;
  raw = nullptr;
  const BOOL opened = OpenThreadToken(GetCurrentThread(), TOKEN_QUERY, TRUE, &raw);
  const BOOL reverted = RevertToSelf();
  Handle peer_token(raw);
  if (!reverted) {
    // Never reuse a service thread whose caller impersonation could not end.
    ExitProcess(ERROR_ACCESS_DENIED);
  }
  Identity peer;
  if (!opened || !ReadIdentity(peer_token.get(), &peer) ||
      !SameIdentity(peer, caller->identity)) return ERROR_ACCESS_DENIED;
  raw = nullptr;
  if (!WTSQueryUserToken(console, &raw)) return ERROR_ACCESS_DENIED;
  Handle console_token(raw);
  Identity console_identity;
  if (!ReadIdentity(console_token.get(), &console_identity) ||
      !SameIdentity(console_identity, caller->identity)) return ERROR_ACCESS_DENIED;

  std::vector<wchar_t> path(kPathCapacity);
  DWORD length = static_cast<DWORD>(path.size());
  if (!QueryFullProcessImageNameW(caller->process.get(), 0, path.data(), &length))
    return ERROR_ACCESS_DENIED;
  std::wstring canonical;
  if (!OpenImage(std::wstring(path.data(), length), &caller->image, &canonical) ||
      _wcsicmp(canonical.c_str(), approval.path) != 0) return ERROR_ACCESS_DENIED;
  UCHAR digest[32] = {};
  if (!Sha256(caller->image.get(), digest) ||
      std::memcmp(digest, approval.sha256, sizeof(digest)) != 0 ||
      WaitForSingleObject(caller->process.get(), 0) != WAIT_TIMEOUT)
    return ERROR_ACCESS_DENIED;
  return ERROR_SUCCESS;
}

void StopWorker(Worker* worker) {
  if (worker->job) TerminateJobObject(worker->job.get(), ERROR_CANCELLED);
  if (worker->process) WaitForSingleObject(worker->process.get(), 1000);
  worker->job.reset();
  worker->process.reset();
  worker->worker_image.reset();
  worker->host_image.reset();
  worker->owner.reset();
}

void PruneWorkers(std::vector<Worker>* workers) {
  const DWORD console = WTSGetActiveConsoleSessionId();
  for (auto it = workers->begin(); it != workers->end();) {
    if (it->session != console ||
        WaitForSingleObject(it->owner.get(), 0) != WAIT_TIMEOUT ||
        WaitForSingleObject(it->process.get(), 0) != WAIT_TIMEOUT) {
      StopWorker(&*it);
      it = workers->erase(it);
    } else {
      ++it;
    }
  }
}

bool ValidRequest(const SecureCaptureRequest& request) {
  if (request.magic != kSecureCaptureControlMagic ||
      request.version != kSecureCaptureVersion ||
      (request.command != SecureCaptureCommand::kStart &&
       request.command != SecureCaptureCommand::kStop)) return false;
  if (request.command == SecureCaptureCommand::kStop) return true;
  if (request.max_width > kSecureCaptureMaxDimension ||
      request.max_height > kSecureCaptureMaxDimension ||
      (request.max_width && (request.max_width & 1)) ||
      (request.max_height && (request.max_height & 1)) ||
      request.frame_rate < 1 || request.frame_rate > 60 ||
      !wmemchr(request.device_name, L'\0', std::size(request.device_name)))
    return false;
  if (!request.device_name[0]) return true;
  constexpr wchar_t prefix[] = L"\\\\.\\DISPLAY";
  if (wcsncmp(request.device_name, prefix, std::size(prefix) - 1) != 0)
    return false;
  const wchar_t* digit = request.device_name + std::size(prefix) - 1;
  if (!*digit) return false;
  for (; *digit; ++digit) if (*digit < L'0' || *digit > L'9') return false;
  return true;
}

DWORD LaunchWorker(Caller* caller, const SecureCaptureRequest& request,
                   Worker* worker, SecureCaptureReply* reply) {
  const std::wstring directory = ServiceDirectory();
  if (directory.empty()) return ERROR_PATH_NOT_FOUND;
  wchar_t module[MAX_PATH] = {};
  const DWORD module_length = GetModuleFileNameW(nullptr, module, MAX_PATH);
  if (!module_length || module_length >= MAX_PATH ||
      _wcsicmp(module, (directory + L"\\" + kSecureCaptureHelperFile).c_str()) != 0)
    return ERROR_ACCESS_DENIED;
  const std::wstring executable = directory + L"\\" + kSecureCaptureWorkerFile;
  std::wstring canonical;
  if (!OpenImage(executable, &worker->worker_image, &canonical))
    return ErrorOr(ERROR_FILE_NOT_FOUND);
  if (_wcsicmp(canonical.c_str(), (L"\\\\?\\" + executable).c_str()) != 0)
    return ERROR_ACCESS_DENIED;

  UUID uuid = {};
  const RPC_STATUS uuid_status = UuidCreate(&uuid);
  if (uuid_status != RPC_S_OK && uuid_status != RPC_S_UUID_LOCAL_ONLY)
    return ERROR_GEN_FAILURE;
  RPC_WSTR uuid_text = nullptr;
  if (UuidToStringW(&uuid, &uuid_text) != RPC_S_OK) return ERROR_GEN_FAILURE;
  worker->frame_pipe = std::wstring(kSecureCaptureFramePipePrefix) +
                       reinterpret_cast<wchar_t*>(uuid_text);
  RpcStringFreeW(&uuid_text);
  const std::wstring command = L"\"" + executable + L"\" --pipe \"" +
      worker->frame_pipe + L"\" --host-pid " + std::to_wstring(caller->pid) +
      L" --session " + std::to_wstring(caller->identity.session) +
      L" --device \"" + request.device_name + L"\" --max-width " +
      std::to_wstring(request.max_width) + L" --max-height " +
      std::to_wstring(request.max_height) + L" --fps " +
      std::to_wstring(request.frame_rate);

  HANDLE raw = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY | TOKEN_DUPLICATE,
                         &raw)) return ErrorOr(ERROR_ACCESS_DENIED);
  Handle system_token(raw);
  std::vector<BYTE> user;
  if (!TokenData(system_token.get(), TokenUser, &user) ||
      !IsWellKnownSid(reinterpret_cast<TOKEN_USER*>(user.data())->User.Sid,
                       WinLocalSystemSid)) return ERROR_ACCESS_DENIED;
  raw = nullptr;
  if (!DuplicateTokenEx(system_token.get(), TOKEN_ALL_ACCESS, nullptr,
                         SecurityImpersonation, TokenPrimary, &raw))
    return ErrorOr(ERROR_ACCESS_DENIED);
  Handle primary(raw);
  DWORD session = caller->identity.session;
  if (!SetTokenInformation(primary.get(), TokenSessionId, &session,
                            sizeof(session))) return ErrorOr(ERROR_ACCESS_DENIED);
  worker->job.reset(CreateJobObjectW(nullptr, nullptr));
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits = {};
  limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE |
                                          JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION;
  if (!worker->job || !SetInformationJobObject(worker->job.get(),
      JobObjectExtendedLimitInformation, &limits, sizeof(limits)))
    return ErrorOr(ERROR_ACCESS_DENIED);
  LPVOID environment = nullptr;
  if (!CreateEnvironmentBlock(&environment, primary.get(), FALSE))
    return ErrorOr(ERROR_ENVVAR_NOT_FOUND);
  STARTUPINFOW startup = {};
  startup.cb = sizeof(startup);
  wchar_t desktop[] = L"winsta0\\default";
  startup.lpDesktop = desktop;
  PROCESS_INFORMATION process = {};
  std::vector<wchar_t> mutable_command(command.begin(), command.end());
  mutable_command.push_back(L'\0');
  const BOOL created = CreateProcessAsUserW(primary.get(), executable.c_str(),
      mutable_command.data(), nullptr, nullptr, FALSE,
      CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT | CREATE_NO_WINDOW,
      environment, directory.c_str(), &startup, &process);
  const DWORD create_error = created ? ERROR_SUCCESS : GetLastError();
  DestroyEnvironmentBlock(environment);
  if (!created) return create_error;
  worker->process.reset(process.hProcess);
  Handle thread(process.hThread);
  if (!AssignProcessToJobObject(worker->job.get(), worker->process.get())) {
    const DWORD error = ErrorOr(ERROR_ACCESS_DENIED);
    // This exact handle came from our suspended CreateProcessAsUser call.
    TerminateProcess(worker->process.get(), error);
    WaitForSingleObject(worker->process.get(), 1000);
    return error;
  }
  if (WTSGetActiveConsoleSessionId() != session ||
      WaitForSingleObject(caller->process.get(), 0) != WAIT_TIMEOUT)
    return ERROR_NO_SUCH_LOGON_SESSION;
  if (ResumeThread(thread.get()) == static_cast<DWORD>(-1))
    return ErrorOr(ERROR_GEN_FAILURE);
  worker->host_pid = caller->pid;
  worker->session = session;
  worker->owner = std::move(caller->process);
  worker->host_image = std::move(caller->image);
  reply->worker_pid = process.dwProcessId;
  wcscpy_s(reply->frame_pipe, worker->frame_pipe.c_str());
  return ERROR_SUCCESS;
}

bool PipeIo(HANDLE pipe, HANDLE stop, bool write, void* data, DWORD size,
            DWORD timeout) {
  Handle event(CreateEventW(nullptr, TRUE, FALSE, nullptr));
  if (!event) return false;
  OVERLAPPED operation = {};
  operation.hEvent = event.get();
  DWORD transferred = 0;
  BOOL ok = write ? WriteFile(pipe, data, size, &transferred, &operation)
                  : ReadFile(pipe, data, size, &transferred, &operation);
  if (!ok && GetLastError() == ERROR_IO_PENDING) {
    HANDLE waits[] = {stop, event.get()};
    if (WaitForMultipleObjects(2, waits, FALSE, timeout) != WAIT_OBJECT_0 + 1) {
      CancelIoEx(pipe, &operation);
      GetOverlappedResult(pipe, &operation, &transferred, TRUE);
      return false;
    }
    ok = GetOverlappedResult(pipe, &operation, &transferred, FALSE);
  }
  return ok && transferred == size;
}

bool Accept(HANDLE pipe, HANDLE stop, std::vector<Worker>* workers) {
  Handle event(CreateEventW(nullptr, TRUE, FALSE, nullptr));
  if (!event) return false;
  OVERLAPPED operation = {};
  operation.hEvent = event.get();
  if (ConnectNamedPipe(pipe, &operation)) return true;
  const DWORD error = GetLastError();
  if (error == ERROR_PIPE_CONNECTED) return true;
  if (error != ERROR_IO_PENDING) return false;
  HANDLE waits[] = {stop, event.get()};
  for (;;) {
    PruneWorkers(workers);
    const DWORD wait = WaitForMultipleObjects(2, waits, FALSE, 250);
    if (wait == WAIT_OBJECT_0 + 1) {
      DWORD unused = 0;
      return GetOverlappedResult(pipe, &operation, &unused, FALSE) != FALSE;
    }
    if (wait != WAIT_TIMEOUT) {
      CancelIoEx(pipe, &operation);
      DWORD unused = 0;
      GetOverlappedResult(pipe, &operation, &unused, TRUE);
      return false;
    }
  }
}

}  // namespace

DWORD AuthorizeSecureCaptureHost(const std::wstring& host_exe) {
  if (!IsAdministrator()) return ErrorOr(ERROR_ELEVATION_REQUIRED);
  auto approval = std::make_unique<Approval>();
  Handle image;
  std::wstring canonical;
  std::wstring sid;
  if (!OpenImage(host_exe, &image, &canonical) ||
      canonical.size() < 4 ||
      _wcsicmp(canonical.c_str() + canonical.size() - 4, L".exe") != 0)
    return ErrorOr(ERROR_BAD_EXE_FORMAT);
  if (!ConsoleSid(&sid)) return ErrorOr(ERROR_NO_SUCH_LOGON_SESSION);
  if (sid.size() >= std::size(approval->sid) ||
      canonical.size() >= std::size(approval->path)) return ERROR_FILENAME_EXCED_RANGE;
  wcscpy_s(approval->sid, sid.c_str());
  wcscpy_s(approval->path, canonical.c_str());
  if (!Sha256(image.get(), approval->sha256)) return ErrorOr(ERROR_CRC);
  std::wstring directory;
  if (!EnsureServiceDirectory(&directory)) return ErrorOr(ERROR_ACCESS_DENIED);
  Handle file;
  if (!CreateProtectedFile(directory + L"\\" + kApprovalFile, &file))
    return ErrorOr(ERROR_ACCESS_DENIED);
  DWORD written = 0;
  if (!WriteFile(file.get(), approval.get(), sizeof(*approval), &written,
                   nullptr) || written != sizeof(*approval) ||
      !FlushFileBuffers(file.get())) return ErrorOr(ERROR_WRITE_FAULT);
  return ERROR_SUCCESS;
}

DWORD StageSecureCaptureServiceBinaries(const std::wstring& source_helper,
                                        std::wstring* staged_helper) {
  if (!staged_helper) return ERROR_INVALID_PARAMETER;
  if (!IsAdministrator()) return ErrorOr(ERROR_ELEVATION_REQUIRED);
  const size_t slash = source_helper.find_last_of(L"\\/");
  if (slash == std::wstring::npos) return ERROR_BAD_PATHNAME;
  const std::wstring source_worker = source_helper.substr(0, slash + 1) +
                                     kSecureCaptureWorkerFile;
  std::wstring directory;
  if (!EnsureServiceDirectory(&directory)) return ErrorOr(ERROR_ACCESS_DENIED);
  const std::wstring destination = directory + L"\\" + kSecureCaptureHelperFile;
  if (!CopyProtected(source_worker, directory + L"\\" + kSecureCaptureWorkerFile) ||
      !CopyProtected(source_helper, destination)) return ErrorOr(ERROR_WRITE_FAULT);
  *staged_helper = destination;
  return ERROR_SUCCESS;
}

void RemoveSecureCaptureServiceFiles() {
  if (!IsAdministrator()) return;
  const std::wstring directory = ServiceDirectory();
  if (directory.empty()) return;
  for (const wchar_t* name : {kApprovalFile, kSecureCaptureWorkerFile,
                              kSecureCaptureHelperFile}) {
    DeleteFileW((directory + L"\\" + name).c_str());
  }
  RemoveDirectoryW(directory.c_str());
}

void RunSecureCaptureBroker(HANDLE stop_event) {
  auto approval = std::make_unique<Approval>();
  if (!LoadApproval(approval.get())) return;
  if (!EnablePrivilege(SE_TCB_NAME) || !EnablePrivilege(SE_ASSIGNPRIMARYTOKEN_NAME) ||
      !EnablePrivilege(SE_INCREASE_QUOTA_NAME)) return;
  const std::wstring sddl = L"D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GRGW;;;" +
                            std::wstring(approval->sid) + L")";
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl.c_str(),
        SDDL_REVISION_1, &descriptor, nullptr)) return;
  SECURITY_ATTRIBUTES attributes = {sizeof(attributes), descriptor, FALSE};
  Handle pipe(CreateNamedPipeW(kSecureCaptureControlPipe,
      PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED | FILE_FLAG_FIRST_PIPE_INSTANCE,
      PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE | PIPE_WAIT |
          PIPE_REJECT_REMOTE_CLIENTS,
      1, sizeof(SecureCaptureReply), sizeof(SecureCaptureRequest), 0, &attributes));
  LocalFree(descriptor);
  if (!pipe) return;
  std::vector<Worker> workers;
  while (WaitForSingleObject(stop_event, 0) == WAIT_TIMEOUT) {
    if (!Accept(pipe.get(), stop_event, &workers)) break;
    SecureCaptureRequest request;
    SecureCaptureReply reply;
    if (PipeIo(pipe.get(), stop_event, false, &request, sizeof(request), 2000)) {
      Caller caller;
      reply.error_code = AuthenticateCaller(pipe.get(), *approval, &caller);
      if (!reply.error_code && !ValidRequest(request))
        reply.error_code = ERROR_INVALID_PARAMETER;
      if (!reply.error_code) {
        PruneWorkers(&workers);
        for (auto it = workers.begin(); it != workers.end();) {
          if (it->host_pid == caller.pid) {
            StopWorker(&*it);
            it = workers.erase(it);
          } else { ++it; }
        }
        if (request.command == SecureCaptureCommand::kStart) {
          Worker worker;
          reply.error_code = LaunchWorker(&caller, request, &worker, &reply);
          if (!reply.error_code) workers.push_back(std::move(worker));
          else StopWorker(&worker);
        }
      }
      const bool replied = PipeIo(pipe.get(), stop_event, true, &reply,
                                   sizeof(reply), 1000);
      if (replied) {
        // Let the client consume the reply and close. Never FlushFileBuffers on
        // an untrusted pipe: it waits indefinitely for the reader to drain it.
        BYTE unused = 0;
        PipeIo(pipe.get(), stop_event, false, &unused, sizeof(unused), 500);
      }
      if (!replied && !reply.error_code &&
          request.command == SecureCaptureCommand::kStart) {
        for (auto it = workers.begin(); it != workers.end();) {
          if (it->host_pid == caller.pid) {
            StopWorker(&*it);
            it = workers.erase(it);
          } else { ++it; }
        }
      }
    }
    DisconnectNamedPipe(pipe.get());
    PruneWorkers(&workers);
  }
  for (auto& worker : workers) StopWorker(&worker);
}

}  // namespace bao_screen
