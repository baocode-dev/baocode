#include "voice_audio.h"

#include <audioclient.h>
#include <flutter/standard_method_codec.h>
#include <ksmedia.h>
#include <mmdeviceapi.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <utility>

namespace {

constexpr double kTargetSampleRate = 16000.0;
constexpr size_t kChunkSamples = 640;  // 40 ms at 16 kHz
constexpr size_t kMaxQueuedChunks = 128;

// Minimal RAII wrapper for COM interface pointers (avoids ATL/WRL headers).
template <typename T>
class ComPtr {
 public:
  ComPtr() = default;
  ~ComPtr() { Reset(); }
  ComPtr(const ComPtr&) = delete;
  ComPtr& operator=(const ComPtr&) = delete;

  T** Put() {
    Reset();
    return &ptr_;
  }

  T* Get() const { return ptr_; }
  T* operator->() const { return ptr_; }
  explicit operator bool() const { return ptr_ != nullptr; }

  void Reset() {
    if (ptr_ != nullptr) {
      ptr_->Release();
      ptr_ = nullptr;
    }
  }

 private:
  T* ptr_ = nullptr;
};

struct CoTaskMemDeleter {
  void operator()(void* ptr) const {
    if (ptr != nullptr) {
      ::CoTaskMemFree(ptr);
    }
  }
};

enum class SampleFormat { kUnknown, kFloat32, kInt16, kInt24, kInt32 };

SampleFormat DetectSampleFormat(const WAVEFORMATEX* fmt) {
  if (fmt == nullptr) return SampleFormat::kUnknown;
  if (fmt->wFormatTag == WAVE_FORMAT_IEEE_FLOAT && fmt->wBitsPerSample == 32) {
    return SampleFormat::kFloat32;
  }
  if (fmt->wFormatTag == WAVE_FORMAT_PCM) {
    if (fmt->wBitsPerSample == 16) return SampleFormat::kInt16;
    if (fmt->wBitsPerSample == 24) return SampleFormat::kInt24;
    if (fmt->wBitsPerSample == 32) return SampleFormat::kInt32;
  }
  if (fmt->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
      fmt->cbSize >= sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX)) {
    const auto* ext = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(fmt);
    if (::IsEqualGUID(ext->SubFormat, KSDATAFORMAT_SUBTYPE_IEEE_FLOAT) &&
        fmt->wBitsPerSample == 32) {
      return SampleFormat::kFloat32;
    }
    if (::IsEqualGUID(ext->SubFormat, KSDATAFORMAT_SUBTYPE_PCM)) {
      if (fmt->wBitsPerSample == 16) return SampleFormat::kInt16;
      if (fmt->wBitsPerSample == 24) return SampleFormat::kInt24;
      if (fmt->wBitsPerSample == 32) return SampleFormat::kInt32;
    }
  }
  return SampleFormat::kUnknown;
}

size_t BytesPerSample(SampleFormat format) {
  switch (format) {
    case SampleFormat::kFloat32:
    case SampleFormat::kInt32:
      return 4;
    case SampleFormat::kInt24:
      return 3;
    case SampleFormat::kInt16:
      return 2;
    case SampleFormat::kUnknown:
      return 0;
  }
  return 0;
}

// Reads one mono sample (averaged across channels) from frame |frame_index|.
float ReadMonoSample(const BYTE* data, size_t frame_index, WORD channels,
                     WORD block_align, SampleFormat format) {
  if (channels == 0) return 0.0f;
  const BYTE* frame = data + frame_index * block_align;
  float sum = 0.0f;
  for (WORD ch = 0; ch < channels; ++ch) {
    switch (format) {
      case SampleFormat::kFloat32: {
        float v = 0.0f;
        std::memcpy(&v, frame + ch * 4, sizeof(float));
        if (std::isfinite(v)) {
          sum += v;
        }
        break;
      }
      case SampleFormat::kInt16: {
        int16_t v = 0;
        std::memcpy(&v, frame + ch * 2, sizeof(int16_t));
        sum += static_cast<float>(v) / 32768.0f;
        break;
      }
      case SampleFormat::kInt24: {
        const BYTE* p = frame + ch * 3;
        const uint32_t raw = static_cast<uint32_t>(p[0]) |
                             (static_cast<uint32_t>(p[1]) << 8) |
                             (static_cast<uint32_t>(p[2]) << 16);
        const int32_t v = (raw & 0x800000u) != 0
                              ? static_cast<int32_t>(raw | 0xFF000000u)
                              : static_cast<int32_t>(raw);
        sum += static_cast<float>(v) / 8388608.0f;
        break;
      }
      case SampleFormat::kInt32: {
        int32_t v = 0;
        std::memcpy(&v, frame + ch * 4, sizeof(int32_t));
        sum += static_cast<float>(static_cast<double>(v) / 2147483648.0);
        break;
      }
      case SampleFormat::kUnknown:
        break;
    }
  }
  return std::clamp(sum / static_cast<float>(channels), -1.0f, 1.0f);
}

