#include "mf_h264_decoder.h"

#include <codecapi.h>
#include <mferror.h>
#include <wmcodecdsp.h>

#include <algorithm>
#include <cstdlib>
#include <cstring>

namespace bao_screen {

namespace {

using Microsoft::WRL::ComPtr;

inline uint8_t ClampByte(int v) {
  return static_cast<uint8_t>(v < 0 ? 0 : (v > 255 ? 255 : v));
}

}  // namespace

MfH264Viewer::MfH264Viewer(uint32_t viewer_id,
                           flutter::TextureRegistrar* registrar)
    : viewer_id_(viewer_id),
      registrar_(registrar),
      frame_state_(std::make_shared<FrameState>()) {}

MfH264Viewer::~MfH264Viewer() { Dispose(); }

bool MfH264Viewer::Initialize() {
  if (!registrar_ || !mf_guard_.ok()) {
    return false;
  }

  auto state = frame_state_;
  texture_variant_ = std::make_unique<flutter::TextureVariant>(
      flutter::PixelBufferTexture(
          [state](size_t width,
                  size_t height) -> const FlutterDesktopPixelBuffer* {
            return CopyPixelBufferFromState(state, width, height);
          }));

  texture_id_ = registrar_->RegisterTexture(texture_variant_.get());
  if (texture_id_ < 0) {
    texture_variant_.reset();
    return false;
  }

  InitDecoderMft();
  return true;
}

void MfH264Viewer::Dispose(bool unregister_texture) {
  if (texture_id_ >= 0) {
    if (unregister_texture && registrar_) {
      // Keep texture_variant_ alive until Flutter confirms unregistration.
      auto variant_keepalive =
          std::shared_ptr<flutter::TextureVariant>(std::move(texture_variant_));
      registrar_->UnregisterTexture(texture_id_,
                                    [variant_keepalive]() { /* released */ });
    } else {
      texture_variant_.reset();
    }
    texture_id_ = -1;
  }
  if (!unregister_texture) {
    registrar_ = nullptr;
  }

  std::lock_guard<std::mutex> lock(decode_mutex_);
  if (decoder_) {
    decoder_->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
    decoder_.Reset();
  }
  decoder_ready_ = false;
}

bool MfH264Viewer::InitDecoderMft() {
  std::lock_guard<std::mutex> lock(decode_mutex_);
  decoder_.Reset();
  decoder_ready_ = false;
  waiting_for_idr_ = true;

  HRESULT hr = CoCreateInstance(CLSID_CMSH264DecoderMFT, nullptr,
                                CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&decoder_));
  if (FAILED(hr) || !decoder_) {
    return false;
  }

  ComPtr<IMFAttributes> attrs;
  if (SUCCEEDED(decoder_->GetAttributes(&attrs)) && attrs) {
    attrs->SetUINT32(CODECAPI_AVLowLatencyMode, TRUE);
  }

  ComPtr<IMFMediaType> in_type;
  if (FAILED(MFCreateMediaType(&in_type)) || !in_type) {
    decoder_.Reset();
    return false;
  }
  in_type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
  in_type->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264);
  if (FAILED(decoder_->SetInputType(0, in_type.Get(), 0))) {
    decoder_.Reset();
    return false;
  }

  if (!ConfigureOutputType()) {
    decoder_.Reset();
    return false;
  }

  decoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
  decoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
  decoder_ready_ = true;
  return true;
}

bool MfH264Viewer::ConfigureOutputType() {
  if (!decoder_) return false;

  for (DWORD idx = 0;; ++idx) {
    ComPtr<IMFMediaType> avail;
    HRESULT hr = decoder_->GetOutputAvailableType(0, idx, &avail);
    if (hr == MF_E_NO_MORE_TYPES) {
      break;
    }
    if (FAILED(hr) || !avail) {
      continue;
    }
    GUID subtype = {};
    if (SUCCEEDED(avail->GetGUID(MF_MT_SUBTYPE, &subtype)) &&
        subtype == MFVideoFormat_NV12) {
      if (SUCCEEDED(decoder_->SetOutputType(0, avail.Get(), 0))) {
        UINT32 w = 0;
        UINT32 h = 0;
        if (SUCCEEDED(MFGetAttributeSize(avail.Get(), MF_MT_FRAME_SIZE, &w, &h)) &&
            w > 0 && h > 0) {
          frame_width_ = static_cast<int32_t>(w);
          frame_height_ = static_cast<int32_t>(h);
        }

        // Respect crop aperture when present (e.g. 1080 vs 1088 macroblock).
        MFVideoArea area = {};
        UINT32 area_size = sizeof(area);
        if (SUCCEEDED(avail->GetBlob(MF_MT_MINIMUM_DISPLAY_APERTURE,
                                     reinterpret_cast<UINT8*>(&area), area_size,
                                     &area_size)) &&
            area.Area.cx > 0 && area.Area.cy > 0) {
          frame_width_ = area.Area.cx;
          frame_height_ = area.Area.cy;
        }

        UINT32 raw_stride = 0;
        if (SUCCEEDED(avail->GetUINT32(MF_MT_DEFAULT_STRIDE, &raw_stride))) {
          output_stride_ = std::abs(static_cast<int32_t>(raw_stride));
        } else {
          output_stride_ = frame_width_;
        }

        MFT_OUTPUT_STREAM_INFO info = {};
        if (SUCCEEDED(decoder_->GetOutputStreamInfo(0, &info))) {
          mft_provides_samples_ =
              (info.dwFlags & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES |
                               MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES)) != 0;
          output_buffer_size_ = info.cbSize;
        }
        return true;
      }
    }
  }
  return false;
}

