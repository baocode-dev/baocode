#include "flutter_window.h"

#include <flutter_windows.h>
#include <windows.h>
#include <optional>
#include <utility>

#include "flutter/generated_plugin_registrant.h"
#include "gpu_sentinel.h"
#include "hang_watchdog.h"
#include "log_folder.h"

static_assert(AppWindows::kCloseMessage != hang_watchdog::kPingMessage);
static_assert(VoiceAudioChannel::kDrainMessage != StashChannel::kRunMessage);
static_assert(gpu_sentinel::kRestartMessage != hang_watchdog::kPingMessage);
static_assert(gpu_sentinel::kRestartMessage != AppWindows::kCloseMessage);
static_assert(gpu_sentinel::kRestartMessage != AppWindows::kQuitMessage);
static_assert(gpu_sentinel::kRestartMessage != VoiceAudioChannel::kDrainMessage);
static_assert(gpu_sentinel::kRestartMessage != StashChannel::kRunMessage);

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             std::vector<std::string> open_paths)
    : project_(project) {
  if (!open_paths.empty()) {
    open_paths_.push_back(std::move(open_paths));
  }
}

FlutterWindow::~FlutterWindow() {
  // Here, where OnDestroy is still this window's (Win32Window's destructor
  // would only call its own): the IDE's windows and the view go while the
  // engine is there.
  Destroy();
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  flutter::BinaryMessenger* messenger =
      flutter_controller_->engine()->messenger();

  // Register every runner channel before sizing or parenting the view:
  // HostView (MoveWindow) and PlaceMain (SetWindowPos) send synchronous
  // WM_SIZE into the engine, which can pump Dart's startup and channel calls
  // re-entrantly before OnCreate returns (#1107).

  // The data folder's logs\, which Flutter names (see log_folder.h).
  logs_ = log_folder::Listen(messenger);
  gpu_sentinel::Start(GetHandle(), logs_.get());

  // Paths the app is asked to open (see open_requests.dart): those it was
  // started with first, then those a second copy of it hands this window
  // (see main.cpp), which is marked for it to find.
  open_requests_ = std::make_unique<OpenRequests>(messenger,
                                                  std::vector<std::string>());
  for (std::vector<std::string>& paths : open_paths_) {
    open_requests_->Deliver(std::move(paths));
  }
  open_paths_.clear();
  MarkOpenRequestWindow(GetHandle(), true);

  // The IDE's windows, views of this engine beside this one (see
  // lib/window/window_host.dart).
  app_windows_ = std::make_unique<AppWindows>(messenger, GetHandle());

  // Notifications, the taskbar button's count and the tray icon (see
  // lib/notifications/).
  attention_ = std::make_unique<Attention>(messenger, GetHandle(),
                                           app_windows_.get());
  app_windows_->SetAttention(attention_.get());

  // The stash's shortcut (see lib/stash/), a hot key of this window's.
  stash_ = std::make_unique<StashChannel>(messenger, GetHandle());

  // The channel build's login window (see lib/channel/account/).
  login_window_ = std::make_unique<LoginWindow>(messenger, GetHandle());

  // On-device voice input microphone capture (see lib/voice/).
  voice_audio_ = std::make_unique<VoiceAudioChannel>(messenger, GetHandle());

  HostView(messenger, flutter_controller_->view()->GetNativeWindow(),
           "baocode/window", "baocode/drop");
  SetObserver(app_windows_.get(), 0);
  // Where it was left at the last quit, as big.
  app_windows_->PlaceMain();

  // Shown with its first frame — unless the app starts in the IDE's windows
  // alone (see AppWindows::MainShownAtLaunch), which show themselves, or
  // Flutter has already shown or hidden it (for example Focus(0) showing it
  // maximized before this callback runs — calling ShowWindow(SW_SHOWNORMAL)
  // then would unmaximize it, possibly re-entrantly inside MoveWindow).
  flutter_controller_->engine()->SetNextFrameCallback([this]() {
    const HWND hwnd = GetHandle();
    if (hwnd == nullptr || ::IsWindowVisible(hwnd) ||
        (app_windows_ != nullptr && app_windows_->MainVisibilityHandled())) {
      return;
    }
    if (AppWindows::MainShownAtLaunch()) {
      ::ShowWindow(hwnd, app_windows_ != nullptr
                             ? app_windows_->MainShowCommand(SW_SHOWNORMAL)
                             : SW_SHOWNORMAL);
    } else if (app_windows_ != nullptr) {
      app_windows_->HoldMainBack();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  // The IDE's windows first: their views are this engine's, which goes with
  // the controller below.
  SetObserver(nullptr, 0);
  // Moved or resized just before quitting, before it settled.
  if (app_windows_ != nullptr) {
    app_windows_->KeepMainFrame();
  }
  if (attention_ != nullptr) {
    attention_->DetachWindows();
  }
  stash_ = nullptr;
  voice_audio_ = nullptr;
  login_window_ = nullptr;
  app_windows_ = nullptr;
  ReleaseView();

  if (const HWND window = GetHandle()) {
    MarkOpenRequestWindow(window, false);
  }
  open_requests_ = nullptr;
  attention_ = nullptr;
  gpu_sentinel::Stop();
  logs_ = nullptr;
  // Ended unasked (WM_ENDSESSION), Dart had no say: what it keeps running
  // is still there, the LAN broadcast first (LinkHost.stopAdvertising, from
  // onExitRequested). Its plugin lets its channel go only in the engine's
  // teardown, after the messenger: a crash at every shutdown
  // (flutter_windows.dll+0x1551f, read of 0x1e8). The system would end the
  // process next anyway; it ends here, with the native side above done.
  if (session_ending_) {
    ::TerminateProcess(::GetCurrentProcess(), 0);
  }
  if (flutter_controller_) {
    // Native child destruction can re-enter this window's message handler.
    auto controller = std::move(flutter_controller_);
    controller.reset();
  }

  Win32Window::OnDestroy();
}

std::optional<LRESULT> FlutterWindow::EngineMessage(HWND hwnd, UINT message,
                                                   WPARAM wparam,
                                                   LPARAM lparam) {
  if (!flutter_controller_) {
    return std::nullopt;
  }
  return flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                       lparam);
}

void FlutterWindow::ReloadSystemFonts() {
  if (flutter_controller_) {
    flutter_controller_->engine()->ReloadSystemFonts();
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // The watchdog's ping (see hang_watchdog.h): this thread takes messages.
  if (message == hang_watchdog::kPingMessage) {
    hang_watchdog::Answer();
    return 0;
  }

  // Confirmed GPU device loss restart request from the native Win32 recovery
  // dialog (see gpu_sentinel.h). Bypass Dart quit confirmation because the
  // SwapChain is already dead and cannot display it.
  if (message == gpu_sentinel::kRestartMessage) {
    if (gpu_sentinel::RestartProcess()) {
      ::DestroyWindow(hwnd);
    }
    return 0;
  }

  if (message == WM_TIMER && wparam == gpu_sentinel::kProbeTimer) {
    if (::IsWindowVisible(hwnd) && !::IsIconic(hwnd)) {
      gpu_sentinel::Probe("periodic");
    }
    return 0;
  }

  if (message == WM_ACTIVATE && LOWORD(wparam) != WA_INACTIVE &&
      ::IsWindowVisible(hwnd)) {
    gpu_sentinel::Probe("activate");
  } else if (message == WM_DISPLAYCHANGE) {
    gpu_sentinel::Probe("display change", /*force=*/true);
  } else if (message == WM_POWERBROADCAST &&
             (wparam == PBT_APMRESUMEAUTOMATIC ||
              wparam == PBT_APMRESUMESUSPEND)) {
    gpu_sentinel::Probe("power resume", /*force=*/true);
  }

  // Work the stash did in the background, to finish here.
  if (message == StashChannel::kRunMessage) {
    StashChannel::Run(lparam, stash_ != nullptr);
    return 0;
  }

  if (message == VoiceAudioChannel::kDrainMessage) {
    if (voice_audio_ != nullptr) {
      voice_audio_->Drain();
    }
    return 0;
  }

  if (message == WM_HOTKEY && stash_ != nullptr &&
      stash_->HandleHotkey(wparam)) {
    return 0;
  }

  if (message == AppWindows::kCloseMessage) {
    if (app_windows_ != nullptr) {
      app_windows_->ClosePendingWindows();
    }
    return 0;
  }

  // The app quits (see AppWindows::kQuitMessage): this window goes, and the
  // engine and the IDE's windows with it, in OnDestroy.
  if (message == AppWindows::kQuitMessage) {
    ::DestroyWindow(hwnd);
    return 0;
  }

  // The session ends, or an installer closes the app for the files it
  // replaces (the Restart Manager: ENDSESSION_CLOSEAPP). It goes the same
  // way, unasked: no one is there to answer, and the engine does nothing
  // with it, which left the app running and the installer unable to close
  // it. What it ran (agents, terminals) is ended at the next launch.
  if (message == WM_ENDSESSION && wparam) {
    log_folder::AppendExit(
        (lparam & ENDSESSION_CLOSEAPP) != 0
            ? "closed by an installer (the Restart Manager)"
            : (lparam & ENDSESSION_LOGOFF) != 0
                  ? "the session ended: logging off"
                  : "the session ended: shutting down");
    session_ending_ = true;
    ::DestroyWindow(hwnd);
    return 0;
  }

  // Once the app keeps windows of its own, the close button is the app's to
  // decide about (see AppWindows): the tray, if any, is what keeps it.
  const bool app_closes =
      message == WM_CLOSE && app_windows_ != nullptr && app_windows_->started();

  // The tray icon's messages, and the close button while there is a tray
  // icon to hide the window to: before the engine, which would quit.
  if (attention_ != nullptr && !app_closes) {
    if (const std::optional<LRESULT> handled =
            attention_->HandleMessage(hwnd, message, wparam, lparam)) {
      return *handled;
    }
  }

  // Paths a second copy of the app hands over (see ForwardToRunningWindow),
  // for Flutter to open. Before the app keeps windows of its own, this
  // window comes to the front for them, as the user just asked for it;
  // after, the app brings the one it opens them in.
  if (message == WM_COPYDATA) {
    const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
    if (data != nullptr && data->dwData == kOpenRequestData) {
      std::vector<std::string> paths = OpenRequestPaths(*data);
      const bool reopen = paths.empty();
      if (open_requests_ != nullptr) {
        open_requests_->Deliver(std::move(paths));
      } else {
        open_paths_.push_back(std::move(paths));
      }
      // Starting the app from its desktop shortcut sends an empty request
      // when another instance is already running. With the main window in
      // the tray, there are no paths for OpenRequests to deliver, so ask
      // Flutter to reopen the appropriate window instead.
      if (reopen && app_windows_ != nullptr && app_windows_->started()) {
        app_windows_->RequestReopen();
      }
      if (app_windows_ == nullptr || !app_windows_->started()) {
        if (::IsIconic(hwnd)) {
          ::ShowWindow(hwnd, SW_RESTORE);
        }
        ::SetForegroundWindow(hwnd);
      }
      return TRUE;
    }
  }

  // The app asks before it quits (see quit_confirmation.dart), in this
  // window: brought back for it when closed from the taskbar minimized.
  if (message == WM_CLOSE && ::IsIconic(hwnd) && !app_closes) {
    ::ShowWindow(hwnd, SW_RESTORE);
  }

  return ViewWindow::MessageHandler(hwnd, message, wparam, lparam);
}
