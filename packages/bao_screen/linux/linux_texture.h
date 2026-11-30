#ifndef BAO_SCREEN_LINUX_TEXTURE_H_
#define BAO_SCREEN_LINUX_TEXTURE_H_

#include <flutter_linux/flutter_linux.h>

#include <cstdint>
#include <vector>

G_BEGIN_DECLS

#define BAO_TYPE_SCREEN_TEXTURE (bao_screen_texture_get_type())
G_DECLARE_FINAL_TYPE(BaoScreenTexture,
                     bao_screen_texture,
                     BAO,
                     SCREEN_TEXTURE,
                     FlPixelBufferTexture)

BaoScreenTexture* bao_screen_texture_new(void);

G_END_DECLS

// C++ helper to upload a decoded RGBA8888 frame (moves buffer into staging
// slot without blocking the Flutter render thread).
void bao_screen_texture_update_frame(BaoScreenTexture* self,
                                     std::vector<uint8_t> rgba,
                                     uint32_t width,
                                     uint32_t height);

#endif  // BAO_SCREEN_LINUX_TEXTURE_H_
