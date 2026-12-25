#include "wayland_portal.h"

#include <dlfcn.h>
#include <gio/gio.h>
#include <gio/gunixfdlist.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>

#include "h264_codec.h"

namespace bao_screen {

namespace {

constexpr char kPortalBusName[] = "org.freedesktop.portal.Desktop";
constexpr char kPortalObjectPath[] = "/org/freedesktop/portal/desktop";
constexpr char kScreenCastIface[] = "org.freedesktop.portal.ScreenCast";
constexpr char kRemoteDesktopIface[] = "org.freedesktop.portal.RemoteDesktop";
constexpr char kRequestIface[] = "org.freedesktop.portal.Request";
constexpr char kSessionIface[] = "org.freedesktop.portal.Session";

// Linux input event codes for pointer buttons (linux/input-event-codes.h).
constexpr int32_t kLinuxBtnLeft = 0x110;
constexpr int32_t kLinuxBtnRight = 0x111;
constexpr int32_t kLinuxBtnMiddle = 0x112;

uint32_t ReadU32LE(const uint8_t* p) {
  return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) |
         (static_cast<uint32_t>(p[2]) << 16) |
         (static_cast<uint32_t>(p[3]) << 24);
}

float ReadF32LE(const uint8_t* p) {
  uint32_t bits = ReadU32LE(p);
  float v = 0.0f;
  std::memcpy(&v, &bits, sizeof(float));
  return v;
}

std::string RestoreTokenPath() {
  const char* state_home = std::getenv("XDG_STATE_HOME");
  std::string dir;
  if (state_home && *state_home) {
    dir = std::string(state_home) + "/baocode";
  } else if (const char* home = std::getenv("HOME"); home && *home) {
    dir = std::string(home) + "/.local/state/baocode";
  } else {
    return std::string();
  }
  return dir + "/screen_portal_token";
}

std::string LoadRestoreToken() {
  const std::string path = RestoreTokenPath();
  if (path.empty()) return std::string();
  std::ifstream in(path);
  if (!in.is_open()) return std::string();
  std::string token;
  std::getline(in, token);
  return token;
}

void SaveRestoreToken(const std::string& token) {
  if (token.empty()) return;
  const std::string path = RestoreTokenPath();
  if (path.empty()) return;
  const size_t slash = path.find_last_of('/');
  if (slash != std::string::npos) {
    std::string dir = path.substr(0, slash);
    g_mkdir_with_parents(dir.c_str(), 0700);
  }
  std::ofstream out(path, std::ios::trunc);
  if (out.is_open()) {
    out << token;
  }
}

void ComputeEvenScaledSize(int32_t src_w,
                           int32_t src_h,
                           int32_t max_w,
                           int32_t max_h,
                           int32_t* out_w,
                           int32_t* out_h) {
  int32_t w = src_w;
  int32_t h = src_h;
  if (max_w > 0 && max_h > 0 && (w > max_w || h > max_h)) {
    const double sx = static_cast<double>(max_w) / static_cast<double>(w);
    const double sy = static_cast<double>(max_h) / static_cast<double>(h);
    const double s = std::min(sx, sy);
    w = static_cast<int32_t>(std::lround(static_cast<double>(w) * s));
    h = static_cast<int32_t>(std::lround(static_cast<double>(h) * s));
  }
  *out_w = std::max<int32_t>(2, w & ~1);
  *out_h = std::max<int32_t>(2, h & ~1);
}

// Helper to invoke a portal method that returns a Request object path (o),
// then wait synchronously on a dedicated GMainLoop for its Response(u, a{sv}).
struct PortalResponseWait {
  GMainLoop* loop = nullptr;
  bool got_response = false;
  uint32_t response_code = 2;
  GVariant* results = nullptr;
};

void OnPortalRequestResponse(GDBusConnection* /*conn*/,
                             const gchar* /*sender_name*/,
                             const gchar* /*object_path*/,
                             const gchar* /*interface_name*/,
                             const gchar* /*signal_name*/,
                             GVariant* parameters,
                             gpointer user_data) {
  auto* wait = static_cast<PortalResponseWait*>(user_data);
  if (!parameters || !wait) return;
  guint32 code = 2;
  GVariant* res = nullptr;
  g_variant_get(parameters, "(u@a{sv})", &code, &res);
  wait->response_code = code;
  wait->results = res;  // transferred ref
  wait->got_response = true;
  if (wait->loop) {
    g_main_loop_quit(wait->loop);
  }
}

gboolean OnPortalTimeout(gpointer user_data) {
  auto* wait = static_cast<PortalResponseWait*>(user_data);
  if (wait && wait->loop) {
    g_main_loop_quit(wait->loop);
  }
  return G_SOURCE_REMOVE;
}

std::string MakeHandleToken(const char* prefix) {
  static std::atomic<uint32_t> counter{1};
  return std::string(prefix) + "_" + std::to_string(getpid()) + "_" +
         std::to_string(counter.fetch_add(1));
}

std::string ExpectedRequestPath(GDBusConnection* conn,
                                const std::string& token) {
  const char* unique = g_dbus_connection_get_unique_name(conn);
  if (!unique) return std::string();
  std::string sender(unique);
  if (!sender.empty() && sender[0] == ':') {
    sender.erase(0, 1);
  }
  for (char& c : sender) {
    if (c == '.') c = '_';
  }
  return "/org/freedesktop/portal/desktop/request/" + sender + "/" + token;
}

bool CallPortalRequest(GDBusConnection* conn,
                       const char* iface,
                       const char* method,
                       GVariant* params,
                       const std::string& handle_token,
                       int timeout_ms,
                       GVariant** out_results,
                       std::string* error_out) {
  *out_results = nullptr;
  const std::string req_path = ExpectedRequestPath(conn, handle_token);

  GMainContext* ctx = g_main_context_new();
  g_main_context_push_thread_default(ctx);
  PortalResponseWait wait;
  wait.loop = g_main_loop_new(ctx, FALSE);

  guint sub_id = g_dbus_connection_signal_subscribe(
      conn, kPortalBusName, kRequestIface, "Response", req_path.c_str(),
      nullptr, G_DBUS_SIGNAL_FLAGS_NONE, OnPortalRequestResponse,
      &wait, nullptr);

  GError* err = nullptr;
  GVariant* reply = g_dbus_connection_call_sync(
      conn, kPortalBusName, kPortalObjectPath, iface, method, params,
      G_VARIANT_TYPE("(o)"), G_DBUS_CALL_FLAGS_NONE, 10000, nullptr, &err);

  if (!reply) {
    if (error_out) {
      *error_out = err ? err->message : "Portal DBus call failed";
    }
    if (err) g_error_free(err);
    g_dbus_connection_signal_unsubscribe(conn, sub_id);
    g_main_loop_unref(wait.loop);
    g_main_context_pop_thread_default(ctx);
    g_main_context_unref(ctx);
    return false;
  }
  g_variant_unref(reply);

  GSource* timer = g_timeout_source_new(static_cast<guint>(timeout_ms));
  g_source_set_callback(timer, OnPortalTimeout, &wait, nullptr);
  g_source_attach(timer, ctx);
  g_source_unref(timer);

  if (!wait.got_response) {
    g_main_loop_run(wait.loop);
  }

  g_dbus_connection_signal_unsubscribe(conn, sub_id);
  g_main_loop_unref(wait.loop);
  g_main_context_pop_thread_default(ctx);
  g_main_context_unref(ctx);

  if (!wait.got_response) {
    if (error_out) *error_out = "Portal request timed out";
    return false;
  }
  if (wait.response_code != 0) {
    if (wait.results) g_variant_unref(wait.results);
    if (error_out) *error_out = "Portal permission cancelled or denied";
    return false;
  }

  *out_results = wait.results;
  return true;
}

// Minimal PipeWire 0.3 ABI structs/functions loaded dynamically via dlopen
// ("libpipewire-0.3.so.0") so Ubuntu 20.04 builds need zero PipeWire headers.
struct pw_loop;
struct pw_thread_loop;
struct pw_context;
struct pw_core;
struct pw_stream;
struct pw_properties;
struct spa_pod;

enum pw_direction {
  PW_DIRECTION_INPUT = 0,
  PW_DIRECTION_OUTPUT = 1,
};

enum pw_stream_flags {
  PW_STREAM_FLAG_NONE = 0,
  PW_STREAM_FLAG_AUTOCONNECT = (1 << 0),
  PW_STREAM_FLAG_MAP_BUFFERS = (1 << 2),
};

struct spa_chunk {
  uint32_t offset;
  uint32_t size;
  int32_t stride;
  int32_t flags;
};

struct spa_data {
  uint32_t type;
  uint32_t flags;
  int64_t fd;
  uint32_t mapoffset;
  uint32_t maxsize;
  void* data;
  spa_chunk* chunk;
};

struct spa_buffer {
  uint32_t n_metas;
  uint32_t n_datas;
  void* metas;
  spa_data* datas;
};

struct pw_buffer {
  spa_buffer* buffer;
  void* user_data;
  uint64_t size;
  uint64_t requested;
};

struct pw_stream_events {
  uint32_t version;
  void (*destroy)(void* data);
  void (*state_changed)(void* data, int old_state, int state, const char* error);
  void (*control_info)(void* data, uint32_t id, const void* control);
  void (*io_changed)(void* data, uint32_t id, void* area, uint32_t size);
  void (*param_changed)(void* data, uint32_t id, const spa_pod* param);
  void (*add_buffer)(void* data, pw_buffer* buffer);
  void (*remove_buffer)(void* data, pw_buffer* buffer);
  void (*process)(void* data);
  void (*drained)(void* data);
  void (*command)(void* data, const void* command);
  void (*trigger_done)(void* data);
};

struct spa_hook {
  void* next;
  void* prev;
  struct {
    const void* funcs;
    void* data;
  } cb;
  void (*removed)(spa_hook* hook);
  void* priv;
};

struct PipeWireApi {
  void* handle = nullptr;
  bool attempted = false;
  bool loaded = false;

