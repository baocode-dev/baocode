#include <windows.h>
#include <wtsapi32.h>

#include "secure_capture_client.h"
#include "mf_h264_encoder.h"

#include <algorithm>
#include <charconv>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <cwchar>
#include <exception>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <string>
#include <system_error>
#include <vector>

namespace {
using Clock = std::chrono::steady_clock;
namespace fs = std::filesystem;
constexpr int32_t kFps = 60;
constexpr int32_t kBitrateKbps = 10000;
constexpr int kMaxPriming = 9;
constexpr int64_t kTimestampStepMs = (1000 + kFps - 1) / kFps;

struct Options {
  fs::path output;
  std::wstring device;
  int seconds = 0;
  bool deny_only = false;
  bool input_smoke = false;
  bool input_diagnostics = false;
  bool lock_test = false;
};

bool ParseOptions(int argc, wchar_t** argv, Options* options) {
  bool have_output = false;
  bool have_seconds = false;
  bool have_device = false;
  for (int i = 1; i < argc; ++i) {
    const std::wstring key(argv[i]);
    if (key == L"--deny-only" && !options->deny_only) {
      options->deny_only = true;
      continue;
    }
    if (key == L"--input-smoke" && !options->input_smoke) {
      options->input_smoke = true;
      continue;
    }
    if (key == L"--input-diagnostics" && !options->input_diagnostics) {
      options->input_diagnostics = true;
      continue;
    }
    if (key == L"--lock-test" && !options->lock_test) {
      options->lock_test = true;
      continue;
    }
    if (i + 1 >= argc) return false;
    const std::wstring value(argv[++i]);
    if (key == L"--output" && !have_output && !value.empty()) {
      options->output = value;
      have_output = true;
    } else if (key == L"--device" && !have_device) {
      const std::wstring prefix = LR"(\\.\DISPLAY)";
      if (value.size() <= prefix.size() || value.compare(0, prefix.size(), prefix) != 0 ||
          value[prefix.size()] < L'1' || value[prefix.size()] > L'9') return false;
      for (size_t n = prefix.size(); n < value.size(); ++n) {
        if (value[n] < L'0' || value[n] > L'9') return false;
      }
      options->device = value;
      have_device = true;
    } else if (key == L"--seconds" && !have_seconds && !value.empty()) {
      int seconds = 0;
      for (const wchar_t ch : value) {
        if (ch < L'0' || ch > L'9' || seconds > 180) return false;
        seconds = seconds * 10 + static_cast<int>(ch - L'0');
      }
      if (seconds < 1 || seconds > 180) return false;
      options->seconds = seconds;
      have_seconds = true;
    } else {
      return false;
    }
  }
  return have_output && have_seconds && have_device &&
      (!options->lock_test || (options->input_smoke && options->seconds >= 10)) &&
      (!options->deny_only || (!options->input_smoke && !options->lock_test &&
                              !options->input_diagnostics)) &&
      (!options->input_diagnostics || (!options->input_smoke && !options->lock_test));
}

int64_t ElapsedMs(Clock::time_point since) {
  return std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - since).count();
}

bool SessionLocked(DWORD session, bool* locked, std::string* error) {
  LPWSTR buffer = nullptr;
  DWORD bytes = 0;
  if (!WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, session,
                                   WTSSessionInfoEx, &buffer, &bytes)) {
    *error = "session_lock_query_failed_" + std::to_string(GetLastError());
    return false;
  }
  bool valid = false;
  if (buffer && bytes >= sizeof(WTSINFOEXW)) {
    const auto* info = reinterpret_cast<const WTSINFOEXW*>(buffer);
    const auto& state = info->Data.WTSInfoExLevel1;
    valid = info->Level == 1 && state.SessionId == session &&
        (state.SessionFlags == WTS_SESSIONSTATE_LOCK ||
         state.SessionFlags == WTS_SESSIONSTATE_UNLOCK);
    if (valid) *locked = state.SessionFlags == WTS_SESSIONSTATE_LOCK;
  }
  if (buffer) WTSFreeMemory(buffer);
  if (!valid) *error = "invalid_session_lock_query_result";
  return valid;
}

