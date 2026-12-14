#ifndef BAO_SCREEN_WINDOWS_DXGI_CAPTURE_H_
#define BAO_SCREEN_WINDOWS_DXGI_CAPTURE_H_

#include <d3d11.h>
#include <dxgi1_2.h>
#include <windows.h>
#include <wrl/client.h>

#include <cstdint>
#include <string>
#include <vector>

namespace bao_screen {

struct WinDisplayInfo {
  int32_t id = 0;
  std::string name;
  int32_t width = 0;
  int32_t height = 0;
  double scale = 1.0;
  int32_t x = 0;
  int32_t y = 0;
  bool primary = false;
  bool active = false;
  bool use_gdi = false;
  uint32_t adapter_index = 0;
  uint32_t output_index = 0;
  HMONITOR monitor = nullptr;
  std::wstring device_name;
};

struct WinDisplayMode {
  int32_t width = 0;
  int32_t height = 0;
  double scale = 1.0;
  int32_t refresh_hz = 0;
  bool current = false;
};

// Enumerates all attached desktop outputs. Uses Win32 EnumDisplayMonitors (GDI)
// in RDP sessions (SM_REMOTESESSION) or whenever DXGI returns 0 outputs;
// otherwise enumerates all DXGI adapters and outputs (multi-GPU safe).
std::vector<WinDisplayInfo> EnumerateDisplays(HWND active_hwnd);

// Lists deduplicated OS display resolution modes for |display|.
std::vector<WinDisplayMode> ListDisplayModes(const WinDisplayInfo& display);

// Applies a temporary (non-persistent) OS resolution change on |display|.
bool SetDisplayResolution(const WinDisplayInfo& display,
                          int32_t width,
                          int32_t height);

class DxgiCapture {
 public:
  DxgiCapture() = default;
  ~DxgiCapture();

  DxgiCapture(const DxgiCapture&) = delete;
  DxgiCapture& operator=(const DxgiCapture&) = delete;

  // Initializes capture for |display|. In RDP sessions or when |force_gdi| or
  // |display.use_gdi| is set, uses GDI BitBlt directly without touching D3D11
  // or DXGI. On console sessions, tries DXGI Desktop Duplication first and
  // falls back automatically to GDI BitBlt if DXGI initialization fails.
  bool Initialize(const WinDisplayInfo& display,
                  int32_t max_width,
                  int32_t max_height,
                  bool force_gdi,
                  std::string* error_out);

  void Shutdown();

  // Acquires a new desktop frame when available and converts/scales it to NV12.
  // Returns true on normal operation (even when timed out / unchanged, in which
  // case |had_update| is false). Returns false on fatal or recoverable error;
  // if |access_lost| is true, caller should re-initialize (e.g. UAC / lock
  // screen / mode change).
  bool AcquireFrameNV12(uint32_t timeout_ms,
                        std::vector<uint8_t>* out_nv12,
                        bool* had_update,
                        bool* access_lost,
                        std::string* error_out);

  int32_t source_width() const { return src_width_; }
  int32_t source_height() const { return src_height_; }
  int32_t output_width() const { return out_width_; }
  int32_t output_height() const { return out_height_; }
  bool is_gdi() const { return use_gdi_; }

 private:
  bool InitDxgiCapture(const WinDisplayInfo& display,
                       int32_t max_width,
                       int32_t max_height,
                       std::string* error_out);
  bool InitGdiCapture(const WinDisplayInfo& display,
                      int32_t max_width,
                      int32_t max_height,
                      std::string* error_out);
  bool AcquireGdiFrameNV12(std::vector<uint8_t>* out_nv12,
                           bool* had_update,
                           std::string* error_out);

  bool InitVideoProcessor();
  bool InitCpuStagingFallback();
  bool ConvertWithVideoProcessor(ID3D11Texture2D* src_tex,
                                 std::vector<uint8_t>* out_nv12);
  bool ConvertWithCpuFallback(ID3D11Texture2D* src_tex,
                              std::vector<uint8_t>* out_nv12);
  void ConvertBgraBufferToNV12(const uint8_t* bgra,
                               size_t pitch,
                               std::vector<uint8_t>* out_nv12) const;
  void CompositePointerOntoNV12(std::vector<uint8_t>* nv12) const;

  // DXGI / D3D11 capture state (console sessions).
  Microsoft::WRL::ComPtr<ID3D11Device> device_;
  Microsoft::WRL::ComPtr<ID3D11DeviceContext> context_;
  Microsoft::WRL::ComPtr<IDXGIOutputDuplication> duplication_;

  // GPU VideoProcessor path (BGRA -> scaled NV12).
  bool use_video_processor_ = false;
  Microsoft::WRL::ComPtr<ID3D11VideoDevice> video_device_;
  Microsoft::WRL::ComPtr<ID3D11VideoContext> video_context_;
  Microsoft::WRL::ComPtr<ID3D11VideoProcessorEnumerator> vp_enum_;
  Microsoft::WRL::ComPtr<ID3D11VideoProcessor> video_processor_;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> gpu_src_bgra_;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> gpu_dst_nv12_;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> staging_nv12_;
  Microsoft::WRL::ComPtr<ID3D11VideoProcessorInputView> vp_input_view_;
  Microsoft::WRL::ComPtr<ID3D11VideoProcessorOutputView> vp_output_view_;

  // CPU fallback path for DXGI.
  Microsoft::WRL::ComPtr<ID3D11Texture2D> staging_bgra_;

  // DXGI hardware cursor state + cursor-free NV12 cache for mouse-only frames.
  std::vector<uint8_t> pointer_shape_;
  DXGI_OUTDUPL_POINTER_SHAPE_INFO pointer_shape_info_ = {};
  bool has_pointer_shape_ = false;
  bool pointer_visible_ = false;
  int32_t pointer_x_ = 0;
  int32_t pointer_y_ = 0;
  std::vector<uint8_t> last_nv12_base_;

  // GDI BitBlt capture state (RDP sessions & virtual adapter fallback).
  bool use_gdi_ = false;
  HDC gdi_mem_dc_ = nullptr;
  HBITMAP gdi_dib_ = nullptr;
  HGDIOBJ gdi_old_bmp_ = nullptr;
  void* gdi_bits_ = nullptr;
  std::vector<uint8_t> prev_gdi_bgra_;

  int32_t src_x_ = 0;
  int32_t src_y_ = 0;
  int32_t src_width_ = 0;
  int32_t src_height_ = 0;
  int32_t out_width_ = 0;
  int32_t out_height_ = 0;
  bool first_frame_ = true;
};

}  // namespace bao_screen

#endif  // BAO_SCREEN_WINDOWS_DXGI_CAPTURE_H_
