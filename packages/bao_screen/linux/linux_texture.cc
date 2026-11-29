#include "linux_texture.h"

#include <mutex>
#include <utility>
#include <vector>

struct _BaoScreenTexture {
  FlPixelBufferTexture parent_instance;

  std::mutex* mutex;
  std::vector<uint8_t>* staging_rgba;
  uint32_t staging_width;
  uint32_t staging_height;
  bool has_new_frame;

  // Accessed solely on the Flutter render thread inside copy_pixels().
  std::vector<uint8_t>* front_rgba;
  uint32_t front_width;
  uint32_t front_height;
};

G_DEFINE_TYPE(BaoScreenTexture,
              bao_screen_texture,
              fl_pixel_buffer_texture_get_type())

static gboolean bao_screen_texture_copy_pixels(FlPixelBufferTexture* texture,
                                               const uint8_t** out_buffer,
                                               uint32_t* width,
                                               uint32_t* height,
                                               GError** error) {
  (void)error;
  auto* self = BAO_SCREEN_TEXTURE(texture);
  if (!self->mutex || !self->staging_rgba || !self->front_rgba) {
    return FALSE;
  }

  {
    std::lock_guard<std::mutex> lock(*self->mutex);
    if (self->has_new_frame && !self->staging_rgba->empty() &&
        self->staging_width > 0 && self->staging_height > 0) {
      self->front_rgba->swap(*self->staging_rgba);
      self->front_width = self->staging_width;
      self->front_height = self->staging_height;
      self->has_new_frame = false;
    }
  }

  if (self->front_rgba->empty() || self->front_width == 0 ||
      self->front_height == 0) {
    return FALSE;
  }

  *out_buffer = self->front_rgba->data();
  *width = self->front_width;
  *height = self->front_height;
  return TRUE;
}

static void bao_screen_texture_dispose(GObject* object) {
  auto* self = BAO_SCREEN_TEXTURE(object);
  delete self->front_rgba;
  self->front_rgba = nullptr;
  delete self->staging_rgba;
  self->staging_rgba = nullptr;
  delete self->mutex;
  self->mutex = nullptr;
  G_OBJECT_CLASS(bao_screen_texture_parent_class)->dispose(object);
}

static void bao_screen_texture_class_init(BaoScreenTextureClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = bao_screen_texture_dispose;
  FL_PIXEL_BUFFER_TEXTURE_CLASS(klass)->copy_pixels =
      bao_screen_texture_copy_pixels;
}

static void bao_screen_texture_init(BaoScreenTexture* self) {
  self->mutex = new std::mutex();
  self->staging_rgba = new std::vector<uint8_t>();
  self->front_rgba = new std::vector<uint8_t>();
  self->staging_width = 0;
  self->staging_height = 0;
  self->front_width = 0;
  self->front_height = 0;
  self->has_new_frame = false;
}

BaoScreenTexture* bao_screen_texture_new(void) {
  return BAO_SCREEN_TEXTURE(g_object_new(BAO_TYPE_SCREEN_TEXTURE, nullptr));
}

void bao_screen_texture_update_frame(BaoScreenTexture* self,
                                     std::vector<uint8_t> rgba,
                                     uint32_t width,
                                     uint32_t height) {
  if (!self || !self->mutex || !self->staging_rgba) return;
  std::lock_guard<std::mutex> lock(*self->mutex);
  *self->staging_rgba = std::move(rgba);
  self->staging_width = width;
  self->staging_height = height;
  self->has_new_frame = true;
}
