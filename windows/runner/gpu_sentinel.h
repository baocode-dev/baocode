#ifndef RUNNER_GPU_SENTINEL_H_
#define RUNNER_GPU_SENTINEL_H_

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

// Lightweight D3D11/DXGI sentinel that detects Windows GPU TDR / Device Lost
// events and display/driver topology changes that leave Flutter's ANGLE/D3D11
// SwapChain permanently frozen while the UI thread keeps running.
//
// Zero static link dependencies: dxgi.dll and d3d11.dll are loaded dynamically
// at runtime. On headless servers, RDP sessions, or software-only adapters
// (no hardware GPU), the sentinel disables itself silently.
namespace gpu_sentinel {

// Posted to the main window when the user confirms restarting from the native
// Win32 recovery dialog after a confirmed GPU device loss.
constexpr UINT kRestartMessage = WM_APP + 0x49;

// Periodic low-frequency probe timer on the main window (only fires while the
// window is visible and not minimized).
constexpr UINT_PTR kProbeTimer = 0x4245;
constexpr UINT kProbeIntervalMilliseconds = 5000;

// Outcome of a sentinel probe.
enum class Status {
  kOk,
  kUnavailable,
  kTopologyChanged,
  kTransientError,
  kDeviceLost,
};

// Stable short name for logging / method channel return values.
const char* StatusName(Status status);

// Starts monitoring for |main_window|. |channel| (owned by FlutterWindow) must
// remain valid until Stop() is called on the main thread.
void Start(HWND main_window,
           flutter::MethodChannel<flutter::EncodableValue>* channel);

// Stops monitoring, kills the periodic timer, detaches |channel| and releases
// D3D11/DXGI objects and dynamically loaded DLL handles. Call on the main
// thread before destroying |channel|.
void Stop();

// Probes the sentinel device on the main thread. Safe to call frequently:
// non-urgent callers (periodic timer, activate) are throttled lightly while
// explicit callers (display change, power resume, slow raster, present stall)
// probe immediately.
Status Probe(const char* reason, bool force = false);

// Hands ownership of the single-instance mutex handle (created in wWinMain) so
// RestartProcess() can release it before launching the replacement process.
void SetSingleInstanceHandle(HANDLE mutex, const wchar_t* mutex_name);

// Closes the tracked single-instance mutex handle, if still held.
void ReleaseSingleInstanceHandle();

// Releases the single-instance mutex and spawns a fresh copy of this
// executable with the original command-line arguments. Returns true if the new
// process started (caller should destroy the window and exit without waiting
// for Dart UI confirmation). Returns false on failure after attempting to
// re-acquire the single-instance mutex and showing a native error notice.
bool RestartProcess();

}  // namespace gpu_sentinel

#endif  // RUNNER_GPU_SENTINEL_H_