  void (*pw_init)(int* argc, char** argv[]) = nullptr;
  pw_thread_loop* (*pw_thread_loop_new)(const char* name,
                                        const void* props) = nullptr;
  pw_loop* (*pw_thread_loop_get_loop)(pw_thread_loop* loop) = nullptr;
  int (*pw_thread_loop_start)(pw_thread_loop* loop) = nullptr;
  void (*pw_thread_loop_stop)(pw_thread_loop* loop) = nullptr;
  void (*pw_thread_loop_destroy)(pw_thread_loop* loop) = nullptr;
  void (*pw_thread_loop_lock)(pw_thread_loop* loop) = nullptr;
  void (*pw_thread_loop_unlock)(pw_thread_loop* loop) = nullptr;

  pw_context* (*pw_context_new)(pw_loop* main_loop,
                                pw_properties* props,
                                size_t user_data_size) = nullptr;
  pw_core* (*pw_context_connect_fd)(pw_context* context,
                                    int fd,
                                    pw_properties* properties,
                                    size_t user_data_size) = nullptr;
  void (*pw_context_destroy)(pw_context* context) = nullptr;
  int (*pw_core_disconnect)(pw_core* core) = nullptr;

  pw_stream* (*pw_stream_new)(pw_core* core,
                              const char* name,
                              pw_properties* props) = nullptr;
  void (*pw_stream_add_listener)(pw_stream* stream,
                                 spa_hook* listener,
                                 const pw_stream_events* events,
                                 void* data) = nullptr;
  int (*pw_stream_connect)(pw_stream* stream,
                           pw_direction direction,
                           uint32_t target_id,
                           pw_stream_flags flags,
                           const spa_pod** params,
                           uint32_t n_params) = nullptr;
  int (*pw_stream_disconnect)(pw_stream* stream) = nullptr;
  void (*pw_stream_destroy)(pw_stream* stream) = nullptr;
  pw_buffer* (*pw_stream_dequeue_buffer)(pw_stream* stream) = nullptr;
  int (*pw_stream_queue_buffer)(pw_stream* stream, pw_buffer* buffer) = nullptr;
};

PipeWireApi& GetPipeWire() {
  static PipeWireApi api;
  static std::mutex mu;
  std::lock_guard<std::mutex> lock(mu);
  if (api.attempted) return api;
  api.attempted = true;

  void* h = dlopen("libpipewire-0.3.so.0", RTLD_LAZY | RTLD_LOCAL);
  if (!h) {
    h = dlopen("libpipewire-0.3.so", RTLD_LAZY | RTLD_LOCAL);
  }
  if (!h) return api;

  auto load = [h](const char* sym) -> void* { return dlsym(h, sym); };
  api.pw_init = reinterpret_cast<decltype(api.pw_init)>(load("pw_init"));
  api.pw_thread_loop_new = reinterpret_cast<decltype(api.pw_thread_loop_new)>(
      load("pw_thread_loop_new"));
  api.pw_thread_loop_get_loop =
      reinterpret_cast<decltype(api.pw_thread_loop_get_loop)>(
          load("pw_thread_loop_get_loop"));
  api.pw_thread_loop_start =
      reinterpret_cast<decltype(api.pw_thread_loop_start)>(
          load("pw_thread_loop_start"));
  api.pw_thread_loop_stop = reinterpret_cast<decltype(api.pw_thread_loop_stop)>(
      load("pw_thread_loop_stop"));
  api.pw_thread_loop_destroy =
      reinterpret_cast<decltype(api.pw_thread_loop_destroy)>(
          load("pw_thread_loop_destroy"));
  api.pw_thread_loop_lock = reinterpret_cast<decltype(api.pw_thread_loop_lock)>(
      load("pw_thread_loop_lock"));
  api.pw_thread_loop_unlock =
      reinterpret_cast<decltype(api.pw_thread_loop_unlock)>(
          load("pw_thread_loop_unlock"));
  api.pw_context_new =
      reinterpret_cast<decltype(api.pw_context_new)>(load("pw_context_new"));
  api.pw_context_connect_fd =
      reinterpret_cast<decltype(api.pw_context_connect_fd)>(
          load("pw_context_connect_fd"));
  api.pw_context_destroy = reinterpret_cast<decltype(api.pw_context_destroy)>(
      load("pw_context_destroy"));
  api.pw_core_disconnect = reinterpret_cast<decltype(api.pw_core_disconnect)>(
      load("pw_core_disconnect"));
  api.pw_stream_new =
      reinterpret_cast<decltype(api.pw_stream_new)>(load("pw_stream_new"));
  api.pw_stream_add_listener =
      reinterpret_cast<decltype(api.pw_stream_add_listener)>(
          load("pw_stream_add_listener"));
  api.pw_stream_connect = reinterpret_cast<decltype(api.pw_stream_connect)>(
      load("pw_stream_connect"));
  api.pw_stream_disconnect =
      reinterpret_cast<decltype(api.pw_stream_disconnect)>(
          load("pw_stream_disconnect"));
  api.pw_stream_destroy = reinterpret_cast<decltype(api.pw_stream_destroy)>(
      load("pw_stream_destroy"));
  api.pw_stream_dequeue_buffer =
      reinterpret_cast<decltype(api.pw_stream_dequeue_buffer)>(
          load("pw_stream_dequeue_buffer"));
  api.pw_stream_queue_buffer =
      reinterpret_cast<decltype(api.pw_stream_queue_buffer)>(
          load("pw_stream_queue_buffer"));

  if (api.pw_init && api.pw_thread_loop_new && api.pw_thread_loop_get_loop &&
      api.pw_thread_loop_start && api.pw_thread_loop_stop &&
      api.pw_thread_loop_destroy && api.pw_thread_loop_lock &&
      api.pw_thread_loop_unlock && api.pw_context_new &&
      api.pw_context_connect_fd && api.pw_context_destroy &&
      api.pw_core_disconnect && api.pw_stream_new &&
      api.pw_stream_add_listener && api.pw_stream_connect &&
      api.pw_stream_disconnect && api.pw_stream_destroy &&
      api.pw_stream_dequeue_buffer && api.pw_stream_queue_buffer) {
    api.handle = h;
    api.pw_init(nullptr, nullptr);
    api.loaded = true;
  } else {
    dlclose(h);
  }
  return api;
}

uint32_t HidUsageToXkbKeySym(uint32_t hid) {
  if (hid >= 0x04 && hid <= 0x1D) return 0x0061 + (hid - 0x04);  // 'a'..'z'
  if (hid >= 0x1E && hid <= 0x26) return 0x0031 + (hid - 0x1E);  // '1'..'9'
  if (hid == 0x27) return 0x0030;
  if (hid >= 0x3A && hid <= 0x45) return 0xFFBE + (hid - 0x3A);  // F1..F12
  switch (hid) {
    case 0x28: return 0xFF0D;  // Return
    case 0x29: return 0xFF1B;  // Escape
    case 0x2A: return 0xFF08;  // BackSpace
    case 0x2B: return 0xFF09;  // Tab
    case 0x2C: return 0x0020;  // space
    case 0x49: return 0xFF63;  // Insert
    case 0x4A: return 0xFF50;  // Home
    case 0x4B: return 0xFF55;  // Page_Up
    case 0x4C: return 0xFFFF;  // Delete
    case 0x4D: return 0xFF57;  // End
    case 0x4E: return 0xFF56;  // Page_Down
    case 0x4F: return 0xFF53;  // Right
    case 0x50: return 0xFF51;  // Left
    case 0x51: return 0xFF54;  // Down
    case 0x52: return 0xFF52;  // Up
    case 0xE0: return 0xFFE3;  // Control_L
    case 0xE1: return 0xFFE1;  // Shift_L
    case 0xE2: return 0xFFE9;  // Alt_L
    case 0xE3: return 0xFFEB;  // Super_L
    case 0xE4: return 0xFFE4;  // Control_R
    case 0xE5: return 0xFFE2;  // Shift_R
    case 0xE6: return 0xFFEA;  // Alt_R
    case 0xE7: return 0xFFEC;  // Super_R
    default: return 0;
  }
}

}  // namespace

