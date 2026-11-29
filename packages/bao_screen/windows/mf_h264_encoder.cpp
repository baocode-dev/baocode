#include "mf_h264_encoder.h"

#include <mferror.h>
#include <wmcodecdsp.h>

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <mutex>

namespace bao_screen {

namespace {

using Microsoft::WRL::ComPtr;

std::mutex& MfInitMutex() {
  static std::mutex m;
  return m;
}

int g_mf_ref_count = 0;

std::string FormatHr(const char* msg, HRESULT hr) {
  char buf[128];
  snprintf(buf, sizeof(buf), "%s (hr=0x%08lX)", msg,
           static_cast<unsigned long>(hr));
  return std::string(buf);
}

void SetCodecApiBool(ICodecAPI* api, const GUID& guid, bool value) {
  if (!api) return;
  VARIANT var;
  VariantInit(&var);
  var.vt = VT_BOOL;
  var.boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
  api->SetValue(&guid, &var);
}

void SetCodecApiUI4(ICodecAPI* api, const GUID& guid, ULONG value) {
  if (!api) return;
  VARIANT var;
  VariantInit(&var);
  var.vt = VT_UI4;
  var.ulVal = value;
  api->SetValue(&guid, &var);
}

// Finds the next Annex-B start code (00 00 01 or 00 00 00 01) at or after pos.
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

MfSessionGuard::MfSessionGuard() {
  std::lock_guard<std::mutex> lock(MfInitMutex());
  if (g_mf_ref_count == 0) {
    HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_NOSOCKET);
    if (SUCCEEDED(hr)) {
      g_mf_ref_count = 1;
      ok_ = true;
    }
  } else {
    ++g_mf_ref_count;
    ok_ = true;
  }
}

MfSessionGuard::~MfSessionGuard() {
  if (!ok_) return;
  std::lock_guard<std::mutex> lock(MfInitMutex());
  if (g_mf_ref_count > 0) {
    --g_mf_ref_count;
    if (g_mf_ref_count == 0) {
      MFShutdown();
    }
  }
}

MfH264Encoder::~MfH264Encoder() { Shutdown(); }

void MfH264Encoder::Shutdown() {
  if (encoder_) {
    encoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
    encoder_->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
  }
  event_gen_.Reset();
  codec_api_.Reset();
  encoder_.Reset();
  width_ = 0;
  height_ = 0;
  is_hardware_ = false;
  is_async_ = false;
  pending_input_requests_ = 0;
  mft_provides_samples_ = false;
  output_buffer_size_ = 0;
  frame_index_ = 0;
  cached_sps_.clear();
  cached_pps_.clear();
}

bool MfH264Encoder::Initialize(int32_t width,
                               int32_t height,
                               int32_t fps,
                               int32_t bitrate_kbps,
                               std::string* error_out) {
  Shutdown();
  if (!mf_guard_.ok()) {
    if (error_out) *error_out = "MFStartup failed";
    return false;
  }

  width = std::max<int32_t>(2, width & ~1);
  height = std::max<int32_t>(2, height & ~1);
  fps = std::clamp<int32_t>(fps, 1, 60);
  bitrate_kbps = std::clamp<int32_t>(bitrate_kbps, 150, 20000);

  // 1. Try hardware H.264 encoder MFTs first.
  MFT_REGISTER_TYPE_INFO input_info = {MFMediaType_Video, MFVideoFormat_NV12};
  MFT_REGISTER_TYPE_INFO output_info = {MFMediaType_Video, MFVideoFormat_H264};
  IMFActivate** activates = nullptr;
  UINT32 count = 0;

  HRESULT hr = MFTEnumEx(
      MFT_CATEGORY_VIDEO_ENCODER,
      MFT_ENUM_FLAG_HARDWARE | MFT_ENUM_FLAG_SORTANDFILTER,
      &input_info, &output_info, &activates, &count);

  if (SUCCEEDED(hr) && activates) {
    for (UINT32 i = 0; i < count; ++i) {
      ComPtr<IMFTransform> hw_mft;
      if (SUCCEEDED(activates[i]->ActivateObject(IID_PPV_ARGS(&hw_mft))) &&
          hw_mft) {
        std::string hw_err;
        if (TryConfigureMft(hw_mft, true, width, height, fps, bitrate_kbps,
                            &hw_err)) {
          for (UINT32 j = 0; j < count; ++j) {
            activates[j]->Release();
          }
          CoTaskMemFree(activates);
          return true;
        }
        activates[i]->ShutdownObject();
      }
    }
    for (UINT32 i = 0; i < count; ++i) {
      activates[i]->Release();
    }
    CoTaskMemFree(activates);
  }

  // 2. Fallback to built-in Windows software H.264 MFT.
  ComPtr<IMFTransform> sw_mft;
  hr = CoCreateInstance(CLSID_CMSH264EncoderMFT, nullptr, CLSCTX_INPROC_SERVER,
                        IID_PPV_ARGS(&sw_mft));
  if (FAILED(hr) || !sw_mft) {
    if (error_out) {
      *error_out = FormatHr("CoCreateInstance(CLSID_CMSH264EncoderMFT) failed", hr);
    }
    return false;
  }

  return TryConfigureMft(sw_mft, false, width, height, fps, bitrate_kbps,
                         error_out);
}

bool MfH264Encoder::TryConfigureMft(ComPtr<IMFTransform> mft,
                                    bool hardware,
                                    int32_t width,
                                    int32_t height,
                                    int32_t fps,
                                    int32_t bitrate_kbps,
                                    std::string* error_out) {
  ComPtr<IMFAttributes> attrs;
  bool is_async = false;
  if (SUCCEEDED(mft->GetAttributes(&attrs)) && attrs) {
    UINT32 async_val = 0;
    if (SUCCEEDED(attrs->GetUINT32(MF_TRANSFORM_ASYNC, &async_val)) &&
        async_val != 0) {
      if (FAILED(attrs->SetUINT32(MF_TRANSFORM_ASYNC_UNLOCK, TRUE))) {
        if (error_out) *error_out = "Failed to unlock async MFT";
        return false;
      }
      is_async = true;
    }
  }

  ComPtr<IMFMediaEventGenerator> event_gen;
  if (is_async) {
    if (FAILED(mft.As(&event_gen)) || !event_gen) {
      if (error_out) *error_out = "Async MFT missing IMFMediaEventGenerator";
      return false;
    }
  }

  ComPtr<ICodecAPI> codec_api;
  mft.As(&codec_api);

  // Configure output type (H.264 Annex-B).
  ComPtr<IMFMediaType> out_type;
  HRESULT hr = MFCreateMediaType(&out_type);
  if (FAILED(hr) || !out_type) {
    if (error_out) *error_out = FormatHr("MFCreateMediaType(out) failed", hr);
    return false;
  }
  out_type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
  out_type->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264);
  out_type->SetUINT32(MF_MT_AVG_BITRATE,
                      static_cast<UINT32>(bitrate_kbps) * 1000U);
  out_type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
  MFSetAttributeSize(out_type.Get(), MF_MT_FRAME_SIZE,
                     static_cast<UINT32>(width), static_cast<UINT32>(height));
  MFSetAttributeRatio(out_type.Get(), MF_MT_FRAME_RATE,
                      static_cast<UINT32>(fps), 1);
  MFSetAttributeRatio(out_type.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
  out_type->SetUINT32(MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_Main);

  hr = mft->SetOutputType(0, out_type.Get(), 0);
  if (FAILED(hr)) {
    // Retry with Baseline profile if Main is rejected.
    out_type->SetUINT32(MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_Base);
    hr = mft->SetOutputType(0, out_type.Get(), 0);
  }
  if (FAILED(hr)) {
    if (error_out) *error_out = FormatHr("SetOutputType(H264) failed", hr);
    return false;
  }

  // Configure input type (NV12).
  ComPtr<IMFMediaType> in_type;
  hr = MFCreateMediaType(&in_type);
  if (FAILED(hr) || !in_type) {
    if (error_out) *error_out = FormatHr("MFCreateMediaType(in) failed", hr);
    return false;
  }
  in_type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
  in_type->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_NV12);
  in_type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
  MFSetAttributeSize(in_type.Get(), MF_MT_FRAME_SIZE,
                     static_cast<UINT32>(width), static_cast<UINT32>(height));
  MFSetAttributeRatio(in_type.Get(), MF_MT_FRAME_RATE,
                      static_cast<UINT32>(fps), 1);
  MFSetAttributeRatio(in_type.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);