// 3-tap anti-alias pre-filter + linear resampler to 16 kHz mono f32
// (matches the browser worklet in upstream tinyasr).
class Resampler {
 public:
  explicit Resampler(double input_rate)
      : ratio_(input_rate / kTargetSampleRate) {}

  void Process(const float* mono, size_t count, std::vector<float>* out) {
    if (count == 0) return;
    filtered_.resize(count);
    for (size_t j = 0; j < count; ++j) {
      const float a = j > 0 ? mono[j - 1] : prev_raw_;
      const float b = mono[j];
      const float d = j + 1 < count ? mono[j + 1] : mono[j];
      filtered_[j] = ratio_ >= 2.0 ? (a + b + d) / 3.0f : b;
    }
    double t = phase_;
    const double limit = static_cast<double>(count) - 1.0;
    while (t < limit) {
      const auto k = static_cast<ptrdiff_t>(std::floor(t));
      const float frac = static_cast<float>(t - static_cast<double>(k));
      const float a = k < 0 ? prev_filtered_ : filtered_[static_cast<size_t>(k)];
      const float b = filtered_[static_cast<size_t>(k + 1)];
      out->push_back(a + (b - a) * frac);
      t += ratio_;
    }
    phase_ = t - static_cast<double>(count);
    prev_raw_ = mono[count - 1];
    prev_filtered_ = filtered_[count - 1];
  }

 private:
  double ratio_ = 1.0;
  double phase_ = 0.0;
  float prev_raw_ = 0.0f;
  float prev_filtered_ = 0.0f;
  std::vector<float> filtered_;
};

std::string FormatHResult(HRESULT hr) {
  char buf[32];
  std::snprintf(buf, sizeof(buf), "0x%08lX", static_cast<unsigned long>(hr));
  return std::string(buf);
}

}  // namespace

VoiceAudioChannel::VoiceAudioChannel(flutter::BinaryMessenger* messenger,
                                     HWND window)
    : window_(window),
      channel_(std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "baocode/voice_audio",
          &flutter::StandardMethodCodec::GetInstance())) {
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleMethodCall(call, std::move(result)); });
}

VoiceAudioChannel::~VoiceAudioChannel() {
  channel_->SetMethodCallHandler(nullptr);
  StopCapture();
}

void VoiceAudioChannel::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method == "requestPermission") {
    result->Success(flutter::EncodableValue("granted"));
    return;
  }
  if (method == "start") {
    std::string code;
    std::string message;
    if (StartCapture(&code, &message)) {
      result->Success();
    } else {
      result->Error(code, message);
    }
    return;
  }
  if (method == "stop") {
    StopCapture(/*drain=*/true);
    result->Success();
    return;
  }
  result->NotImplemented();
}

