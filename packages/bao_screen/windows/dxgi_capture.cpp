#include "dxgi_capture.h"

#include <wtsapi32.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <iterator>

namespace bao_screen {

namespace {

using Microsoft::WRL::ComPtr;

std::string WideToUtf8(const wchar_t* wstr) {
  if (!wstr || !*wstr) {
    return std::string();
  }
  int len = WideCharToMultiByte(CP_UTF8, 0, wstr, -1, nullptr, 0, nullptr,
                                nullptr);
  if (len <= 1) {
    return std::string();
  }
  std::string out(static_cast<size_t>(len - 1), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wstr, -1, out.data(), len, nullptr, nullptr);
  return out;
}

double GetMonitorScale(HMONITOR monitor) {
  // Dynamically load GetDpiForMonitor from shcore.dll to avoid a hard link
  // dependency and stay safe across all Windows 10/11 x64 & ARM64 builds.
  using GetDpiForMonitorFn = HRESULT(WINAPI*)(HMONITOR, int, UINT*, UINT*);
  static GetDpiForMonitorFn get_dpi_fn = []() -> GetDpiForMonitorFn {
    HMODULE mod = LoadLibraryW(L"shcore.dll");
    if (!mod) {
      return nullptr;
    }
    return reinterpret_cast<GetDpiForMonitorFn>(
        GetProcAddress(mod, "GetDpiForMonitor"));
  }();

  if (get_dpi_fn && monitor) {
    UINT dpi_x = 96;
    UINT dpi_y = 96;
    // MDT_EFFECTIVE_DPI == 0
    if (SUCCEEDED(get_dpi_fn(monitor, 0, &dpi_x, &dpi_y)) && dpi_x > 0) {
      return static_cast<double>(dpi_x) / 96.0;
    }
  }
  return 1.0;
}

std::string FormatHResult(const char* prefix, HRESULT hr) {
  char buf[128];
  snprintf(buf, sizeof(buf), "%s (hr=0x%08lX)", prefix,
           static_cast<unsigned long>(hr));
  return std::string(buf);
}

void ComputeEvenScaledSize(int32_t src_w,
                           int32_t src_h,
                           int32_t max_w,
                           int32_t max_h,
                           int32_t* out_w,
                           int32_t* out_h) {
  int32_t w = src_w;
  int32_t h = src_h;
  if (max_w > 0 && max_h > 0 && (w > max_w || h > max_h)) {
    const double sx = static_cast<double>(max_w) / static_cast<double>(w);
    const double sy = static_cast<double>(max_h) / static_cast<double>(h);
    const double s = std::min(sx, sy);
    w = static_cast<int32_t>(std::lround(static_cast<double>(w) * s));
    h = static_cast<int32_t>(std::lround(static_cast<double>(h) * s));
  }
  w = std::max<int32_t>(2, w & ~1);
  h = std::max<int32_t>(2, h & ~1);
  *out_w = w;
  *out_h = h;
}

inline uint8_t ClampU8(int v) {
  return static_cast<uint8_t>(v < 0 ? 0 : (v > 255 ? 255 : v));
}

bool IsRemoteSession() { return GetSystemMetrics(SM_REMOTESESSION) != 0; }

bool IsSessionDisconnected() {
  LPWSTR buf = nullptr;
  DWORD bytes = 0;
  if (!WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE,
                                   WTS_CURRENT_SESSION, WTSConnectState, &buf,
                                   &bytes) ||
      !buf || bytes < sizeof(WTS_CONNECTSTATE_CLASS)) {
    if (buf) WTSFreeMemory(buf);
    return false;
  }
  const auto state = *reinterpret_cast<const WTS_CONNECTSTATE_CLASS*>(buf);
  WTSFreeMemory(buf);
  return state == WTSDisconnected;
}

struct GdiMonitorEnumContext {
  std::vector<WinDisplayInfo>* displays = nullptr;
  HMONITOR active_monitor = nullptr;
  int32_t next_id = 1;
  bool any_active = false;
};

BOOL CALLBACK EnumMonitorProc(HMONITOR hmon,
                              HDC /*hdc*/,
                              LPRECT /*lprc*/,
                              LPARAM lparam) {
  auto* ctx = reinterpret_cast<GdiMonitorEnumContext*>(lparam);
  if (!ctx || !ctx->displays) return FALSE;

  MONITORINFOEXW mi = {};
  mi.cbSize = sizeof(mi);
  if (!GetMonitorInfoW(hmon, &mi)) {
    return TRUE;
  }

  const int32_t w = mi.rcMonitor.right - mi.rcMonitor.left;
  const int32_t h = mi.rcMonitor.bottom - mi.rcMonitor.top;
  if (w <= 0 || h <= 0) {
    return TRUE;
  }

  WinDisplayInfo info;
  info.id = ctx->next_id++;
  info.x = mi.rcMonitor.left;
  info.y = mi.rcMonitor.top;
  info.width = w;
  info.height = h;
  info.scale = GetMonitorScale(hmon);
  info.primary = (mi.dwFlags & MONITORINFOF_PRIMARY) != 0;
  info.use_gdi = true;
  info.monitor = hmon;
  info.device_name = mi.szDevice;

  DISPLAY_DEVICEW dd = {};
  dd.cb = sizeof(dd);
  if (EnumDisplayDevicesW(mi.szDevice, 0, &dd, 0) &&
      dd.DeviceString[0] != L'\0') {
    info.name = WideToUtf8(dd.DeviceString);
  } else {
    info.name = WideToUtf8(mi.szDevice);
  }
  if (info.name.empty()) {
    info.name = "Display " + std::to_string(info.id);
  }

  if (ctx->active_monitor && hmon == ctx->active_monitor) {
    info.active = true;
    ctx->any_active = true;
  }

  ctx->displays->push_back(std::move(info));
  return TRUE;
}

void EnsureOneActiveDisplay(std::vector<WinDisplayInfo>* displays,
                            bool any_active) {
  if (any_active || !displays || displays->empty()) return;
  for (auto& d : *displays) {
    if (d.primary) {
      d.active = true;
      return;
    }
  }
  (*displays)[0].active = true;
}

std::vector<WinDisplayInfo> EnumerateDisplaysViaGdi(
    HWND active_hwnd,
    bool allow_primary_fallback) {
  std::vector<WinDisplayInfo> displays;
  GdiMonitorEnumContext ctx;
  ctx.displays = &displays;
  if (active_hwnd) {
    ctx.active_monitor =
        MonitorFromWindow(active_hwnd, MONITOR_DEFAULTTONEAREST);
  }

  EnumDisplayMonitors(nullptr, nullptr, EnumMonitorProc,
                      reinterpret_cast<LPARAM>(&ctx));

  if (displays.empty() && allow_primary_fallback) {
    const int32_t sw = GetSystemMetrics(SM_CXSCREEN);
    const int32_t sh = GetSystemMetrics(SM_CYSCREEN);
    if (sw > 0 && sh > 0) {
      WinDisplayInfo fallback;
      fallback.id = 1;
      fallback.name = "Primary Display";
      fallback.width = sw;
      fallback.height = sh;
      fallback.scale = 1.0;
      fallback.x = 0;
      fallback.y = 0;
      fallback.primary = true;
      fallback.active = true;
      fallback.use_gdi = true;
      displays.push_back(std::move(fallback));
      return displays;
    }
  }

  EnsureOneActiveDisplay(&displays, ctx.any_active);
  return displays;
}

}  // namespace

