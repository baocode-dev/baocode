// The side panel's browser (lib/browser/embedded/): CEF in the app's own
// process, each browser a view under the Flutter view, which leaves its
// place see-through. Built into libbaocef.dylib by build.sh and loaded by
// CefBrowsers.swift only once a browser is first asked for, so the
// framework costs nothing until then. A plain C interface for Swift.

#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>

#include <map>
#include <set>
#include <string>

#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_devtools_message_observer.h"
#include "include/cef_keyboard_handler.h"
#include "include/wrapper/cef_library_loader.h"

extern "C" {
/// What a browser is now, as JSON, to Swift: `{"id":…, "url":…, …}`.
typedef void (*baocef_event_fn)(const char* json);

/// A key the page left alone (an NSEvent), for the app: whether it took it.
typedef bool (*baocef_key_fn)(int id, void* event);
}

namespace {

baocef_event_fn g_event = nullptr;
baocef_key_fn g_key = nullptr;
bool g_started = false;
/// The framework's folder, for the helpers too (helper.mm).
std::string g_framework_dir;
bool g_handling_send_event = false;
NSTimer* g_pump_timer = nil;
bool g_in_work = false;

std::string Escape(const std::string& text) {
  std::string out;
  out.reserve(text.size() + 2);
  for (unsigned char c : text) {
    switch (c) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '\t': out += "\\t"; break;
      default:
        if (c < 0x20) {
          char buffer[8];
          snprintf(buffer, sizeof buffer, "\\u%04x", c);
          out += buffer;
        } else {
          out += static_cast<char>(c);
        }
    }
  }
  return out;
}

void ScheduleWork(int64_t delay_ms);

void DoWork() {
  if (g_in_work) return;
  g_in_work = true;
  CefDoMessageLoopWork();
  g_in_work = false;
  // Again before long, unless CEF asked for sooner: it does not always ask.
  if (!g_pump_timer) ScheduleWork(1000 / 30);
}

/// CEF's work, on the main thread as it asks (the external message pump):
/// at once, or after [delay_ms]; a timer in the common modes, for it to go
/// on while a menu is open or the window is resized.
void ScheduleWork(int64_t delay_ms) {
  dispatch_async(dispatch_get_main_queue(), ^{
    [g_pump_timer invalidate];
    g_pump_timer = nil;
    if (delay_ms <= 0) {
      DoWork();
      return;
    }
    // At least this often, as cefclient's pump does: CEF does not always
    // ask again.
    double seconds = MIN(delay_ms, 1000 / 30) / 1000.0;
    g_pump_timer = [NSTimer timerWithTimeInterval:seconds
                                          repeats:NO
                                            block:^(NSTimer*) {
                                              g_pump_timer = nil;
                                              DoWork();
                                            }];
    [[NSRunLoop mainRunLoop] addTimer:g_pump_timer forMode:NSRunLoopCommonModes];
  });
}

class App : public CefApp, public CefBrowserProcessHandler {
 public:
  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }

  void OnBeforeCommandLineProcessing(const CefString& process_type,
                                     CefRefPtr<CefCommandLine> command_line) override {
    // No keychain prompt for the cookies' key: the app's own store.
    command_line->AppendSwitch("use-mock-keychain");
  }

  void OnScheduleMessagePumpWork(int64_t delay_ms) override { ScheduleWork(delay_ms); }

  /// Where the framework is, to the helpers: not beside them where it is
  /// the browser plugin's, downloaded.
  void OnBeforeChildProcessLaunch(CefRefPtr<CefCommandLine> command_line) override {
    command_line->AppendSwitchWithValue("baocode-cef-framework", g_framework_dir);
  }

 private:
  IMPLEMENT_REFCOUNTING(App);
};

class Client;
std::map<int, CefRefPtr<CefBrowser>> g_browsers;