bool VoiceAudioChannel::StartCapture(std::string* error_code,
                                     std::string* error_message) {
  StopCapture();

  stop_event_ = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (stop_event_ == nullptr) {
    *error_code = "capture_failed";
    *error_message = "Could not create capture stop event.";
    return false;
  }

  auto init = std::make_shared<InitState>();
  init->ready_event = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (init->ready_event == nullptr) {
    ::CloseHandle(stop_event_);
    stop_event_ = nullptr;
    *error_code = "capture_failed";
    *error_message = "Could not create capture ready event.";
    return false;
  }

  const uint64_t gen = generation_.fetch_add(1) + 1;

  capture_thread_ = std::thread(
      [this, gen, init]() { CaptureLoop(gen, init); });

  const DWORD wait_result = ::WaitForSingleObject(init->ready_event, 5000);

  bool init_ok = false;
  std::string init_code;
  std::string init_msg;
  if (wait_result == WAIT_OBJECT_0) {
    std::lock_guard<std::mutex> lock(init->mutex);
    init_ok = init->ok;
    init_code = init->code;
    init_msg = init->message;
  }

  if (!init_ok) {
    StopCapture();
    {
      std::lock_guard<std::mutex> lock(init->mutex);
      if (init_code.empty()) init_code = init->code;
      if (init_msg.empty()) init_msg = init->message;
    }
    *error_code = init_code.empty() ? "capture_failed" : init_code;
    *error_message =
        init_msg.empty()
            ? (wait_result == WAIT_TIMEOUT
                   ? "Timed out starting Windows microphone capture."
                   : "Could not start Windows microphone capture.")
            : init_msg;
    return false;
  }
  return true;
}

void VoiceAudioChannel::StopCapture(bool drain) {
  generation_.fetch_add(1);
  if (stop_event_ != nullptr) {
    ::SetEvent(stop_event_);
  }
  if (capture_thread_.joinable()) {
    capture_thread_.join();
  }
  if (stop_event_ != nullptr) {
    ::CloseHandle(stop_event_);
    stop_event_ = nullptr;
  }
  if (drain) {
    Drain();
  }
  std::lock_guard<std::mutex> lock(queue_mutex_);
  audio_queue_.clear();
  error_queue_.clear();
  drain_posted_ = false;
}