std::vector<WinDisplayInfo> EnumerateDisplays(HWND active_hwnd) {
  // A disconnected session (e.g. after closing an RDP window) has no active
  // desktop compositor -- GDI BitBlt would only return solid black frames.
  // Report 0 displays so the virtual display manager can reattach the session
  // to console or surface a clear noDisplay error.
  if (IsSessionDisconnected()) {
    return {};
  }

  // In active RDP sessions, never probe DXGI/D3D11 — use Win32
  // EnumDisplayMonitors and GDI BitBlt capture so RDP's own GPU encoder is
  // never disturbed.
  if (IsRemoteSession()) {
    return EnumerateDisplaysViaGdi(active_hwnd,
                                   /*allow_primary_fallback=*/true);
  }

  std::vector<WinDisplayInfo> displays;

  ComPtr<IDXGIFactory1> factory;
  if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory))) || !factory) {
    if (GetSystemMetrics(SM_CMONITORS) <= 0) {
      return {};
    }
    return EnumerateDisplaysViaGdi(active_hwnd,
                                   /*allow_primary_fallback=*/false);
  }

  HMONITOR active_monitor = nullptr;
  if (active_hwnd) {
    active_monitor = MonitorFromWindow(active_hwnd, MONITOR_DEFAULTTONEAREST);
  }

  int32_t next_id = 1;
  bool any_active = false;

  for (UINT adapter_idx = 0;; ++adapter_idx) {
    ComPtr<IDXGIAdapter1> adapter;
    HRESULT hr = factory->EnumAdapters1(adapter_idx, &adapter);
    if (hr == DXGI_ERROR_NOT_FOUND) {
      break;
    }
    if (FAILED(hr) || !adapter) {
      continue;
    }

    for (UINT output_idx = 0;; ++output_idx) {
      ComPtr<IDXGIOutput> output;
      hr = adapter->EnumOutputs(output_idx, &output);
      if (hr == DXGI_ERROR_NOT_FOUND) {
        break;
      }
      if (FAILED(hr) || !output) {
        continue;
      }

      DXGI_OUTPUT_DESC desc = {};
      if (FAILED(output->GetDesc(&desc)) || !desc.AttachedToDesktop) {
        continue;
      }

      WinDisplayInfo info;
      info.id = next_id++;
      info.adapter_index = adapter_idx;
      info.output_index = output_idx;
      info.monitor = desc.Monitor;
      info.use_gdi = false;
      info.x = desc.DesktopCoordinates.left;
      info.y = desc.DesktopCoordinates.top;
      info.width = desc.DesktopCoordinates.right - desc.DesktopCoordinates.left;
      info.height =
          desc.DesktopCoordinates.bottom - desc.DesktopCoordinates.top;
      info.scale = GetMonitorScale(desc.Monitor);

      MONITORINFOEXW mi = {};
      mi.cbSize = sizeof(mi);
      if (desc.Monitor && GetMonitorInfoW(desc.Monitor, &mi)) {
        info.primary = (mi.dwFlags & MONITORINFOF_PRIMARY) != 0;
        info.device_name = mi.szDevice;
        DISPLAY_DEVICEW dd = {};
        dd.cb = sizeof(dd);
        if (EnumDisplayDevicesW(mi.szDevice, 0, &dd, 0) &&
            dd.DeviceString[0] != L'\0') {
          info.name = WideToUtf8(dd.DeviceString);
        } else {
          info.name = WideToUtf8(mi.szDevice);
        }
      } else {
        info.device_name = desc.DeviceName;
        info.name = WideToUtf8(desc.DeviceName);
      }

      if (info.name.empty()) {
        info.name = "Display " + std::to_string(info.id);
      }

      if (active_monitor && desc.Monitor == active_monitor) {
        info.active = true;
        any_active = true;
      }

      displays.push_back(std::move(info));
    }
  }

  if (displays.empty()) {
    // On a non-RDP console session, a healthy DXGI factory reporting 0
    // attached outputs means the machine is headless (no physical or virtual
    // monitor). Do not fabricate a GDI display here so the virtual display
    // manager can enable MttVDD or surface a clean noDisplay error.
    return {};
  }

  EnsureOneActiveDisplay(&displays, any_active);
  return displays;
}

std::vector<WinDisplayMode> ListDisplayModes(const WinDisplayInfo& display) {
  std::vector<WinDisplayMode> modes;
  if (display.device_name.empty() || IsRemoteSession() ||
      IsSessionDisconnected()) {
    return modes;
  }

  DEVMODEW cur = {};
  cur.dmSize = sizeof(cur);
  if (!EnumDisplaySettingsW(display.device_name.c_str(), ENUM_CURRENT_SETTINGS,
                            &cur)) {
    return modes;
  }

  const bool have_cur_orient = (cur.dmFields & DM_DISPLAYORIENTATION) != 0;
  for (DWORD idx = 0;; ++idx) {
    DEVMODEW dm = {};
    dm.dmSize = sizeof(dm);
    if (!EnumDisplaySettingsW(display.device_name.c_str(), idx, &dm)) {
      break;
    }
    const int32_t w = static_cast<int32_t>(dm.dmPelsWidth);
    const int32_t h = static_cast<int32_t>(dm.dmPelsHeight);
    if (w < 640 || h < 480) continue;
    if (cur.dmBitsPerPel > 0 && dm.dmBitsPerPel != cur.dmBitsPerPel) continue;
    if (have_cur_orient && (dm.dmFields & DM_DISPLAYORIENTATION) != 0 &&
        dm.dmDisplayOrientation != cur.dmDisplayOrientation) {
      continue;
    }

    const int32_t hz = static_cast<int32_t>(dm.dmDisplayFrequency);
    bool updated = false;
    for (auto& existing : modes) {
      if (existing.width == w && existing.height == h) {
        if (hz > existing.refresh_hz) {
          existing.refresh_hz = hz;
        }
        updated = true;
        break;
      }
    }
    if (!updated) {
      WinDisplayMode m;
      m.width = w;
      m.height = h;
      m.scale = display.scale;
      m.refresh_hz = hz;
      m.current = (w == static_cast<int32_t>(cur.dmPelsWidth) &&
                   h == static_cast<int32_t>(cur.dmPelsHeight));
      modes.push_back(m);
    }
  }

  std::sort(modes.begin(), modes.end(),
            [](const WinDisplayMode& a, const WinDisplayMode& b) {
              const int64_t area_a =
                  static_cast<int64_t>(a.width) * static_cast<int64_t>(a.height);
              const int64_t area_b =
                  static_cast<int64_t>(b.width) * static_cast<int64_t>(b.height);
              if (area_a != area_b) return area_a > area_b;
              return a.width > b.width;
            });
  return modes;
}

