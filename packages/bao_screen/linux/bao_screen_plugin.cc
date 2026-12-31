#include "include/bao_screen/bao_screen_plugin.h"

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#include "h264_codec.h"
#include "linux_texture.h"
#include "wayland_portal.h"
#include "x11_capture.h"

#define BAO_SCREEN_PLUGIN(obj)                                     \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), bao_screen_plugin_get_type(), \
                              BaoScreenPlugin))

namespace {

constexpr char kControlChannelName[] = "dev.baocode.bao_screen/control";
constexpr char kEncodedFramesChannelName[] =
    "dev.baocode.bao_screen/encoded_frames";
constexpr char kDecodeFrameChannelName[] =
    "dev.baocode.bao_screen/decode_frame";

uint32_t ReadU32LE(const uint8_t* p) {
  return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) |
         (static_cast<uint32_t>(p[2]) << 16) |
         (static_cast<uint32_t>(p[3]) << 24);
}

void WriteU16LE(uint8_t* p, uint16_t v) {
  p[0] = static_cast<uint8_t>(v & 0xFF);
  p[1] = static_cast<uint8_t>((v >> 8) & 0xFF);
}

void WriteU32LE(uint8_t* p, uint32_t v) {
  p[0] = static_cast<uint8_t>(v & 0xFF);
  p[1] = static_cast<uint8_t>((v >> 8) & 0xFF);
  p[2] = static_cast<uint8_t>((v >> 16) & 0xFF);
  p[3] = static_cast<uint8_t>((v >> 24) & 0xFF);
}