  hr = mft->SetInputType(0, in_type.Get(), 0);
  if (FAILED(hr)) {
    if (error_out) *error_out = FormatHr("SetInputType(NV12) failed", hr);
    return false;
  }

  // Low-latency, zero B-frames, CBR rate control.
  if (codec_api) {
    SetCodecApiBool(codec_api.Get(), CODECAPI_AVLowLatencyMode, true);
    SetCodecApiUI4(codec_api.Get(), CODECAPI_AVEncCommonRateControlMode,
                   eAVEncCommonRateControlMode_CBR);
    SetCodecApiUI4(codec_api.Get(), CODECAPI_AVEncCommonMeanBitRate,
                   static_cast<ULONG>(bitrate_kbps) * 1000UL);
    SetCodecApiUI4(codec_api.Get(), CODECAPI_AVEncMPVDefaultBPictureCount, 0);
    SetCodecApiUI4(codec_api.Get(), CODECAPI_AVEncVideoMaxKeyframeDistance,
                   static_cast<ULONG>(std::max<int32_t>(fps * 2, 30)));
  }

  MFT_OUTPUT_STREAM_INFO out_stream_info = {};
  hr = mft->GetOutputStreamInfo(0, &out_stream_info);
  if (FAILED(hr)) {
    if (error_out) *error_out = FormatHr("GetOutputStreamInfo failed", hr);
    return false;
  }

