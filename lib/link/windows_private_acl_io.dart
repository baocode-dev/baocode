// In-process Windows private file ACL enforcement via advapi32.dll:
// sets a protected owner-only DACL (`D:P(A;;FA;;;<userSid>)`) directly through
// `SetNamedSecurityInfoW` without spawning `whoami.exe` or `icacls.exe`,
// avoiding Windows Server 2019 `icacls` exit=-1 failures, localized GBK error
// strings, and child-process overhead.

import 'dart:ffi';
import 'dart:io';

/// Outcome of applying an owner-only Windows NTFS DACL via Win32 FFI.
enum WindowsAclStatus {
  /// Owner-only protected DACL was applied (`ERROR_SUCCESS`).
  applied,

  /// Target filesystem does not support NTFS ACLs (`ERROR_INVALID_FUNCTION` or
  /// `ERROR_NOT_SUPPORTED`, e.g. FAT32/exFAT/WebDAV).
  unsupportedFilesystem,

  /// Access or privilege was denied (`ERROR_ACCESS_DENIED` or
  /// `ERROR_PRIVILEGE_NOT_HELD`); caller must fail closed.
  accessDenied,

  /// Native Win32 ACL API could not complete (non-Windows, symbol failure, or
  /// unexpected Win32 error); caller may attempt `icacls.exe` fallback.
  unavailable,
}

typedef WindowsAclResult = ({
  WindowsAclStatus status,
  int win32Error,
  String? detail,
});

const int win32ErrorSuccess = 0;
const int win32ErrorInvalidFunction = 1;
const int win32ErrorAccessDenied = 5;
const int win32ErrorNotSupported = 50;
const int win32ErrorInsufficientBuffer = 122;
const int win32ErrorPrivilegeNotHeld = 1314;

/// Whether [errorCode] from Win32 security APIs means the underlying volume
/// does not support NTFS ACLs.
bool isUnsupportedWin32AclError(int errorCode) =>
    errorCode == win32ErrorInvalidFunction ||
    errorCode == win32ErrorNotSupported;

/// Whether [errorCode] from Win32 security APIs indicates an explicit access
/// or privilege denial that must fail closed.
bool isAccessDeniedWin32AclError(int errorCode) =>
    errorCode == win32ErrorAccessDenied ||
    errorCode == win32ErrorPrivilegeNotHeld;

/// Returns the current Windows process user's SID (`S-1-...`) via
/// `OpenProcessToken` + `GetTokenInformation(TokenUser)` +
/// `ConvertSidToStringSidW`, cached per isolate. Returns `null` on non-Windows
/// or if Win32 lookup fails.
String? resolveCurrentWindowsUserSid() {
  if (!Platform.isWindows) return null;
  if (_sidLookedUp) return _cachedSid;
  final bindings = _Win32AclBindings.tryLoad();
  if (bindings == null) return null;
  final sid = bindings.currentUserSid();
  if (sid != null) {
    _cachedSid = sid;
    _sidLookedUp = true;
  }
  return sid;
}

/// Applies a protected owner-only DACL (`D:P(A;;FA;;;<currentUserSid>)`) to
/// [path] using `SetNamedSecurityInfoW`.
WindowsAclResult restrictWindowsPrivateFileAcl(String path) {
  if (!Platform.isWindows) {
    return (
      status: WindowsAclStatus.unavailable,
      win32Error: 0,
      detail: 'Not Windows',
    );
  }
  final bindings = _Win32AclBindings.tryLoad();
  if (bindings == null) {
    return (
      status: WindowsAclStatus.unavailable,
      win32Error: 0,
      detail: 'advapi32 unavailable',
    );
  }
  final sid = resolveCurrentWindowsUserSid();
  if (sid == null || sid.isEmpty) {
    return (
      status: WindowsAclStatus.unavailable,
      win32Error: 0,
      detail: 'current user SID unavailable',
    );
  }
  return bindings.applyProtectedOwnerOnlyDacl(path, sid);
}

String? _cachedSid;
bool _sidLookedUp = false;