int32_t GetIntArg(FlValue* map, const char* key, int32_t fallback) {
  if (!map || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return fallback;
  FlValue* v = fl_value_lookup_string(map, key);
  if (!v) return fallback;
  if (fl_value_get_type(v) == FL_VALUE_TYPE_INT) {
    return static_cast<int32_t>(fl_value_get_int(v));
  }
  return fallback;
}

bool HasKey(FlValue* map, const char* key) {
  if (!map || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return false;
  FlValue* v = fl_value_lookup_string(map, key);
  return v != nullptr && fl_value_get_type(v) != FL_VALUE_TYPE_NULL;
}

bool GetBoolArg(FlValue* map, const char* key, bool fallback) {
  if (!map || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return fallback;
  FlValue* v = fl_value_lookup_string(map, key);
  if (v && fl_value_get_type(v) == FL_VALUE_TYPE_BOOL) {
    return fl_value_get_bool(v);
  }
  return fallback;
}

std::string GetStringArg(FlValue* map,
                         const char* key,
                         const std::string& fallback) {
  if (!map || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return fallback;
  FlValue* v = fl_value_lookup_string(map, key);
  if (v && fl_value_get_type(v) == FL_VALUE_TYPE_STRING) {
    const gchar* s = fl_value_get_string(v);
    return s ? std::string(s) : fallback;
  }
  return fallback;
}

struct CaptureConfig {
  int32_t display_id = 0;
  int32_t max_width = 1280;
  int32_t max_height = 720;
  int32_t fps = 15;
  int32_t bitrate_kbps = 1500;
};

struct LinuxViewer {
  uint32_t viewer_id = 0;
  BaoScreenTexture* texture = nullptr;
  int64_t texture_id = -1;
  std::mutex decode_mutex;
  bao_screen::LinuxH264Decoder decoder;
  bool decoder_ready = false;
};

struct PluginState {
  FlPluginRegistrar* registrar = nullptr;
  FlBasicMessageChannel* encoded_frames_channel = nullptr;
  FlTextureRegistrar* texture_registrar = nullptr;

  std::shared_ptr<std::atomic<bool>> alive =
      std::make_shared<std::atomic<bool>>(true);

  std::mutex capture_mutex;
  std::thread capture_thread;
  std::atomic<bool> capture_running{false};
  std::atomic<bool> force_idr{false};
  std::atomic<int32_t> target_fps{15};
  std::atomic<int32_t> target_bitrate_kbps{1500};
  std::atomic<bool> bitrate_dirty{false};
  CaptureConfig active_config;

  bao_screen::WaylandPortalSession wayland_portal;
  std::mutex wayland_enc_mutex;
  bao_screen::LinuxH264Encoder wayland_encoder;
  std::chrono::steady_clock::time_point wayland_start_tp;
  std::chrono::steady_clock::time_point wayland_last_tp;

  std::mutex displays_mutex;
  std::vector<bao_screen::LinuxDisplayInfo> cached_displays;
  bao_screen::X11InputInjector x11_input;

  std::mutex viewers_mutex;
  uint32_t next_viewer_id = 1;
  std::unordered_map<uint32_t, std::unique_ptr<LinuxViewer>> viewers;
};

struct IdleFramePayload {
  FlBasicMessageChannel* channel = nullptr;
  std::shared_ptr<std::atomic<bool>> alive;
  std::vector<uint8_t> packet;
};

gboolean SendEncodedFrameOnMainLoop(gpointer user_data) {
  std::unique_ptr<IdleFramePayload> payload(
      static_cast<IdleFramePayload*>(user_data));
  if (payload->alive && payload->alive->load() && payload->channel &&
      !payload->packet.empty()) {
    g_autoptr(FlValue) msg = fl_value_new_uint8_list(payload->packet.data(),
                                                     payload->packet.size());
    fl_basic_message_channel_send(payload->channel, msg, nullptr, nullptr,
                                  nullptr);
  }
  if (payload->channel) {
    g_object_unref(payload->channel);
  }
  return G_SOURCE_REMOVE;
}

void PostEncodedFrame(PluginState* state,
                      uint8_t flags,
                      int32_t width,
                      int32_t height,
                      uint32_t ts_ms,
                      const std::vector<uint8_t>& annexb) {
  if (!state || !state->encoded_frames_channel || annexb.empty()) return;
  auto* payload = new IdleFramePayload();
  payload->channel = FL_BASIC_MESSAGE_CHANNEL(
      g_object_ref(state->encoded_frames_channel));
  payload->alive = state->alive;
  payload->packet.resize(9 + annexb.size());
  payload->packet[0] = flags;
  WriteU16LE(payload->packet.data() + 1, static_cast<uint16_t>(width));
  WriteU16LE(payload->packet.data() + 3, static_cast<uint16_t>(height));
  WriteU32LE(payload->packet.data() + 5, ts_ms);
  std::memcpy(payload->packet.data() + 9, annexb.data(), annexb.size());

  g_idle_add(SendEncodedFrameOnMainLoop, payload);
}

void GetActiveWindowPoint(PluginState* state, int32_t* out_x, int32_t* out_y) {
  *out_x = -1;
  *out_y = -1;
  if (!state || !state->registrar) return;
  FlView* view = fl_plugin_registrar_get_view(state->registrar);
  if (!view) return;
  GtkWidget* toplevel = gtk_widget_get_toplevel(GTK_WIDGET(view));
  if (!toplevel || !GTK_IS_WINDOW(toplevel)) return;
  gint wx = 0;
  gint wy = 0;
  gint ww = 0;
  gint wh = 0;
  gtk_window_get_position(GTK_WINDOW(toplevel), &wx, &wy);
  gtk_window_get_size(GTK_WINDOW(toplevel), &ww, &wh);
  *out_x = wx + ww / 2;
  *out_y = wy + wh / 2;
}

std::vector<bao_screen::LinuxDisplayInfo> RefreshDisplays(PluginState* state) {
  std::vector<bao_screen::LinuxDisplayInfo> displays;
  if (bao_screen::IsWaylandSession() && state->wayland_portal.is_active()) {
    displays = state->wayland_portal.GetDisplays();
  } else {
    int32_t ax = -1;
    int32_t ay = -1;
    GetActiveWindowPoint(state, &ax, &ay);
    displays = bao_screen::EnumerateX11Displays(ax, ay);
    if (displays.empty() && bao_screen::IsWaylandSession()) {
      displays = state->wayland_portal.GetDisplays();
    }
  }
  std::lock_guard<std::mutex> lock(state->displays_mutex);
  state->cached_displays = displays;
  return displays;
}

void StopCaptureInternal(PluginState* state) {
  state->capture_running.store(false);
  std::thread to_join;
  {
    std::lock_guard<std::mutex> lock(state->capture_mutex);
    if (state->capture_thread.joinable()) {
      to_join = std::move(state->capture_thread);
    }
  }
  if (to_join.joinable()) {
    to_join.join();
  }
  state->wayland_portal.Stop();
  {
    std::lock_guard<std::mutex> elock(state->wayland_enc_mutex);
    state->wayland_encoder.Shutdown();
  }
}

void X11CaptureLoop(PluginState* state,
                    bao_screen::LinuxDisplayInfo display,
                    CaptureConfig cfg) {
  bao_screen::X11Capture capture;
  bao_screen::LinuxH264Encoder encoder;
  std::vector<uint8_t> i420_buf;
  std::vector<uint8_t> annexb_buf;
  std::string err;

  if (!capture.Initialize(display, cfg.max_width, cfg.max_height, &err)) {
    state->capture_running.store(false);
    return;
  }

  const int32_t enc_w = capture.output_width();
  const int32_t enc_h = capture.output_height();
  if (!encoder.Initialize(enc_w, enc_h, state->target_fps.load(),
                          state->target_bitrate_kbps.load(), &err)) {
    capture.Shutdown();
    state->capture_running.store(false);
    return;
  }

  const auto start_tp = std::chrono::steady_clock::now();
  auto last_tp = start_tp - std::chrono::seconds(1);
  state->force_idr.store(true);

  while (state->capture_running.load()) {
    const int32_t fps = std::clamp<int32_t>(state->target_fps.load(), 1, 60);
    const auto frame_interval = std::chrono::milliseconds(1000 / fps);
    const auto now = std::chrono::steady_clock::now();
    if (now - last_tp < frame_interval) {
      const auto remain =
          std::chrono::duration_cast<std::chrono::milliseconds>(
              frame_interval - (now - last_tp));
      if (remain.count() > 0) {
        std::this_thread::sleep_for(
            std::min(remain, std::chrono::milliseconds(50)));
      }
      continue;
    }

    if (state->bitrate_dirty.exchange(false)) {
      encoder.SetBitrate(state->target_bitrate_kbps.load());
    }

    const bool want_idr = state->force_idr.load();
    bool had_update = false;
    const int32_t timeout_ms = std::clamp<int32_t>(1000 / fps, 16, 100);
    if (!capture.GrabFrameI420(timeout_ms, want_idr, &i420_buf, &had_update,
                               &err)) {
      std::this_thread::sleep_for(std::chrono::milliseconds(50));
      continue;
    }

    if (!had_update) {
      continue;
    }

    last_tp = std::chrono::steady_clock::now();
    const uint32_t ts_ms = static_cast<uint32_t>(
        std::chrono::duration_cast<std::chrono::milliseconds>(last_tp - start_tp)
            .count());

    const bool force_idr_now = state->force_idr.exchange(false);
    bool is_idr = false;
    bool has_sps_pps = false;
    if (!encoder.EncodeI420(i420_buf.data(), i420_buf.size(), ts_ms,
                            force_idr_now, &annexb_buf, &is_idr, &has_sps_pps,
                            &err)) {
      continue;
    }
    if (annexb_buf.empty()) {
      continue;
    }

    uint8_t flags = 0;
    if (is_idr) flags |= 0x01;
    if (has_sps_pps) flags |= 0x02;
    PostEncodedFrame(state, flags, enc_w, enc_h, ts_ms, annexb_buf);
  }

  encoder.Shutdown();
  capture.Shutdown();
}

bool StartCaptureInternal(PluginState* state,
                          const CaptureConfig& cfg,
                          int32_t* out_width,
                          int32_t* out_height,
                          std::string* error_out) {
  StopCaptureInternal(state);

  if (!bao_screen::LinuxH264Encoder::IsRuntimeAvailable()) {
    if (error_out) {
      *error_out =
          "OpenH264 runtime library not found (bundled libopenh264.so or "
          "system libopenh264.so.{8,7,6} missing)";
    }
    return false;
  }

  CaptureConfig resolved = cfg;
  resolved.fps = std::clamp<int32_t>(cfg.fps, 1, 60);
  resolved.bitrate_kbps = std::clamp<int32_t>(cfg.bitrate_kbps, 150, 20000);
  state->active_config = resolved;
  state->target_fps.store(resolved.fps);
  state->target_bitrate_kbps.store(resolved.bitrate_kbps);
  state->bitrate_dirty.store(false);
  state->force_idr.store(true);

  if (bao_screen::IsWaylandSession()) {
    int32_t w = 0;
    int32_t h = 0;
    state->wayland_start_tp = std::chrono::steady_clock::now();
    state->wayland_last_tp = state->wayland_start_tp - std::chrono::seconds(1);

    auto on_frame = [state](const uint8_t* i420, size_t len, int32_t fw,
                            int32_t fh) {
      if (!state->capture_running.load()) return;
      const int32_t fps = std::clamp<int32_t>(state->target_fps.load(), 1, 60);
      const auto now = std::chrono::steady_clock::now();
      if (!state->force_idr.load() &&
          now - state->wayland_last_tp < std::chrono::milliseconds(1000 / fps)) {
        return;
      }

      std::lock_guard<std::mutex> elock(state->wayland_enc_mutex);
      if (state->wayland_encoder.width() != fw ||
          state->wayland_encoder.height() != fh) {
        std::string enc_err;
        if (!state->wayland_encoder.Initialize(
                fw, fh, fps, state->target_bitrate_kbps.load(), &enc_err)) {
          return;
        }
        state->force_idr.store(true);
      }
      if (state->bitrate_dirty.exchange(false)) {
        state->wayland_encoder.SetBitrate(state->target_bitrate_kbps.load());
      }

      const uint32_t ts_ms = static_cast<uint32_t>(
          std::chrono::duration_cast<std::chrono::milliseconds>(
              now - state->wayland_start_tp)
              .count());
      std::vector<uint8_t> annexb;
      bool is_idr = false;
      bool has_sps_pps = false;
      std::string enc_err;
      if (state->wayland_encoder.EncodeI420(
              i420, len, ts_ms, state->force_idr.exchange(false), &annexb,
              &is_idr, &has_sps_pps, &enc_err) &&
          !annexb.empty()) {
        state->wayland_last_tp = now;
        uint8_t flags = 0;
        if (is_idr) flags |= 0x01;
        if (has_sps_pps) flags |= 0x02;
        PostEncodedFrame(state, flags, fw, fh, ts_ms, annexb);
      }
    };

    state->capture_running.store(true);
    if (!state->wayland_portal.Start(resolved.max_width, resolved.max_height,
                                     std::move(on_frame), &w, &h, error_out)) {
      state->capture_running.store(false);
      return false;
    }
    *out_width = w;
    *out_height = h;
    return true;
  }

  // X11 capture path.
  auto displays = RefreshDisplays(state);
  if (displays.empty()) {
    if (error_out) *error_out = "No X11 displays available";
    return false;
  }

  const bao_screen::LinuxDisplayInfo* target = nullptr;
  if (resolved.display_id > 0) {
    for (const auto& d : displays) {
      if (d.id == resolved.display_id) {
        target = &d;
        break;
      }
    }
  }
  if (!target) {
    for (const auto& d : displays) {
      if (d.active) {
        target = &d;
        break;
      }
    }
  }
  if (!target) target = &displays[0];

  int32_t w = target->width;
  int32_t h = target->height;
  if (resolved.max_width > 0 && resolved.max_height > 0 &&
      (w > resolved.max_width || h > resolved.max_height)) {
    const double sx =
        static_cast<double>(resolved.max_width) / static_cast<double>(w);
    const double sy =
        static_cast<double>(resolved.max_height) / static_cast<double>(h);
    const double s = std::min(sx, sy);
    w = static_cast<int32_t>(std::lround(static_cast<double>(w) * s));
    h = static_cast<int32_t>(std::lround(static_cast<double>(h) * s));
  }
  w = std::max<int32_t>(2, w & ~1);
  h = std::max<int32_t>(2, h & ~1);

  *out_width = w;
  *out_height = h;
  resolved.display_id = target->id;
  state->active_config = resolved;
  state->capture_running.store(true);

  bao_screen::LinuxDisplayInfo chosen = *target;
  std::lock_guard<std::mutex> lock(state->capture_mutex);
  state->capture_thread = std::thread(
      [state, chosen, resolved]() { X11CaptureLoop(state, chosen, resolved); });
  return true;
}

bool WriteGtkClipboard(const std::string& text) {
  GtkClipboard* cb = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
  if (!cb) return false;
  gtk_clipboard_set_text(cb, text.c_str(), static_cast<gint>(text.size()));
  gtk_clipboard_store(cb);
  return true;
}

FlValue* MakePermissionsMap(PluginState* state) {
  const bool wayland = bao_screen::IsWaylandSession();
  const bool screen_ok =
      !wayland || bao_screen::WaylandPortalSession::IsPipeWireRuntimeAvailable();
  const bool input_ok = !wayland || state->wayland_portal.has_remote_desktop() ||
                        screen_ok;
  FlValue* map = fl_value_new_map();
  fl_value_set_string_take(map, "screen", fl_value_new_bool(screen_ok));
  fl_value_set_string_take(map, "input", fl_value_new_bool(input_ok));
  fl_value_set_string_take(map, "platform", fl_value_new_string("linux"));
  return map;
}

}  // namespace

struct _BaoScreenPlugin {
  GObject parent_instance;
  PluginState* state;
};

G_DEFINE_TYPE(BaoScreenPlugin, bao_screen_plugin, g_object_get_type())

static void handle_decode_frame_cb(
    FlBasicMessageChannel* channel,
    FlValue* message,
    FlBasicMessageChannelResponseHandle* response_handle,
    gpointer user_data) {
  auto* self = BAO_SCREEN_PLUGIN(user_data);
  if (self && self->state && message &&
      fl_value_get_type(message) == FL_VALUE_TYPE_UINT8_LIST) {
    const uint8_t* bytes = fl_value_get_uint8_list(message);
    const size_t len = fl_value_get_length(message);
    if (bytes && len > 13) {
      const uint32_t viewer_id = ReadU32LE(bytes);
      const uint8_t flags = bytes[4];
      const bool is_idr = (flags & 0x01) != 0;

      LinuxViewer* viewer = nullptr;
      {
        std::lock_guard<std::mutex> lock(self->state->viewers_mutex);
        auto it = self->state->viewers.find(viewer_id);
        if (it != self->state->viewers.end()) {
          viewer = it->second.get();
        }
      }
      if (viewer && viewer->texture) {
        std::vector<uint8_t> rgba;
        int32_t w = 0;
        int32_t h = 0;
        bool decoded = false;
        {
          std::lock_guard<std::mutex> dlock(viewer->decode_mutex);
          if (viewer->decoder_ready) {
            decoded = viewer->decoder.DecodeToRgba(bytes + 13, len - 13, is_idr,
                                                   &rgba, &w, &h);
          }
        }
        if (decoded && w > 0 && h > 0) {
          bao_screen_texture_update_frame(viewer->texture, std::move(rgba),
                                          static_cast<uint32_t>(w),
                                          static_cast<uint32_t>(h));
          if (self->state->texture_registrar) {
            fl_texture_registrar_mark_texture_frame_available(
                self->state->texture_registrar, FL_TEXTURE(viewer->texture));
          }
        }
      }
    }
  }
  fl_basic_message_channel_respond(channel, response_handle, nullptr, nullptr);
}

static void handle_method_call(BaoScreenPlugin* self,
                               FlMethodCall* method_call) {
  PluginState* state = self->state;
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (std::strcmp(method, "checkPermissions") == 0 ||
      std::strcmp(method, "requestPermissions") == 0) {
    g_autoptr(FlValue) result = MakePermissionsMap(state);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (std::strcmp(method, "openPermissionSettings") == 0) {
    g_autoptr(FlValue) result = fl_value_new_bool(false);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (std::strcmp(method, "listDisplays") == 0) {
    auto displays = RefreshDisplays(state);
    g_autoptr(FlValue) list = fl_value_new_list();
    for (const auto& d : displays) {
      FlValue* item = fl_value_new_map();
      fl_value_set_string_take(item, "id", fl_value_new_int(d.id));
      fl_value_set_string_take(item, "name",
                               fl_value_new_string(d.name.c_str()));
      fl_value_set_string_take(item, "width", fl_value_new_int(d.width));
      fl_value_set_string_take(item, "height", fl_value_new_int(d.height));
      fl_value_set_string_take(item, "scale", fl_value_new_float(d.scale));
      fl_value_set_string_take(item, "x", fl_value_new_int(d.x));
      fl_value_set_string_take(item, "y", fl_value_new_int(d.y));
      fl_value_set_string_take(item, "primary", fl_value_new_bool(d.primary));
      fl_value_set_string_take(item, "active", fl_value_new_bool(d.active));
      fl_value_append_take(list, item);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(list));
  } else if (std::strcmp(method, "startCapture") == 0) {
    CaptureConfig cfg;
    cfg.display_id = GetIntArg(args, "displayId", 0);
    cfg.max_width = GetIntArg(args, "maxWidth", 1280);
    cfg.max_height = GetIntArg(args, "maxHeight", 720);
    cfg.fps = GetIntArg(args, "fps", 15);
    cfg.bitrate_kbps = GetIntArg(args, "bitrateKbps", 1500);

    int32_t out_w = 0;
    int32_t out_h = 0;
    std::string err;
    const bool ok = StartCaptureInternal(state, cfg, &out_w, &out_h, &err);

    g_autoptr(FlValue) map = fl_value_new_map();
    fl_value_set_string_take(map, "ok", fl_value_new_bool(ok));
    fl_value_set_string_take(map, "width", fl_value_new_int(out_w));
    fl_value_set_string_take(map, "height", fl_value_new_int(out_h));
    if (!ok && !err.empty()) {
      fl_value_set_string_take(map, "error", fl_value_new_string(err.c_str()));
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(map));
  } else if (std::strcmp(method, "updateCapture") == 0) {
    if (!state->capture_running.load()) {
      g_autoptr(FlValue) r = fl_value_new_bool(false);
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(r));
    } else {
      CaptureConfig next = state->active_config;
      bool need_restart = false;
      if (HasKey(args, "displayId")) {
        int32_t v = GetIntArg(args, "displayId", next.display_id);
        if (v != next.display_id) {
          next.display_id = v;
          need_restart = true;
        }
      }
      if (HasKey(args, "maxWidth")) {
        int32_t v = GetIntArg(args, "maxWidth", next.max_width);
        if (v != next.max_width) {
          next.max_width = v;
          need_restart = true;
        }
      }
      if (HasKey(args, "maxHeight")) {
        int32_t v = GetIntArg(args, "maxHeight", next.max_height);
        if (v != next.max_height) {
          next.max_height = v;
          need_restart = true;
        }
      }
      if (HasKey(args, "fps")) {
        next.fps = std::clamp<int32_t>(GetIntArg(args, "fps", next.fps), 1, 60);
        state->target_fps.store(next.fps);
      }
      if (HasKey(args, "bitrateKbps")) {
        next.bitrate_kbps = std::clamp<int32_t>(
            GetIntArg(args, "bitrateKbps", next.bitrate_kbps), 150, 20000);
        state->target_bitrate_kbps.store(next.bitrate_kbps);
        state->bitrate_dirty.store(true);
      }
      const bool want_idr = GetBoolArg(args, "forceIdr", false);

      bool ok = true;
      if (need_restart) {
        int32_t w = 0;
        int32_t h = 0;
        std::string err;
        ok = StartCaptureInternal(state, next, &w, &h, &err);
      } else {
        state->active_config.fps = next.fps;
        state->active_config.bitrate_kbps = next.bitrate_kbps;
        if (want_idr) {
          state->force_idr.store(true);
        }
      }
      g_autoptr(FlValue) r = fl_value_new_bool(ok);
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(r));
    }
  } else if (std::strcmp(method, "stopCapture") == 0) {
    StopCaptureInternal(state);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (std::strcmp(method, "isPrivacyScreenSupported") == 0 ||
             std::strcmp(method, "setPrivacyScreen") == 0) {
    // X11/Wayland display capture records the composited framebuffer directly,
    // so local overlay windows cannot be hidden from the remote stream.
    g_autoptr(FlValue) r = fl_value_new_bool(false);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(r));
  } else if (std::strcmp(method, "injectInput") == 0) {
    bool ok = false;
    if (args && fl_value_get_type(args) == FL_VALUE_TYPE_UINT8_LIST) {
      const uint8_t* bytes = fl_value_get_uint8_list(args);
      const size_t len = fl_value_get_length(args);
      if (bytes && len > 0) {
        if (bao_screen::IsWaylandSession() &&
            state->wayland_portal.has_remote_desktop()) {
          ok = state->wayland_portal.InjectInput(bytes, len);
        } else {
          std::vector<bao_screen::LinuxDisplayInfo> displays;
          {
            std::lock_guard<std::mutex> lock(state->displays_mutex);
            displays = state->cached_displays;
          }
          if (displays.empty()) {
            displays = RefreshDisplays(state);
          }
          ok = state->x11_input.Inject(bytes, len, displays, WriteGtkClipboard);
        }
      }
    }
    g_autoptr(FlValue) r = fl_value_new_bool(ok);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(r));
  } else if (std::strcmp(method, "readClipboard") == 0) {
    GtkClipboard* cb = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
    gchar* text = cb ? gtk_clipboard_wait_for_text(cb) : nullptr;
    if (text) {
      g_autoptr(FlValue) val = fl_value_new_string(text);
      g_free(text);
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(val));
    } else {
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    }
  } else if (std::strcmp(method, "writeClipboard") == 0) {
    const std::string text = GetStringArg(args, "text", "");
    const bool ok = WriteGtkClipboard(text);
    g_autoptr(FlValue) r = fl_value_new_bool(ok);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(r));
  } else if (std::strcmp(method, "createViewer") == 0) {
    if (!state->texture_registrar) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "unavailable", "TextureRegistrar unavailable", nullptr));
    } else {
      auto viewer = std::make_unique<LinuxViewer>();
      viewer->texture = bao_screen_texture_new();
      if (!fl_texture_registrar_register_texture(
              state->texture_registrar, FL_TEXTURE(viewer->texture))) {
        g_object_unref(viewer->texture);
        response = FL_METHOD_RESPONSE(fl_method_error_response_new(
            "viewer_init_failed", "Failed to register FlPixelBufferTexture",
            nullptr));
      } else {
        const int64_t tid = fl_texture_get_id(FL_TEXTURE(viewer->texture));
        viewer->texture_id = tid;
        std::string dec_err;
        viewer->decoder_ready = viewer->decoder.Initialize(&dec_err);
        uint32_t vid = 0;
        {
          std::lock_guard<std::mutex> lock(state->viewers_mutex);
          vid = state->next_viewer_id++;
          viewer->viewer_id = vid;
          state->viewers.emplace(vid, std::move(viewer));
        }
        g_autoptr(FlValue) map = fl_value_new_map();
        fl_value_set_string_take(map, "viewerId", fl_value_new_int(vid));
        fl_value_set_string_take(map, "textureId", fl_value_new_int(tid));
        response = FL_METHOD_RESPONSE(fl_method_success_response_new(map));
      }
    }
  } else if (std::strcmp(method, "disposeViewer") == 0) {
    const uint32_t viewer_id =
        static_cast<uint32_t>(GetIntArg(args, "viewerId", 0));
    std::unique_ptr<LinuxViewer> to_dispose;
    {
      std::lock_guard<std::mutex> lock(state->viewers_mutex);
      auto it = state->viewers.find(viewer_id);
      if (it != state->viewers.end()) {
        to_dispose = std::move(it->second);
        state->viewers.erase(it);
      }
    }
    if (to_dispose) {
      if (state->texture_registrar && to_dispose->texture) {
        fl_texture_registrar_unregister_texture(
            state->texture_registrar, FL_TEXTURE(to_dispose->texture));
      }
      if (to_dispose->texture) {
        g_object_unref(to_dispose->texture);
        to_dispose->texture = nullptr;
      }
      to_dispose->decoder.Shutdown();
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  fl_method_call_respond(method_call, response, nullptr);
}

static void method_call_cb(FlMethodChannel* /*channel*/,
                           FlMethodCall* method_call,
                           gpointer user_data) {
  handle_method_call(BAO_SCREEN_PLUGIN(user_data), method_call);
}

static void bao_screen_plugin_dispose(GObject* object) {
  auto* self = BAO_SCREEN_PLUGIN(object);
  if (self->state) {
    self->state->alive->store(false);
    StopCaptureInternal(self->state);

    {
      std::lock_guard<std::mutex> lock(self->state->viewers_mutex);
      for (auto& kv : self->state->viewers) {
        if (kv.second) {
          if (self->state->texture_registrar && kv.second->texture) {
            fl_texture_registrar_unregister_texture(
                self->state->texture_registrar,
                FL_TEXTURE(kv.second->texture));
          }
          if (kv.second->texture) {
            g_object_unref(kv.second->texture);
            kv.second->texture = nullptr;
          }
          kv.second->decoder.Shutdown();
        }
      }
      self->state->viewers.clear();
    }

    if (self->state->encoded_frames_channel) {
      g_object_unref(self->state->encoded_frames_channel);
      self->state->encoded_frames_channel = nullptr;
    }
    if (self->state->registrar) {
      g_object_unref(self->state->registrar);
      self->state->registrar = nullptr;
    }

    delete self->state;
    self->state = nullptr;
  }

  G_OBJECT_CLASS(bao_screen_plugin_parent_class)->dispose(object);
}

static void bao_screen_plugin_class_init(BaoScreenPluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = bao_screen_plugin_dispose;
}

static void bao_screen_plugin_init(BaoScreenPlugin* self) {
  self->state = new PluginState();
}

void bao_screen_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  BaoScreenPlugin* plugin =
      BAO_SCREEN_PLUGIN(g_object_new(bao_screen_plugin_get_type(), nullptr));

  plugin->state->registrar = FL_PLUGIN_REGISTRAR(g_object_ref(registrar));
  plugin->state->texture_registrar =
      fl_plugin_registrar_get_texture_registrar(registrar);
  FlBinaryMessenger* messenger = fl_plugin_registrar_get_messenger(registrar);

  g_autoptr(FlStandardMethodCodec) method_codec =
      fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) control_channel = fl_method_channel_new(
      messenger, kControlChannelName, FL_METHOD_CODEC(method_codec));
  fl_method_channel_set_method_call_handler(
      control_channel, method_call_cb, g_object_ref(plugin), g_object_unref);

  g_autoptr(FlBinaryCodec) binary_codec = fl_binary_codec_new();
  plugin->state->encoded_frames_channel = fl_basic_message_channel_new(
      messenger, kEncodedFramesChannelName, FL_MESSAGE_CODEC(binary_codec));

  g_autoptr(FlBasicMessageChannel) decode_frame_channel =
      fl_basic_message_channel_new(messenger, kDecodeFrameChannelName,
                                   FL_MESSAGE_CODEC(binary_codec));
  fl_basic_message_channel_set_message_handler(
      decode_frame_channel, handle_decode_frame_cb, g_object_ref(plugin),
      g_object_unref);

  g_object_unref(plugin);
}
