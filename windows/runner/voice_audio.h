#ifndef RUNNER_VOICE_AUDIO_H_
#define RUNNER_VOICE_AUDIO_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_call.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>
#include <windows.h>

#include <atomic>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

// Native 16 kHz mono Float32 microphone capture over WASAPI (`IAudioClient`)
// for on-device speech recognition (see `lib/voice/voice_audio_capture.dart`).
// Zero external DLL dependencies (uses standard system COM / ole32 / uuid).
//
// Channel `baocode/voice_audio`:
//   - `requestPermission` -> `"granted"`
//   - `start` -> null (or FlutterError `permission_denied` / `no_device` / `capture_failed`)
//   - `stop` -> null
//
// Pushes back to Dart on the UI thread (drained via `kDrainMessage`):
//   - `audio` -> `{"pcm": Float32List(640), "rms": double}`
//   - `error` -> `{"code": string, "message": string}`
class VoiceAudioChannel {
 public:
  static constexpr UINT kDrainMessage = WM_APP + 0x48;

  VoiceAudioChannel(flutter::BinaryMessenger* messenger, HWND window);
  ~VoiceAudioChannel();

  VoiceAudioChannel(const VoiceAudioChannel&) = delete;
  VoiceAudioChannel& operator=(const VoiceAudioChannel&) = delete;

  // Drains queued audio chunks and errors onto the Flutter platform channel.
  // Must be called on the UI thread when `kDrainMessage` arrives.
  void Drain();

 private:
  struct PendingAudio {
    std::vector<float> pcm;
    double rms = 0.0;
  };

  struct PendingError {
    std::string code;
    std::string message;
  };

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // Starts the WASAPI capture thread; fills |error_code| and |error_message|
  // on immediate initialization failure.
  bool StartCapture(std::string* error_code, std::string* error_message);
  void StopCapture(bool drain = false);

  struct InitState {
    InitState() = default;
    ~InitState() {
      if (ready_event != nullptr) {
        ::CloseHandle(ready_event);
        ready_event = nullptr;
      }
    }
    InitState(const InitState&) = delete;
    InitState& operator=(const InitState&) = delete;

    HANDLE ready_event = nullptr;
    std::mutex mutex;
    bool ok = false;
    std::string code;
    std::string message;
  };

  void CaptureLoop(uint64_t generation, std::shared_ptr<InitState> init);

  void EnqueueAudio(uint64_t generation, std::vector<float> pcm, double rms);
  void EnqueueError(uint64_t generation, std::string code, std::string message);

  HWND window_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;

  HANDLE stop_event_ = nullptr;
  std::thread capture_thread_;
  std::atomic<uint64_t> generation_{0};

  std::mutex queue_mutex_;
  std::deque<PendingAudio> audio_queue_;
  std::deque<PendingError> error_queue_;
  bool drain_posted_ = false;
};

#endif  // RUNNER_VOICE_AUDIO_H_