class Client : public CefClient,
               public CefLifeSpanHandler,
               public CefDisplayHandler,
               public CefLoadHandler,
               public CefKeyboardHandler,
               public CefDevToolsMessageObserver {
 public:
  CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return this; }

  /// The app's shortcuts (⌘P…) the page did not take: the menu's first (⌘C
  /// and the rest of the Edit menu come back to the page from there), then
  /// Flutter's, as if it had the keyboard.
  bool OnKeyEvent(CefRefPtr<CefBrowser> browser,
                  const CefKeyEvent& event,
                  CefEventHandle os_event) override {
    if (!os_event || !g_key) return false;
    NSEvent* ns_event = (__bridge NSEvent*)os_event;
    const bool shortcut = (ns_event.modifierFlags & (NSEventModifierFlagCommand |
                                                      NSEventModifierFlagControl)) != 0;
    if (ns_event.type == NSEventTypeKeyDown) {
      if (!shortcut) return false;
      if ([[NSApp mainMenu] performKeyEquivalent:ns_event]) return true;
      if (g_key(browser->GetIdentifier(), os_event)) {
        forwarded_.insert(ns_event.keyCode);
        return true;
      }
      return false;
    }
    // Its key up, to Flutter too.
    if (ns_event.type == NSEventTypeKeyUp && forwarded_.erase(ns_event.keyCode)) {
      return g_key(browser->GetIdentifier(), os_event);
    }
    return false;
  }

  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }

  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    g_browsers[browser->GetIdentifier()] = browser;
    devtools_[browser->GetIdentifier()] = browser->GetHost()->AddDevToolsMessageObserver(this);
    // Sized with the view it was put in, which Swift moves and sizes.
    NSView* view = (__bridge NSView*)browser->GetHost()->GetWindowHandle();
    if (view.superview) {
      view.frame = view.superview.bounds;
      view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    }
    Send(browser, "created",
         std::to_string(reinterpret_cast<uintptr_t>((__bridge void*)view.superview)));
  }

  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    g_browsers.erase(browser->GetIdentifier());
    devtools_.erase(browser->GetIdentifier());
    Send(browser, "closed");
  }

  /// Links to new windows: a tab of the app's own each ("popup").
  bool OnBeforePopup(CefRefPtr<CefBrowser> browser,
                     CefRefPtr<CefFrame> frame,
                     int popup_id,
                     const CefString& target_url,
                     const CefString& target_frame_name,
                     WindowOpenDisposition target_disposition,
                     bool user_gesture,
                     const CefPopupFeatures& popup_features,
                     CefWindowInfo& window_info,
                     CefRefPtr<CefClient>& client,
                     CefBrowserSettings& settings,
                     CefRefPtr<CefDictionaryValue>& extra_info,
                     bool* no_javascript_access) override {
    if (g_event && !target_url.empty()) {
      std::string json = "{\"event\":\"popup\",\"id\":" +
                         std::to_string(browser->GetIdentifier()) + ",\"url\":\"" +
                         Escape(target_url.ToString()) + "\"}";
      g_event(json.c_str());
    }
    return true;
  }

  void OnAddressChange(CefRefPtr<CefBrowser> browser,
                       CefRefPtr<CefFrame> frame,
                       const CefString& url) override {
    if (frame->IsMain()) Send(browser, "state");
  }

  void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString& title) override {
    Send(browser, "state");
  }

  void OnLoadingStateChange(CefRefPtr<CefBrowser> browser,
                            bool is_loading,
                            bool can_go_back,
                            bool can_go_forward) override {
    loading_[browser->GetIdentifier()] = is_loading;
    Send(browser, "state");
  }

  void OnLoadError(CefRefPtr<CefBrowser> browser,
                   CefRefPtr<CefFrame> frame,
                   ErrorCode error_code,
                   const CefString& error_text,
                   const CefString& failed_url) override {
    if (!frame->IsMain() || error_code == ERR_ABORTED) return;
    std::string json = "{\"event\":\"error\",\"id\":" +
                       std::to_string(browser->GetIdentifier()) + ",\"code\":" +
                       std::to_string(error_code) + ",\"text\":\"" +
                       Escape(error_text.ToString()) + "\",\"url\":\"" +
                       Escape(failed_url.ToString()) + "\"}";
    if (g_event) g_event(json.c_str());
  }

  /// A DevTools method's result (baocef_snapshot's), as it came: its JSON
  /// in "result", null if it failed.
  void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser,
                              int message_id,
                              bool success,
                              const void* result,
                              size_t result_size) override {
    if (!g_event) return;
    std::string json = "{\"event\":\"devtools\",\"id\":" +
                       std::to_string(browser->GetIdentifier()) + ",\"message\":" +
                       std::to_string(message_id) + ",\"result\":" +
                       (success ? std::string(static_cast<const char*>(result), result_size)
                                : std::string("null")) +
                       "}";
    g_event(json.c_str());
  }

 private:
  /// [parent]: the view it was made in, once it is ("created").
  void Send(CefRefPtr<CefBrowser> browser, const char* event, const std::string& parent = "") {
    if (!g_event) return;
    const int id = browser->GetIdentifier();
    std::string url, title;
    if (auto frame = browser->GetMainFrame()) url = frame->GetURL().ToString();
    // The title CEF gives is the URL's until the page names itself.
    if (auto entry = browser->GetHost()->GetVisibleNavigationEntry()) {
      title = entry->GetTitle().ToString();
    }
    std::string json = std::string("{\"event\":\"") + event + "\",\"id\":" +
                       std::to_string(id) + ",\"url\":\"" + Escape(url) +
                       "\",\"title\":\"" + Escape(title) + "\",\"loading\":" +
                       (loading_[id] ? "true" : "false") + ",\"back\":" +
                       (browser->CanGoBack() ? "true" : "false") + ",\"forward\":" +
                       (browser->CanGoForward() ? "true" : "false") +
                       (parent.empty() ? "" : ",\"parent\":" + parent) + "}";
    g_event(json.c_str());
  }

  std::map<int, bool> loading_;
  std::map<int, CefRefPtr<CefRegistration>> devtools_;
  std::set<unsigned short> forwarded_;

  IMPLEMENT_REFCOUNTING(Client);
};