bool SetDisplayResolution(const WinDisplayInfo& display,
                          int32_t width,
                          int32_t height) {
  if (display.device_name.empty() || IsRemoteSession() ||
      IsSessionDisconnected() || width < 640 || height < 480) {
    return false;
  }

  DEVMODEW cur = {};
  cur.dmSize = sizeof(cur);
  if (!EnumDisplaySettingsW(display.device_name.c_str(), ENUM_CURRENT_SETTINGS,
                            &cur)) {
    return false;
  }
  if (static_cast<int32_t>(cur.dmPelsWidth) == width &&
      static_cast<int32_t>(cur.dmPelsHeight) == height) {
    return true;
  }

  const bool have_cur_orient = (cur.dmFields & DM_DISPLAYORIENTATION) != 0;
  DEVMODEW best = {};
  bool found = false;
  int best_score = -1;

  for (DWORD idx = 0;; ++idx) {
    DEVMODEW dm = {};
    dm.dmSize = sizeof(dm);
    if (!EnumDisplaySettingsW(display.device_name.c_str(), idx, &dm)) {
      break;
    }
    if (static_cast<int32_t>(dm.dmPelsWidth) != width ||
        static_cast<int32_t>(dm.dmPelsHeight) != height) {
      continue;
    }
    if (cur.dmBitsPerPel > 0 && dm.dmBitsPerPel != cur.dmBitsPerPel) continue;
    if (have_cur_orient && (dm.dmFields & DM_DISPLAYORIENTATION) != 0 &&
        dm.dmDisplayOrientation != cur.dmDisplayOrientation) {
      continue;
    }

    int score = 0;
    if (dm.dmDisplayFrequency == cur.dmDisplayFrequency) {
      score += 10000;
    } else if (dm.dmDisplayFrequency <= 60) {
      score += 5000 + static_cast<int>(dm.dmDisplayFrequency);
    } else {
      score += static_cast<int>(dm.dmDisplayFrequency);
    }

    if (!found || score > best_score) {
      best = dm;
      best_score = score;
      found = true;
    }
  }

  if (!found) return false;

  best.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_BITSPERPEL |
                  DM_DISPLAYFREQUENCY;
  if (have_cur_orient) {
    best.dmFields |= DM_DISPLAYORIENTATION;
  }

  // Dynamic session-only change (flags = 0, no CDS_UPDATEREGISTRY) so a crash
  // or reboot never leaves a physical display permanently changed.
  const LONG res =
      ChangeDisplaySettingsExW(display.device_name.c_str(), &best, nullptr, 0,
                               nullptr);
  return res == DISP_CHANGE_SUCCESSFUL;
}

DxgiCapture::~DxgiCapture() { Shutdown(); }

void DxgiCapture::Shutdown() {
  vp_output_view_.Reset();
  vp_input_view_.Reset();
  staging_nv12_.Reset();
  gpu_dst_nv12_.Reset();
  gpu_src_bgra_.Reset();
  video_processor_.Reset();
  vp_enum_.Reset();
  video_context_.Reset();
  video_device_.Reset();
  staging_bgra_.Reset();
  duplication_.Reset();
  context_.Reset();
  device_.Reset();
  use_video_processor_ = false;

  if (gdi_mem_dc_) {
    if (gdi_old_bmp_) {
      SelectObject(gdi_mem_dc_, gdi_old_bmp_);
      gdi_old_bmp_ = nullptr;
    }
    DeleteDC(gdi_mem_dc_);
    gdi_mem_dc_ = nullptr;
  }
  if (gdi_dib_) {
    DeleteObject(gdi_dib_);
    gdi_dib_ = nullptr;
  }
  gdi_bits_ = nullptr;
  prev_gdi_bgra_.clear();
  use_gdi_ = false;

  pointer_shape_.clear();
  pointer_shape_info_ = {};
  has_pointer_shape_ = false;
  pointer_visible_ = false;
  pointer_x_ = 0;
  pointer_y_ = 0;
  last_nv12_base_.clear();

  src_x_ = 0;
  src_y_ = 0;
  src_width_ = 0;
  src_height_ = 0;
  out_width_ = 0;
  out_height_ = 0;
  first_frame_ = true;
}

bool DxgiCapture::Initialize(const WinDisplayInfo& display,
                             int32_t max_width,
                             int32_t max_height,
                             bool force_gdi,
                             std::string* error_out) {
  Shutdown();

  if (force_gdi || display.use_gdi || IsRemoteSession()) {
    return InitGdiCapture(display, max_width, max_height, error_out);
  }

  std::string dxgi_err;
  if (InitDxgiCapture(display, max_width, max_height, &dxgi_err)) {
    return true;
  }

  // Console session DXGI failed (e.g. virtual display adapter or E_ACCESSDENIED):
  // fall back cleanly to GDI BitBlt instead of spinning on DXGI errors.
  return InitGdiCapture(display, max_width, max_height, error_out);
}