void MfH264Viewer::DecodeFrame(const uint8_t* annexb_data,
                               size_t annexb_size,
                               uint8_t flags,
                               uint16_t width_hint,
                               uint16_t height_hint,
                               uint32_t ts_ms) {
  if (!annexb_data || annexb_size == 0) return;

  std::lock_guard<std::mutex> lock(decode_mutex_);
  if (!decoder_ready_ || !decoder_) {
    return;
  }

  const bool is_idr = (flags & 0x01) != 0;
  if (waiting_for_idr_) {
    if (!is_idr) {
      return;
    }
    waiting_for_idr_ = false;
  }

  if (frame_width_ == 0 && width_hint > 0 && height_hint > 0) {
    frame_width_ = width_hint;
    frame_height_ = height_hint;
    output_stride_ = width_hint;
  }

  ComPtr<IMFSample> sample;
  if (FAILED(MFCreateSample(&sample)) || !sample) {
    return;
  }
  ComPtr<IMFMediaBuffer> buf;
  if (FAILED(MFCreateMemoryBuffer(static_cast<DWORD>(annexb_size), &buf)) ||
      !buf) {
    return;
  }

  BYTE* dst = nullptr;
  if (FAILED(buf->Lock(&dst, nullptr, nullptr)) || !dst) {
    return;
  }
  std::memcpy(dst, annexb_data, annexb_size);
  buf->Unlock();
  buf->SetCurrentLength(static_cast<DWORD>(annexb_size));
  sample->AddBuffer(buf.Get());
  sample->SetSampleTime(static_cast<LONGLONG>(ts_ms) * 10000LL);

  HRESULT hr = decoder_->ProcessInput(0, sample.Get(), 0);
  if (hr == MF_E_NOTACCEPTING) {
    DrainDecoderOutputs();
    hr = decoder_->ProcessInput(0, sample.Get(), 0);
  }
  if (SUCCEEDED(hr)) {
    DrainDecoderOutputs();
  }
}

void MfH264Viewer::DrainDecoderOutputs() {
  for (int iter = 0; iter < 8; ++iter) {
    MFT_OUTPUT_DATA_BUFFER out_buf = {};
    out_buf.dwStreamID = 0;
    ComPtr<IMFSample> alloc_sample;

    if (!mft_provides_samples_) {
      if (output_buffer_size_ == 0) {
        output_buffer_size_ =
            static_cast<DWORD>(std::max<int32_t>(frame_width_, 64) *
                               std::max<int32_t>(frame_height_, 64) * 2);
      }
      if (FAILED(MFCreateSample(&alloc_sample))) return;
      ComPtr<IMFMediaBuffer> mbuf;
      if (FAILED(MFCreateMemoryBuffer(output_buffer_size_, &mbuf))) return;
      alloc_sample->AddBuffer(mbuf.Get());
      out_buf.pSample = alloc_sample.Get();
    }

    DWORD status = 0;
    HRESULT hr = decoder_->ProcessOutput(0, 1, &out_buf, &status);
    if (out_buf.pEvents) {
      out_buf.pEvents->Release();
      out_buf.pEvents = nullptr;
    }

    if (hr == MF_E_TRANSFORM_NEED_MORE_INPUT) {
      return;
    }
    if (hr == MF_E_TRANSFORM_STREAM_CHANGE) {
      ConfigureOutputType();
      continue;
    }
    if (FAILED(hr)) {
      if (mft_provides_samples_ && out_buf.pSample) {
        out_buf.pSample->Release();
      }
      return;
    }

    if (out_buf.pSample) {
      ComPtr<IMFMediaBuffer> mbuf;
      if (SUCCEEDED(out_buf.pSample->ConvertToContiguousBuffer(&mbuf)) && mbuf) {
        BYTE* ptr = nullptr;
        DWORD max_len = 0;
        DWORD cur_len = 0;
        if (SUCCEEDED(mbuf->Lock(&ptr, &max_len, &cur_len)) && ptr &&
            cur_len > 0 && frame_width_ > 0 && frame_height_ > 0) {
          int32_t stride =
              output_stride_ >= frame_width_ ? output_stride_ : frame_width_;
          ConvertNv12ToRgba(ptr, cur_len, stride, frame_width_, frame_height_);
          mbuf->Unlock();
        } else if (ptr) {
          mbuf->Unlock();
        }
      }
      if (mft_provides_samples_) {
        out_buf.pSample->Release();
      }
    }
  }
}