struct Totals {
  uint64_t frames = 0;
  uint64_t generations = 0;
  uint64_t encode_calls = 0;
  uint64_t packets = 0;
  uint64_t idrs = 0;
  uint64_t timeouts = 0;
};

struct NalInfo {
  bool annexb = false;
  bool idr = false;
  bool sps = false;
  bool pps = false;
  bool headers_before_idr = true;
};

NalInfo InspectAnnexB(const std::vector<uint8_t>& bytes) {
  NalInfo result;
  for (size_t i = 0; i + 3 < bytes.size();) {
    size_t prefix = 0;
    if (bytes[i] == 0 && bytes[i + 1] == 0) {
      if (bytes[i + 2] == 1) prefix = 3;
      else if (i + 4 < bytes.size() && bytes[i + 2] == 0 && bytes[i + 3] == 1) prefix = 4;
    }
    if (prefix == 0) { ++i; continue; }
    const uint8_t type = bytes[i + prefix] & 0x1f;
    result.annexb = true;
    if (type == 7) result.sps = true;
    if (type == 8) result.pps = true;
    if (type == 5) {
      result.idr = true;
      if (!result.sps || !result.pps) result.headers_before_idr = false;
    }
    i += prefix + 1;
  }
  return result;
}

struct Generation {
  std::ofstream video;
  std::ofstream log;
  uint64_t number = 0;
  uint64_t frames = 0;
  uint64_t calls = 0;
  uint64_t packets = 0;
  uint64_t idrs = 0;
  uint64_t bytes = 0;
  bool active = false;
  bool ready = false;

  bool Open(const fs::path& output, uint64_t index, int32_t width, int32_t height) {
    number = index;
    frames = calls = packets = idrs = bytes = 0;
    ready = false;
    active = true;
    video.clear();
    log.clear();
    const std::string stem = "generation-" + std::to_string(index);
    video.open(output / (stem + ".h264"), std::ios::binary | std::ios::out);
    log.open(output / (stem + ".log"));
    log << "observed_generation=" << index << " width=" << width << " height=" << height
        << " fps=" << kFps << " bitrate_kbps=" << kBitrateKbps
        << " idr_request=force_idr_on_first_encode max_priming=" << kMaxPriming << '\n'
        << "encoder_pts_ms,attempt,bytes,api_idr,api_headers,idr,sps,pps,headers_before_idr,written\n";
    return video.good() && log.good();
  }

  bool Finish(std::ostream& summary, bool capture_ok) {
    if (!active) return true;
    bool ok = capture_ok && ready && packets != 0 && idrs != 0 && video.good() && log.good();
    log << "end result=" << (ok ? "pass" : "fail") << " frames=" << frames
        << " encode_calls=" << calls << " packets=" << packets << " idrs=" << idrs
        << " bytes=" << bytes << '\n';
    video.flush();
    log.flush();
    ok = ok && video.good() && log.good();
    video.close();
    log.close();
    ok = ok && !video.fail() && !log.fail();
    summary << "generation=" << number << " result=" << (ok ? "pass" : "fail")
            << " frames=" << frames << " encode_calls=" << calls << " packets=" << packets
            << " idrs=" << idrs << " bytes=" << bytes << '\n';
    summary.flush();
    active = false;
    return ok && summary.good();
  }
};

enum class InputCheckResult { kFailed, kWaitForDesktopFrame, kPassed };

struct InputCheckProgress {
  unsigned step = 0;
  unsigned deferrals = 0;
};

bool ErrorCode(const std::string& error, uint32_t* code);