  hr = mft->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
  if (FAILED(hr)) {
    if (error_out) {
      *error_out = FormatHr("MFT_MESSAGE_NOTIFY_BEGIN_STREAMING failed", hr);
    }
    return false;
  }
  mft->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);

  // Extract SPS/PPS sequence header if immediately exposed by the MFT.
  ComPtr<IMFMediaType> current_out;
  if (SUCCEEDED(mft->GetOutputCurrentType(0, &current_out)) && current_out) {
    UINT32 blob_size = 0;
    if (SUCCEEDED(current_out->GetBlobSize(MF_MT_MPEG_SEQUENCE_HEADER,
                                           &blob_size)) &&
        blob_size > 0) {
      std::vector<uint8_t> seq(blob_size);
      if (SUCCEEDED(current_out->GetBlob(MF_MT_MPEG_SEQUENCE_HEADER, seq.data(),
                                         blob_size, &blob_size))) {
        bool dummy_sps = false;
        bool dummy_idr = false;
        CacheSpsPpsFromBuffer(seq.data(), seq.size(), &dummy_sps, &dummy_idr);
      }
    }
  }

  encoder_ = std::move(mft);
  codec_api_ = std::move(codec_api);
  event_gen_ = std::move(event_gen);
  width_ = width;
  height_ = height;
  fps_ = fps;
  bitrate_kbps_ = bitrate_kbps;
  is_hardware_ = hardware;
  is_async_ = is_async;
  pending_input_requests_ = 0;
  mft_provides_samples_ =
      (out_stream_info.dwFlags &
       (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES |
        MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES)) != 0;
  output_buffer_size_ =
      std::max<DWORD>(out_stream_info.cbSize,
                      static_cast<DWORD>(width * height));
  frame_index_ = 0;
  return true;
}

bool MfH264Encoder::SetBitrate(int32_t bitrate_kbps) {
  bitrate_kbps = std::clamp<int32_t>(bitrate_kbps, 150, 20000);
  bitrate_kbps_ = bitrate_kbps;
  if (!codec_api_) return false;
  SetCodecApiUI4(codec_api_.Get(), CODECAPI_AVEncCommonMeanBitRate,
                 static_cast<ULONG>(bitrate_kbps) * 1000UL);
  return true;
}

bool MfH264Encoder::RequestKeyFrame() {
  if (!codec_api_) return false;
  SetCodecApiUI4(codec_api_.Get(), CODECAPI_AVEncVideoForceKeyFrame, 1);
  return true;
}

void MfH264Encoder::CacheSpsPpsFromBuffer(const uint8_t* data,
                                          size_t size,
                                          bool* has_sps_pps,
                                          bool* has_idr) {
  bool saw_sps = false;
  bool saw_pps = false;
  size_t pos = 0;
  while (pos < size) {
    size_t sc_len = 0;
    size_t sc_pos = FindStartCode(data, size, pos, &sc_len);
    if (sc_pos >= size || sc_len == 0) break;

    size_t nal_start = sc_pos + sc_len;
    size_t next_sc_len = 0;
    size_t next_sc = FindStartCode(data, size, nal_start, &next_sc_len);
    size_t nal_end = next_sc;

    if (nal_start < nal_end) {
      uint8_t nal_type = data[nal_start] & 0x1F;
      if (nal_type == 7) {
        cached_sps_.assign(data + sc_pos, data + nal_end);
        saw_sps = true;
      } else if (nal_type == 8) {
        cached_pps_.assign(data + sc_pos, data + nal_end);
        saw_pps = true;
      } else if (nal_type == 5) {
        *has_idr = true;
      }
    }
    pos = nal_end;
  }
  if (saw_sps && saw_pps) {
    *has_sps_pps = true;
  }
}

