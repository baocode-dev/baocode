#ifndef BAO_SCREEN_WINDOWS_MF_H264_DECODER_H_
#define BAO_SCREEN_WINDOWS_MF_H264_DECODER_H_

#include <flutter/texture_registrar.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mftransform.h>
#include <windows.h>
#include <wrl/client.h>

#include <cstdint>
#include <memory>
#include <mutex>
#include <vector>

#include "mf_h264_encoder.h"

namespace bao_screen {

class MfH264Viewer {
 public:
  MfH264Viewer(uint32_t viewer_id, flutter::TextureRegistrar* registrar);
  ~MfH264Viewer();

  MfH264Viewer(const MfH264Viewer&) = delete;
  MfH264Viewer& operator=(const MfH264Viewer&) = delete;

  bool Initialize();
  void Dispose(bool unregister_texture = true);

  // Feeds an Annex-B H.264 access unit. Decoded frames update the internal
  // RGBA8888 buffer and notify Flutter via MarkTextureFrameAvailable.
  void DecodeFrame(const uint8_t* annexb_data,
                   size_t annexb_size,
                   uint8_t flags,
                   uint16_t width_hint,
                   uint16_t height_hint,
                   uint32_t ts_ms);

  uint32_t viewer_id() const { return viewer_id_; }
  int64_t texture_id() const { return texture_id_; }

 private:
  bool InitDecoderMft();
  bool ConfigureOutputType();
  void DrainDecoderOutputs();
  void ConvertNv12ToRgba(const uint8_t* nv12,
                         size_t nv12_len,
                         int32_t stride,
                         int32_t width,
                         int32_t height);

  struct FrameState {
    std::mutex mutex;
    std::shared_ptr<std::vector<uint8_t>> latest_rgba;
    size_t latest_width = 0;
    size_t latest_height = 0;
  };

  struct PixelBufferHold {
    std::shared_ptr<std::vector<uint8_t>> pixels;
    FlutterDesktopPixelBuffer desc = {};
  };
  static void ReleasePixelBufferHold(void* context);
  static const FlutterDesktopPixelBuffer* CopyPixelBufferFromState(
      const std::shared_ptr<FrameState>& state,
      size_t width,
      size_t height);

  MfSessionGuard mf_guard_;
  uint32_t viewer_id_ = 0;
  flutter::TextureRegistrar* registrar_ = nullptr;
  int64_t texture_id_ = -1;
  std::unique_ptr<flutter::TextureVariant> texture_variant_;

  std::mutex decode_mutex_;
  Microsoft::WRL::ComPtr<IMFTransform> decoder_;
  bool decoder_ready_ = false;
  bool waiting_for_idr_ = true;
  bool mft_provides_samples_ = false;
  DWORD output_buffer_size_ = 0;
  int32_t frame_width_ = 0;
  int32_t frame_height_ = 0;
  int32_t output_stride_ = 0;

  std::shared_ptr<FrameState> frame_state_;
};

}  // namespace bao_screen

#endif  // BAO_SCREEN_WINDOWS_MF_H264_DECODER_H_
