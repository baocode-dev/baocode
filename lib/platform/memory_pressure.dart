import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

/// Snapshot of system physical and commit (page-file) memory headroom.
class MemoryPressureSnapshot {
  const MemoryPressureSnapshot({
    required this.totalCommitBytes,
    required this.availableCommitBytes,
    required this.totalPhysicalBytes,
    required this.availablePhysicalBytes,
    required this.memoryLoadPercent,
  });

  /// Total virtual commit limit (`ullTotalPageFile` on Windows).
  final int totalCommitBytes;

  /// Remaining commit headroom (`ullAvailPageFile` on Windows).
  final int availableCommitBytes;

  /// Total physical RAM (`ullTotalPhys` on Windows).
  final int totalPhysicalBytes;

  /// Available physical RAM (`ullAvailPhys` on Windows).
  final int availablePhysicalBytes;

  /// OS-reported memory load percentage (0..100).
  final int memoryLoadPercent;

  /// Currently committed bytes across all processes.
  int get usedCommitBytes {
    final used = totalCommitBytes - availableCommitBytes;
    if (used <= 0) return 0;
    return used > totalCommitBytes ? totalCommitBytes : used;
  }

  /// Committed fraction of the system commit limit in `[0.0, 1.0]`.
  double get commitUsedRatio =>
      totalCommitBytes <= 0 ? 0.0 : usedCommitBytes / totalCommitBytes;

  /// Whether the system is close to exhausting its commit limit (e.g. before
  /// `dwm.exe` or child processes hit `STATUS_COMMITMENT_LIMIT` / `0xc00001ad`).
  bool isUnderPressure({
    int lowAvailableCommitBytes = MemoryPressure.defaultLowAvailableCommitBytes,
    double highCommitUsedRatio = MemoryPressure.defaultHighCommitUsedRatio,
  }) =>
      (totalCommitBytes > 0 &&
          availableCommitBytes < lowAvailableCommitBytes) ||
      commitUsedRatio >= highCommitUsedRatio;

  @override
  String toString() {
    final availMiB = availableCommitBytes >> 20;
    final totalMiB = totalCommitBytes >> 20;
    final pct = (commitUsedRatio * 100).round();
    return 'commit=$pct% avail=${availMiB}MiB/${totalMiB}MiB load=$memoryLoadPercent%';
  }
}

/// Lightweight system commit/memory pressure probe.
///
/// On Windows, calls `GlobalMemoryStatusEx` from `kernel32.dll` directly so
/// concurrent session spawns can evict idle background runtimes before system
/// commit exhaustion tears down `dwm.exe` (`0xc00001ad`). Returns `null` on
/// non-Windows platforms unless overridden via [probeForTesting].
abstract final class MemoryPressure {
  /// Trigger eviction when remaining system commit falls below 2 GiB.
  static const int defaultLowAvailableCommitBytes = 2 << 30;

  /// Trigger eviction when system commit usage reaches 85% or higher.
  static const double defaultHighCommitUsedRatio = 0.85;

  /// Optional test override replacing the native OS probe.
  @visibleForTesting
  static MemoryPressureSnapshot? Function()? probeForTesting;

  /// Reads the current system memory/commit headroom, or `null` when
  /// unavailable on this platform.
  static MemoryPressureSnapshot? read() {
    if (probeForTesting case final probe?) return probe();
    if (!Platform.isWindows) return null;
    return _readWindows();
  }

  /// Whether the system is currently reporting commit pressure.
  static bool isUnderPressure({
    int lowAvailableCommitBytes = defaultLowAvailableCommitBytes,
    double highCommitUsedRatio = defaultHighCommitUsedRatio,
  }) {
    final snap = read();
    return snap != null &&
        snap.isUnderPressure(
          lowAvailableCommitBytes: lowAvailableCommitBytes,
          highCommitUsedRatio: highCommitUsedRatio,
        );
  }
}