bool DxgiCapture::InitDxgiCapture(const WinDisplayInfo& display,
                                  int32_t max_width,
                                  int32_t max_height,
                                  std::string* error_out) {
  ComPtr<IDXGIFactory1> factory;
  HRESULT hr = CreateDXGIFactory1(IID_PPV_ARGS(&factory));
  if (FAILED(hr) || !factory) {
    if (error_out) *error_out = FormatHResult("CreateDXGIFactory1 failed", hr);
    return false;
  }

  ComPtr<IDXGIAdapter1> adapter;
  hr = factory->EnumAdapters1(display.adapter_index, &adapter);
  if (FAILED(hr) || !adapter) {
    if (error_out) *error_out = FormatHResult("EnumAdapters1 failed", hr);
    return false;
  }

  ComPtr<IDXGIOutput> output;
  hr = adapter->EnumOutputs(display.output_index, &output);
  if (FAILED(hr) || !output) {
    if (error_out) *error_out = FormatHResult("EnumOutputs failed", hr);
    return false;
  }

  ComPtr<IDXGIOutput1> output1;
  hr = output.As(&output1);
  if (FAILED(hr) || !output1) {
    if (error_out) *error_out = FormatHResult("Query IDXGIOutput1 failed", hr);
    return false;
  }

  DXGI_OUTPUT_DESC out_desc = {};
  hr = output->GetDesc(&out_desc);
  if (FAILED(hr)) {
    if (error_out) *error_out = FormatHResult("IDXGIOutput::GetDesc failed", hr);
    return false;
  }

  src_x_ = out_desc.DesktopCoordinates.left;
  src_y_ = out_desc.DesktopCoordinates.top;
  src_width_ = out_desc.DesktopCoordinates.right - out_desc.DesktopCoordinates.left;
  src_height_ = out_desc.DesktopCoordinates.bottom - out_desc.DesktopCoordinates.top;
  if (src_width_ <= 0 || src_height_ <= 0) {
    if (error_out) *error_out = "Invalid display dimensions";
    return false;
  }

  ComputeEvenScaledSize(src_width_, src_height_, max_width, max_height,
                        &out_width_, &out_height_);

  const D3D_FEATURE_LEVEL feature_levels[] = {
      D3D_FEATURE_LEVEL_11_1,
      D3D_FEATURE_LEVEL_11_0,
      D3D_FEATURE_LEVEL_10_1,
      D3D_FEATURE_LEVEL_10_0,
  };
  D3D_FEATURE_LEVEL created_level = D3D_FEATURE_LEVEL_11_0;
  UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT;
  hr = D3D11CreateDevice(adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, flags,
                         feature_levels,
                         static_cast<UINT>(std::size(feature_levels)),
                         D3D11_SDK_VERSION, &device_, &created_level,
                         &context_);
  if (FAILED(hr)) {
    // Retry without VIDEO_SUPPORT for software/VM/virtual adapters.
    flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
    hr = D3D11CreateDevice(adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr,
                           flags, feature_levels,
                           static_cast<UINT>(std::size(feature_levels)),
                           D3D11_SDK_VERSION, &device_, &created_level,
                           &context_);
  }
  if (FAILED(hr) || !device_ || !context_) {
    if (error_out) *error_out = FormatHResult("D3D11CreateDevice failed", hr);
    Shutdown();
    return false;
  }

  hr = output1->DuplicateOutput(device_.Get(), &duplication_);
  if (FAILED(hr) || !duplication_) {
    if (error_out) {
      *error_out = FormatHResult("IDXGIOutput1::DuplicateOutput failed", hr);
    }
    Shutdown();
    return false;
  }

  if (InitVideoProcessor()) {
    use_video_processor_ = true;
  } else if (InitCpuStagingFallback()) {
    use_video_processor_ = false;
  } else {
    if (error_out) *error_out = "Failed to initialize DXGI frame staging";
    Shutdown();
    return false;
  }

  use_gdi_ = false;
  first_frame_ = true;
  return true;
}

bool DxgiCapture::InitGdiCapture(const WinDisplayInfo& display,
                                 int32_t max_width,
                                 int32_t max_height,
                                 std::string* error_out) {
  Shutdown();

  src_x_ = display.x;
  src_y_ = display.y;
  src_width_ = display.width;
  src_height_ = display.height;
  if (src_width_ <= 0 || src_height_ <= 0) {
    src_x_ = 0;
    src_y_ = 0;
    src_width_ = GetSystemMetrics(SM_CXSCREEN);
    src_height_ = GetSystemMetrics(SM_CYSCREEN);
  }
  if (src_width_ <= 0 || src_height_ <= 0) {
    if (error_out) *error_out = "Invalid GDI display dimensions";
    return false;
  }

  ComputeEvenScaledSize(src_width_, src_height_, max_width, max_height,
                        &out_width_, &out_height_);

  HDC screen_dc = GetDC(nullptr);
  if (!screen_dc) {
    if (error_out) *error_out = "GetDC(nullptr) failed";
    Shutdown();
    return false;
  }

  gdi_mem_dc_ = CreateCompatibleDC(screen_dc);
  if (!gdi_mem_dc_) {
    ReleaseDC(nullptr, screen_dc);
    if (error_out) *error_out = "CreateCompatibleDC failed";
    Shutdown();
    return false;
  }

  BITMAPINFO bmi = {};
  bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bmi.bmiHeader.biWidth = src_width_;
  bmi.bmiHeader.biHeight = -src_height_;  // Top-down 32-bit BGRA DIB.
  bmi.bmiHeader.biPlanes = 1;
  bmi.bmiHeader.biBitCount = 32;
  bmi.bmiHeader.biCompression = BI_RGB;

  gdi_dib_ = CreateDIBSection(screen_dc, &bmi, DIB_RGB_COLORS, &gdi_bits_,
                              nullptr, 0);
  ReleaseDC(nullptr, screen_dc);

  if (!gdi_dib_ || !gdi_bits_) {
    if (error_out) *error_out = "CreateDIBSection failed";
    Shutdown();
    return false;
  }

  gdi_old_bmp_ = SelectObject(gdi_mem_dc_, gdi_dib_);
  prev_gdi_bgra_.clear();
  use_gdi_ = true;
  first_frame_ = true;
  return true;
}