InputCheckResult CheckInput(bao_screen::SecureCaptureClient& client, bool tab,
                           uint64_t generation, InputCheckProgress* progress,
                           std::ostream& summary, std::string* error) {
  bao_screen::SecureInputReply reply;
  if (progress->step == 0) {
    bao_screen::SecureInputDiagnostics d;
    if (!client.InspectInput(&d, error)) {
      uint32_t code = 0;
      if (error->rfind("secure_input_", 0) != 0 ||
          !ErrorCode(*error, &code) || code != ERROR_RETRY)
        return InputCheckResult::kFailed;
      if (++progress->deferrals > 2) {
        *error = "input_inspection_transition_retry_limit";
        return InputCheckResult::kFailed;
      }
      // Inspect cannot send input. Consume the next desktop-generation frame
      // before retrying this still-unstarted round.
      summary << "input_inspect_transition_deferred=1 generation=" << generation
              << " zero_events_sent=1" << std::endl;
      error->clear();
      return InputCheckResult::kWaitForDesktopFrame;
    }
    summary << "input_binding generation=" << generation
            << " desktop_access=" << d.desktop_access
            << " desktop_is_input=" << d.desktop_is_input
            << " token_error=" << d.token_error
            << " integrity_rid=" << d.integrity_rid << std::endl;
    const uint8_t invalid[] = {0xFF};
    if (client.InjectInput(invalid, sizeof(invalid), false, &reply, error) ||
        reply.error_code != ERROR_INVALID_DATA || reply.requested != 0) {
      *error = "invalid_input_was_not_rejected";
      return InputCheckResult::kFailed;
    }
    summary << "input_invalid_rejected=1 generation=" << generation << '\n';
    ++progress->step;
  }
  while (progress->step < 6) {
    if (!tab && progress->step == 4) { progress->step = 6; break; }
    uint8_t move[11] = {2, 0, 0};
    const float dx = progress->step == 1 ? 0.01f : -0.01f;
    std::memcpy(move + 3, &dx, sizeof(dx));
    // HID Tab only; never type, submit, read or log any credential.
    const uint8_t key[7] = {5, 0x2B, 0, 0, 0,
                           static_cast<uint8_t>(progress->step == 4), 0};
    const bool is_key = progress->step >= 4;
    const bool yielding = progress->step == 3;
    const bool accepted = client.InjectInput(is_key ? key : move,
        is_key ? sizeof(key) : sizeof(move), yielding, &reply, error);
    if (!accepted && reply.error_code == ERROR_RETRY &&
        reply.requested == 0 && reply.sent == 0 &&
        (reply.stage == bao_screen::SecureInputStage::kGeneration ||
         reply.stage == bao_screen::SecureInputStage::kVerifyDesktop)) {
      // Never replay an accepted event. Refresh the video generation only for
      // an event that the worker explicitly rejected before SendInput.
      if (++progress->deferrals > 2) {
        *error = "input_desktop_transition_retry_limit";
        return InputCheckResult::kFailed;
      }
      if (!client.ReleaseInput(error)) return InputCheckResult::kFailed;
      summary << "input_transition_deferred=1 generation=" << reply.desktop_generation
              << " zero_events_sent=1" << std::endl;
      if (progress->step == 5) {
        // ReleaseAll also releases Tab if its up event crossed the transition.
        summary << "input_tab_release_after_transition=1 generation="
                << reply.desktop_generation << std::endl;
        ++progress->step;
        break;
      }
      error->clear();
      return InputCheckResult::kWaitForDesktopFrame;
    }
    if (yielding) {
      if (accepted || reply.error_code != ERROR_BUSY || reply.sent != 0) {
        *error = "local_input_yield_was_not_respected";
        return InputCheckResult::kFailed;
      }
      summary << "input_local_yield_suppressed=1 generation=" << generation << '\n';
    } else {
      if (!accepted || reply.requested != 1 || reply.sent != 1 || reply.error_code) {
        summary << "input_failure stage=" << static_cast<uint32_t>(reply.stage)
                << " requested=" << reply.requested << " sent=" << reply.sent
                << " error=" << reply.error_code
                << " generation=" << reply.desktop_generation << std::endl;
        *error = std::string(is_key ? "tab" : "mouse") +
            "_injection_failed_" + std::to_string(reply.error_code);
        return InputCheckResult::kFailed;
      }
      summary << (is_key ? "input_tab" : "input_mouse")
              << " generation=" << reply.desktop_generation
              << " requested=" << reply.requested << " sent=" << reply.sent
              << " error=" << reply.error_code << '\n';
    }
    ++progress->step;
  }
  if (!client.ReleaseInput(error)) return InputCheckResult::kFailed;
  summary << "input_release_ack=1 generation=" << generation << std::endl;
  error->clear();
  return InputCheckResult::kPassed;
}

