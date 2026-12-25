#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif

#include "h264_codec.h"

#include <dlfcn.h>

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <mutex>

namespace bao_screen {

namespace {

// Exact Cisco OpenH264 v2.x ABI declarations (codec_def.h, codec_app_def.h,
// codec_api.h) so we can dlopen libopenh264.so (bundled v2.6.0 or system
// v2.0-v2.6) cleanly on Ubuntu 20.04+ x64 & arm64 with zero compile-time
// header dependencies.
constexpr int kMaxLayerNumOfFrame = 128;

enum WelsVideoFormatType : int {
  kVideoFormatI420 = 23,
};

enum WelsVideoFrameType : int {
  kVideoFrameTypeInvalid = 0,
  kVideoFrameTypeIDR = 1,
  kVideoFrameTypeI = 2,
  kVideoFrameTypeP = 3,
  kVideoFrameTypeSkip = 4,
  kVideoFrameTypeIPMixed = 5,
};

enum WelsUsageType : int {
  kCameraVideoRealTime = 0,
  kScreenContentRealTime = 1,
};

enum WelsRcModes : int {
  kRcQualityMode = 0,
  kRcBitrateMode = 1,
  kRcBufferBasedMode = 2,
  kRcTimestampMode = 3,
  kRcBitrateModePostSkip = 4,
  kRcOffMode = -1,
};

enum WelsEncoderOption : int {
  kEncoderOptionDataFormat = 0,
  kEncoderOptionIdrInterval = 1,
  kEncoderOptionSvcEncodeParamBase = 2,
  kEncoderOptionSvcEncodeParamExt = 3,
  kEncoderOptionFrameRate = 4,
  kEncoderOptionBitrate = 5,
  kEncoderOptionMaxBitrate = 6,
};

enum WelsLayerNum : int {
  kSpatialLayer0 = 0,
  kSpatialLayerAll = 4,
};

enum WelsErrorConIdc : int {
  kErrorConDisable = 0,
  kErrorConSliceCopy = 2,
  kErrorConSliceCopyCrossIdr = 4,
  kErrorConSliceMvCopyCrossIdr = 6,
};

enum WelsVideoBitstreamType : int {
  kVideoBitstreamAvc = 0,
  kVideoBitstreamSvc = 1,
};

enum WelsDecodingState : int {
  kDsErrorFree = 0x00,
};

struct WelsOpenH264Version {
  unsigned int uMajor;
  unsigned int uMinor;
  unsigned int uRevision;
  unsigned int uReserved;
};

struct WelsEncParamBase {
  WelsUsageType iUsageType;
  int iPicWidth;
  int iPicHeight;
  int iTargetBitrate;
  WelsRcModes iRCMode;
  float fMaxFrameRate;
};

struct WelsSourcePicture {
  int iColorFormat;
  int iStride[4];
  unsigned char* pData[4];
  int iPicWidth;
  int iPicHeight;
  long long uiTimeStamp;
  bool bPsnrY;
  bool bPsnrU;
  bool bPsnrV;
};

// OpenH264 v2.0 - v2.5 (libopenh264.so.5 / .6 / .7): no rPsnr field.
struct WelsLayerBSInfoV25 {
  unsigned char uiTemporalId;
  unsigned char uiSpatialId;
  unsigned char uiQualityId;
  WelsVideoFrameType eFrameType;
  unsigned char uiLayerType;
  int iSubSeqId;
  int iNalCount;
  int* pNalLengthInByte;
  unsigned char* pBsBuf;
};

struct WelsFrameBSInfoV25 {
  int iLayerNum;
  WelsLayerBSInfoV25 sLayerInfo[kMaxLayerNumOfFrame];
  WelsVideoFrameType eFrameType;
  int iFrameSizeInBytes;
  long long uiTimeStamp;
};

// OpenH264 v2.6+ (libopenh264.so.8): added float rPsnr[3] to SLayerBSInfo.
struct WelsLayerBSInfoV26 {
  unsigned char uiTemporalId;
  unsigned char uiSpatialId;
  unsigned char uiQualityId;
  WelsVideoFrameType eFrameType;
  unsigned char uiLayerType;
  int iSubSeqId;
  int iNalCount;
  int* pNalLengthInByte;
  unsigned char* pBsBuf;
  float rPsnr[3];
};

struct WelsFrameBSInfoV26 {
  int iLayerNum;
  WelsLayerBSInfoV26 sLayerInfo[kMaxLayerNumOfFrame];
  WelsVideoFrameType eFrameType;
  int iFrameSizeInBytes;
  long long uiTimeStamp;
};

struct WelsBitrateInfo {
  WelsLayerNum iLayer;
  int iBitrate;
};

struct WelsVideoProperty {
  unsigned int size;
  WelsVideoBitstreamType eVideoBsType;
};

struct WelsDecodingParam {
  char* pFileNameRestructed;
  unsigned int uiCpuLoad;
  unsigned char uiTargetDqLayer;
  WelsErrorConIdc eEcActiveIdc;
  bool bParseOnly;
  WelsVideoProperty sVideoProperty;
};

struct WelsSysMemBuffer {
  int iWidth;
  int iHeight;
  int iFormat;
  int iStride[2];
};

struct WelsBufferInfo {
  int iBufferStatus;
  unsigned long long uiInBsTimeStamp;
  unsigned long long uiOutYuvTimeStamp;
  union {
    WelsSysMemBuffer sSystemBuffer;
  } UsrData;
  unsigned char* pDst[3];
};

// Exact C++ virtual interface matching OpenH264 v2.x ISVCEncoder.
class WelsISVCEncoder {
 public:
  virtual int Initialize(const WelsEncParamBase* pParam) = 0;
  virtual int InitializeExt(const void* pParam) = 0;
  virtual int GetDefaultParams(void* pParam) = 0;
  virtual int Uninitialize() = 0;
  virtual int EncodeFrame(const WelsSourcePicture* kpSrcPic,
                          void* pBsInfo) = 0;
  virtual int EncodeParameterSets(void* pBsInfo) = 0;
  virtual int ForceIntraFrame(bool bIDR, int iLayerId = -1) = 0;
  virtual int SetOption(WelsEncoderOption eOptionId, void* pOption) = 0;
  virtual int GetOption(WelsEncoderOption eOptionId, void* pOption) = 0;
  virtual ~WelsISVCEncoder() {}
};

// Exact C++ virtual interface matching OpenH264 v2.x ISVCDecoder.
class WelsISVCDecoder {
 public:
  virtual long Initialize(const WelsDecodingParam* pParam) = 0;
  virtual long Uninitialize() = 0;
  virtual WelsDecodingState DecodeFrame(const unsigned char* pSrc,
                                        int iSrcLen,
                                        unsigned char** ppDst,
                                        int* pStride,
                                        int& iWidth,
                                        int& iHeight) = 0;
  virtual WelsDecodingState DecodeFrameNoDelay(const unsigned char* pSrc,
                                               int iSrcLen,
                                               unsigned char** ppDst,
                                               WelsBufferInfo* pDstInfo) = 0;
  virtual WelsDecodingState DecodeFrame2(const unsigned char* pSrc,
                                         int iSrcLen,
                                         unsigned char** ppDst,
                                         WelsBufferInfo* pDstInfo) = 0;
  virtual WelsDecodingState FlushFrame(unsigned char** ppDst,
                                       WelsBufferInfo* pDstInfo) = 0;
  virtual WelsDecodingState DecodeParser(const unsigned char* pSrc,
                                         int iSrcLen,
                                         void* pDstInfo) = 0;
  virtual WelsDecodingState DecodeFrameEx(const unsigned char* pSrc,
                                          int iSrcLen,
                                          unsigned char* pDst,
                                          int iDstStride,
                                          int& iDstLen,
                                          int& iWidth,
                                          int& iHeight,
                                          int& iColorFormat) = 0;
  virtual long SetOption(int eOptionId, void* pOption) = 0;
  virtual long GetOption(int eOptionId, void* pOption) = 0;
  virtual ~WelsISVCDecoder() {}
};

struct OpenH264Api {
  using CreateEncoderFn = int (*)(WelsISVCEncoder**);
  using DestroyEncoderFn = void (*)(WelsISVCEncoder*);
  using CreateDecoderFn = long (*)(WelsISVCDecoder**);
  using DestroyDecoderFn = void (*)(WelsISVCDecoder*);
  using GetCodecVersionExFn = void (*)(WelsOpenH264Version*);
  using GetCodecVersionFn = WelsOpenH264Version (*)();