bool DxgiCapture::InitVideoProcessor() {
  if (FAILED(device_.As(&video_device_)) || !video_device_) {
    return false;
  }
  if (FAILED(context_.As(&video_context_)) || !video_context_) {
    return false;
  }

  UINT nv12_support = 0;
  if (FAILED(device_->CheckFormatSupport(DXGI_FORMAT_NV12, &nv12_support)) ||
      !(nv12_support & D3D11_FORMAT_SUPPORT_VIDEO_PROCESSOR_OUTPUT)) {
    return false;
  }

  D3D11_VIDEO_PROCESSOR_CONTENT_DESC content_desc = {};
  content_desc.InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE;
  content_desc.InputWidth = static_cast<UINT>(src_width_);
  content_desc.InputHeight = static_cast<UINT>(src_height_);
  content_desc.OutputWidth = static_cast<UINT>(out_width_);
  content_desc.OutputHeight = static_cast<UINT>(out_height_);
  content_desc.Usage = D3D11_VIDEO_USAGE_PLAYBACK_NORMAL;

  if (FAILED(video_device_->CreateVideoProcessorEnumerator(&content_desc,
                                                           &vp_enum_)) ||
      !vp_enum_) {
    return false;
  }

  if (FAILED(video_device_->CreateVideoProcessor(vp_enum_.Get(), 0,
                                                 &video_processor_)) ||
      !video_processor_) {
    return false;
  }

  // GPU copy target matching desktop BGRA texture.
  D3D11_TEXTURE2D_DESC src_desc = {};
  src_desc.Width = static_cast<UINT>(src_width_);
  src_desc.Height = static_cast<UINT>(src_height_);
  src_desc.MipLevels = 1;
  src_desc.ArraySize = 1;
  src_desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
  src_desc.SampleDesc.Count = 1;
  src_desc.Usage = D3D11_USAGE_DEFAULT;
  src_desc.BindFlags = D3D11_BIND_RENDER_TARGET;
  if (FAILED(device_->CreateTexture2D(&src_desc, nullptr, &gpu_src_bgra_))) {
    return false;
  }

  // GPU output NV12 texture.
  D3D11_TEXTURE2D_DESC dst_desc = {};
  dst_desc.Width = static_cast<UINT>(out_width_);
  dst_desc.Height = static_cast<UINT>(out_height_);
  dst_desc.MipLevels = 1;
  dst_desc.ArraySize = 1;
  dst_desc.Format = DXGI_FORMAT_NV12;
  dst_desc.SampleDesc.Count = 1;
  dst_desc.Usage = D3D11_USAGE_DEFAULT;
  dst_desc.BindFlags = D3D11_BIND_RENDER_TARGET;
  if (FAILED(device_->CreateTexture2D(&dst_desc, nullptr, &gpu_dst_nv12_))) {
    return false;
  }

  // Staging NV12 texture for CPU readback into Media Foundation buffer.
  D3D11_TEXTURE2D_DESC stage_desc = dst_desc;
  stage_desc.Usage = D3D11_USAGE_STAGING;
  stage_desc.BindFlags = 0;
  stage_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
  if (FAILED(device_->CreateTexture2D(&stage_desc, nullptr, &staging_nv12_))) {
    return false;
  }

  D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC iv_desc = {};
  iv_desc.FourCC = 0;
  iv_desc.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
  iv_desc.Texture2D.MipSlice = 0;
  iv_desc.Texture2D.ArraySlice = 0;
  if (FAILED(video_device_->CreateVideoProcessorInputView(
          gpu_src_bgra_.Get(), vp_enum_.Get(), &iv_desc, &vp_input_view_))) {
    return false;
  }

  D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC ov_desc = {};
  ov_desc.ViewDimension = D3D11_VPOV_DIMENSION_TEXTURE2D;
  ov_desc.Texture2D.MipSlice = 0;
  if (FAILED(video_device_->CreateVideoProcessorOutputView(
          gpu_dst_nv12_.Get(), vp_enum_.Get(), &ov_desc, &vp_output_view_))) {
    return false;
  }

  RECT src_rect = {0, 0, src_width_, src_height_};
  RECT dst_rect = {0, 0, out_width_, out_height_};
  video_context_->VideoProcessorSetStreamSourceRect(video_processor_.Get(), 0,
                                                    TRUE, &src_rect);
  video_context_->VideoProcessorSetStreamDestRect(video_processor_.Get(), 0,
                                                  TRUE, &dst_rect);
  video_context_->VideoProcessorSetOutputTargetRect(video_processor_.Get(),
                                                    TRUE, &dst_rect);

  D3D11_VIDEO_PROCESSOR_COLOR_SPACE in_cs = {};
  in_cs.Usage = 0;
  in_cs.RGB_Range = 0;  // Full range RGB (0..255).
  in_cs.YCbCr_Matrix = 0;
  in_cs.Nominal_Range = D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE_0_255;
  video_context_->VideoProcessorSetStreamColorSpace(video_processor_.Get(), 0,
                                                    &in_cs);

  D3D11_VIDEO_PROCESSOR_COLOR_SPACE out_cs = {};
  out_cs.Usage = 0;
  out_cs.RGB_Range = 0;
  out_cs.YCbCr_Matrix = 0;  // BT.601
  out_cs.Nominal_Range = D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE_16_235;
  video_context_->VideoProcessorSetOutputColorSpace(video_processor_.Get(),
                                                    &out_cs);
  return true;
}

bool DxgiCapture::InitCpuStagingFallback() {
  vp_output_view_.Reset();
  vp_input_view_.Reset();
  staging_nv12_.Reset();
  gpu_dst_nv12_.Reset();
  gpu_src_bgra_.Reset();
  video_processor_.Reset();
  vp_enum_.Reset();
  video_context_.Reset();
  video_device_.Reset();

  D3D11_TEXTURE2D_DESC desc = {};
  desc.Width = static_cast<UINT>(src_width_);
  desc.Height = static_cast<UINT>(src_height_);
  desc.MipLevels = 1;
  desc.ArraySize = 1;
  desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
  desc.SampleDesc.Count = 1;
  desc.Usage = D3D11_USAGE_STAGING;
  desc.BindFlags = 0;
  desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
  return SUCCEEDED(device_->CreateTexture2D(&desc, nullptr, &staging_bgra_));
}