bool Capture(const Options& options, bao_screen::SecureCaptureClient& client,
             Totals* totals, std::ostream& summary, std::string* error) {
  bao_screen::MfH264Encoder encoder;
  Generation generation;
  std::vector<uint8_t> nv12;
  std::vector<uint8_t> annexb;
  const auto began = Clock::now();
  const auto deadline = began + std::chrono::seconds(options.seconds);
  int64_t last_timestamp_ms = -1;  // Deliberately never reset on generation changes.
  DWORD session = 0;
  bool lock_confirmed = false;
  bool first_idr_ready = false;
  unsigned lock_input_rounds = 0;
  InputCheckProgress lock_input_progress;
  bool lock_input_active = false;
  bool wait_for_desktop_frame = false;
  auto lock_confirmed_at = began;
  auto first_idr_at = began;
  bool ok = true;
  try {
    if (options.lock_test) {
      if (!ProcessIdToSessionId(GetCurrentProcessId(), &session)) {
        *error = "process_session_query_failed_" + std::to_string(GetLastError());
        return false;
      }
      bool locked = false;
      if (!SessionLocked(session, &locked, error)) return false;
      summary << "lock_initial session=" << session << " locked=" << locked
              << " tick_ms=" << GetTickCount64() << std::endl;
      if (locked) {
        lock_confirmed = true;
        lock_confirmed_at = Clock::now();
        summary << "lock_skipped_already_locked=1" << std::endl;
      } else {
        if (!LockWorkStation()) {
          *error = "LockWorkStation_failed_" + std::to_string(GetLastError());
          return false;
        }
        summary << "lock_requested=1 tick_ms=" << GetTickCount64() << std::endl;
      }
    }
    while (Clock::now() < deadline) {
      // This state machine must run even when the desktop has no changed frame.
      if (options.lock_test) {
        bool locked = false;
        if (!SessionLocked(session, &locked, error)) { ok = false; break; }
        if (lock_confirmed && !locked) {
          *error = "session_unlocked_during_lock_test";
          ok = false;
          break;
        }
        if (!lock_confirmed && locked) {
          lock_confirmed = true;
          lock_confirmed_at = Clock::now();
          summary << "lock_confirmed session=" << session
                  << " tick_ms=" << GetTickCount64() << std::endl;
        }
        const auto input_ready_at = std::max(lock_confirmed_at, first_idr_at);
        if (lock_confirmed && first_idr_ready && lock_input_rounds < 2 &&
            !wait_for_desktop_frame &&
            Clock::now() >= input_ready_at +
                std::chrono::milliseconds(1000 + 2000 * lock_input_rounds)) {
          if (!lock_input_active) {
            lock_input_active = true;
            summary << "lock_input_begin round=" << lock_input_rounds + 1
                    << " locked=1 tick_ms=" << GetTickCount64() << std::endl;
          }
          const auto result = CheckInput(client, true, totals->generations,
                                         &lock_input_progress, summary, error);
          if (result == InputCheckResult::kFailed) {
            ok = false;
            break;
          }
          if (result == InputCheckResult::kWaitForDesktopFrame) {
            wait_for_desktop_frame = true;
          } else {
            ++lock_input_rounds;
            lock_input_progress = {};
            lock_input_active = false;
            summary << "lock_input_complete round=" << lock_input_rounds
                    << " native_ack=1 tick_ms=" << GetTickCount64() << std::endl;
          }
        }
      }
      const int64_t remaining = std::chrono::duration_cast<std::chrono::milliseconds>(
          deadline - Clock::now()).count();
      const uint32_t timeout = static_cast<uint32_t>(std::clamp<int64_t>(remaining, 1, 250));
      bool updated = false;
      bool desktop_changed = false;
      if (!client.AcquireFrameNV12(timeout, &nv12, &updated, &desktop_changed, error)) {
        ok = false;
        break;
      }
      if (!updated) { ++totals->timeouts; continue; }
      if (desktop_changed) wait_for_desktop_frame = false;
      ++totals->frames;
      summary << "frame_received number=" << totals->frames
              << " tick_ms=" << GetTickCount64() << '\n';
      const int32_t width = client.output_width();
      const int32_t height = client.output_height();
      if (width < 2 || height < 2 || (width & 1) || (height & 1) ||
          nv12.size() != static_cast<size_t>(width) * static_cast<size_t>(height) * 3 / 2) {
        *error = "invalid_actual_nv12_dimensions_or_size";
        ok = false;
        break;
      }
      if (!generation.active || desktop_changed) {
        if (!generation.Finish(summary, true)) {
          *error = "previous_generation_failed_or_output_io_error";
          ok = false;
          break;
        }
        encoder.Shutdown();
        ++totals->generations;
        if (options.input_diagnostics) {
          bao_screen::SecureInputDiagnostics d;
          if (!client.InspectInput(&d, error)) { ok = false; break; }
          summary << "input_diagnostics version=" << d.version
                  << " thread_id=" << d.thread_id
                  << " token_error=" << d.token_error
                  << " thread_token=" << d.has_thread_token
                  << " integrity_rid=" << d.integrity_rid
                  << " ui_access=" << d.ui_access
                  << " restricted=" << d.restricted
                  << " session=" << d.session_id
                  << " desktop_is_input=" << d.desktop_is_input
                  << " desktop_error=" << d.desktop_error
                  << " desktop_access=" << d.desktop_access
                  << " desktop_query_status=" << d.desktop_query_status
                  << " station_access=" << d.station_access
                  << " station_query_status=" << d.station_query_status
                  << " station_flags=" << d.station_flags
                  << " station_error=" << d.station_error << std::endl;
        }
        if (options.input_smoke && !options.lock_test) {
          InputCheckProgress progress;
          if (CheckInput(client, false, totals->generations, &progress,
                         summary, error) != InputCheckResult::kPassed) {
            if (error->empty()) *error = "non_lock_input_desktop_changed";
            ok = false;
            break;
          }
        }
        if (!generation.Open(options.output, totals->generations, width, height)) {
          *error = "generation_output_open_failed";
          ok = false;
          break;
        }
        if (!encoder.Initialize(width, height, kFps, kBitrateKbps, error)) {
          ok = false;
          break;
        }
      } else if (encoder.width() != width || encoder.height() != height) {
        *error = "dimensions_changed_without_desktop_changed_notification";
        ok = false;
        break;
      }
      ++generation.frames;
      const bool want_idr = !generation.ready;
      const int attempts = want_idr ? kMaxPriming : 1;
      for (int attempt = 0; attempt < attempts; ++attempt) {
        const int64_t timestamp_ms = std::max<int64_t>(
            ElapsedMs(began), last_timestamp_ms < 0 ? 0 : last_timestamp_ms + kTimestampStepMs);
        last_timestamp_ms = timestamp_ms;
        bool api_idr = false;
        bool api_headers = false;
        ++totals->encode_calls;
        ++generation.calls;
        if (!encoder.EncodeNV12(nv12.data(), nv12.size(), timestamp_ms,
                                want_idr && attempt == 0, &annexb, &api_idr, &api_headers, error)) {
          ok = false;
          break;
        }
        const NalInfo nals = InspectAnnexB(annexb);
        const bool invalid = (!annexb.empty() && !nals.annexb) || (api_idr && !nals.idr) ||
            (nals.idr && (!nals.sps || !nals.pps || !nals.headers_before_idr || !api_headers));
        const bool write = !invalid && !annexb.empty() && (!want_idr || nals.idr);
        generation.log << timestamp_ms << ',' << attempt + 1 << ',' << annexb.size() << ','
                       << api_idr << ',' << api_headers << ',' << nals.idr << ',' << nals.sps
                       << ',' << nals.pps << ',' << (nals.idr && nals.headers_before_idr)
                       << ',' << write << '\n';
        if (invalid) {
          *error = "invalid_annexb_or_idr_without_preceding_sps_pps";
          ok = false;
          break;
        }
        if (write) {
          generation.video.write(reinterpret_cast<const char*>(annexb.data()),
                                 static_cast<std::streamsize>(annexb.size()));
          if (!generation.video.good() || !generation.log.good()) {
            *error = "generation_output_write_failed";
            ok = false;
            break;
          }
          ++totals->packets;
          ++generation.packets;
          generation.bytes += static_cast<uint64_t>(annexb.size());
          if (nals.idr) {
            ++totals->idrs;
            ++generation.idrs;
            generation.ready = true;
            generation.log.flush();
          }
          break;
        }
      }
      if (!ok) break;
      if (want_idr && !generation.ready) {
        *error = "idr_not_received_within_9_priming_calls";
        ok = false;
        break;
      }
      if (!first_idr_ready && generation.ready) {
        first_idr_ready = true;
        first_idr_at = Clock::now();
        summary << "first_idr_ready=1 tick_ms=" << GetTickCount64() << std::endl;
      }
    }
  } catch (const std::exception& exception) {
    *error = exception.what();
    ok = false;
  }
  if (!ok && generation.active) generation.log << "error=" << std::quoted(*error) << '\n';
  if (!generation.Finish(summary, ok)) {
    if (ok) *error = "final_generation_failed_or_output_io_error";
    ok = false;
  }
  encoder.Shutdown();
  if (ok && (totals->frames == 0 || totals->generations == 0 || totals->idrs == 0)) {
    *error = "no_decodable_generation_received_before_deadline";
    ok = false;
  }
  if (ok && options.lock_test) {
    bool locked = false;
    if (!SessionLocked(session, &locked, error)) ok = false;
    else if (!lock_confirmed || !locked || lock_input_rounds != 2) {
      *error = "locked_input_rounds_not_completed";
      ok = false;
    } else {
      summary << "lock_test_result=native_ack rounds=2 locked=1"
              << " credential_observed=unverified tick_ms=" << GetTickCount64()
              << std::endl;
    }
  }
  summary << "capture_elapsed_ms=" << ElapsedMs(began)
          << " last_input_timestamp_ms=" << last_timestamp_ms << '\n';
  return ok;
}