  void* handle = nullptr;
  CreateEncoderFn create_encoder = nullptr;
  DestroyEncoderFn destroy_encoder = nullptr;
  CreateDecoderFn create_decoder = nullptr;
  DestroyDecoderFn destroy_decoder = nullptr;
  bool has_layer_psnr = false;  // True for OpenH264 >= 2.6.0 (SO major >= 8).
  bool loaded = false;
  bool attempted = false;
};

void LoadOpenH264(OpenH264Api* api) {
  std::vector<std::string> candidates;

  // 1. First check beside libbao_screen_plugin.so ($ORIGIN, i.e. bundle/lib/).
  Dl_info dl_info = {};
  if (dladdr(reinterpret_cast<const void*>(&LoadOpenH264), &dl_info) != 0 &&
      dl_info.dli_fname && *dl_info.dli_fname) {
    std::string self_path(dl_info.dli_fname);
    const size_t slash = self_path.find_last_of('/');
    if (slash != std::string::npos) {
      const std::string plugin_dir = self_path.substr(0, slash);
      candidates.emplace_back(plugin_dir + "/libopenh264.so");
      candidates.emplace_back(plugin_dir + "/libopenh264.so.8");
      candidates.emplace_back(plugin_dir + "/libopenh264.so.7");
      candidates.emplace_back(plugin_dir + "/libopenh264.so.6");
      candidates.emplace_back(plugin_dir + "/libopenh264.so.5");
    }
  }

  // 2. Explicit user/environment override.
  if (const char* env_path = std::getenv("BAO_OPENH264_PATH");
      env_path && *env_path) {
    candidates.emplace_back(env_path);
  }

  // 3. System-installed OpenH264 shared libraries.
  candidates.emplace_back("libopenh264.so.8");
  candidates.emplace_back("libopenh264.so.7");
  candidates.emplace_back("libopenh264.so.6");
  candidates.emplace_back("libopenh264.so.5");
  candidates.emplace_back("libopenh264.so");

  for (const auto& name : candidates) {
    void* h = dlopen(name.c_str(), RTLD_NOW | RTLD_LOCAL);
    if (!h) continue;
    auto ce = reinterpret_cast<OpenH264Api::CreateEncoderFn>(
        dlsym(h, "WelsCreateSVCEncoder"));
    auto de = reinterpret_cast<OpenH264Api::DestroyEncoderFn>(
        dlsym(h, "WelsDestroySVCEncoder"));
    auto cd = reinterpret_cast<OpenH264Api::CreateDecoderFn>(
        dlsym(h, "WelsCreateDecoder"));
    auto dd = reinterpret_cast<OpenH264Api::DestroyDecoderFn>(
        dlsym(h, "WelsDestroyDecoder"));
    if (ce && de && cd && dd) {
      WelsOpenH264Version ver = {};
      auto get_ver_ex = reinterpret_cast<OpenH264Api::GetCodecVersionExFn>(
          dlsym(h, "WelsGetCodecVersionEx"));
      auto get_ver = reinterpret_cast<OpenH264Api::GetCodecVersionFn>(
          dlsym(h, "WelsGetCodecVersion"));
      if (get_ver_ex) {
        get_ver_ex(&ver);
      } else if (get_ver) {
        ver = get_ver();
      }
      api->handle = h;
      api->create_encoder = ce;
      api->destroy_encoder = de;
      api->create_decoder = cd;
      api->destroy_decoder = dd;
      api->has_layer_psnr =
          (ver.uMajor > 2U) || (ver.uMajor == 2U && ver.uMinor >= 6U);
      api->loaded = true;
      return;
    }
    dlclose(h);
  }
}

OpenH264Api& GetOpenH264() {
  static OpenH264Api api;
  static std::mutex mu;
  std::lock_guard<std::mutex> lock(mu);
  if (api.attempted) {
    return api;
  }
  api.attempted = true;
  LoadOpenH264(&api);
  return api;
}

template <typename FrameBsInfoT>
bool EncodeAndExtractLayers(WelsISVCEncoder* enc,
                            const WelsSourcePicture& pic,
                            std::vector<uint8_t>* raw_out,
                            bool* is_idr_out,
                            bool* skipped_out) {
  FrameBsInfoT bs_info = {};
  if (enc->EncodeFrame(&pic, &bs_info) != 0) {
    return false;
  }
  if (bs_info.eFrameType == kVideoFrameTypeSkip ||
      bs_info.eFrameType == kVideoFrameTypeInvalid) {
    *skipped_out = true;
    return true;
  }
  *skipped_out = false;
  *is_idr_out = (bs_info.eFrameType == kVideoFrameTypeIDR);
  for (int i = 0; i < bs_info.iLayerNum && i < kMaxLayerNumOfFrame; ++i) {
    const auto& layer = bs_info.sLayerInfo[i];
    if (!layer.pBsBuf || !layer.pNalLengthInByte || layer.iNalCount <= 0) {
      continue;
    }
    size_t layer_bytes = 0;
    for (int j = 0; j < layer.iNalCount; ++j) {
      if (layer.pNalLengthInByte[j] > 0) {
        layer_bytes += static_cast<size_t>(layer.pNalLengthInByte[j]);
      }
    }
    if (layer_bytes > 0) {
      raw_out->insert(raw_out->end(), layer.pBsBuf, layer.pBsBuf + layer_bytes);
    }
  }
  return true;
}

inline uint8_t ClampU8(int v) {
  return static_cast<uint8_t>(v < 0 ? 0 : (v > 255 ? 255 : v));
}

size_t FindStartCode(const uint8_t* data,
                     size_t size,
                     size_t pos,
                     size_t* sc_len) {
  for (size_t i = pos; i + 2 < size; ++i) {
    if (data[i] == 0 && data[i + 1] == 0) {
      if (data[i + 2] == 1) {
        *sc_len = 3;
        return i;
      }
      if (i + 3 < size && data[i + 2] == 0 && data[i + 3] == 1) {
        *sc_len = 4;
        return i;
      }
    }
  }
  *sc_len = 0;
  return size;
}

}  // namespace

void ScaleAndConvertBgraToI420(const uint8_t* src,
                               int32_t src_w,
                               int32_t src_h,
                               int32_t src_stride,
                               bool swap_rb,
                               int32_t dst_w,
                               int32_t dst_h,
                               std::vector<uint8_t>* out_i420) {
  const size_t y_size =
      static_cast<size_t>(dst_w) * static_cast<size_t>(dst_h);
  const size_t uv_size = y_size / 4;
  out_i420->resize(y_size + uv_size * 2);

  uint8_t* dst_y = out_i420->data();
  uint8_t* dst_u = dst_y + y_size;
  uint8_t* dst_v = dst_u + uv_size;

  const double sx_ratio =
      static_cast<double>(src_w) / static_cast<double>(dst_w);
  const double sy_ratio =
      static_cast<double>(src_h) / static_cast<double>(dst_h);
  const int32_t uv_w = dst_w / 2;

  for (int32_t y = 0; y < dst_h; ++y) {
    const int32_t sy = std::min(
        src_h - 1, static_cast<int32_t>(static_cast<double>(y) * sy_ratio));
    const uint8_t* row = src + static_cast<size_t>(sy) * src_stride;
    uint8_t* y_row = dst_y + static_cast<size_t>(y) * dst_w;

    for (int32_t x = 0; x < dst_w; ++x) {
      const int32_t sx = std::min(
          src_w - 1, static_cast<int32_t>(static_cast<double>(x) * sx_ratio));
      const uint8_t* px = row + static_cast<size_t>(sx) * 4;
      const int r = swap_rb ? px[0] : px[2];
      const int g = px[1];
      const int b = swap_rb ? px[2] : px[0];
      y_row[x] = ClampU8(((66 * r + 129 * g + 25 * b + 128) >> 8) + 16);
    }

    if ((y & 1) == 0) {
      const int32_t sy2 = std::min(
          src_h - 1,
          static_cast<int32_t>(static_cast<double>(y + 1) * sy_ratio));
      const uint8_t* row2 = src + static_cast<size_t>(sy2) * src_stride;
      uint8_t* u_row = dst_u + static_cast<size_t>(y / 2) * uv_w;
      uint8_t* v_row = dst_v + static_cast<size_t>(y / 2) * uv_w;

      for (int32_t x = 0; x < dst_w; x += 2) {
        const int32_t sx0 = std::min(
            src_w - 1, static_cast<int32_t>(static_cast<double>(x) * sx_ratio));
        const int32_t sx1 = std::min(
            src_w - 1,
            static_cast<int32_t>(static_cast<double>(x + 1) * sx_ratio));
        const uint8_t* p00 = row + static_cast<size_t>(sx0) * 4;
        const uint8_t* p01 = row + static_cast<size_t>(sx1) * 4;
        const uint8_t* p10 = row2 + static_cast<size_t>(sx0) * 4;
        const uint8_t* p11 = row2 + static_cast<size_t>(sx1) * 4;

        const int c0 = (p00[0] + p01[0] + p10[0] + p11[0] + 2) >> 2;
        const int g = (p00[1] + p01[1] + p10[1] + p11[1] + 2) >> 2;
        const int c2 = (p00[2] + p01[2] + p10[2] + p11[2] + 2) >> 2;
        const int r = swap_rb ? c0 : c2;
        const int b = swap_rb ? c2 : c0;

        const int32_t ux = x / 2;
        u_row[ux] = ClampU8(((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128);
        v_row[ux] = ClampU8(((112 * r - 94 * g - 18 * b + 128) >> 8) + 128);
      }
    }
  }
}

void ConvertI420ToRgba(const uint8_t* y_plane,
                       const uint8_t* u_plane,
                       const uint8_t* v_plane,
                       int32_t y_stride,
                       int32_t uv_stride,
                       int32_t width,
                       int32_t height,
                       std::vector<uint8_t>* out_rgba) {
  out_rgba->resize(static_cast<size_t>(width) * static_cast<size_t>(height) * 4);
  uint8_t* dst = out_rgba->data();

  for (int32_t y = 0; y < height; ++y) {
    const uint8_t* yr = y_plane + static_cast<size_t>(y) * y_stride;
    const uint8_t* ur = u_plane + static_cast<size_t>(y / 2) * uv_stride;
    const uint8_t* vr = v_plane + static_cast<size_t>(y / 2) * uv_stride;
    uint8_t* out_row = dst + static_cast<size_t>(y) * width * 4;

    for (int32_t x = 0; x < width; ++x) {
      const int c = static_cast<int>(yr[x]) - 16;
      const int d = static_cast<int>(ur[x / 2]) - 128;
      const int e = static_cast<int>(vr[x / 2]) - 128;

      out_row[x * 4 + 0] = ClampU8((298 * c + 409 * e + 128) >> 8);
      out_row[x * 4 + 1] = ClampU8((298 * c - 100 * d - 208 * e + 128) >> 8);
      out_row[x * 4 + 2] = ClampU8((298 * c + 516 * d + 128) >> 8);
      out_row[x * 4 + 3] = 255;
    }
  }
}

bool LinuxH264Encoder::IsRuntimeAvailable() { return GetOpenH264().loaded; }

LinuxH264Encoder::~LinuxH264Encoder() { Shutdown(); }

void LinuxH264Encoder::Shutdown() {
  if (encoder_) {
    auto* enc = static_cast<WelsISVCEncoder*>(encoder_);
    enc->Uninitialize();
    auto& api = GetOpenH264();
    if (api.destroy_encoder) {
      api.destroy_encoder(enc);
    }
    encoder_ = nullptr;
  }
  width_ = 0;
  height_ = 0;
  frame_index_ = 0;
  cached_sps_.clear();
  cached_pps_.clear();
}

bool LinuxH264Encoder::Initialize(int32_t width,
                                  int32_t height,
                                  int32_t fps,
                                  int32_t bitrate_kbps,
                                  std::string* error_out) {
  Shutdown();
  auto& api = GetOpenH264();
  if (!api.loaded) {
    if (error_out) {
      *error_out =
          "OpenH264 runtime library not found (bundled libopenh264.so or "
          "system libopenh264.so.{8,7,6} missing)";
    }
    return false;
  }

  width = std::max<int32_t>(2, width & ~1);
  height = std::max<int32_t>(2, height & ~1);
  fps = std::clamp<int32_t>(fps, 1, 60);
  bitrate_kbps = std::clamp<int32_t>(bitrate_kbps, 150, 20000);

  WelsISVCEncoder* enc = nullptr;
  if (api.create_encoder(&enc) != 0 || !enc) {
    if (error_out) *error_out = "WelsCreateSVCEncoder failed";
    return false;
  }

  WelsEncParamBase param = {};
  param.iUsageType = kScreenContentRealTime;
  param.iPicWidth = width;
  param.iPicHeight = height;
  param.iTargetBitrate = bitrate_kbps * 1000;
  param.iRCMode = kRcBitrateMode;
  param.fMaxFrameRate = static_cast<float>(fps);

  if (enc->Initialize(&param) != 0) {
    // Retry with camera realtime usage if screen content mode fails.
    param.iUsageType = kCameraVideoRealTime;
    if (enc->Initialize(&param) != 0) {
      api.destroy_encoder(enc);
      if (error_out) *error_out = "OpenH264 Initialize failed";
      return false;
    }
  }

  int fmt = kVideoFormatI420;
  enc->SetOption(kEncoderOptionDataFormat, &fmt);
  int idr_interval = std::max<int32_t>(fps * 2, 30);
  enc->SetOption(kEncoderOptionIdrInterval, &idr_interval);

  encoder_ = enc;
  width_ = width;
  height_ = height;
  fps_ = fps;
  bitrate_kbps_ = bitrate_kbps;
  frame_index_ = 0;
  return true;
}

bool LinuxH264Encoder::SetBitrate(int32_t bitrate_kbps) {
  bitrate_kbps = std::clamp<int32_t>(bitrate_kbps, 150, 20000);
  bitrate_kbps_ = bitrate_kbps;
  if (!encoder_) return false;
  auto* enc = static_cast<WelsISVCEncoder*>(encoder_);
  WelsBitrateInfo info = {};
  info.iLayer = kSpatialLayerAll;
  info.iBitrate = bitrate_kbps * 1000;
  return enc->SetOption(kEncoderOptionBitrate, &info) == 0;
}

bool LinuxH264Encoder::RequestKeyFrame() {
  if (!encoder_) return false;
  auto* enc = static_cast<WelsISVCEncoder*>(encoder_);
  return enc->ForceIntraFrame(true, -1) == 0;
}

bool LinuxH264Encoder::EncodeI420(const uint8_t* i420_data,
                                  size_t i420_size,
                                  int64_t timestamp_ms,
                                  bool force_idr,
                                  std::vector<uint8_t>* out_annexb,
                                  bool* out_is_idr,
                                  bool* out_has_sps_pps,
                                  std::string* error_out) {
  out_annexb->clear();
  *out_is_idr = false;
  *out_has_sps_pps = false;

  if (!encoder_ || !i420_data) {
    if (error_out) *error_out = "Encoder not initialized";
    return false;
  }

  const size_t y_size =
      static_cast<size_t>(width_) * static_cast<size_t>(height_);
  const size_t uv_size = y_size / 4;
  if (i420_size < y_size + uv_size * 2) {
    if (error_out) *error_out = "I420 input buffer too small";
    return false;
  }

  auto* enc = static_cast<WelsISVCEncoder*>(encoder_);
  if (force_idr || frame_index_ == 0) {
    enc->ForceIntraFrame(true, -1);
  }

  WelsSourcePicture pic = {};
  pic.iColorFormat = kVideoFormatI420;
  pic.iPicWidth = width_;
  pic.iPicHeight = height_;
  pic.iStride[0] = width_;
  pic.iStride[1] = width_ / 2;
  pic.iStride[2] = width_ / 2;
  pic.pData[0] = const_cast<unsigned char*>(i420_data);
  pic.pData[1] = const_cast<unsigned char*>(i420_data + y_size);
  pic.pData[2] = const_cast<unsigned char*>(i420_data + y_size + uv_size);
  pic.uiTimeStamp = timestamp_ms;

  std::vector<uint8_t> raw;
  bool skipped = false;
  const bool encode_ok =
      GetOpenH264().has_layer_psnr
          ? EncodeAndExtractLayers<WelsFrameBSInfoV26>(enc, pic, &raw,
                                                       out_is_idr, &skipped)
          : EncodeAndExtractLayers<WelsFrameBSInfoV25>(enc, pic, &raw,
                                                       out_is_idr, &skipped);
  if (!encode_ok) {
    if (error_out) *error_out = "OpenH264 EncodeFrame failed";
    return false;
  }
  ++frame_index_;

  if (skipped || raw.empty()) {
    return true;
  }

  bool saw_sps = false;
  bool saw_pps = false;
  size_t pos = 0;
  while (pos < raw.size()) {
    size_t sc_len = 0;
    size_t sc_pos = FindStartCode(raw.data(), raw.size(), pos, &sc_len);
    if (sc_pos >= raw.size() || sc_len == 0) break;
    size_t nal_start = sc_pos + sc_len;
    size_t next_sc_len = 0;
    size_t next_sc =
        FindStartCode(raw.data(), raw.size(), nal_start, &next_sc_len);
    if (nal_start < next_sc) {
      uint8_t nal_type = raw[nal_start] & 0x1F;
      if (nal_type == 7) {
        cached_sps_.assign(raw.begin() + static_cast<std::ptrdiff_t>(sc_pos),
                           raw.begin() + static_cast<std::ptrdiff_t>(next_sc));
        saw_sps = true;
      } else if (nal_type == 8) {
        cached_pps_.assign(raw.begin() + static_cast<std::ptrdiff_t>(sc_pos),
                           raw.begin() + static_cast<std::ptrdiff_t>(next_sc));
        saw_pps = true;
      } else if (nal_type == 5) {
        *out_is_idr = true;
      }
    }
    pos = next_sc;
  }

  *out_has_sps_pps = (saw_sps && saw_pps);
  if (*out_is_idr && !*out_has_sps_pps && !cached_sps_.empty() &&
      !cached_pps_.empty()) {
    out_annexb->reserve(cached_sps_.size() + cached_pps_.size() + raw.size());
    out_annexb->insert(out_annexb->end(), cached_sps_.begin(),
                       cached_sps_.end());
    out_annexb->insert(out_annexb->end(), cached_pps_.begin(),
                       cached_pps_.end());
    out_annexb->insert(out_annexb->end(), raw.begin(), raw.end());
    *out_has_sps_pps = true;
  } else {
    *out_annexb = std::move(raw);
  }

  return true;
}

LinuxH264Decoder::~LinuxH264Decoder() { Shutdown(); }

void LinuxH264Decoder::Shutdown() {
  if (decoder_) {
    auto* dec = static_cast<WelsISVCDecoder*>(decoder_);
    dec->Uninitialize();
    auto& api = GetOpenH264();
    if (api.destroy_decoder) {
      api.destroy_decoder(dec);
    }
    decoder_ = nullptr;
  }
  waiting_for_idr_ = true;
}

bool LinuxH264Decoder::Initialize(std::string* error_out) {
  Shutdown();
  auto& api = GetOpenH264();
  if (!api.loaded) {
    if (error_out) {
      *error_out =
          "OpenH264 runtime library not found (bundled libopenh264.so or "
          "system libopenh264.so.{8,7,6} missing)";
    }
    return false;
  }

  WelsISVCDecoder* dec = nullptr;
  if (api.create_decoder(&dec) != 0 || !dec) {
    if (error_out) *error_out = "WelsCreateDecoder failed";
    return false;
  }

  WelsDecodingParam param = {};
  param.pFileNameRestructed = nullptr;
  param.uiCpuLoad = 0;
  param.uiTargetDqLayer = static_cast<unsigned char>(-1);
  param.eEcActiveIdc = kErrorConSliceMvCopyCrossIdr;
  param.bParseOnly = false;
  param.sVideoProperty.size = sizeof(param.sVideoProperty);
  param.sVideoProperty.eVideoBsType = kVideoBitstreamAvc;

  if (dec->Initialize(&param) != 0) {
    api.destroy_decoder(dec);
    if (error_out) *error_out = "OpenH264 decoder Initialize failed";
    return false;
  }

  decoder_ = dec;
  waiting_for_idr_ = true;
  return true;
}

bool LinuxH264Decoder::DecodeToRgba(const uint8_t* annexb_data,
                                    size_t annexb_size,
                                    bool is_idr,
                                    std::vector<uint8_t>* out_rgba,
                                    int32_t* out_width,
                                    int32_t* out_height) {
  if (!decoder_ || !annexb_data || annexb_size == 0) {
    return false;
  }
  if (waiting_for_idr_) {
    if (!is_idr) return false;
    waiting_for_idr_ = false;
  }

  auto* dec = static_cast<WelsISVCDecoder*>(decoder_);
  unsigned char* dst[3] = {nullptr, nullptr, nullptr};
  WelsBufferInfo info = {};

  dec->DecodeFrameNoDelay(annexb_data, static_cast<int>(annexb_size), dst,
                          &info);
  if (info.iBufferStatus != 1) {
    return false;
  }

  const int32_t w = info.UsrData.sSystemBuffer.iWidth;
  const int32_t h = info.UsrData.sSystemBuffer.iHeight;
  const int32_t y_stride = info.UsrData.sSystemBuffer.iStride[0];
  const int32_t uv_stride = info.UsrData.sSystemBuffer.iStride[1];
  const uint8_t* y_ptr = dst[0] ? dst[0] : info.pDst[0];
  const uint8_t* u_ptr = dst[1] ? dst[1] : info.pDst[1];
  const uint8_t* v_ptr = dst[2] ? dst[2] : info.pDst[2];

  if (w <= 0 || h <= 0 || !y_ptr || !u_ptr || !v_ptr) {
    return false;
  }

  ConvertI420ToRgba(y_ptr, u_ptr, v_ptr, y_stride, uv_stride, w, h, out_rgba);
  *out_width = w;
  *out_height = h;
  return true;
}

}  // namespace bao_screen
