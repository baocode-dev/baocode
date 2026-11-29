#ifndef BAO_SCREEN_WINDOWS_MF_H264_ENCODER_H_
#define BAO_SCREEN_WINDOWS_MF_H264_ENCODER_H_

#include <codecapi.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mftransform.h>
#include <strmif.h>
#include <windows.h>
#include <wrl/client.h>

#include <cstdint>
#include <string>
#include <vector>

namespace bao_screen {

// Reference-counted Media Foundation lifetime guard.
class MfSessionGuard {
 public:
  MfSessionGuard();
  ~MfSessionGuard();

  MfSessionGuard(const MfSessionGuard&) = delete;
  MfSessionGuard& operator=(const MfSessionGuard&) = delete;

  bool ok() const { return ok_; }

 private:
  bool ok_ = false;
};

class MfH264Encoder {
 public:
  MfH264Encoder() = default;
  ~MfH264Encoder();

  MfH264Encoder(const MfH264Encoder&) = delete;
  MfH264Encoder& operator=(const MfH264Encoder&) = delete;

  bool Initialize(int32_t width,
                  int32_t height,
                  int32_t fps,
                  int32_t bitrate_kbps,
                  std::string* error_out);

  void Shutdown();

  // Encodes a single NV12 frame (width * height * 3 / 2 bytes) into Annex-B
  // H.264 NAL units. Sets |out_is_idr| and |out_has_sps_pps|.
  bool EncodeNV12(const uint8_t* nv12_data,
                  size_t nv12_size,
                  int64_t timestamp_ms,
                  bool force_idr,
                  std::vector<uint8_t>* out_annexb,
                  bool* out_is_idr,
                  bool* out_has_sps_pps,
                  std::string* error_out);

  bool SetBitrate(int32_t bitrate_kbps);
  bool RequestKeyFrame();

  int32_t width() const { return width_; }
  int32_t height() const { return height_; }
  bool is_hardware() const { return is_hardware_; }

 private:
  bool TryConfigureMft(Microsoft::WRL::ComPtr<IMFTransform> mft,
                       bool hardware,
                       int32_t width,
                       int32_t height,
                       int32_t fps,
                       int32_t bitrate_kbps,
                       std::string* error_out);

  bool DrainSyncOutput(std::vector<uint8_t>* out_annexb,
                       bool* out_is_idr,
                       bool* out_has_sps_pps,
                       std::string* error_out);

  bool DrainAsyncOutput(std::vector<uint8_t>* out_annexb,
                        bool* out_is_idr,
                        bool* out_has_sps_pps,
                        std::string* error_out);

  bool ReadOutputSample(IMFSample* sample,
                        std::vector<uint8_t>* out_annexb,
                        bool* out_is_idr,
                        bool* out_has_sps_pps);

  void CacheSpsPpsFromBuffer(const uint8_t* data,
                             size_t size,
                             bool* has_sps_pps,
                             bool* has_idr);

  MfSessionGuard mf_guard_;
  Microsoft::WRL::ComPtr<IMFTransform> encoder_;
  Microsoft::WRL::ComPtr<ICodecAPI> codec_api_;
  Microsoft::WRL::ComPtr<IMFMediaEventGenerator> event_gen_;

  int32_t width_ = 0;
  int32_t height_ = 0;
  int32_t fps_ = 30;
  int32_t bitrate_kbps_ = 1500;
  bool is_hardware_ = false;
  bool is_async_ = false;
  int pending_input_requests_ = 0;
  bool mft_provides_samples_ = false;
  DWORD output_buffer_size_ = 0;
  uint64_t frame_index_ = 0;

  std::vector<uint8_t> cached_sps_;
  std::vector<uint8_t> cached_pps_;
};

}  // namespace bao_screen

#endif  // BAO_SCREEN_WINDOWS_MF_H264_ENCODER_H_