bool IsWaylandSession() {
  const char* wd = std::getenv("WAYLAND_DISPLAY");
  if (wd && *wd) return true;
  const char* session = std::getenv("XDG_SESSION_TYPE");
  return session && std::strcmp(session, "wayland") == 0;
}

bool WaylandPortalSession::IsPipeWireRuntimeAvailable() {
  return GetPipeWire().loaded;
}

struct WaylandPortalSession::Impl {
  GDBusConnection* bus = nullptr;
  std::string session_handle;
  uint32_t pw_node_id = 0;
  int pw_fd = -1;
  int32_t src_w = 1920;
  int32_t src_h = 1080;
  int32_t out_w = 1280;
  int32_t out_h = 720;

  FrameCallback on_frame;
  std::vector<uint8_t> i420_buf;

  pw_thread_loop* pw_loop_handle = nullptr;
  pw_context* pw_ctx = nullptr;
  pw_core* pw_core_handle = nullptr;
  pw_stream* pw_stream_handle = nullptr;
  spa_hook stream_listener = {};
  pw_stream_events stream_events = {};
};

namespace {

void OnPipeWireProcess(void* user_data) {
  auto* impl = static_cast<WaylandPortalSession::Impl*>(user_data);
  if (!impl || !impl->pw_stream_handle) return;
  auto& pw = GetPipeWire();
  pw_buffer* b = pw.pw_stream_dequeue_buffer(impl->pw_stream_handle);
  if (!b) return;

  if (b->buffer && b->buffer->n_datas > 0) {
    const spa_data& d = b->buffer->datas[0];
    const uint8_t* pixels = nullptr;
    void* mapped = nullptr;
    size_t mapped_len = 0;

    if (d.data) {
      pixels = static_cast<const uint8_t*>(d.data);
    } else if (d.fd >= 0 && d.maxsize > 0) {
      mapped_len = d.maxsize;
      mapped = mmap(nullptr, mapped_len, PROT_READ, MAP_SHARED,
                    static_cast<int>(d.fd), d.mapoffset);
      if (mapped != MAP_FAILED) {
        pixels = static_cast<const uint8_t*>(mapped);
      } else {
        mapped = nullptr;
      }
    }

    if (pixels && d.chunk && d.chunk->size > 0 && impl->src_w > 0 &&
        impl->src_h > 0) {
      const int32_t stride =
          d.chunk->stride > 0 ? d.chunk->stride : (impl->src_w * 4);
      const size_t needed =
          static_cast<size_t>(stride) * static_cast<size_t>(impl->src_h);
      if (d.chunk->offset + needed <= d.maxsize) {
        ScaleAndConvertBgraToI420(pixels + d.chunk->offset, impl->src_w,
                                  impl->src_h, stride, false, impl->out_w,
                                  impl->out_h, &impl->i420_buf);
        if (impl->on_frame && !impl->i420_buf.empty()) {
          impl->on_frame(impl->i420_buf.data(), impl->i420_buf.size(),
                         impl->out_w, impl->out_h);
        }
      }
    }

    if (mapped) {
      munmap(mapped, mapped_len);
    }
  }

  pw.pw_stream_queue_buffer(impl->pw_stream_handle, b);
}

}  // namespace

