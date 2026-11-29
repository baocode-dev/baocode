#include "dxgi_capture.h"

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

}  // namespace

std::vector<WinDisplayInfo> EnumerateDisplays(HWND active_hwnd) {
  std::vector<WinDisplayInfo> displays;

  ComPtr<IDXGIFactory1> factory;
  if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory))) || !factory) {
    return displays;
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
        DISPLAY_DEVICEW dd = {};
        dd.cb = sizeof(dd);
        if (EnumDisplayDevicesW(mi.szDevice, 0, &dd, 0) &&
            dd.DeviceString[0] != L'\0') {
          info.name = WideToUtf8(dd.DeviceString);
        } else {
          info.name = WideToUtf8(mi.szDevice);
        }
      } else {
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

  if (!any_active && !displays.empty()) {
    bool marked = false;
    for (auto& d : displays) {
      if (d.primary) {
        d.active = true;
        marked = true;
        break;
      }
    }
    if (!marked) {
      displays[0].active = true;
    }
  }

  return displays;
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
  src_width_ = 0;
  src_height_ = 0;
  out_width_ = 0;
  out_height_ = 0;
  first_frame_ = true;
}

bool DxgiCapture::Initialize(uint32_t adapter_index,
                             uint32_t output_index,
                             int32_t max_width,
                             int32_t max_height,
                             std::string* error_out) {
  Shutdown();

  ComPtr<IDXGIFactory1> factory;
  HRESULT hr = CreateDXGIFactory1(IID_PPV_ARGS(&factory));
  if (FAILED(hr) || !factory) {
    if (error_out) *error_out = FormatHResult("CreateDXGIFactory1 failed", hr);
    return false;
  }

  ComPtr<IDXGIAdapter1> adapter;
  hr = factory->EnumAdapters1(adapter_index, &adapter);
  if (FAILED(hr) || !adapter) {
    if (error_out) *error_out = FormatHResult("EnumAdapters1 failed", hr);
    return false;
  }

  ComPtr<IDXGIOutput> output;
  hr = adapter->EnumOutputs(output_index, &output);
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
    // Retry without VIDEO_SUPPORT for software/VM adapters.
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
  const size_t pitch = mapped.RowPitch;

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

  context_->Unmap(staging_bgra_.Get(), 0);
  return true;
}

bool DxgiCapture::AcquireFrameNV12(uint32_t timeout_ms,
                                   std::vector<uint8_t>* out_nv12,
                                   bool* had_update,
                                   bool* access_lost,
                                   std::string* error_out) {
  *had_update = false;
  *access_lost = false;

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

  // Only emit when there are actual desktop pixel updates (or on first frame).
  const bool visual_dirty =
      first_frame_ || frame_info.LastPresentTime.QuadPart != 0 ||
      frame_info.TotalMetadataBufferSize > 0 ||
      frame_info.AccumulatedFrames > 0;
  if (!visual_dirty) {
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
    ok = ConvertWithVideoProcessor(desktop_tex.Get(), out_nv12);
    if (!ok) {
      // Fallback transparently to CPU path if VideoProcessorBlt fails.
      use_video_processor_ = false;
      ok = ConvertWithCpuFallback(desktop_tex.Get(), out_nv12);
    }
  } else {
    ok = ConvertWithCpuFallback(desktop_tex.Get(), out_nv12);
  }

  if (!ok) {
    if (error_out) *error_out = "Failed to convert DXGI frame to NV12";
    return false;
  }

  first_frame_ = false;
  *had_update = true;
  return true;
}

}  // namespace bao_screen