void MfH264Viewer::ConvertNv12ToRgba(const uint8_t* nv12,
                                     size_t nv12_len,
                                     int32_t stride,
                                     int32_t width,
                                     int32_t height) {
  // Media Foundation NV12 plane height may be aligned to 16 pixels.
  int32_t plane_height = height;
  const size_t min_aligned =
      static_cast<size_t>(stride) * static_cast<size_t>((height + 15) & ~15) *
      3 / 2;
  if (nv12_len >= min_aligned) {
    plane_height = (height + 15) & ~15;
  }
  const size_t y_plane_bytes =
      static_cast<size_t>(stride) * static_cast<size_t>(plane_height);
  if (nv12_len < y_plane_bytes +
                     static_cast<size_t>(stride) * static_cast<size_t>(height / 2)) {
    plane_height = height;
  }

  const uint8_t* y_plane = nv12;
  const uint8_t* uv_plane =
      nv12 + static_cast<size_t>(stride) * static_cast<size_t>(plane_height);
  if (static_cast<size_t>(uv_plane - nv12) +
          static_cast<size_t>(stride) * static_cast<size_t>(height / 2) >
      nv12_len) {
    return;
  }

  auto rgba = std::make_shared<std::vector<uint8_t>>(
      static_cast<size_t>(width) * static_cast<size_t>(height) * 4);
  uint8_t* dst = rgba->data();

  for (int32_t y = 0; y < height; ++y) {
    const uint8_t* y_row = y_plane + static_cast<size_t>(y) * stride;
    const uint8_t* uv_row = uv_plane + static_cast<size_t>(y / 2) * stride;
    uint8_t* out_row = dst + static_cast<size_t>(y) * width * 4;

    for (int32_t x = 0; x < width; ++x) {
      const int c = static_cast<int>(y_row[x]) - 16;
      const int d = static_cast<int>(uv_row[(x & ~1)]) - 128;
      const int e = static_cast<int>(uv_row[(x & ~1) + 1]) - 128;

      const int r = (298 * c + 409 * e + 128) >> 8;
      const int g = (298 * c - 100 * d - 208 * e + 128) >> 8;
      const int b = (298 * c + 516 * d + 128) >> 8;

      out_row[x * 4 + 0] = ClampByte(r);
      out_row[x * 4 + 1] = ClampByte(g);
      out_row[x * 4 + 2] = ClampByte(b);
      out_row[x * 4 + 3] = 255;
    }
  }

  {
    std::lock_guard<std::mutex> lock(frame_state_->mutex);
    frame_state_->latest_rgba = std::move(rgba);
    frame_state_->latest_width = static_cast<size_t>(width);
    frame_state_->latest_height = static_cast<size_t>(height);
  }

  if (registrar_ && texture_id_ >= 0) {
    registrar_->MarkTextureFrameAvailable(texture_id_);
  }
}

void MfH264Viewer::ReleasePixelBufferHold(void* context) {
  delete static_cast<PixelBufferHold*>(context);
}

const FlutterDesktopPixelBuffer* MfH264Viewer::CopyPixelBufferFromState(
    const std::shared_ptr<FrameState>& state,
    size_t width,
    size_t height) {
  (void)width;
  (void)height;
  if (!state) {
    return nullptr;
  }
  std::shared_ptr<std::vector<uint8_t>> pixels;
  size_t w = 0;
  size_t h = 0;
  {
    std::lock_guard<std::mutex> lock(state->mutex);
    pixels = state->latest_rgba;
    w = state->latest_width;
    h = state->latest_height;
  }
  if (!pixels || pixels->empty() || w == 0 || h == 0) {
    return nullptr;
  }

  auto* hold = new PixelBufferHold();
  hold->pixels = std::move(pixels);
  hold->desc.buffer = hold->pixels->data();
  hold->desc.width = w;
  hold->desc.height = h;
  hold->desc.release_callback = &MfH264Viewer::ReleasePixelBufferHold;
  hold->desc.release_context = hold;
  return &hold->desc;
}

}  // namespace bao_screen