void DxgiCapture::ConvertBgraBufferToNV12(const uint8_t* bgra,
                                          size_t pitch,
                                          std::vector<uint8_t>* out_nv12) const {
  const size_t y_plane_size =
      static_cast<size_t>(out_width_) * static_cast<size_t>(out_height_);
  out_nv12->resize(y_plane_size + y_plane_size / 2);
  uint8_t* dst_y = out_nv12->data();
  uint8_t* dst_uv = out_nv12->data() + y_plane_size;

  const double scale_x =
      static_cast<double>(src_width_) / static_cast<double>(out_width_);
  const double scale_y =
      static_cast<double>(src_height_) / static_cast<double>(out_height_);

  for (int32_t y = 0; y < out_height_; ++y) {
    const int32_t sy = std::min(
        src_height_ - 1,
        static_cast<int32_t>(static_cast<double>(y) * scale_y));
    const uint8_t* row = bgra + static_cast<size_t>(sy) * pitch;
    uint8_t* y_out = dst_y + static_cast<size_t>(y) * out_width_;

    for (int32_t x = 0; x < out_width_; ++x) {
      const int32_t sx = std::min(
          src_width_ - 1,
          static_cast<int32_t>(static_cast<double>(x) * scale_x));
      const uint8_t* px = row + static_cast<size_t>(sx) * 4;
      const int b = px[0];
      const int g = px[1];
      const int r = px[2];
      // BT.601 studio swing Y
      const int yv = ((66 * r + 129 * g + 25 * b + 128) >> 8) + 16;
      y_out[x] = ClampU8(yv);
    }

    if ((y & 1) == 0) {
      const int32_t sy2 = std::min(
          src_height_ - 1,
          static_cast<int32_t>(static_cast<double>(y + 1) * scale_y));
      const uint8_t* row2 = bgra + static_cast<size_t>(sy2) * pitch;
      uint8_t* uv_out = dst_uv + static_cast<size_t>(y / 2) * out_width_;

      for (int32_t x = 0; x < out_width_; x += 2) {
        const int32_t sx0 = std::min(
            src_width_ - 1,
            static_cast<int32_t>(static_cast<double>(x) * scale_x));
        const int32_t sx1 = std::min(
            src_width_ - 1,
            static_cast<int32_t>(static_cast<double>(x + 1) * scale_x));

        const uint8_t* p00 = row + static_cast<size_t>(sx0) * 4;
        const uint8_t* p01 = row + static_cast<size_t>(sx1) * 4;
        const uint8_t* p10 = row2 + static_cast<size_t>(sx0) * 4;
        const uint8_t* p11 = row2 + static_cast<size_t>(sx1) * 4;

        const int b = (p00[0] + p01[0] + p10[0] + p11[0] + 2) >> 2;
        const int g = (p00[1] + p01[1] + p10[1] + p11[1] + 2) >> 2;
        const int r = (p00[2] + p01[2] + p10[2] + p11[2] + 2) >> 2;

        const int u = ((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128;
        const int v = ((112 * r - 94 * g - 18 * b + 128) >> 8) + 128;
        uv_out[x] = ClampU8(u);
        uv_out[x + 1] = ClampU8(v);
      }
    }
  }
}

bool DxgiCapture::ConvertWithVideoProcessor(ID3D11Texture2D* src_tex,
                                            std::vector<uint8_t>* out_nv12) {
  context_->CopyResource(gpu_src_bgra_.Get(), src_tex);

  D3D11_VIDEO_PROCESSOR_STREAM stream = {};
  stream.Enable = TRUE;
  stream.pInputSurface = vp_input_view_.Get();

  HRESULT hr = video_context_->VideoProcessorBlt(
      video_processor_.Get(), vp_output_view_.Get(), 0, 1, &stream);
  if (FAILED(hr)) {
    return false;
  }

  context_->CopyResource(staging_nv12_.Get(), gpu_dst_nv12_.Get());

  D3D11_MAPPED_SUBRESOURCE mapped = {};
  hr = context_->Map(staging_nv12_.Get(), 0, D3D11_MAP_READ, 0, &mapped);
  if (FAILED(hr)) {
    return false;
  }

  const size_t y_plane_size =
      static_cast<size_t>(out_width_) * static_cast<size_t>(out_height_);
  const size_t uv_plane_size = y_plane_size / 2;
  out_nv12->resize(y_plane_size + uv_plane_size);

  const uint8_t* src = static_cast<const uint8_t*>(mapped.pData);
  uint8_t* dst_y = out_nv12->data();
  for (int32_t row = 0; row < out_height_; ++row) {
    std::memcpy(dst_y + static_cast<size_t>(row) * out_width_,
                src + static_cast<size_t>(row) * mapped.RowPitch,
                static_cast<size_t>(out_width_));
  }

  const uint8_t* src_uv = src + static_cast<size_t>(out_height_) * mapped.RowPitch;
  uint8_t* dst_uv = out_nv12->data() + y_plane_size;
  const int32_t uv_rows = out_height_ / 2;
  for (int32_t row = 0; row < uv_rows; ++row) {
    std::memcpy(dst_uv + static_cast<size_t>(row) * out_width_,
                src_uv + static_cast<size_t>(row) * mapped.RowPitch,
                static_cast<size_t>(out_width_));
  }

  context_->Unmap(staging_nv12_.Get(), 0);
  return true;
}

bool DxgiCapture::ConvertWithCpuFallback(ID3D11Texture2D* src_tex,
                                         std::vector<uint8_t>* out_nv12) {
  if (!staging_bgra_) {
    if (!InitCpuStagingFallback()) {
      return false;
    }
  }

  context_->CopyResource(staging_bgra_.Get(), src_tex);

  D3D11_MAPPED_SUBRESOURCE mapped = {};
  HRESULT hr = context_->Map(staging_bgra_.Get(), 0, D3D11_MAP_READ, 0, &mapped);
  if (FAILED(hr)) {
    return false;
  }

  const uint8_t* bgra = static_cast<const uint8_t*>(mapped.pData);
  ConvertBgraBufferToNV12(bgra, mapped.RowPitch, out_nv12);

  context_->Unmap(staging_bgra_.Get(), 0);
  return true;
}

void DxgiCapture::CompositePointerOntoNV12(std::vector<uint8_t>* nv12) const {
  if (!nv12 || !pointer_visible_ || !has_pointer_shape_ || src_width_ <= 0 ||
      src_height_ <= 0 || out_width_ <= 0 || out_height_ <= 0) {
    return;
  }

  const size_t y_plane_size =
      static_cast<size_t>(out_width_) * static_cast<size_t>(out_height_);
  if (nv12->size() < y_plane_size + y_plane_size / 2) {
    return;
  }

  const UINT type = pointer_shape_info_.Type;
  const int32_t ptr_w = static_cast<int32_t>(pointer_shape_info_.Width);
  const int32_t ptr_h =
      (type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_MONOCHROME)
          ? static_cast<int32_t>(pointer_shape_info_.Height / 2)
          : static_cast<int32_t>(pointer_shape_info_.Height);
  const UINT pitch = pointer_shape_info_.Pitch;
  if (ptr_w <= 0 || ptr_h <= 0 || pitch == 0) {
    return;
  }

  if (type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_MONOCHROME) {
    const size_t need = static_cast<size_t>(pitch) * static_cast<size_t>(ptr_h) * 2;
    if (pointer_shape_.size() < need) return;
  } else if (type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_COLOR ||
             type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_MASKED_COLOR) {
    const size_t need = static_cast<size_t>(pitch) * static_cast<size_t>(ptr_h);
    if (pitch < static_cast<UINT>(ptr_w) * 4 || pointer_shape_.size() < need) {
      return;
    }
  } else {
    return;
  }

  const double scale_x =
      static_cast<double>(out_width_) / static_cast<double>(src_width_);
  const double scale_y =
      static_cast<double>(out_height_) / static_cast<double>(src_height_);

  const int32_t dst_x0 = std::clamp<int32_t>(
      static_cast<int32_t>(std::floor(static_cast<double>(pointer_x_) * scale_x)),
      0, out_width_);
  const int32_t dst_y0 = std::clamp<int32_t>(
      static_cast<int32_t>(std::floor(static_cast<double>(pointer_y_) * scale_y)),
      0, out_height_);
  const int32_t dst_x1 = std::clamp<int32_t>(
      static_cast<int32_t>(
          std::ceil(static_cast<double>(pointer_x_ + ptr_w) * scale_x)),
      0, out_width_);
  const int32_t dst_y1 = std::clamp<int32_t>(
      static_cast<int32_t>(
          std::ceil(static_cast<double>(pointer_y_ + ptr_h) * scale_y)),
      0, out_height_);
  if (dst_x0 >= dst_x1 || dst_y0 >= dst_y1) {
    return;
  }

  // Round the local RGB patch to even coordinates so 2x2 NV12 chroma blocks
  // are re-encoded cleanly without color bleed.
  const int32_t bx0 = dst_x0 & ~1;
  const int32_t by0 = dst_y0 & ~1;
  const int32_t bx1 = std::min<int32_t>(out_width_, (dst_x1 + 1) & ~1);
  const int32_t by1 = std::min<int32_t>(out_height_, (dst_y1 + 1) & ~1);
  const int32_t bw = bx1 - bx0;
  const int32_t bh = by1 - by0;
  if (bw <= 0 || bh <= 0) return;

  uint8_t* y_plane = nv12->data();
  uint8_t* uv_plane = nv12->data() + y_plane_size;

  // Step 1: Decode the small NV12 patch into RGB.
  std::vector<uint8_t> patch(static_cast<size_t>(bw) * static_cast<size_t>(bh) * 3);
  for (int32_t y = by0; y < by1; ++y) {
    const uint8_t* y_row = y_plane + static_cast<size_t>(y) * out_width_;
    const uint8_t* uv_row = uv_plane + static_cast<size_t>(y / 2) * out_width_;
    uint8_t* p_row = patch.data() + static_cast<size_t>(y - by0) * bw * 3;
    for (int32_t x = bx0; x < bx1; ++x) {
      const int c = static_cast<int>(y_row[x]) - 16;
      const int uv_idx = x & ~1;
      const int d = static_cast<int>(uv_row[uv_idx]) - 128;
      const int e = static_cast<int>(uv_row[uv_idx + 1]) - 128;
      uint8_t* rgb = p_row + static_cast<size_t>(x - bx0) * 3;
      rgb[0] = ClampU8((298 * c + 409 * e + 128) >> 8);
      rgb[1] = ClampU8((298 * c - 100 * d - 208 * e + 128) >> 8);
      rgb[2] = ClampU8((298 * c + 516 * d + 128) >> 8);
    }
  }

  // Step 2: Blend the cursor pixels onto the RGB patch.
  bool any_drawn = false;
  const uint8_t* shape = pointer_shape_.data();
  for (int32_t dy = dst_y0; dy < dst_y1; ++dy) {
    const int32_t sy =
        static_cast<int32_t>(std::floor((static_cast<double>(dy) + 0.5) / scale_y)) -
        pointer_y_;
    if (sy < 0 || sy >= ptr_h) continue;
    uint8_t* p_row = patch.data() + static_cast<size_t>(dy - by0) * bw * 3;

    for (int32_t dx = dst_x0; dx < dst_x1; ++dx) {
      const int32_t sx =
          static_cast<int32_t>(std::floor((static_cast<double>(dx) + 0.5) / scale_x)) -
          pointer_x_;
      if (sx < 0 || sx >= ptr_w) continue;

      uint8_t* rgb = p_row + static_cast<size_t>(dx - bx0) * 3;
      if (type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_MONOCHROME) {
        const uint8_t mask_bit = static_cast<uint8_t>(0x80u >> (sx & 7));
        const size_t byte_x = static_cast<size_t>(sx >> 3);
        const bool and_set =
            (shape[static_cast<size_t>(sy) * pitch + byte_x] & mask_bit) != 0;
        const bool xor_set =
            (shape[static_cast<size_t>(sy + ptr_h) * pitch + byte_x] & mask_bit) !=
            0;
        if (and_set && !xor_set) {
          continue;  // Transparent.
        }
        if (!and_set && !xor_set) {
          rgb[0] = 0;
          rgb[1] = 0;
          rgb[2] = 0;
        } else if (!and_set && xor_set) {
          rgb[0] = 255;
          rgb[1] = 255;
          rgb[2] = 255;
        } else {
          rgb[0] = static_cast<uint8_t>(255 - rgb[0]);
          rgb[1] = static_cast<uint8_t>(255 - rgb[1]);
          rgb[2] = static_cast<uint8_t>(255 - rgb[2]);
        }
        any_drawn = true;
      } else if (type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_COLOR) {
        const uint8_t* px =
            shape + static_cast<size_t>(sy) * pitch + static_cast<size_t>(sx) * 4;
        const uint8_t a = px[3];
        if (a == 0) continue;
        if (a == 255) {
          rgb[0] = px[2];
          rgb[1] = px[1];
          rgb[2] = px[0];
        } else {
          const int inv_a = 255 - a;
          rgb[0] = ClampU8((px[2] * a + rgb[0] * inv_a + 127) / 255);
          rgb[1] = ClampU8((px[1] * a + rgb[1] * inv_a + 127) / 255);
          rgb[2] = ClampU8((px[0] * a + rgb[2] * inv_a + 127) / 255);
        }
        any_drawn = true;
      } else {
        // DXGI_OUTDUPL_POINTER_SHAPE_TYPE_MASKED_COLOR
        const uint8_t* px =
            shape + static_cast<size_t>(sy) * pitch + static_cast<size_t>(sx) * 4;
        if (px[3] == 0) {
          rgb[0] = px[2];
          rgb[1] = px[1];
          rgb[2] = px[0];
          any_drawn = true;
        } else if (px[0] != 0 || px[1] != 0 || px[2] != 0) {
          rgb[0] ^= px[2];
          rgb[1] ^= px[1];
          rgb[2] ^= px[0];
          any_drawn = true;
        }
      }
    }
  }

  if (!any_drawn) return;

  // Step 3: Write the updated RGB patch back into NV12.
  for (int32_t y = by0; y < by1; ++y) {
    const uint8_t* p_row = patch.data() + static_cast<size_t>(y - by0) * bw * 3;
    uint8_t* y_row = y_plane + static_cast<size_t>(y) * out_width_;
    for (int32_t x = bx0; x < bx1; ++x) {
      const uint8_t* rgb = p_row + static_cast<size_t>(x - bx0) * 3;
      const int yv = ((66 * rgb[0] + 129 * rgb[1] + 25 * rgb[2] + 128) >> 8) + 16;
      y_row[x] = ClampU8(yv);
    }

    if ((y & 1) == 0 && (y + 1) < by1) {
      const uint8_t* p_row2 =
          patch.data() + static_cast<size_t>(y + 1 - by0) * bw * 3;
      uint8_t* uv_row = uv_plane + static_cast<size_t>(y / 2) * out_width_;
      for (int32_t x = bx0; x + 1 < bx1; x += 2) {
        const uint8_t* c00 = p_row + static_cast<size_t>(x - bx0) * 3;
        const uint8_t* c01 = c00 + 3;
        const uint8_t* c10 = p_row2 + static_cast<size_t>(x - bx0) * 3;
        const uint8_t* c11 = c10 + 3;
        const int r = (c00[0] + c01[0] + c10[0] + c11[0] + 2) >> 2;
        const int g = (c00[1] + c01[1] + c10[1] + c11[1] + 2) >> 2;
        const int b = (c00[2] + c01[2] + c10[2] + c11[2] + 2) >> 2;
        uv_row[x] = ClampU8(((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128);
        uv_row[x + 1] = ClampU8(((112 * r - 94 * g - 18 * b + 128) >> 8) + 128);
      }
    }
  }
}

bool DxgiCapture::AcquireGdiFrameNV12(std::vector<uint8_t>* out_nv12,
                                      bool* had_update,
                                      std::string* error_out) {
  if (!gdi_mem_dc_ || !gdi_bits_) {
    if (error_out) *error_out = "GDI capture not initialized";
    return false;
  }

  HDC screen_dc = GetDC(nullptr);
  if (!screen_dc) {
    if (error_out) *error_out = "GetDC(nullptr) failed";
    return false;
  }

  const BOOL blt_ok = BitBlt(gdi_mem_dc_, 0, 0, src_width_, src_height_,
                             screen_dc, src_x_, src_y_,
                             SRCCOPY | CAPTUREBLT);
  ReleaseDC(nullptr, screen_dc);
  if (!blt_ok) {
    if (error_out) *error_out = "GDI BitBlt failed";
    return false;
  }

  // Composite the real Windows cursor onto the captured frame.
  CURSORINFO ci = {};
  ci.cbSize = sizeof(ci);
  if (GetCursorInfo(&ci) && (ci.flags & CURSOR_SHOWING) && ci.hCursor) {
    ICONINFO ii = {};
    if (GetIconInfo(ci.hCursor, &ii)) {
      const int cx =
          ci.ptScreenPos.x - src_x_ - static_cast<int>(ii.xHotspot);
      const int cy =
          ci.ptScreenPos.y - src_y_ - static_cast<int>(ii.yHotspot);
      if (cx > -128 && cy > -128 && cx < src_width_ + 128 &&
          cy < src_height_ + 128) {
        DrawIconEx(gdi_mem_dc_, cx, cy, ci.hCursor, 0, 0, 0, nullptr,
                   DI_NORMAL);
      }
      if (ii.hbmMask) DeleteObject(ii.hbmMask);
      if (ii.hbmColor) DeleteObject(ii.hbmColor);
    }
  }

  GdiFlush();

  const size_t pitch = static_cast<size_t>(src_width_) * 4;
  const size_t byte_count = pitch * static_cast<size_t>(src_height_);
  const auto* bgra = static_cast<const uint8_t*>(gdi_bits_);

  if (!first_frame_ && prev_gdi_bgra_.size() == byte_count &&
      std::memcmp(prev_gdi_bgra_.data(), bgra, byte_count) == 0) {
    *had_update = false;
    return true;
  }

  prev_gdi_bgra_.resize(byte_count);
  std::memcpy(prev_gdi_bgra_.data(), bgra, byte_count);

  ConvertBgraBufferToNV12(bgra, pitch, out_nv12);
  first_frame_ = false;
  *had_update = true;
  return true;
}

bool DxgiCapture::AcquireFrameNV12(uint32_t timeout_ms,
                                   std::vector<uint8_t>* out_nv12,
                                   bool* had_update,
                                   bool* access_lost,
                                   std::string* error_out) {
  *had_update = false;
  *access_lost = false;

  if (use_gdi_) {
    return AcquireGdiFrameNV12(out_nv12, had_update, error_out);
  }

  if (!duplication_) {
    if (error_out) *error_out = "DXGI duplication not initialized";
    return false;
  }

  DXGI_OUTDUPL_FRAME_INFO frame_info = {};
  ComPtr<IDXGIResource> resource;
  HRESULT hr = duplication_->AcquireNextFrame(timeout_ms, &frame_info, &resource);

  if (hr == DXGI_ERROR_WAIT_TIMEOUT) {
    return true;
  }
  if (hr == DXGI_ERROR_ACCESS_LOST || hr == DXGI_ERROR_DEVICE_REMOVED ||
      hr == DXGI_ERROR_DEVICE_RESET || hr == DXGI_ERROR_SESSION_DISCONNECTED) {
    *access_lost = true;
    if (error_out) *error_out = FormatHResult("DXGI access lost", hr);
    return false;
  }
  if (FAILED(hr)) {
    if (error_out) *error_out = FormatHResult("AcquireNextFrame failed", hr);
    return false;
  }

  // Ensure ReleaseFrame is always called.
  struct FrameGuard {
    IDXGIOutputDuplication* dup;
    ~FrameGuard() {
      if (dup) dup->ReleaseFrame();
    }
  } guard{duplication_.Get()};

  // Update cached hardware cursor position & shape whenever DXGI reports one.
  bool mouse_dirty = false;
  if (frame_info.LastMouseUpdateTime.QuadPart != 0) {
    const bool next_visible = (frame_info.PointerPosition.Visible != FALSE);
    const int32_t next_x = frame_info.PointerPosition.Position.x;
    const int32_t next_y = frame_info.PointerPosition.Position.y;
    if (next_visible != pointer_visible_ ||
        (next_visible && (next_x != pointer_x_ || next_y != pointer_y_))) {
      mouse_dirty = true;
    }
    pointer_visible_ = next_visible;
    pointer_x_ = next_x;
    pointer_y_ = next_y;

    if (frame_info.PointerShapeBufferSize > 0) {
      std::vector<uint8_t> buf(frame_info.PointerShapeBufferSize);
      UINT required = 0;
      DXGI_OUTDUPL_POINTER_SHAPE_INFO shape_info = {};
      const HRESULT shape_hr = duplication_->GetFramePointerShape(
          frame_info.PointerShapeBufferSize, buf.data(), &required,
          &shape_info);
      if (SUCCEEDED(shape_hr)) {
        pointer_shape_ = std::move(buf);
        pointer_shape_info_ = shape_info;
        has_pointer_shape_ = true;
        mouse_dirty = true;
      }
    }
  }

  // Emit on desktop pixel updates, first frame, or hardware cursor movement.
  const bool desktop_dirty =
      first_frame_ || frame_info.LastPresentTime.QuadPart != 0 ||
      frame_info.TotalMetadataBufferSize > 0 ||
      frame_info.AccumulatedFrames > 0;
  if (!desktop_dirty) {
    if (!mouse_dirty || last_nv12_base_.empty()) {
      return true;
    }
    *out_nv12 = last_nv12_base_;
    CompositePointerOntoNV12(out_nv12);
    *had_update = true;
    return true;
  }

  ComPtr<ID3D11Texture2D> desktop_tex;
  hr = resource.As(&desktop_tex);
  if (FAILED(hr) || !desktop_tex) {
    if (error_out) *error_out = FormatHResult("Query ID3D11Texture2D failed", hr);
    return false;
  }

  D3D11_TEXTURE2D_DESC tex_desc = {};
  desktop_tex->GetDesc(&tex_desc);
  if (static_cast<int32_t>(tex_desc.Width) != src_width_ ||
      static_cast<int32_t>(tex_desc.Height) != src_height_) {
    *access_lost = true;
    if (error_out) *error_out = "Display mode changed";
    return false;
  }

  bool ok = false;
  if (use_video_processor_) {
    ok = ConvertWithVideoProcessor(desktop_tex.Get(), &last_nv12_base_);
    if (!ok) {
      // Permanently fall back to CPU staging if VideoProcessorBlt fails.
      use_video_processor_ = false;
      ok = ConvertWithCpuFallback(desktop_tex.Get(), &last_nv12_base_);
    }
  } else {
    ok = ConvertWithCpuFallback(desktop_tex.Get(), &last_nv12_base_);
  }

  if (!ok) {
    if (error_out) *error_out = "Failed to convert DXGI frame to NV12";
    return false;
  }

  *out_nv12 = last_nv12_base_;
  CompositePointerOntoNV12(out_nv12);

  first_frame_ = false;
  *had_update = true;
  return true;
}

}  // namespace bao_screen
