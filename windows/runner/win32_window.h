#ifndef RUNNER_WIN32_WINDOW_H_
#define RUNNER_WIN32_WINDOW_H_

#include <windows.h>

#include <cstdint>
#include <functional>
#include <memory>
#include <optional>
#include <string>

// A class abstraction for a high DPI-aware Win32 Window. Intended to be
// inherited from by classes that wish to specialize with custom
// rendering and input handling
class Win32Window {
 public:
  struct Point {
    unsigned int x;
    unsigned int y;
    Point(unsigned int x, unsigned int y) : x(x), y(y) {}
  };

  struct Size {
    unsigned int width;
    unsigned int height;
    Size(unsigned int width, unsigned int height)
        : width(width), height(height) {}
  };

  // The window's style: an ordinary resizable window, minus the caption —
  // the app draws the header itself (see lib/workspace/window_header/), and
  // a window with a caption keeps one drawn for it over the top of the
  // client, whatever the client rectangle says.
  //
  // What is left is what the header needs from the system: the resize border
  // (WS_THICKFRAME, which also keeps the shadow and the rounded corners), the
  // system menu, and the two buttons' commands.
  static constexpr DWORD kStyle = WS_OVERLAPPEDWINDOW & ~WS_CAPTION;

  Win32Window();
  virtual ~Win32Window();

  // Creates a win32 window with |title| that is positioned and sized using
  // |origin| and |size|. New windows are created on the default monitor. Window
  // sizes are specified to the OS in physical pixels, hence to ensure a
  // consistent size this function will scale the inputted width and height as
  // as appropriate for the default monitor. The window is invisible until
  // |Show| is called. Returns true if the window was created successfully.
  bool Create(const std::wstring& title, const Point& origin, const Size& size);

  // Show the current window. Returns true if the window was successfully shown.
  bool Show();

  // Release OS resources associated with window.
  void Destroy();

  // Inserts |content| into the window tree.
  void SetChildContent(HWND content);

  // Returns the backing Window handle to enable clients to set icon and other
  // window properties. Returns nullptr if the window has been destroyed.
  HWND GetHandle();

  // If true, closing this window will quit the application.
  void SetQuitOnClose(bool quit_on_close);

  // The smallest the client area may be, in logical pixels: the window's
  // frame and its dpi at the time are added to it. Zero means none.
  void SetMinimumSize(const Size& size);

  // Return a RECT representing the bounds of the current client area.
  RECT GetClientArea();

  static void SetDarkAppearance(bool dark);

  // Settings → Appearance: the system's acrylic under every window
  // (Windows 11), or none, Flutter then painting them opaque. Kept for the
  // next start, whose windows open as it says; off the first time.
  static void SetWindowBlur(bool blurred);

  // Full screen: the window over the whole of its monitor, the taskbar too,
  // with no border to resize it by; and, out of it, back as it was (where it
  // was, maximized or not). The header stays, the app's own.
  void SetFullScreen(bool full_screen);
  bool IsFullScreen() const { return full_screen_; }

  // Where the window goes back to out of full screen (only then).
  const WINDOWPLACEMENT& FullScreenRestore() const { return restore_; }

  // Marks the hosted content for SwapChain resync and schedules ResyncContent()
  // if the window is currently visible and not minimized (otherwise it runs as
  // soon as the window is shown or activated). Set |from_stall| when triggered
  // by Dart's present-stall detector so a later FrameTiming can cancel it
  // without cancelling a genuine resize or display-change resync.
  void RequestResync(const char* reason, bool from_stall = false);

  // Requests a SwapChain resync on every visible, non-minimized Win32Window
  // owned by the calling thread.
  static void RequestResyncAllVisible(const char* reason,
                                      bool from_stall = false);

  // Cancels a pending present-stall resync (and its retry timer). Genuine
  // resize or display-change resyncs are left intact.
  void CancelResync(const char* reason);

  // Cancels pending present-stall resyncs on every Win32Window owned by the
  // calling thread.
  static void CancelResyncAll(const char* reason);

  // Retrieves a class instance pointer for |window|, of a window it made (a
  // subclass handling a child window's messages this way finds the window
  // those messages are about).
  static Win32Window* GetThisFromHandle(HWND const window) noexcept;

 protected:
  // Processes and route salient window messages for mouse handling,
  // size change and DPI. Delegates handling of these to member overloads that
  // inheriting classes can handle.
  virtual LRESULT MessageHandler(HWND window,
                                 UINT const message,
                                 WPARAM const wparam,
                                 LPARAM const lparam) noexcept;

  // Called when CreateAndShow is called, allowing subclass window-related
  // setup. Subclasses should return false if setup fails.
  virtual bool OnCreate();

  // Called when Destroy is called.
  virtual void OnDestroy();

  // What the window answers with when |point|, in client pixels, is on its
  // resize border; nullopt when it is not, or the window is maximized (where
  // the system drags it back down by the header instead).
  //
  // The border is the system's at the left, right and bottom, outside the
  // client (see NonClientSize); at the top there is none, the header being
  // the app's, so a strip of the client as tall as the border stands in —
  // and on every side where the border is kept inside (see frame_inside_).
  std::optional<LRESULT> ResizeHitTest(const POINT& point) const;

