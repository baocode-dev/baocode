#ifndef FLUTTER_PLUGIN_BAO_SCREEN_PLUGIN_H_
#define FLUTTER_PLUGIN_BAO_SCREEN_PLUGIN_H_

#include <flutter_linux/flutter_linux.h>

G_BEGIN_DECLS

#ifdef FLUTTER_PLUGIN_IMPL
#define FLUTTER_PLUGIN_EXPORT __attribute__((visibility("default")))
#else
#define FLUTTER_PLUGIN_EXPORT
#endif

typedef struct _BaoScreenPlugin BaoScreenPlugin;
typedef struct {
  GObjectClass parent_class;
} BaoScreenPluginClass;

FLUTTER_PLUGIN_EXPORT GType bao_screen_plugin_get_type(void);

FLUTTER_PLUGIN_EXPORT void bao_screen_plugin_register_with_registrar(
    FlPluginRegistrar* registrar);

G_END_DECLS

#endif  // FLUTTER_PLUGIN_BAO_SCREEN_PLUGIN_H_