bool MfH264Encoder::ReadOutputSample(IMFSample* sample,
                                     std::vector<uint8_t>* out_annexb,
                                     bool* out_is_idr,
                                     bool* out_has_sps_pps) {
  if (!sample) return false;

  UINT32 clean_point = 0;
  if (SUCCEEDED(sample->GetUINT32(MFSampleExtension_CleanPoint, &clean_point)) &&
      clean_point != 0) {
    *out_is_idr = true;
  }

  ComPtr<IMFMediaBuffer> buf;
  if (FAILED(sample->ConvertToContiguousBuffer(&buf)) || !buf) {
    return false;
  }

  BYTE* ptr = nullptr;
  DWORD max_len = 0;
  DWORD cur_len = 0;
  if (FAILED(buf->Lock(&ptr, &max_len, &cur_len)) || !ptr || cur_len == 0) {
    if (ptr) buf->Unlock();
    return false;
  }

  CacheSpsPpsFromBuffer(ptr, cur_len, out_has_sps_pps, out_is_idr);

  out_annexb->clear();
  if (*out_is_idr && !*out_has_sps_pps && !cached_sps_.empty() &&
      !cached_pps_.empty()) {
    out_annexb->reserve(cached_sps_.size() + cached_pps_.size() + cur_len);
    out_annexb->insert(out_annexb->end(), cached_sps_.begin(),
                       cached_sps_.end());
    out_annexb->insert(out_annexb->end(), cached_pps_.begin(),
                       cached_pps_.end());
    out_annexb->insert(out_annexb->end(), ptr, ptr + cur_len);
    *out_has_sps_pps = true;
  } else {
    out_annexb->assign(ptr, ptr + cur_len);
  }

  buf->Unlock();
  return !out_annexb->empty();
}

bool MfH264Encoder::DrainSyncOutput(std::vector<uint8_t>* out_annexb,
                                    bool* out_is_idr,
                                    bool* out_has_sps_pps,
                                    std::string* error_out) {
  for (int attempt = 0; attempt < 8; ++attempt) {
    MFT_OUTPUT_DATA_BUFFER out_buf = {};
    out_buf.dwStreamID = 0;
    ComPtr<IMFSample> alloc_sample;

    if (!mft_provides_samples_) {
      if (FAILED(MFCreateSample(&alloc_sample))) {
        if (error_out) *error_out = "MFCreateSample failed";
        return false;
      }
      ComPtr<IMFMediaBuffer> mbuf;
      if (FAILED(MFCreateMemoryBuffer(output_buffer_size_, &mbuf))) {
        if (error_out) *error_out = "MFCreateMemoryBuffer failed";
        return false;
      }
      alloc_sample->AddBuffer(mbuf.Get());
      out_buf.pSample = alloc_sample.Get();
    }

    DWORD status = 0;
    HRESULT hr = encoder_->ProcessOutput(0, 1, &out_buf, &status);
    if (out_buf.pEvents) {
      out_buf.pEvents->Release();
      out_buf.pEvents = nullptr;
    }

    if (hr == MF_E_TRANSFORM_NEED_MORE_INPUT) {
      return true;
    }
    if (hr == MF_E_TRANSFORM_STREAM_CHANGE) {
      ComPtr<IMFMediaType> new_type;
      if (SUCCEEDED(encoder_->GetOutputAvailableType(0, 0, &new_type)) &&
          new_type) {
        encoder_->SetOutputType(0, new_type.Get(), 0);
        MFT_OUTPUT_STREAM_INFO info = {};
        if (SUCCEEDED(encoder_->GetOutputStreamInfo(0, &info))) {
          output_buffer_size_ = std::max<DWORD>(output_buffer_size_, info.cbSize);
        }
      }
      continue;
    }
    if (FAILED(hr)) {
      if (mft_provides_samples_ && out_buf.pSample) {
        out_buf.pSample->Release();
      }
      if (error_out) *error_out = FormatHr("ProcessOutput failed", hr);
      return false;
    }

    bool got = ReadOutputSample(out_buf.pSample, out_annexb, out_is_idr,
                                out_has_sps_pps);
    if (mft_provides_samples_ && out_buf.pSample) {
      out_buf.pSample->Release();
    }
    if (got) {
      return true;
    }
  }
  return true;
}

