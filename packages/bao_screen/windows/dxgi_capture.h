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
  uint32_t adapter_index = 0;
  uint32_t output_index = 0;
  HMONITOR monitor = nullptr;
};

// Enumerates all attached desktop outputs across all DXGI adapters
// (correctly handling multi-GPU / hybrid laptop configurations).
std::vector<WinDisplayInfo> EnumerateDisplays(HWND active_hwnd);

class DxgiCapture {
 public:
  DxgiCapture() = default;
  ~DxgiCapture();

  DxgiCapture(const DxgiCapture&) = delete;
  DxgiCapture& operator=(const DxgiCapture&) = delete;

  bool Initialize(uint32_t adapter_index,
                  uint32_t output_index,
                  int32_t max_width,
                  int32_t max_height,
                  std::string* error_out);

  void Shutdown();

  // Acquires a new desktop frame when available and converts/scales it to NV12.
  // Returns true on normal operation (even when timed out with no visual
  // update, in which case |had_update| is false). Returns false on fatal or
  // recoverable error; if |access_lost| is true, caller should re-initialize
  // (e.g. UAC / lock screen / mode change).
  bool AcquireFrameNV12(uint32_t timeout_ms,
                        std::vector<uint8_t>* out_nv12,
                        bool* had_update,
                        bool* access_lost,
                        std::string* error_out);

  int32_t source_width() const { return src_width_; }
  int32_t source_height() const { return src_height_; }
  int32_t output_width() const { return out_width_; }
  int32_t output_height() const { return out_height_; }

 private:
  bool InitVideoProcessor();
  bool InitCpuStagingFallback();
  bool ConvertWithVideoProcessor(ID3D11Texture2D* src_tex,
                                 std::vector<uint8_t>* out_nv12);
  bool ConvertWithCpuFallback(ID3D11Texture2D* src_tex,
                              std::vector<uint8_t>* out_nv12);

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

  // CPU fallback path (staging BGRA -> bilinear scale + BGRA->NV12).
  Microsoft::WRL::ComPtr<ID3D11Texture2D> staging_bgra_;

  int32_t src_width_ = 0;
  int32_t src_height_ = 0;
  int32_t out_width_ = 0;
  int32_t out_height_ = 0;
  bool first_frame_ = true;
};

}  // namespace bao_screen

#endif  // BAO_SCREEN_WINDOWS_DXGI_CAPTURE_H_