WaylandPortalSession::~WaylandPortalSession() { Stop(); }

void WaylandPortalSession::Stop() {
  std::lock_guard<std::mutex> lock(mutex_);
  active_ = false;
  has_remote_desktop_ = false;
  if (!impl_) return;

  auto& pw = GetPipeWire();
  if (pw.loaded && impl_->pw_loop_handle) {
    pw.pw_thread_loop_stop(impl_->pw_loop_handle);
    if (impl_->pw_stream_handle) {
      pw.pw_stream_disconnect(impl_->pw_stream_handle);
      pw.pw_stream_destroy(impl_->pw_stream_handle);
      impl_->pw_stream_handle = nullptr;
    }
    if (impl_->pw_core_handle) {
      pw.pw_core_disconnect(impl_->pw_core_handle);
      impl_->pw_core_handle = nullptr;
    }
    if (impl_->pw_ctx) {
      pw.pw_context_destroy(impl_->pw_ctx);
      impl_->pw_ctx = nullptr;
    }
    pw.pw_thread_loop_destroy(impl_->pw_loop_handle);
    impl_->pw_loop_handle = nullptr;
  }

  if (impl_->pw_fd >= 0) {
    close(impl_->pw_fd);
    impl_->pw_fd = -1;
  }

  if (impl_->bus) {
    if (!impl_->session_handle.empty()) {
      GVariant* r = g_dbus_connection_call_sync(
          impl_->bus, kPortalBusName, impl_->session_handle.c_str(),
          kSessionIface, "Close", nullptr, nullptr, G_DBUS_CALL_FLAGS_NONE,
          2000, nullptr, nullptr);
      if (r) g_variant_unref(r);
    }
    g_object_unref(impl_->bus);
    impl_->bus = nullptr;
  }

  delete impl_;
  impl_ = nullptr;
}