void VoiceAudioChannel::CaptureLoop(uint64_t generation,
                                    std::shared_ptr<InitState> init) {
  // RAII COM guard declared BEFORE all ComPtr locals so every COM interface
  // releases in reverse stack order prior to ::CoUninitialize().
  struct ComScope {
    bool owned = false;
    ComScope() : owned(SUCCEEDED(::CoInitializeEx(nullptr, COINIT_MULTITHREADED))) {}
    ~ComScope() {
      if (owned) ::CoUninitialize();
    }
    ComScope(const ComScope&) = delete;
    ComScope& operator=(const ComScope&) = delete;
  } com_scope;

  auto fail_init = [&](const char* code, std::string msg) {
    {
      std::lock_guard<std::mutex> lock(init->mutex);
      init->code = code;
      init->message = std::move(msg);
      init->ok = false;
    }
    ::SetEvent(init->ready_event);
  };

  ComPtr<IMMDeviceEnumerator> enumerator;
  HRESULT hr = ::CoCreateInstance(
      __uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
      __uuidof(IMMDeviceEnumerator),
      reinterpret_cast<void**>(enumerator.Put()));
  if (FAILED(hr)) {
    fail_init("capture_failed",
              "Failed to create audio device enumerator (" +
                  FormatHResult(hr) + ").");
    return;
  }

  ComPtr<IMMDevice> device;
  hr = enumerator->GetDefaultAudioEndpoint(eCapture, eConsole, device.Put());
  if (FAILED(hr)) {
    fail_init(hr == E_ACCESSDENIED ? "permission_denied" : "no_device",
              hr == E_ACCESSDENIED
                  ? "Microphone access was denied by Windows privacy settings."
                  : "No active microphone input device found.");
    return;
  }

  ComPtr<IAudioClient> audio_client;
  hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                        reinterpret_cast<void**>(audio_client.Put()));
  if (FAILED(hr)) {
    fail_init(hr == E_ACCESSDENIED ? "permission_denied" : "capture_failed",
              "Failed to activate audio capture client (" + FormatHResult(hr) +
                  ").");
    return;
  }

  WAVEFORMATEX* raw_mix = nullptr;
  hr = audio_client->GetMixFormat(&raw_mix);
  std::unique_ptr<WAVEFORMATEX, CoTaskMemDeleter> mix_format(raw_mix);
  if (FAILED(hr) || !mix_format) {
    fail_init("capture_failed",
              "Failed to query microphone format (" + FormatHResult(hr) + ").");
    return;
  }

  const SampleFormat sample_format = DetectSampleFormat(mix_format.get());
  const size_t min_block_align =
      static_cast<size_t>(mix_format->nChannels) * BytesPerSample(sample_format);
  if (sample_format == SampleFormat::kUnknown ||
      mix_format->nSamplesPerSec == 0 || mix_format->nChannels == 0 ||
      mix_format->nBlockAlign < min_block_align) {
    fail_init("capture_failed", "Unsupported Windows microphone audio format.");
    return;
  }

  // 200 ms shared-mode ring buffer with event-driven wakeup.
  constexpr REFERENCE_TIME kBufferDuration = 2000000;
  hr = audio_client->Initialize(AUDCLNT_SHAREMODE_SHARED,
                                AUDCLNT_STREAMFLAGS_EVENTCALLBACK,
                                kBufferDuration, 0, mix_format.get(), nullptr);
  if (FAILED(hr)) {
    fail_init(hr == E_ACCESSDENIED ? "permission_denied" : "capture_failed",
              hr == E_ACCESSDENIED
                  ? "Microphone access was denied by Windows privacy settings."
                  : "Failed to initialize WASAPI capture (" +
                        FormatHResult(hr) + ").");
    return;
  }

  HANDLE sample_event = ::CreateEventW(nullptr, FALSE, FALSE, nullptr);
  if (sample_event == nullptr) {
    fail_init("capture_failed", "Could not create WASAPI sample event.");
    return;
  }

  hr = audio_client->SetEventHandle(sample_event);
  if (FAILED(hr)) {
    ::CloseHandle(sample_event);
    fail_init("capture_failed",
              "Failed to attach WASAPI event (" + FormatHResult(hr) + ").");
    return;
  }

  ComPtr<IAudioCaptureClient> capture_client;
  hr = audio_client->GetService(
      __uuidof(IAudioCaptureClient),
      reinterpret_cast<void**>(capture_client.Put()));
  if (FAILED(hr)) {
    ::CloseHandle(sample_event);
    fail_init("capture_failed",
              "Failed to acquire WASAPI capture service (" +
                  FormatHResult(hr) + ").");
    return;
  }

  hr = audio_client->Start();
  if (FAILED(hr)) {
    ::CloseHandle(sample_event);
    fail_init("capture_failed",
              "Failed to start WASAPI capture (" + FormatHResult(hr) + ").");
    return;
  }

  {
    std::lock_guard<std::mutex> lock(init->mutex);
    init->ok = true;
  }
  ::SetEvent(init->ready_event);

  Resampler resampler(static_cast<double>(mix_format->nSamplesPerSec));
  std::vector<float> mono_buf;
  std::vector<float> pending;
  pending.reserve(kChunkSamples * 2);

  HANDLE wait_handles[2] = {stop_event_, sample_event};
  bool fatal_error = false;
  while (!fatal_error) {
    const DWORD waited =
        ::WaitForMultipleObjects(2, wait_handles, FALSE, 250);
    if (waited == WAIT_OBJECT_0) {
      break;
    }
    if (generation_.load() != generation) {
      break;
    }

    UINT32 packet_frames = 0;
    hr = capture_client->GetNextPacketSize(&packet_frames);
    if (FAILED(hr)) {
      if (hr == AUDCLNT_E_DEVICE_INVALIDATED) {
        EnqueueError(generation, "device_lost",
                     "Microphone device was disconnected.");
      } else {
        EnqueueError(generation, "capture_failed",
                     "WASAPI capture error (" + FormatHResult(hr) + ").");
      }
      break;
    }

    while (packet_frames > 0 && generation_.load() == generation) {
      BYTE* data = nullptr;
      UINT32 num_frames = 0;
      DWORD flags = 0;
      hr = capture_client->GetBuffer(&data, &num_frames, &flags, nullptr,
                                     nullptr);
      if (FAILED(hr)) {
        if (hr == AUDCLNT_E_DEVICE_INVALIDATED) {
          EnqueueError(generation, "device_lost",
                       "Microphone device was disconnected.");
        } else {
          EnqueueError(generation, "capture_failed",
                       "WASAPI capture error (" + FormatHResult(hr) + ").");
        }
        fatal_error = true;
        break;
      }

      if (num_frames > 0) {
        mono_buf.resize(num_frames);
        if ((flags & AUDCLNT_BUFFERFLAGS_SILENT) != 0 || data == nullptr) {
          std::fill(mono_buf.begin(), mono_buf.end(), 0.0f);
        } else {
          for (UINT32 i = 0; i < num_frames; ++i) {
            mono_buf[i] = ReadMonoSample(data, i, mix_format->nChannels,
                                         mix_format->nBlockAlign,
                                         sample_format);
          }
        }
        resampler.Process(mono_buf.data(), mono_buf.size(), &pending);
      }

      capture_client->ReleaseBuffer(num_frames);

      while (pending.size() >= kChunkSamples) {
        std::vector<float> chunk(pending.begin(),
                                 pending.begin() + kChunkSamples);
        pending.erase(pending.begin(), pending.begin() + kChunkSamples);
        double sum_sq = 0.0;
        for (float v : chunk) {
          sum_sq += static_cast<double>(v) * static_cast<double>(v);
        }
        const double rms =
            std::sqrt(sum_sq / static_cast<double>(kChunkSamples));
        EnqueueAudio(generation, std::move(chunk), rms);
      }

      hr = capture_client->GetNextPacketSize(&packet_frames);
      if (FAILED(hr)) {
        if (hr == AUDCLNT_E_DEVICE_INVALIDATED) {
          EnqueueError(generation, "device_lost",
                       "Microphone device was disconnected.");
        }
        fatal_error = true;
        break;
      }
    }
  }

  audio_client->Stop();
  ::CloseHandle(sample_event);
}