struct ComApartment {
  const HRESULT result = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  ~ComApartment() { if (SUCCEEDED(result)) CoUninitialize(); }
};

bool ErrorCode(const std::string& error, uint32_t* code) {
  const size_t separator = error.find_last_of('_');
  if (separator == std::string::npos) return false;
  const char* first = error.data() + separator + 1;
  const char* last = error.data() + error.size();
  const auto parsed = std::from_chars(first, last, *code);
  return parsed.ec == std::errc{} && parsed.ptr == last;
}

int Run(const Options& options, std::ofstream& summary) {
  bao_screen::SecureCaptureClient client;
  Totals totals;
  std::string error;
  int result = 1;
  const auto began = Clock::now();
  summary << "mode=" << (options.deny_only ? "deny-only" : "capture")
          << " seconds=" << options.seconds << " pid=" << GetCurrentProcessId()
          << " max_width=0 max_height=0 generation_ids=observed_notifications\n"
          << "device=";
  for (const wchar_t ch : options.device) summary << static_cast<char>(ch);
  summary << '\n';
  try {
    bao_screen::WinDisplayInfo display;
    display.device_name = options.device;
    const auto start_began = Clock::now();
    const bool started = client.Start(display, 0, 0, &error);
    uint32_t code = 0;
    const bool has_code = ErrorCode(error, &code);
    summary << "start_ok=" << started << " start_elapsed_ms=" << ElapsedMs(start_began)
            << " error_code=" << (has_code ? std::to_string(code) : "unavailable")
            << " error=" << std::quoted(error) << '\n';
    summary.flush();
    if (options.deny_only) {
      const bool denied = !started && has_code &&
          error.compare(0, 15, "capture_denied_") == 0 &&
          (code == ERROR_ACCESS_DENIED || code == ERROR_PRIVILEGE_NOT_HELD);
      result = denied ? 0 : (started ? 5 : 4);
      summary << "deny_only_result=" << (denied ? "expected_denial" :
          (started ? "unexpected_start_success" : "start_failed_without_denial")) << '\n';
    } else if (!started) {
      result = 4;
    } else {
      ComApartment apartment;
      if (FAILED(apartment.result)) {
        error = "CoInitializeEx_failed_" + std::to_string(static_cast<uint32_t>(apartment.result));
        result = 6;
      } else {
        result = Capture(options, client, &totals, summary, &error) ? 0 : 6;
      }
    }
  } catch (const std::exception& exception) {
    error = exception.what();
    result = 1;
  }
  const auto stop_began = Clock::now();
  client.Stop();
  summary << "stop_returned=1 stop_elapsed_ms=" << ElapsedMs(stop_began)
          << " worker_reaped=unknown reason=no_public_worker_identity_or_stop_status_api\n"
          << "result=" << result << " frames=" << totals.frames << " generations=" << totals.generations
          << " encode_calls=" << totals.encode_calls << " encoded_packets=" << totals.packets
          << " idrs=" << totals.idrs << " acquire_timeouts=" << totals.timeouts
          << " total_elapsed_ms=" << ElapsedMs(began) << " error=" << std::quoted(error) << '\n';
  summary.flush();
  if (!summary.good()) {
    std::cerr << "summary_output_write_failed\n";
    return 3;
  }
  std::cout << "result=" << result << " frames=" << totals.frames
            << " generations=" << totals.generations << " idrs=" << totals.idrs
            << " worker_reaped=unknown\n";
  if (result != 0) std::cerr << "smoke_failed error=" << std::quoted(error) << '\n';
  return result;
}
}  // namespace

int wmain(int argc, wchar_t** argv) {
  Options options;
  if (!ParseOptions(argc, argv, &options)) {
    std::cerr << "Usage: secure_capture_smoke.exe --output <new-directory> --seconds <1..180> "
                 "--device <\\\\.\\DISPLAYn> [--deny-only | --input-smoke [--lock-test]]\n";
    return 2;
  }
  try {
    std::error_code error;
    if (!fs::create_directory(options.output, error)) {
      std::cerr << "output_directory_must_be_new_with_existing_parent code=" << error.value() << '\n';
      return 3;
    }
    std::ofstream summary(options.output / "smoke.log");
    if (!summary.good()) { std::cerr << "summary_output_open_failed\n"; return 3; }
    return Run(options, summary);
  } catch (const std::exception& exception) {
    std::cerr << "smoke_exception " << exception.what() << '\n';
    return 1;
  }
}