const int _tokenQuery = 0x0008;
const int _tokenUserInfoClass = 1;
const int _sddlRevision1 = 1;
const int _seFileObject = 1;
const int _daclSecurityInformation = 0x00000004;
const int _protectedDaclSecurityInformation = 0x80000000;
const int _lmemZeroInit = 0x0040;

final class _Win32AclBindings {
  _Win32AclBindings._(DynamicLibrary advapi32, DynamicLibrary kernel32)
    : _getCurrentProcess = kernel32
          .lookupFunction<IntPtr Function(), int Function()>(
            'GetCurrentProcess',
            isLeaf: true,
          ),
      _closeHandle = kernel32
          .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
            'CloseHandle',
            isLeaf: true,
          ),
      _getLastError = kernel32
          .lookupFunction<Uint32 Function(), int Function()>(
            'GetLastError',
            isLeaf: true,
          ),
      _localAlloc = kernel32
          .lookupFunction<
            Pointer<Void> Function(Uint32, IntPtr),
            Pointer<Void> Function(int, int)
          >('LocalAlloc'),
      _localFree = kernel32
          .lookupFunction<
            Pointer<Void> Function(Pointer<Void>),
            Pointer<Void> Function(Pointer<Void>)
          >('LocalFree'),
      _openProcessToken = advapi32
          .lookupFunction<
            Int32 Function(IntPtr, Uint32, Pointer<IntPtr>),
            int Function(int, int, Pointer<IntPtr>)
          >('OpenProcessToken', isLeaf: true),
      _getTokenInformation = advapi32
          .lookupFunction<
            Int32 Function(
              IntPtr,
              Uint32,
              Pointer<Void>,
              Uint32,
              Pointer<Uint32>,
            ),
            int Function(int, int, Pointer<Void>, int, Pointer<Uint32>)
          >('GetTokenInformation', isLeaf: true),
      _convertSidToStringSidW = advapi32
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Pointer<Uint16>>),
            int Function(Pointer<Void>, Pointer<Pointer<Uint16>>)
          >('ConvertSidToStringSidW', isLeaf: true),
      _convertStringSdToSdW = advapi32
          .lookupFunction<
            Int32 Function(
              Pointer<Uint16>,
              Uint32,
              Pointer<Pointer<Void>>,
              Pointer<Uint32>,
            ),
            int Function(
              Pointer<Uint16>,
              int,
              Pointer<Pointer<Void>>,
              Pointer<Uint32>,
            )
          >(
            'ConvertStringSecurityDescriptorToSecurityDescriptorW',
            isLeaf: true,
          ),
      _getSecurityDescriptorDacl = advapi32
          .lookupFunction<
            Int32 Function(
              Pointer<Void>,
              Pointer<Int32>,
              Pointer<Pointer<Void>>,
              Pointer<Int32>,
            ),
            int Function(
              Pointer<Void>,
              Pointer<Int32>,
              Pointer<Pointer<Void>>,
              Pointer<Int32>,
            )
          >('GetSecurityDescriptorDacl', isLeaf: true),
      _setNamedSecurityInfoW = advapi32
          .lookupFunction<
            Uint32 Function(
              Pointer<Uint16>,
              Uint32,
              Uint32,
              Pointer<Void>,
              Pointer<Void>,
              Pointer<Void>,
              Pointer<Void>,
            ),
            int Function(
              Pointer<Uint16>,
              int,
              int,
              Pointer<Void>,
              Pointer<Void>,
              Pointer<Void>,
              Pointer<Void>,
            )
          >('SetNamedSecurityInfoW');

  static _Win32AclBindings? _cached;
  static bool _attempted = false;

  static _Win32AclBindings? tryLoad() {
    if (_attempted) return _cached;
    _attempted = true;
    try {
      return _cached = _Win32AclBindings._(
        DynamicLibrary.open('advapi32.dll'),
        DynamicLibrary.open('kernel32.dll'),
      );
    } on Object {
      return null;
    }
  }

  final int Function() _getCurrentProcess;
  final int Function(int) _closeHandle;
  final int Function() _getLastError;
  final Pointer<Void> Function(int, int) _localAlloc;
  final Pointer<Void> Function(Pointer<Void>) _localFree;
  final int Function(int, int, Pointer<IntPtr>) _openProcessToken;
  final int Function(int, int, Pointer<Void>, int, Pointer<Uint32>)
  _getTokenInformation;
  final int Function(Pointer<Void>, Pointer<Pointer<Uint16>>)
  _convertSidToStringSidW;
  final int Function(
    Pointer<Uint16>,
    int,
    Pointer<Pointer<Void>>,
    Pointer<Uint32>,
  )
  _convertStringSdToSdW;
  final int Function(
    Pointer<Void>,
    Pointer<Int32>,
    Pointer<Pointer<Void>>,
    Pointer<Int32>,
  )
  _getSecurityDescriptorDacl;
  final int Function(
    Pointer<Uint16>,
    int,
    int,
    Pointer<Void>,
    Pointer<Void>,
    Pointer<Void>,
    Pointer<Void>,
  )
  _setNamedSecurityInfoW;

  Pointer<T> _alloc<T extends NativeType>(int bytes) {
    final ptr = _localAlloc(_lmemZeroInit, bytes);
    if (ptr == nullptr) throw StateError('Out of memory');
    return ptr.cast<T>();
  }

  Pointer<Uint16> _utf16(String value) {
    final units = value.codeUnits;
    final ptr = _alloc<Uint16>((units.length + 1) * sizeOf<Uint16>());
    ptr.asTypedList(units.length).setAll(0, units);
    return ptr;
  }

  String _readUtf16(Pointer<Uint16> ptr, {int maxUnits = 512}) {
    final units = <int>[];
    for (var i = 0; i < maxUnits; i++) {
      final unit = ptr[i];
      if (unit == 0) break;
      units.add(unit);
    }
    return String.fromCharCodes(units);
  }

  static final _sidPattern = RegExp(r'^S-1-\d+(?:-\d+)+$');

  String? currentUserSid() {
    Pointer<IntPtr> tokenOut = nullptr;
    Pointer<Uint32> sizeOut = nullptr;
    Pointer<Pointer<Uint16>> sidStrOut = nullptr;
    Pointer<Void> tokenBuf = nullptr;
    var tokenHandle = 0;
    try {
      tokenOut = _alloc<IntPtr>(sizeOf<IntPtr>());
      sizeOut = _alloc<Uint32>(sizeOf<Uint32>());
      sidStrOut = _alloc<Pointer<Uint16>>(sizeOf<Pointer<Uint16>>());
      if (_openProcessToken(_getCurrentProcess(), _tokenQuery, tokenOut) == 0) {
        return null;
      }
      tokenHandle = tokenOut.value;
      if (tokenHandle == 0) return null;

      final firstOk = _getTokenInformation(
        tokenHandle,
        _tokenUserInfoClass,
        nullptr,
        0,
        sizeOut,
      );
      if (firstOk != 0 || sizeOut.value == 0) return null;
      final firstErr = _getLastError();
      if (firstErr != win32ErrorInsufficientBuffer) return null;

      final needed = sizeOut.value;
      if (needed < sizeOf<Pointer<Void>>()) return null;
      tokenBuf = _alloc<Void>(needed);
      if (_getTokenInformation(
            tokenHandle,
            _tokenUserInfoClass,
            tokenBuf,
            needed,
            sizeOut,
          ) ==
          0) {
        return null;
      }

      // TOKEN_USER starts with SID_AND_ATTRIBUTES { PSID Sid; DWORD Attributes; }.
      final userSid = tokenBuf.cast<Pointer<Void>>().value;
      if (userSid == nullptr) return null;
      if (_convertSidToStringSidW(userSid, sidStrOut) == 0) return null;
      final sidStrPtr = sidStrOut.value;
      if (sidStrPtr == nullptr) return null;
      try {
        final sid = _readUtf16(sidStrPtr);
        return _sidPattern.hasMatch(sid) ? sid : null;
      } finally {
        _localFree(sidStrPtr.cast());
      }
    } finally {
      if (tokenHandle != 0) _closeHandle(tokenHandle);
      if (tokenBuf != nullptr) _localFree(tokenBuf);
      if (sidStrOut != nullptr) _localFree(sidStrOut.cast());
      if (sizeOut != nullptr) _localFree(sizeOut.cast());
      if (tokenOut != nullptr) _localFree(tokenOut.cast());
    }
  }

  WindowsAclResult applyProtectedOwnerOnlyDacl(String path, String sid) {
    if (!_sidPattern.hasMatch(sid)) {
      return (
        status: WindowsAclStatus.unavailable,
        win32Error: 0,
        detail: 'invalid SID format',
      );
    }
    Pointer<Uint16> sddlPtr = nullptr;
    Pointer<Uint16> pathPtr = nullptr;
    Pointer<Pointer<Void>> sdOut = nullptr;
    Pointer<Int32> daclPresent = nullptr;
    Pointer<Int32> daclDefaulted = nullptr;
    Pointer<Pointer<Void>> daclOut = nullptr;
    Pointer<Void> sdPtr = nullptr;
    try {
      sddlPtr = _utf16('D:P(A;;FA;;;$sid)');
      pathPtr = _utf16(path);
      sdOut = _alloc<Pointer<Void>>(sizeOf<Pointer<Void>>());
      daclPresent = _alloc<Int32>(sizeOf<Int32>());
      daclDefaulted = _alloc<Int32>(sizeOf<Int32>());
      daclOut = _alloc<Pointer<Void>>(sizeOf<Pointer<Void>>());
      if (_convertStringSdToSdW(sddlPtr, _sddlRevision1, sdOut, nullptr) == 0) {
        final err = _getLastError();
        return (
          status: WindowsAclStatus.unavailable,
          win32Error: err,
          detail: 'ConvertStringSecurityDescriptorToSecurityDescriptorW failed',
        );
      }
      sdPtr = sdOut.value;
      if (sdPtr == nullptr) {
        return (
          status: WindowsAclStatus.unavailable,
          win32Error: 0,
          detail: 'null security descriptor',
        );
      }
      if (_getSecurityDescriptorDacl(
            sdPtr,
            daclPresent,
            daclOut,
            daclDefaulted,
          ) ==
          0) {
        final err = _getLastError();
        return (
          status: WindowsAclStatus.unavailable,
          win32Error: err,
          detail: 'GetSecurityDescriptorDacl failed',
        );
      }
      final dacl = daclOut.value;
      if (daclPresent.value == 0 || dacl == nullptr) {
        return (
          status: WindowsAclStatus.unavailable,
          win32Error: 0,
          detail: 'DACL missing from descriptor',
        );
      }

      final result = _setNamedSecurityInfoW(
        pathPtr,
        _seFileObject,
        _daclSecurityInformation | _protectedDaclSecurityInformation,
        nullptr,
        nullptr,
        dacl,
        nullptr,
      );
      if (result == win32ErrorSuccess) {
        return (status: WindowsAclStatus.applied, win32Error: 0, detail: null);
      }
      if (isUnsupportedWin32AclError(result)) {
        return (
          status: WindowsAclStatus.unsupportedFilesystem,
          win32Error: result,
          detail: 'filesystem does not support NTFS ACL',
        );
      }
      if (isAccessDeniedWin32AclError(result)) {
        return (
          status: WindowsAclStatus.accessDenied,
          win32Error: result,
          detail: 'access denied',
        );
      }
      return (
        status: WindowsAclStatus.unavailable,
        win32Error: result,
        detail: 'SetNamedSecurityInfoW failed',
      );
    } finally {
      if (sdPtr != nullptr) _localFree(sdPtr);
      if (daclOut != nullptr) _localFree(daclOut.cast());
      if (daclDefaulted != nullptr) _localFree(daclDefaulted.cast());
      if (daclPresent != nullptr) _localFree(daclPresent.cast());
      if (sdOut != nullptr) _localFree(sdOut.cast());
      if (pathPtr != nullptr) _localFree(pathPtr.cast());
      if (sddlPtr != nullptr) _localFree(sddlPtr.cast());
    }
  }
}