bool MfH264Encoder::DrainAsyncOutput(std::vector<uint8_t>* out_annexb,
                                     bool* out_is_idr,
                                     bool* out_has_sps_pps,
                                     std::string* error_out) {
  if (!event_gen_) return false;

  for (int iter = 0; iter < 16; ++iter) {
    ComPtr<IMFMediaEvent> ev;
    HRESULT hr = event_gen_->GetEvent(0, &ev);
    if (FAILED(hr) || !ev) {
      if (error_out) *error_out = FormatHr("Async MFT GetEvent failed", hr);
      return false;
    }
    MediaEventType ev_type = MEUnknown;
    ev->GetType(&ev_type);

    if (ev_type == METransformHaveOutput) {
      return DrainSyncOutput(out_annexb, out_is_idr, out_has_sps_pps, error_out);
    }
    if (ev_type == METransformNeedInput) {
      // Encoder wants another frame before outputting (startup latency).
      ++pending_input_requests_;
      return true;
    }
  }
  return true;
}

bool MfH264Encoder::EncodeNV12(const uint8_t* nv12_data,
                               size_t nv12_size,
                               int64_t timestamp_ms,
                               bool force_idr,
                               std::vector<uint8_t>* out_annexb,
                               bool* out_is_idr,
                               bool* out_has_sps_pps,
                               std::string* error_out) {
  out_annexb->clear();
  *out_is_idr = false;
  *out_has_sps_pps = false;

  if (!encoder_ || !nv12_data) {
    if (error_out) *error_out = "Encoder not initialized";
    return false;
  }

  const size_t expected_size =
      static_cast<size_t>(width_) * static_cast<size_t>(height_) * 3 / 2;
  if (nv12_size < expected_size) {
    if (error_out) *error_out = "NV12 input buffer too small";
    return false;
  }

  if (force_idr || frame_index_ == 0) {
    RequestKeyFrame();
  }

  if (is_async_ && event_gen_) {
    // Wait until async MFT has a pending METransformNeedInput token (draining
    // any METransformHaveOutput events that arrive first).
    int iter = 0;
    while (pending_input_requests_ <= 0 && iter < 16) {
      ++iter;
      ComPtr<IMFMediaEvent> ev;
      HRESULT hr = event_gen_->GetEvent(0, &ev);
      if (FAILED(hr) || !ev) {
        if (error_out) *error_out = FormatHr("Async GetEvent(in) failed", hr);
        return false;
      }
      MediaEventType ev_type = MEUnknown;
      ev->GetType(&ev_type);
      if (ev_type == METransformNeedInput) {
        ++pending_input_requests_;
      } else if (ev_type == METransformHaveOutput) {
        DrainSyncOutput(out_annexb, out_is_idr, out_has_sps_pps, error_out);
      }
    }
    if (pending_input_requests_ <= 0) {
      if (error_out) *error_out = "Async MFT did not request input";
      return false;
    }
    --pending_input_requests_;
  }

  ComPtr<IMFSample> sample;
  HRESULT hr = MFCreateSample(&sample);
  if (FAILED(hr) || !sample) {
    if (error_out) *error_out = FormatHr("MFCreateSample(in) failed", hr);
    return false;
  }

  ComPtr<IMFMediaBuffer> buf;
  hr = MFCreateMemoryBuffer(static_cast<DWORD>(expected_size), &buf);
  if (FAILED(hr) || !buf) {
    if (error_out) *error_out = FormatHr("MFCreateMemoryBuffer(in) failed", hr);
    return false;
  }

  BYTE* dst = nullptr;
  hr = buf->Lock(&dst, nullptr, nullptr);
  if (FAILED(hr) || !dst) {
    if (error_out) *error_out = FormatHr("IMFMediaBuffer::Lock failed", hr);
    return false;
  }
  std::memcpy(dst, nv12_data, expected_size);
  buf->Unlock();
  buf->SetCurrentLength(static_cast<DWORD>(expected_size));
  sample->AddBuffer(buf.Get());

  const LONGLONG sample_time = static_cast<LONGLONG>(timestamp_ms) * 10000LL;
  const LONGLONG sample_dur = 10000000LL / std::max<int32_t>(fps_, 1);
  sample->SetSampleTime(sample_time);
  sample->SetSampleDuration(sample_dur);

  hr = encoder_->ProcessInput(0, sample.Get(), 0);
  if (FAILED(hr)) {
    if (error_out) *error_out = FormatHr("ProcessInput failed", hr);
    return false;
  }
  ++frame_index_;

  if (is_async_) {
    if (!out_annexb->empty()) {
      return true;
    }
    return DrainAsyncOutput(out_annexb, out_is_idr, out_has_sps_pps, error_out);
  }
  return DrainSyncOutput(out_annexb, out_is_idr, out_has_sps_pps, error_out);
}

}  // namespace bao_screen
