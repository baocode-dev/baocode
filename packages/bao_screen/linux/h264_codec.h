#ifndef BAO_SCREEN_LINUX_H264_CODEC_H_
#define BAO_SCREEN_LINUX_H264_CODEC_H_

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace bao_screen {

// Color/scaling helpers (works for both X11 BGRX/BGRA and PipeWire BGRX/RGBX).
void ScaleAndConvertBgraToI420(const uint8_t* src,
                               int32_t src_w,
                               int32_t src_h,
                               int32_t src_stride,
                               bool swap_rb,
                               int32_t dst_w,
                               int32_t dst_h,
                               std::vector<uint8_t>* out_i420);

void ConvertI420ToRgba(const uint8_t* y_plane,
                       const uint8_t* u_plane,
                       const uint8_t* v_plane,
                       int32_t y_stride,
                       int32_t uv_stride,
                       int32_t width,
                       int32_t height,
                       std::vector<uint8_t>* out_rgba);

// Runtime-loaded OpenH264 encoder (via dlopen, zero compile-time OpenH264
// headers or link-time shared library requirements).
class LinuxH264Encoder {
 public:
  LinuxH264Encoder() = default;
  ~LinuxH264Encoder();

  LinuxH264Encoder(const LinuxH264Encoder&) = delete;
  LinuxH264Encoder& operator=(const LinuxH264Encoder&) = delete;

  static bool IsRuntimeAvailable();

  bool Initialize(int32_t width,
                  int32_t height,
                  int32_t fps,
                  int32_t bitrate_kbps,
                  std::string* error_out);
  void Shutdown();

  bool EncodeI420(const uint8_t* i420_data,
                  size_t i420_size,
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

 private:
  void* encoder_ = nullptr;
  int32_t width_ = 0;
  int32_t height_ = 0;
  int32_t fps_ = 15;
  int32_t bitrate_kbps_ = 1500;
  uint64_t frame_index_ = 0;

  std::vector<uint8_t> cached_sps_;
  std::vector<uint8_t> cached_pps_;
};

// Runtime-loaded OpenH264 decoder (via dlopen).
class LinuxH264Decoder {
 public:
  LinuxH264Decoder() = default;
  ~LinuxH264Decoder();

  LinuxH264Decoder(const LinuxH264Decoder&) = delete;
  LinuxH264Decoder& operator=(const LinuxH264Decoder&) = delete;

  bool Initialize(std::string* error_out);
  void Shutdown();

  // Decodes an Annex-B H.264 access unit into RGBA8888.
  // Returns true if a decoded frame was produced in |out_rgba|.
  bool DecodeToRgba(const uint8_t* annexb_data,
                    size_t annexb_size,
                    bool is_idr,
                    std::vector<uint8_t>* out_rgba,
                    int32_t* out_width,
                    int32_t* out_height);

 private:
  void* decoder_ = nullptr;
  bool waiting_for_idr_ = true;
};

}  // namespace bao_screen

#endif  // BAO_SCREEN_LINUX_H264_CODEC_H_