  // The client rectangle for a window that draws its own caption: the window
  // less the system's resize border at the left, right and bottom (invisible,
  // it is what those edges are grabbed by, outside the content), up to its
  // top — or all of it, where DWM shows that border (see frame_inside_); the
  // monitor's work area while maximized (Windows sizes a maximized window to
  // cover the monitor, and that is what keeps the content off the taskbar);
  // empty while minimized.
  //
  // Answered before the engine, which would otherwise have the window keep a
  // frame — and draw a caption over the top of the client, whatever the
  // client rectangle says.
  std::optional<LRESULT> NonClientSize(WPARAM wparam, LPARAM lparam) const;

 private:
  friend class WindowClassRegistrar;

  // OS callback called by message pump. Handles the WM_NCCREATE message which
  // is passed when the non-client area is being created and enables automatic
  // non-client DPI scaling so that the non-client area automatically
  // responds to changes in DPI. All other messages are handled by
  // MessageHandler.
  static LRESULT CALLBACK WndProc(HWND const window,
                                  UINT const message,
                                  WPARAM const wparam,
                                  LPARAM const lparam) noexcept;

  // Update the window frame's theme to match the system theme.
  static void UpdateTheme(HWND const window);

  bool quit_on_close_ = false;

  // Client minimum, in logical pixels; see SetMinimumSize.
  Size minimum_size_ = Size(0, 0);

  // How wide the system's resize border is at the window's dpi: kept at the
  // left, right and bottom (see NonClientSize), and inside the client at the
  // top, where the app draws the header.
  SIZE ResizeBorder() const;

  // Whether the resize border is inside the client on every side, as at the
  // top. Outside it, the border is meant to be the invisible part of the
  // frame; where DWM shows part of it instead (Windows 11 21H2, build 22000),
  // that part is painted by no one — the window class has no brush, the
  // view covers the client only — and shows white around the content. Found
  // so once the window shows (CheckFrameShown), the border goes inside.
  bool frame_inside_ = false;

  // Whether DWM shows most of the border outside the client, not just its
  // outline, the window shown and neither maximized nor full screen:
  // if so, the border is moved inside (see frame_inside_). What it measured
  // and decided is logged either way, each time the measure changes.
  void CheckFrameShown();

  // The measure CheckFrameShown last logged: the pixels of the border shown,
  // and the border's width.
  SIZE frame_logged_ = {-1, -1};

  // The content sized to the client, as the window's size changes.
  //
  // The engine, told the content's new size, waits for a frame of it, and
  // presents no frame of another size until one comes (FlutterWindowsView's
  // OnWindowSizeChanged and OnFrameGenerated). It stops blocking after
  // 100ms, but goes on dropping frames of other sizes; and told a size back
  // to the one its surface still has, it starts no wait of its own. A size
  // that came and went before a frame of it was presented — a maximized
  // window following the work area as a display sleeps and wakes, a window
  // resized while hidden — leaves it dropping every frame: the window shows
  // what it last did and seems not to answer, until it is resized by hand.
  //
  // So a move of the content the engine took that long over marks the
  // content for ResyncContent.
  void SizeContent();

  // Clears what SizeContent may have left: once the window can present
  // again, the content is moved a pixel or two shorter than the client —
  // a size other than the surface's, which the engine waits for afresh —
  // and, once that wait ends with a frame presented, back to the client.
  // A wait that times out (the display still asleep) leaves the content
  // short, tried again later at the other of the two sizes: a move back
  // to the client is never made but from a size the engine presented.
  void ResyncContent();

  // Moves the content to |rect|: how long that took, in milliseconds — as
  // long as the engine waits, or longer, when it gave up waiting for a frame
  // of the new size — and whether another MoveContent re-entered while the
  // engine pumped tasks waiting for that frame.
  struct MoveResult {
    long long waited_ms = 0;
    bool reentered = false;
  };
  MoveResult MoveContent(const RECT& rect);

  // ResyncContent in |milliseconds|.
  void ScheduleResync(UINT milliseconds);

  // window handle for top level window.
  HWND window_handle_ = nullptr;

  // window handle for hosted content.
  HWND child_content_ = nullptr;

  // Whether the content may be out of step with the engine (see
  // SizeContent), whether the pending request originated solely from Dart's
  // present-stall detector (eligible for CancelResync and tighter retry cap),
  // how many times ResyncContent tried in vain since, and a monotonic
  // generation bumped on every new request or cancellation so an in-flight
  // ResyncContent cannot overwrite a newer state.
  bool resync_pending_ = false;
  bool resync_from_stall_ = false;
  int resync_attempts_ = 0;
  uint64_t resync_gen_ = 0;

  // Nesting depth and monotonic counter of MoveContent calls, to detect
  // re-entrant resizes triggered while the engine pumps its task runner
  // during OnWindowSizeChanged (PollOnce).
  int content_move_depth_ = 0;
  uint64_t content_move_gen_ = 0;

  // Whether the user is moving or sizing the window: a resync waits for the
  // end.
  bool sizing_ = false;

  // Whether WTSRegisterSessionNotification succeeded on window_handle_.
  bool wts_registered_ = false;

  // GUID_CONSOLE_DISPLAY_STATE registration and last observed state (0=off,
  // 1=on, 2=dimmed) for Modern Standby / display-only power wakes.
  HPOWERNOTIFY power_notify_ = nullptr;
  std::optional<DWORD> display_power_state_;

  // See SetFullScreen: whether it is, and how it was before.
  bool full_screen_ = false;
  WINDOWPLACEMENT restore_ = {};
  LONG_PTR frame_styles_ = 0;
};

#endif  // RUNNER_WIN32_WINDOW_H_