void VoiceAudioChannel::EnqueueAudio(uint64_t generation,
                                     std::vector<float> pcm, double rms) {
  if (generation_.load() != generation) return;
  bool should_post = false;
  {
    std::lock_guard<std::mutex> lock(queue_mutex_);
    if (audio_queue_.size() >= kMaxQueuedChunks) {
      audio_queue_.pop_front();
    }
    audio_queue_.push_back(PendingAudio{std::move(pcm), rms});
    if (!drain_posted_) {
      drain_posted_ = true;
      should_post = true;
    }
  }
  if (should_post && window_ != nullptr) {
    ::PostMessageW(window_, kDrainMessage, 0, 0);
  }
}

void VoiceAudioChannel::EnqueueError(uint64_t generation, std::string code,
                                     std::string message) {
  if (generation_.load() != generation) return;
  bool should_post = false;
  {
    std::lock_guard<std::mutex> lock(queue_mutex_);
    error_queue_.push_back(PendingError{std::move(code), std::move(message)});
    if (!drain_posted_) {
      drain_posted_ = true;
      should_post = true;
    }
  }
  if (should_post && window_ != nullptr) {
    ::PostMessageW(window_, kDrainMessage, 0, 0);
  }
}

void VoiceAudioChannel::Drain() {
  std::deque<PendingAudio> audios;
  std::deque<PendingError> errors;
  {
    std::lock_guard<std::mutex> lock(queue_mutex_);
    audios.swap(audio_queue_);
    errors.swap(error_queue_);
    drain_posted_ = false;
  }

  for (auto& chunk : audios) {
    flutter::EncodableMap payload;
    payload[flutter::EncodableValue("pcm")] =
        flutter::EncodableValue(std::move(chunk.pcm));
    payload[flutter::EncodableValue("rms")] =
        flutter::EncodableValue(chunk.rms);
    channel_->InvokeMethod(
        "audio", std::make_unique<flutter::EncodableValue>(std::move(payload)));
  }

  for (auto& err : errors) {
    flutter::EncodableMap payload;
    payload[flutter::EncodableValue("code")] =
        flutter::EncodableValue(std::move(err.code));
    payload[flutter::EncodableValue("message")] =
        flutter::EncodableValue(std::move(err.message));
    channel_->InvokeMethod(
        "error", std::make_unique<flutter::EncodableValue>(std::move(payload)));
  }
}