CefRefPtr<Client> g_client;

/// CEF wants the app to say when it is sending an event (CefAppProtocol):
/// added to NSApplication here, as the app's own class is AppKit's.
void AdoptAppProtocol() {
  Class cls = [NSApp class];
  class_addProtocol(cls, @protocol(CrAppProtocol));
  class_addProtocol(cls, @protocol(CrAppControlProtocol));
  class_addProtocol(cls, @protocol(CefAppProtocol));
  class_addMethod(cls, @selector(isHandlingSendEvent),
                  imp_implementationWithBlock(^BOOL(id) { return g_handling_send_event; }),
                  "B@:");
  class_addMethod(cls, @selector(setHandlingSendEvent:),
                  imp_implementationWithBlock(^(id, BOOL value) { g_handling_send_event = value; }),
                  "v@:B");
  Method send = class_getInstanceMethod(cls, @selector(sendEvent:));
  typedef void (*SendEvent)(id, SEL, NSEvent*);
  SendEvent original = (SendEvent)method_getImplementation(send);
  method_setImplementation(send, imp_implementationWithBlock(^(id app, NSEvent* event) {
                             BOOL was = g_handling_send_event;
                             g_handling_send_event = YES;
                             original(app, @selector(sendEvent:), event);
                             g_handling_send_event = was;
                           }));
}

/// The page's view lets itself be drawn vibrant (allowsVibrancy), which in
/// the app's window, an NSVisualEffectView, blends it with the material:
/// its colors came out washed out. Drawn as it is instead.
void RefuseVibrancy() {
  Class cls = NSClassFromString(@"WebContentsViewCocoa");
  if (!cls) return;
  class_replaceMethod(cls, @selector(allowsVibrancy),
                      imp_implementationWithBlock(^BOOL(id) { return NO; }), "B@:");
}

CefRefPtr<CefBrowser> Find(int id) {
  auto it = g_browsers.find(id);
  return it == g_browsers.end() ? nullptr : it->second;
}

}  // namespace