// Win32 MEMORYSTATUSEX (64 bytes, naturally aligned on x64 and arm64):
//   DWORD     dwLength;                offset 0
//   DWORD     dwMemoryLoad;            offset 4
//   DWORDLONG ullTotalPhys;            offset 8
//   DWORDLONG ullAvailPhys;            offset 16
//   DWORDLONG ullTotalPageFile;        offset 24
//   DWORDLONG ullAvailPageFile;        offset 32
//   DWORDLONG ullTotalVirtual;         offset 40
//   DWORDLONG ullAvailVirtual;         offset 48
//   DWORDLONG ullAvailExtendedVirtual; offset 56
final class _MemoryStatusEx extends Struct {
  @Uint32()
  external int dwLength;

  @Uint32()
  external int dwMemoryLoad;

  @Uint64()
  external int ullTotalPhys;

  @Uint64()
  external int ullAvailPhys;

  @Uint64()
  external int ullTotalPageFile;

  @Uint64()
  external int ullAvailPageFile;

  @Uint64()
  external int ullTotalVirtual;

  @Uint64()
  external int ullAvailVirtual;

  @Uint64()
  external int ullAvailExtendedVirtual;
}

typedef _GlobalMemoryStatusExNative = Int32 Function(Pointer<_MemoryStatusEx>);
typedef _GlobalMemoryStatusExDart = int Function(Pointer<_MemoryStatusEx>);

typedef _GetProcessHeapNative = IntPtr Function();
typedef _GetProcessHeapDart = int Function();

typedef _HeapAllocNative = Pointer<Void> Function(IntPtr, Uint32, Size);
typedef _HeapAllocDart = Pointer<Void> Function(int, int, int);

typedef _HeapFreeNative = Int32 Function(IntPtr, Uint32, Pointer<Void>);
typedef _HeapFreeDart = int Function(int, int, Pointer<Void>);

const _heapZeroMemory = 0x00000008;

final class _Win32MemApi {
  _Win32MemApi._(DynamicLibrary kernel32)
    : globalMemoryStatusEx = kernel32
          .lookupFunction<
            _GlobalMemoryStatusExNative,
            _GlobalMemoryStatusExDart
          >('GlobalMemoryStatusEx'),
      getProcessHeap = kernel32
          .lookupFunction<_GetProcessHeapNative, _GetProcessHeapDart>(
            'GetProcessHeap',
          ),
      heapAlloc = kernel32.lookupFunction<_HeapAllocNative, _HeapAllocDart>(
        'HeapAlloc',
      ),
      heapFree = kernel32.lookupFunction<_HeapFreeNative, _HeapFreeDart>(
        'HeapFree',
      );

  final _GlobalMemoryStatusExDart globalMemoryStatusEx;
  final _GetProcessHeapDart getProcessHeap;
  final _HeapAllocDart heapAlloc;
  final _HeapFreeDart heapFree;
}

_Win32MemApi? _cachedWin32;
bool _win32LoadFailed = false;

_Win32MemApi? _win32Api() {
  if (_win32LoadFailed) return null;
  final cached = _cachedWin32;
  if (cached != null) return cached;
  try {
    return _cachedWin32 = _Win32MemApi._(DynamicLibrary.open('kernel32.dll'));
  } on Object {
    _win32LoadFailed = true;
    return null;
  }
}

MemoryPressureSnapshot? _readWindows() {
  assert(sizeOf<_MemoryStatusEx>() == 64);
  final api = _win32Api();
  if (api == null) return null;
  final heap = api.getProcessHeap();
  if (heap == 0) return null;
  final raw = api.heapAlloc(heap, _heapZeroMemory, sizeOf<_MemoryStatusEx>());
  if (raw == nullptr) return null;
  try {
    final status = raw.cast<_MemoryStatusEx>();
    status.ref.dwLength = sizeOf<_MemoryStatusEx>();
    if (api.globalMemoryStatusEx(status) == 0) return null;
    final ref = status.ref;
    return MemoryPressureSnapshot(
      totalCommitBytes: ref.ullTotalPageFile,
      availableCommitBytes: ref.ullAvailPageFile,
      totalPhysicalBytes: ref.ullTotalPhys,
      availablePhysicalBytes: ref.ullAvailPhys,
      memoryLoadPercent: ref.dwMemoryLoad,
    );
  } on Object {
    return null;
  } finally {
    api.heapFree(heap, 0, raw);
  }
}