bool WaylandPortalSession::Start(int32_t max_width,
                                 int32_t max_height,
                                 FrameCallback on_frame,
                                 int32_t* out_width,
                                 int32_t* out_height,
                                 std::string* error_out) {
  Stop();

  auto& pw = GetPipeWire();
  if (!pw.loaded) {
    if (error_out) {
      *error_out =
          "Wayland capture requires libpipewire-0.3.so.0 at runtime";
    }
    return false;
  }

  GError* err = nullptr;
  GDBusConnection* bus = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &err);
  if (!bus) {
    if (error_out) {
      *error_out = err ? err->message : "Failed to connect to session D-Bus";
    }
    if (err) g_error_free(err);
    return false;
  }

  auto* impl = new Impl();
  impl->bus = bus;
  impl->on_frame = std::move(on_frame);

  // 1. CreateSession on RemoteDesktop (preferred: gives both screen + input),
  // falling back to ScreenCast if RemoteDesktop portal is unavailable.
  bool use_remote_desktop = true;
  const std::string sess_token = MakeHandleToken("bao_sess");
  std::string req_token = MakeHandleToken("bao_create");

  auto build_create_params = [&]() {
    GVariantBuilder opts;
    g_variant_builder_init(&opts, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&opts, "{sv}", "handle_token",
                          g_variant_new_string(req_token.c_str()));
    g_variant_builder_add(&opts, "{sv}", "session_handle_token",
                          g_variant_new_string(sess_token.c_str()));
    return g_variant_new("(a{sv})", &opts);
  };

  GVariant* create_res = nullptr;
  std::string call_err;
  if (!CallPortalRequest(bus, kRemoteDesktopIface, "CreateSession",
                         build_create_params(), req_token, 15000, &create_res,
                         &call_err)) {
    use_remote_desktop = false;
    req_token = MakeHandleToken("bao_create_sc");
    if (!CallPortalRequest(bus, kScreenCastIface, "CreateSession",
                           build_create_params(), req_token, 15000, &create_res,
                           error_out)) {
      g_object_unref(bus);
      delete impl;
      return false;
    }
  }

  const gchar* sh = nullptr;
  if (create_res) {
    g_variant_lookup(create_res, "session_handle", "&s", &sh);
    if (sh) impl->session_handle = sh;
    g_variant_unref(create_res);
  }
  if (impl->session_handle.empty()) {
    if (error_out) *error_out = "Portal CreateSession returned no session handle";
    g_object_unref(bus);
    delete impl;
    return false;
  }

  const std::string saved_token = LoadRestoreToken();

  // 2. SelectDevices (keyboard + pointer, persist_mode = 2) when RemoteDesktop.
  if (use_remote_desktop) {
    req_token = MakeHandleToken("bao_dev");
    GVariantBuilder opts;
    g_variant_builder_init(&opts, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&opts, "{sv}", "handle_token",
                          g_variant_new_string(req_token.c_str()));
    g_variant_builder_add(&opts, "{sv}", "types", g_variant_new_uint32(3U));
    g_variant_builder_add(&opts, "{sv}", "persist_mode",
                          g_variant_new_uint32(2U));
    if (!saved_token.empty()) {
      g_variant_builder_add(&opts, "{sv}", "restore_token",
                            g_variant_new_string(saved_token.c_str()));
    }
    GVariant* dev_res = nullptr;
    if (CallPortalRequest(
            bus, kRemoteDesktopIface, "SelectDevices",
            g_variant_new("(oa{sv})", impl->session_handle.c_str(), &opts),
            req_token, 15000, &dev_res, &call_err)) {
      if (dev_res) g_variant_unref(dev_res);
    } else {
      use_remote_desktop = false;
    }
  }

  // 3. SelectSources on ScreenCast (monitor=1, embedded cursor=2, persist=2).
  {
    req_token = MakeHandleToken("bao_src");
    GVariantBuilder opts;
    g_variant_builder_init(&opts, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&opts, "{sv}", "handle_token",
                          g_variant_new_string(req_token.c_str()));
    g_variant_builder_add(&opts, "{sv}", "types", g_variant_new_uint32(1U));
    g_variant_builder_add(&opts, "{sv}", "multiple",
                          g_variant_new_boolean(FALSE));
    g_variant_builder_add(&opts, "{sv}", "cursor_mode",
                          g_variant_new_uint32(2U));
    g_variant_builder_add(&opts, "{sv}", "persist_mode",
                          g_variant_new_uint32(2U));
    if (!saved_token.empty()) {
      g_variant_builder_add(&opts, "{sv}", "restore_token",
                            g_variant_new_string(saved_token.c_str()));
    }
    GVariant* src_res = nullptr;
    if (!CallPortalRequest(
            bus, kScreenCastIface, "SelectSources",
            g_variant_new("(oa{sv})", impl->session_handle.c_str(), &opts),
            req_token, 15000, &src_res, error_out)) {
      g_object_unref(bus);
      delete impl;
      return false;
    }
    if (src_res) g_variant_unref(src_res);
  }

  // 4. Start session (may show user consent dialog on first run, 60s timeout).
  GVariant* start_res = nullptr;
  {
    req_token = MakeHandleToken("bao_start");
    GVariantBuilder opts;
    g_variant_builder_init(&opts, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&opts, "{sv}", "handle_token",
                          g_variant_new_string(req_token.c_str()));
    const char* start_iface =
        use_remote_desktop ? kRemoteDesktopIface : kScreenCastIface;
    if (!CallPortalRequest(
            bus, start_iface, "Start",
            g_variant_new("(osa{sv})", impl->session_handle.c_str(), "", &opts),
            req_token, 60000, &start_res, error_out)) {
      g_object_unref(bus);
      delete impl;
      return false;
    }
  }

  // Extract restore_token & PipeWire stream node_id + dimensions.
  if (start_res) {
    const gchar* new_token = nullptr;
    if (g_variant_lookup(start_res, "restore_token", "&s", &new_token) &&
        new_token && *new_token) {
      SaveRestoreToken(new_token);
    }

    GVariant* streams =
        g_variant_lookup_value(start_res, "streams", G_VARIANT_TYPE("a(ua{sv})"));
    if (streams) {
      GVariantIter iter;
      g_variant_iter_init(&iter, streams);
      guint32 node_id = 0;
      GVariant* props = nullptr;
      if (g_variant_iter_next(&iter, "(u@a{sv})", &node_id, &props)) {
        impl->pw_node_id = node_id;
        if (props) {
          gint32 sw = 0;
          gint32 sh_px = 0;
          if (g_variant_lookup(props, "size", "(ii)", &sw, &sh_px) && sw > 0 &&
              sh_px > 0) {
            impl->src_w = sw;
            impl->src_h = sh_px;
          }
          g_variant_unref(props);
        }
      }
      g_variant_unref(streams);
    }
    g_variant_unref(start_res);
  }

  if (impl->pw_node_id == 0) {
    if (error_out) *error_out = "Portal Start returned no PipeWire stream";
    g_object_unref(bus);
    delete impl;
    return false;
  }

  ComputeEvenScaledSize(impl->src_w, impl->src_h, max_width, max_height,
                        &impl->out_w, &impl->out_h);

  // 5. OpenPipeWireRemote -> FD.
  {
    GVariantBuilder opts;
    g_variant_builder_init(&opts, G_VARIANT_TYPE_VARDICT);
    GUnixFDList* out_fds = nullptr;
    GVariant* fd_reply = g_dbus_connection_call_with_unix_fd_list_sync(
        bus, kPortalBusName, kPortalObjectPath, kScreenCastIface,
        "OpenPipeWireRemote",
        g_variant_new("(oa{sv})", impl->session_handle.c_str(), &opts),
        G_VARIANT_TYPE("(h)"), G_DBUS_CALL_FLAGS_NONE, 10000, nullptr, &out_fds,
        nullptr, &err);
    if (!fd_reply || !out_fds) {
      if (error_out) {
        *error_out = err ? err->message : "OpenPipeWireRemote failed";
      }
      if (err) g_error_free(err);
      if (fd_reply) g_variant_unref(fd_reply);
      if (out_fds) g_object_unref(out_fds);
      g_object_unref(bus);
      delete impl;
      return false;
    }
    gint32 handle_idx = 0;
    g_variant_get(fd_reply, "(h)", &handle_idx);
    impl->pw_fd = g_unix_fd_list_get(out_fds, handle_idx, &err);
    g_variant_unref(fd_reply);
    g_object_unref(out_fds);
    if (impl->pw_fd < 0) {
      if (error_out) {
        *error_out = err ? err->message : "Failed to extract PipeWire FD";
      }
      if (err) g_error_free(err);
      g_object_unref(bus);
      delete impl;
      return false;
    }
  }

  // 6. Connect PipeWire thread loop & stream dynamically.
  impl->pw_loop_handle = pw.pw_thread_loop_new("bao_screen_pw", nullptr);
  if (!impl->pw_loop_handle) {
    if (error_out) *error_out = "pw_thread_loop_new failed";
    close(impl->pw_fd);
    g_object_unref(bus);
    delete impl;
    return false;
  }

  impl->pw_ctx = pw.pw_context_new(
      pw.pw_thread_loop_get_loop(impl->pw_loop_handle), nullptr, 0);
  if (!impl->pw_ctx) {
    if (error_out) *error_out = "pw_context_new failed";
    pw.pw_thread_loop_destroy(impl->pw_loop_handle);
    close(impl->pw_fd);
    g_object_unref(bus);
    delete impl;
    return false;
  }

  // pw_context_connect_fd takes ownership of fd on success.
  const int dup_fd = dup(impl->pw_fd);
  impl->pw_core_handle =
      pw.pw_context_connect_fd(impl->pw_ctx, dup_fd, nullptr, 0);
  if (!impl->pw_core_handle) {
    if (dup_fd >= 0) close(dup_fd);
    if (error_out) *error_out = "pw_context_connect_fd failed";
    pw.pw_context_destroy(impl->pw_ctx);
    pw.pw_thread_loop_destroy(impl->pw_loop_handle);
    close(impl->pw_fd);
    g_object_unref(bus);
    delete impl;
    return false;
  }

  impl->pw_stream_handle =
      pw.pw_stream_new(impl->pw_core_handle, "bao_screen_capture", nullptr);
  if (!impl->pw_stream_handle) {
    if (error_out) *error_out = "pw_stream_new failed";
    pw.pw_core_disconnect(impl->pw_core_handle);
    pw.pw_context_destroy(impl->pw_ctx);
    pw.pw_thread_loop_destroy(impl->pw_loop_handle);
    close(impl->pw_fd);
    g_object_unref(bus);
    delete impl;
    return false;
  }

  std::memset(&impl->stream_events, 0, sizeof(impl->stream_events));
  impl->stream_events.version = 2;  // PW_VERSION_STREAM_EVENTS
  impl->stream_events.process = OnPipeWireProcess;

  pw.pw_stream_add_listener(impl->pw_stream_handle, &impl->stream_listener,
                            &impl->stream_events, impl);

  const int conn_res = pw.pw_stream_connect(
      impl->pw_stream_handle, PW_DIRECTION_INPUT, impl->pw_node_id,
      static_cast<pw_stream_flags>(PW_STREAM_FLAG_AUTOCONNECT |
                                   PW_STREAM_FLAG_MAP_BUFFERS),
      nullptr, 0);
  if (conn_res < 0 || pw.pw_thread_loop_start(impl->pw_loop_handle) < 0) {
    if (error_out) *error_out = "pw_stream_connect/start failed";
    pw.pw_stream_destroy(impl->pw_stream_handle);
    pw.pw_core_disconnect(impl->pw_core_handle);
    pw.pw_context_destroy(impl->pw_ctx);
    pw.pw_thread_loop_destroy(impl->pw_loop_handle);
    close(impl->pw_fd);
    g_object_unref(bus);
    delete impl;
    return false;
  }

  {
    std::lock_guard<std::mutex> lock(mutex_);
    impl_ = impl;
    active_ = true;
    has_remote_desktop_ = use_remote_desktop;
  }

  *out_width = impl->out_w;
  *out_height = impl->out_h;
  return true;
}