extern "C" {

/// Loads the framework from [framework_dir] and starts CEF, its helpers at
/// [helper_path] (`BaoCode Helper.app`'s executable), its profile in
/// [cache_dir]: false if that failed. Once a run.
__attribute__((visibility("default"))) bool baocef_start(const char* framework_dir,
                                                          const char* helper_path,
                                                          const char* cache_dir,
                                                          const char* locale,
                                                          baocef_event_fn event,
                                                          baocef_key_fn key) {
  if (g_started) return true;
  std::string library = std::string(framework_dir) + "/Chromium Embedded Framework";
  if (!cef_load_library(library.c_str())) return false;
  g_framework_dir = framework_dir;
  AdoptAppProtocol();
  RefuseVibrancy();
  g_event = event;
  g_key = key;

  CefMainArgs args(0, nullptr);
  CefSettings settings;
  settings.no_sandbox = true;
  settings.external_message_pump = true;
  settings.persist_session_cookies = true;
  CefString(&settings.framework_dir_path) = framework_dir;
  CefString(&settings.browser_subprocess_path) = helper_path;
  CefString(&settings.root_cache_path) = cache_dir;
  CefString(&settings.cache_path) = std::string(cache_dir) + "/Default";
  if (locale && *locale) CefString(&settings.locale) = locale;
  settings.log_severity = LOGSEVERITY_INFO;
  CefString(&settings.log_file) = std::string(cache_dir) + "/cef.log";
  if (!CefInitialize(args, settings, new App(), nullptr)) return false;
  g_client = new Client();
  g_started = true;
  return true;
}

/// Opens [url] in a browser made in [parent] (an NSView), as big as it is:
/// its id comes later, with the "created" event, which names [parent].
__attribute__((visibility("default"))) void baocef_create(void* parent, const char* url) {
  if (!g_started) return;
  NSView* view = (__bridge NSView*)parent;
  CefWindowInfo info;
  info.SetAsChild((__bridge CefWindowHandle)view,
                  CefRect(0, 0, (int)view.bounds.size.width, (int)view.bounds.size.height));
  info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
  CefBrowserSettings settings;
  CefBrowserHost::CreateBrowser(info, g_client, url, settings, nullptr, nullptr);
}

__attribute__((visibility("default"))) void baocef_load(int id, const char* url) {
  if (auto browser = Find(id)) browser->GetMainFrame()->LoadURL(url);
}

/// 0 back, 1 forward, 2 reload, 3 stop, 4 reload past the cache.
__attribute__((visibility("default"))) void baocef_navigate(int id, int action) {
  auto browser = Find(id);
  if (!browser) return;
  switch (action) {
    case 0: browser->GoBack(); break;
    case 1: browser->GoForward(); break;
    case 2: browser->Reload(); break;
    case 3: browser->StopLoad(); break;
    case 4: browser->ReloadIgnoreCache(); break;
  }
}

/// Gives the page the keyboard, or takes it away.
__attribute__((visibility("default"))) void baocef_focus(int id, bool focused) {
  if (auto browser = Find(id)) browser->GetHost()->SetFocus(focused);
}

/// The Edit menu's [command] (undo, redo, cut, copy, paste, selectAll) in
/// the page's frame with focus.
__attribute__((visibility("default"))) void baocef_edit(int id, const char* command) {
  auto browser = Find(id);
  if (!browser) return;
  auto frame = browser->GetFocusedFrame();
  if (!frame) frame = browser->GetMainFrame();
  const std::string name = command;
  if (name == "undo") frame->Undo();
  else if (name == "redo") frame->Redo();
  else if (name == "cut") frame->Cut();
  else if (name == "copy") frame->Copy();
  else if (name == "paste") frame->Paste();
  else if (name == "selectAll") frame->SelectAll();
}

/// A picture of what the page shows (JPEG), as a "devtools" event's
/// result: `{"data": base64}`.
__attribute__((visibility("default"))) void baocef_snapshot(int id) {
  auto browser = Find(id);
  if (!browser) return;
  auto params = CefDictionaryValue::Create();
  params->SetString("format", "jpeg");
  params->SetInt("quality", 90);
  browser->GetHost()->ExecuteDevToolsMethod(0, "Page.captureScreenshot", params);
}

__attribute__((visibility("default"))) void baocef_close(int id) {
  if (auto browser = Find(id)) browser->GetHost()->CloseBrowser(true);
}

/// Closes every browser and stops CEF, as the app quits: waits up to a
/// second for the browsers to go (their cookies written).
__attribute__((visibility("default"))) void baocef_shutdown(void) {
  if (!g_started) return;
  for (auto& entry : g_browsers) entry.second->GetHost()->CloseBrowser(true);
  NSDate* until = [NSDate dateWithTimeIntervalSinceNow:1];
  while (!g_browsers.empty() && [until timeIntervalSinceNow] > 0) {
    CefDoMessageLoopWork();
    [NSThread sleepForTimeInterval:0.01];
  }
  [g_pump_timer invalidate];
  g_pump_timer = nil;
  g_client = nullptr;
  if (g_browsers.empty()) CefShutdown();
  g_started = false;
}

}  // extern "C"