std::vector<LinuxDisplayInfo> WaylandPortalSession::GetDisplays() const {
  std::vector<LinuxDisplayInfo> list;
  LinuxDisplayInfo d;
  d.id = 1;
  d.name = "Wayland Screen";
  d.x = 0;
  d.y = 0;
  d.width = impl_ ? impl_->src_w : 1920;
  d.height = impl_ ? impl_->src_h : 1080;
  d.scale = 1.0;
  d.primary = true;
  d.active = true;
  list.push_back(std::move(d));
  return list;
}

bool WaylandPortalSession::InjectInput(const uint8_t* payload, size_t length) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (!active_ || !has_remote_desktop_ || !impl_ || !impl_->bus || !payload ||
      length < 1) {
    return false;
  }

  auto call_void = [&](const char* method, GVariant* params) -> bool {
    GVariant* r = g_dbus_connection_call_sync(
        impl_->bus, kPortalBusName, kPortalObjectPath, kRemoteDesktopIface,
        method, params, nullptr, G_DBUS_CALL_FLAGS_NONE, 1000, nullptr,
        nullptr);
    if (r) {
      g_variant_unref(r);
      return true;
    }
    return false;
  };

  auto empty_opts = []() -> GVariant* {
    GVariantBuilder b;
    g_variant_builder_init(&b, G_VARIANT_TYPE_VARDICT);
    return g_variant_builder_end(&b);
  };

  const uint8_t kind = payload[0];
  switch (kind) {
    case 1: {  // PointerMoveAbs
      if (length < 11) return false;
      const double x =
          std::clamp<double>(ReadF32LE(payload + 3), 0.0, 1.0) * impl_->src_w;
      const double y =
          std::clamp<double>(ReadF32LE(payload + 7), 0.0, 1.0) * impl_->src_h;
      return call_void(
          "NotifyPointerMotionAbsolute",
          g_variant_new("(o@a{sv}udd)", impl_->session_handle.c_str(),
                        empty_opts(), impl_->pw_node_id, x, y));
    }
    case 2: {  // PointerMoveRel
      if (length < 11) return false;
      const double dx =
          static_cast<double>(ReadF32LE(payload + 3)) * impl_->src_w;
      const double dy =
          static_cast<double>(ReadF32LE(payload + 7)) * impl_->src_h;
      return call_void(
          "NotifyPointerMotion",
          g_variant_new("(o@a{sv}dd)", impl_->session_handle.c_str(),
                        empty_opts(), dx, dy));
    }
    case 3: {  // PointerButton
      if (length < 13) return false;
      const uint8_t btn = payload[3];
      const uint32_t state = payload[4] ? 1U : 0U;
      const float x = ReadF32LE(payload + 5);
      const float y = ReadF32LE(payload + 9);
      if (x >= 0.0f && y >= 0.0f) {
        call_void(
            "NotifyPointerMotionAbsolute",
            g_variant_new(
                "(o@a{sv}udd)", impl_->session_handle.c_str(), empty_opts(),
                impl_->pw_node_id,
                std::clamp<double>(x, 0.0, 1.0) * impl_->src_w,
                std::clamp<double>(y, 0.0, 1.0) * impl_->src_h));
      }
      int32_t code = kLinuxBtnLeft;
      if (btn == 1) code = kLinuxBtnRight;
      else if (btn == 2) code = kLinuxBtnMiddle;
      return call_void(
          "NotifyPointerButton",
          g_variant_new("(o@a{sv}iu)", impl_->session_handle.c_str(),
                        empty_opts(), code, state));
    }
    case 4: {  // PointerScroll
      float dx = 0.0f;
      float dy = 0.0f;
      if (length >= 11) {
        dx = ReadF32LE(payload + 3);
        dy = ReadF32LE(payload + 7);
      } else if (length >= 9) {
        dx = ReadF32LE(payload + 1);
        dy = ReadF32LE(payload + 5);
      } else {
        return false;
      }
      return call_void(
          "NotifyPointerAxis",
          g_variant_new("(o@a{sv}dd)", impl_->session_handle.c_str(),
                        empty_opts(), static_cast<double>(dx) * 15.0,
                        static_cast<double>(-dy) * 15.0));
    }
    case 5: {  // KeyCode: [5][hidUsage:u32][down:u8][modifiers:u8]
      if (length < 7) return false;
      const uint32_t hid = ReadU32LE(payload + 1);
      const bool down = payload[5] != 0;
      const uint8_t modifiers = payload[6];
      const uint32_t keysym = HidUsageToXkbKeySym(hid);
      if (keysym == 0) return false;

      auto send_sym = [&](int32_t sym, bool is_down) -> bool {
        return call_void(
            "NotifyKeyboardKeysym",
            g_variant_new("(o@a{sv}iu)", impl_->session_handle.c_str(),
                          empty_opts(), sym, is_down ? 1U : 0U));
      };
      const bool is_mod = (hid >= 0xE0 && hid <= 0xE7);
      if (down && modifiers != 0 && !is_mod) {
        if (modifiers & 0x01) send_sym(0xFFE3, true);
        if (modifiers & 0x02) send_sym(0xFFE1, true);
        if (modifiers & 0x04) send_sym(0xFFE9, true);
        if (modifiers & 0x08) send_sym(0xFFEB, true);
      }
      const bool ok = send_sym(static_cast<int32_t>(keysym), down);
      if (!down && modifiers != 0 && !is_mod) {
        if (modifiers & 0x08) send_sym(0xFFEB, false);
        if (modifiers & 0x04) send_sym(0xFFE9, false);
        if (modifiers & 0x02) send_sym(0xFFE1, false);
        if (modifiers & 0x01) send_sym(0xFFE3, false);
      }
      return ok;
    }
    case 6: {  // UnicodeText: [6][utf8Len:u16][utf8Bytes...]
      if (length < 3) return false;
      const uint16_t utf8_len = static_cast<uint16_t>(payload[1]) |
                                (static_cast<uint16_t>(payload[2]) << 8);
      if (length < static_cast<size_t>(3 + utf8_len)) return false;
      if (utf8_len == 0) return true;
      const std::string text(reinterpret_cast<const char*>(payload + 3),
                             utf8_len);
      if (!g_utf8_validate(text.c_str(), static_cast<gssize>(text.size()),
                           nullptr)) {
        return false;
      }
      const gchar* p = text.c_str();
      while (*p) {
        const gunichar cp = g_utf8_get_char(p);
        p = g_utf8_next_char(p);
        int32_t sym = 0;
        if (cp == '\n' || cp == '\r') {
          sym = 0xFF0D;
        } else if (cp == '\t') {
          sym = 0xFF09;
        } else if (cp >= 0x20 && cp <= 0x7E) {
          sym = static_cast<int32_t>(cp);
        } else if (cp >= 0x100 && cp <= 0x10FFFF) {
          sym = static_cast<int32_t>(0x01000000U | cp);
        }
        if (sym != 0) {
          call_void(
              "NotifyKeyboardKeysym",
              g_variant_new("(o@a{sv}iu)", impl_->session_handle.c_str(),
                            empty_opts(), sym, 1U));
          call_void(
              "NotifyKeyboardKeysym",
              g_variant_new("(o@a{sv}iu)", impl_->session_handle.c_str(),
                            empty_opts(), sym, 0U));
        }
      }
      return true;
    }
    case 7: {  // Shortcut
      if (length < 2) return false;
      auto send_sym = [&](int32_t sym, bool down) {
        call_void(
            "NotifyKeyboardKeysym",
            g_variant_new("(o@a{sv}iu)", impl_->session_handle.c_str(),
                          empty_opts(), sym, down ? 1U : 0U));
      };
      auto tap = [&](int32_t sym) {
        send_sym(sym, true);
        send_sym(sym, false);
      };
      auto ctrl_combo = [&](int32_t sym) {
        send_sym(0xFFE3, true);
        tap(sym);
        send_sym(0xFFE3, false);
      };
      switch (payload[1]) {
        case 1: ctrl_combo(0x0063); return true;
        case 2: ctrl_combo(0x0076); return true;
        case 3: ctrl_combo(0x0078); return true;
        case 4: ctrl_combo(0x007A); return true;
        case 5:
          send_sym(0xFFE3, true);
          send_sym(0xFFE1, true);
          tap(0x007A);
          send_sym(0xFFE1, false);
          send_sym(0xFFE3, false);
          return true;
        case 6: ctrl_combo(0x0061); return true;
        case 7: tap(0xFF1B); return true;
        case 8: tap(0xFF09); return true;
        case 9: tap(0xFF0D); return true;
        case 10: tap(0xFF08); return true;
        case 11: tap(0xFFFF); return true;
        case 12: tap(0xFF52); return true;
        case 13: tap(0xFF54); return true;
        case 14: tap(0xFF51); return true;
        case 15: tap(0xFF53); return true;
        default: return false;
      }
    }
    default:
      return false;
  }
}

}  // namespace bao_screen
