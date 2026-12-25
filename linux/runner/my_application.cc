#include "my_application.h"

#include <flutter_linux/flutter_linux.h>

#include "clipboard.h"
#include "login_window.h"
#include "flutter/generated_plugin_registrant.h"

#include <fontconfig/fontconfig.h>
#include <gdk/gdkkeysyms.h>
#include <initializer_list>
#include <string.h>

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  GtkWidget* view;
  FlMethodChannel* window_channel;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Same client size and minimum as the Windows runner (docs/windows.md).
static const int kDefaultWidth = 1024;
static const int kDefaultHeight = 760;
static const int kMinWidth = 400;
static const int kMinHeight = 540;

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

static const char* map_string(FlValue* args, const char* key) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return nullptr;
  }
  FlValue* value = fl_value_lookup_string(args, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
    return nullptr;
  }
  return fl_value_get_string(value);
}

static gboolean map_bool(FlValue* args, const char* key, gboolean fallback) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return fallback;
  }
  FlValue* value = fl_value_lookup_string(args, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_BOOL) {
    return fallback;
  }
  return fl_value_get_bool(value);
}

// GTK file chooser. Returned names are owned by the list (g_free each).
static GSList* choose_files(GtkWindow* parent, GtkFileChooserAction action,
                             const char* title, gboolean multiple,
                             const char* folder, const char* name,
                             gboolean overwrite) {
  GtkWidget* dialog = gtk_file_chooser_dialog_new(
      title, parent, action, "Cancel", GTK_RESPONSE_CANCEL,
      action == GTK_FILE_CHOOSER_ACTION_SAVE ? "Save" : "Open",
      GTK_RESPONSE_ACCEPT, nullptr);
  GtkFileChooser* chooser = GTK_FILE_CHOOSER(dialog);
  if (action != GTK_FILE_CHOOSER_ACTION_SAVE) {
    gtk_file_chooser_set_select_multiple(chooser, multiple);
  }
  if (overwrite) {
    gtk_file_chooser_set_do_overwrite_confirmation(chooser, TRUE);
  }
  if (folder != nullptr && folder[0] != '\0') {
    gtk_file_chooser_set_current_folder(chooser, folder);
  }
  if (name != nullptr && name[0] != '\0') {
    gtk_file_chooser_set_current_name(chooser, name);
  }
  GSList* names = nullptr;
  if (gtk_dialog_run(GTK_DIALOG(dialog)) == GTK_RESPONSE_ACCEPT) {
    if (multiple) {
      names = gtk_file_chooser_get_filenames(chooser);
    } else {
      char* filename = gtk_file_chooser_get_filename(chooser);
      if (filename != nullptr) {
        names = g_slist_append(names, filename);
      }
    }
  }
  gtk_widget_destroy(dialog);
  return names;
}

static void free_filenames(GSList* names) {
  g_slist_free_full(names, g_free);
}

static FlValue* filenames_as_strings(GSList* names) {
  FlValue* list = fl_value_new_list();
  for (GSList* item = names; item != nullptr; item = item->next) {
    fl_value_append_take(list, fl_value_new_string((const char*)item->data));
  }
  return list;
}

// What FileDrops.decode reads: {path, directory} each.
static FlValue* filenames_as_file_maps(GSList* names) {
  FlValue* list = fl_value_new_list();
  for (GSList* item = names; item != nullptr; item = item->next) {
    const char* path = (const char*)item->data;
    FlValue* map = fl_value_new_map();
    fl_value_set_string_take(map, "path", fl_value_new_string(path));
    fl_value_set_string_take(
        map, "directory",
        fl_value_new_bool(g_file_test(path, G_FILE_TEST_IS_DIR)));
    fl_value_append_take(list, map);
  }
  return list;
}

static double map_number(FlValue* args, const char* key) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return 0;
  }
  FlValue* value = fl_value_lookup_string(args, key);
  if (value == nullptr) return 0;
  if (fl_value_get_type(value) == FL_VALUE_TYPE_FLOAT) {
    return fl_value_get_float(value);
  }
  if (fl_value_get_type(value) == FL_VALUE_TYPE_INT) {
    return static_cast<double>(fl_value_get_int(value));
  }
  return 0;
}

static const char* value_string(FlValue* map, const char* key) {
  return map_string(map, key);
}

struct MenuPick {
  gchar* id;
  GMainLoop* loop;
};

static void menu_item_activated(GtkMenuItem* item, gpointer user_data) {
  MenuPick* pick = static_cast<MenuPick*>(user_data);
  const gchar* id =
      static_cast<const gchar*>(g_object_get_data(G_OBJECT(item), "id"));
  // Wayland allows the clipboard read here, inside the paste action, and
  // not later when Dart asks.
  if (id != nullptr && strcmp(id, "paste") == 0) clipboard_snapshot();
  g_free(pick->id);
  pick->id = g_strdup(id);
}

static void menu_deactivated(GtkMenuShell* menu, gpointer user_data) {
  MenuPick* pick = static_cast<MenuPick*>(user_data);
  if (g_main_loop_is_running(pick->loop)) g_main_loop_quit(pick->loop);
}

// The system's menu. Returns the chosen id, or null when dismissed. The
// caller frees it.
static gchar* show_context_menu(MyApplication* self, double x, double y,
                                 FlValue* items) {
  GtkWidget* menu = gtk_menu_new();
  if (self->view != nullptr) {
    gtk_menu_attach_to_widget(GTK_MENU(menu), self->view, nullptr);
  }
  MenuPick pick = {nullptr, g_main_loop_new(nullptr, FALSE)};
  if (items != nullptr && fl_value_get_type(items) == FL_VALUE_TYPE_LIST) {
    const size_t count = fl_value_get_length(items);
    for (size_t i = 0; i < count; i++) {
      FlValue* item = fl_value_get_list_value(items, i);
      if (item == nullptr || fl_value_get_type(item) != FL_VALUE_TYPE_MAP) {
        continue;
      }
      FlValue* separator = fl_value_lookup_string(item, "separator");
      GtkWidget* row;
      if (separator != nullptr &&
          fl_value_get_type(separator) == FL_VALUE_TYPE_BOOL &&
          fl_value_get_bool(separator)) {
        row = gtk_separator_menu_item_new();
      } else {
        const char* label = value_string(item, "label");
        row = gtk_menu_item_new_with_label(label == nullptr ? "" : label);
        const char* id = value_string(item, "id");
        if (id != nullptr) {
          g_object_set_data_full(G_OBJECT(row), "id", g_strdup(id), g_free);
        }
        FlValue* enabled = fl_value_lookup_string(item, "enabled");
        if (enabled != nullptr &&
            fl_value_get_type(enabled) == FL_VALUE_TYPE_BOOL &&
            !fl_value_get_bool(enabled)) {
          gtk_widget_set_sensitive(row, FALSE);
        }
        g_signal_connect(row, "activate", G_CALLBACK(menu_item_activated),
                         &pick);
      }
      gtk_menu_shell_append(GTK_MENU_SHELL(menu), row);
    }
  }
  gtk_widget_show_all(menu);
  g_signal_connect(menu, "deactivate", G_CALLBACK(menu_deactivated), &pick);

  GdkWindow* gdk =
      self->view == nullptr ? nullptr : gtk_widget_get_window(self->view);
  if (gdk != nullptr) {
    const int scale = gtk_widget_get_scale_factor(self->view);
    GdkRectangle rect = {};
    rect.x = static_cast<int>(x * scale + (x < 0 ? -0.5 : 0.5));
    rect.y = static_cast<int>(y * scale + (y < 0 ? -0.5 : 0.5));
    rect.width = 1;
    rect.height = 1;
    gtk_menu_popup_at_rect(GTK_MENU(menu), gdk, &rect, GDK_GRAVITY_NORTH_WEST,
                           GDK_GRAVITY_NORTH_WEST, nullptr);
  } else {
    gtk_menu_popup_at_pointer(GTK_MENU(menu), nullptr);
  }
  g_main_loop_run(pick.loop);
  g_main_loop_unref(pick.loop);
  gtk_widget_destroy(menu);
  return pick.id;
}

static gboolean on_key_press(GtkWidget* widget, GdkEventKey* event,
                             gpointer user_data) {
  (void)widget;
  (void)user_data;
  const guint key = event->keyval;
  const gboolean ctrl = (event->state & GDK_CONTROL_MASK) != 0;
  const gboolean shift = (event->state & GDK_SHIFT_MASK) != 0;
  const gboolean paste = (ctrl && (key == GDK_KEY_v || key == GDK_KEY_V)) ||
                         (shift && key == GDK_KEY_Insert);
  if (paste) clipboard_snapshot();
  return FALSE;
}

// The widget the view takes its pointer events in: FlView's event box.
static GtkWidget* find_event_box(GtkWidget* widget) {
  if (GTK_IS_EVENT_BOX(widget)) return widget;
  if (!GTK_IS_CONTAINER(widget)) return nullptr;
  GList* children = gtk_container_get_children(GTK_CONTAINER(widget));
  GtkWidget* found = nullptr;
  for (GList* item = children; item != nullptr && found == nullptr;
       item = item->next) {
    found = find_event_box(GTK_WIDGET(item->data));
  }
  g_list_free(children);
  return found;
}

// dragWindow: moves the window with the press under way, by the header the
// app draws (see WindowControls.movesByHeader). The press is the window
// manager's from then on, and its release never comes to the view, which
// would take the next press for the same one still held: the view is told
// of the release here, at [time] (the pointer event's, in milliseconds).
static void drag_window(MyApplication* self, guint32 time) {
  if (self->window == nullptr) return;
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(self->window));
  GdkSeat* seat = gdk_display_get_default_seat(display);
  GdkDevice* pointer = seat == nullptr ? nullptr : gdk_seat_get_pointer(seat);
  if (pointer == nullptr) return;
  // Where it is on the screen, for X11; Wayland's compositor knows.
  gint x = 0;
  gint y = 0;
  gdk_device_get_position(pointer, nullptr, &x, &y);
  gtk_window_begin_move_drag(self->window, GDK_BUTTON_PRIMARY, x, y, time);

  GtkWidget* target =
      self->view == nullptr ? nullptr : find_event_box(self->view);
  if (target == nullptr) target = self->view;
  GdkWindow* window = target == nullptr ? nullptr : gtk_widget_get_window(target);
  if (window == nullptr) return;
  GdkEvent* release = gdk_event_new(GDK_BUTTON_RELEASE);
  release->button.window = GDK_WINDOW(g_object_ref(window));
  release->button.send_event = TRUE;
  release->button.time = time;
  release->button.button = GDK_BUTTON_PRIMARY;
  gdk_window_get_device_position_double(window, pointer, &release->button.x,
                                        &release->button.y, nullptr);
  gdk_event_set_device(release, pointer);
  gdk_event_set_source_device(release, pointer);
  gboolean handled = FALSE;
  g_signal_emit_by_name(target, "button-release-event", release, &handled);
  gdk_event_free(release);
}

static void toggle_maximized(GtkWindow* window) {
  if (gtk_window_is_maximized(window)) {
    gtk_window_unmaximize(window);
  } else {
    gtk_window_maximize(window);
  }
}

// handleTitleDoubleClick: what GTK's settings say a double click on a title
// bar does (maximize, by default).
static void title_double_click(GtkWindow* window) {
  g_autofree gchar* action = nullptr;
  g_object_get(gtk_widget_get_settings(GTK_WIDGET(window)),
               "gtk-titlebar-double-click", &action, nullptr);
  if (action == nullptr || strcmp(action, "toggle-maximize") == 0) {
    toggle_maximized(window);
  } else if (strcmp(action, "minimize") == 0) {
    gtk_window_iconify(window);
  } else if (strcmp(action, "lower") == 0) {
    GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
    if (gdk_window != nullptr) gdk_window_lower(gdk_window);
  }
}

// The window's corners, rounded as the system's windows are: GTK draws the
// frame (its shadow) round by the CSS below, the app clips what it draws to
// the same corners (see WindowControls.roundCornersOf), the view's
// background left clear under them. Only where the screen is composited:
// without, what is clear would be black.
static const int kCornerRadius = 8;

static const GdkWindowState kEdgeStates = static_cast<GdkWindowState>(
    GDK_WINDOW_STATE_MAXIMIZED | GDK_WINDOW_STATE_FULLSCREEN |
    GDK_WINDOW_STATE_TILED | GDK_WINDOW_STATE_TOP_TILED |
    GDK_WINDOW_STATE_RIGHT_TILED | GDK_WINDOW_STATE_BOTTOM_TILED |
    GDK_WINDOW_STATE_LEFT_TILED);

static void style_window_frame(GtkWindow* window) {
  GdkScreen* screen = gtk_widget_get_screen(GTK_WIDGET(window));
  GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
  if (visual == nullptr || !gdk_screen_is_composited(screen)) return;
  gtk_widget_set_visual(GTK_WIDGET(window), visual);
  gtk_style_context_add_class(gtk_widget_get_style_context(GTK_WIDGET(window)),
                              "baocode-frame");
  g_autofree gchar* css = g_strdup_printf(
      "window.baocode-frame { background-color: transparent; }"
      "window.baocode-frame decoration { border-radius: %dpx; }"
      "window.baocode-frame.maximized decoration,"
      "window.baocode-frame.fullscreen decoration,"
      "window.baocode-frame.tiled decoration,"
      "window.baocode-frame.tiled-top decoration,"
      "window.baocode-frame.tiled-right decoration,"
      "window.baocode-frame.tiled-bottom decoration,"
      "window.baocode-frame.tiled-left decoration { border-radius: 0; }",
      kCornerRadius);
  g_autoptr(GtkCssProvider) provider = gtk_css_provider_new();
  gtk_css_provider_load_from_data(provider, css, -1, nullptr);
  gtk_style_context_add_provider_for_screen(
      screen, GTK_STYLE_PROVIDER(provider),
      GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
}

// How round the app draws the window's corners now: not at all while it
// fills the screen or sits against its edges, nor where the frame isn't
// round (above).
static int corner_radius(GtkWindow* window) {
  GtkWidget* widget = GTK_WIDGET(window);
  if (!gtk_style_context_has_class(gtk_widget_get_style_context(widget),
                                   "baocode-frame") ||
      !gdk_screen_is_composited(gtk_widget_get_screen(widget))) {
    return 0;
  }
  GdkWindow* gdk_window = gtk_widget_get_window(widget);
  if (gdk_window != nullptr &&
      (gdk_window_get_state(gdk_window) & kEdgeStates) != 0) {
    return 0;
  }
  return kCornerRadius;
}

static void send_corners(MyApplication* self) {
  if (self->window == nullptr || self->window_channel == nullptr) return;
  g_autoptr(FlValue) radius = fl_value_new_int(corner_radius(self->window));
  fl_method_channel_invoke_method(self->window_channel, "corners", radius,
                                  nullptr, nullptr, nullptr);
}

// Tells the app whether the window is maximized, for its maximize button,
// and how round its corners are.
static gboolean window_state_cb(GtkWidget* widget, GdkEventWindowState* event,
                                gpointer user_data) {
  (void)widget;
  MyApplication* self = MY_APPLICATION(user_data);
  if ((event->changed_mask & GDK_WINDOW_STATE_MAXIMIZED) != 0 &&
      self->window_channel != nullptr) {
    g_autoptr(FlValue) maximized = fl_value_new_bool(
        (event->new_window_state & GDK_WINDOW_STATE_MAXIMIZED) != 0);
    fl_method_channel_invoke_method(self->window_channel, "maximized",
                                    maximized, nullptr, nullptr, nullptr);
  }
  if ((event->changed_mask & kEdgeStates) != 0) send_corners(self);
  return FALSE;
}

static void composited_changed_cb(GdkScreen* screen, gpointer user_data) {
  (void)screen;
  send_corners(MY_APPLICATION(user_data));
}

static gboolean reveal_path(const char* path) {
  if (path == nullptr || path[0] == '\0') return FALSE;
  if (!g_file_test(path, G_FILE_TEST_EXISTS)) return FALSE;
  g_autofree char* target = g_file_test(path, G_FILE_TEST_IS_DIR)
                                ? g_strdup(path)
                                : g_path_get_dirname(path);
  char* argv[] = {(char*)"xdg-open", target, nullptr};
  return g_spawn_async(nullptr, argv, nullptr, G_SPAWN_SEARCH_PATH, nullptr,
                       nullptr, nullptr, nullptr);
}

static bool pattern_has_family(FcPattern* pattern, const FcChar8* family) {
  FcChar8* name;
  for (int j = 0; FcPatternGetString(pattern, FC_FAMILY, j, &name) == FcResultMatch; ++j) {
    if (FcStrCmpIgnoreCase(family, name) == 0) return true;
  }
  return false;
}

static bool pattern_has_cjk_glyphs(FcPattern* pattern) {
  FcCharSet* cs = nullptr;
  if (FcPatternGetCharSet(pattern, FC_CHARSET, 0, &cs) != FcResultMatch || cs == nullptr) {
    return false;
  }
  // Check common CJK ideographs ('一', '中', '的') to skip symbol/partial fonts.
  return FcCharSetHasChar(cs, 0x4E00) && FcCharSetHasChar(cs, 0x4E2D) &&
         FcCharSetHasChar(cs, 0x7684);
}

static FcPattern* match_font_pattern(const FcChar8* family, int weight, int slant) {
  FcPattern* query = FcPatternCreate();
  if (family != nullptr) FcPatternAddString(query, FC_FAMILY, family);
  FcPatternAddInteger(query, FC_WEIGHT, weight);
  FcPatternAddInteger(query, FC_SLANT, slant);
  FcConfigSubstitute(nullptr, query, FcMatchPattern);
  FcDefaultSubstitute(query);
  FcResult status = FcResultMatch;
  FcPattern* match = FcFontMatch(nullptr, query, &status);
  FcPatternDestroy(query);
  return match;
}

// uiFallbackFonts: resolves preferred CJK UI fallback families for Linux.
// Returns { "installed": [...], "files": [...] }:
// - "installed": preferred families present with CJK glyphs (kept in order
//   so Skia can pick e.g. SC inside a TTC when native Fontconfig works).
// - "files": at most one regular (plus optional bold) index-0 font file
//   covering common CJK ideographs, so ui.loadFontFromList can register a
//   direct fallback even when Skia does not consult system Fontconfig (#1632).
static FlValue* ui_fallback_fonts(FlValue* args) {
  FlValue* installed = fl_value_new_list();
  FlValue* files = fl_value_new_list();
  bool found_file = false;
  g_autofree char* loaded_regular = nullptr;

  if (fl_value_get_type(args) == FL_VALUE_TYPE_LIST) {
    for (size_t i = 0; i < fl_value_get_length(args); ++i) {
      FlValue* value = fl_value_get_list_value(args, i);
      if (fl_value_get_type(value) != FL_VALUE_TYPE_STRING) continue;
      const char* family_str = fl_value_get_string(value);
      const auto* family = reinterpret_cast<const FcChar8*>(family_str);
      FcPattern* match = match_font_pattern(family, FC_WEIGHT_REGULAR, FC_SLANT_ROMAN);
      if (match == nullptr) continue;
      const bool exact = pattern_has_family(match, family);
      const bool has_cjk = exact && pattern_has_cjk_glyphs(match);
      if (has_cjk) {
        fl_value_append_take(installed, fl_value_new_string(family_str));
        FcChar8* path = nullptr;
        int index = -1;
        if (!found_file &&
            FcPatternGetInteger(match, FC_INDEX, 0, &index) == FcResultMatch &&
            index == 0 &&
            FcPatternGetString(match, FC_FILE, 0, &path) == FcResultMatch &&
            path != nullptr) {
          found_file = true;
          loaded_regular = g_strdup(reinterpret_cast<const char*>(path));
          fl_value_append_take(files, fl_value_new_string(loaded_regular));
          FcPattern* bold = match_font_pattern(family, FC_WEIGHT_BOLD, FC_SLANT_ROMAN);
          if (bold != nullptr) {
            FcChar8* bold_path = nullptr;
            int bold_index = -1;
            if (pattern_has_family(bold, family) && pattern_has_cjk_glyphs(bold) &&
                FcPatternGetInteger(bold, FC_INDEX, 0, &bold_index) == FcResultMatch &&
                bold_index == 0 &&
                FcPatternGetString(bold, FC_FILE, 0, &bold_path) == FcResultMatch &&
                bold_path != nullptr &&
                strcmp(reinterpret_cast<const char*>(bold_path), loaded_regular) != 0) {
              fl_value_append_take(
                  files, fl_value_new_string(reinterpret_cast<const char*>(bold_path)));
            }
            FcPatternDestroy(bold);
          }
        }
      }
      FcPatternDestroy(match);
    }
  }

  // Fallback when no preferred family exposed an index-0 file (e.g. only
  // NotoSansCJK-Regular.ttc where SC is index 2): pick the first zh-cn font
  // sorted by Fontconfig whose face 0 covers common CJK ideographs.
  if (!found_file) {
    FcPattern* query = FcPatternCreate();
    FcCharSet* cs = FcCharSetCreate();
    FcCharSetAddChar(cs, 0x4E00);
    FcCharSetAddChar(cs, 0x4E2D);
    FcCharSetAddChar(cs, 0x7684);
    FcPatternAddCharSet(query, FC_CHARSET, cs);
    FcCharSetDestroy(cs);
    FcLangSet* langset = FcLangSetCreate();
    FcLangSetAdd(langset, reinterpret_cast<const FcChar8*>("zh-cn"));
    FcPatternAddLangSet(query, FC_LANG, langset);
    FcLangSetDestroy(langset);
    FcPatternAddInteger(query, FC_WEIGHT, FC_WEIGHT_REGULAR);
    FcPatternAddInteger(query, FC_SLANT, FC_SLANT_ROMAN);
    FcConfigSubstitute(nullptr, query, FcMatchPattern);
    FcDefaultSubstitute(query);
    FcResult status = FcResultMatch;
    FcFontSet* sorted = FcFontSort(nullptr, query, FcFalse, nullptr, &status);
    FcPatternDestroy(query);
    if (sorted != nullptr) {
      for (int i = 0; i < sorted->nfont; ++i) {
        FcPattern* candidate = sorted->fonts[i];
        FcChar8* path = nullptr;
        int index = -1;
        if (pattern_has_cjk_glyphs(candidate) &&
            FcPatternGetInteger(candidate, FC_INDEX, 0, &index) == FcResultMatch &&
            index == 0 &&
            FcPatternGetString(candidate, FC_FILE, 0, &path) == FcResultMatch &&
            path != nullptr) {
          fl_value_append_take(
              files, fl_value_new_string(reinterpret_cast<const char*>(path)));
          break;
        }
      }
      FcFontSetDestroy(sorted);
    }
  }

  FlValue* result = fl_value_new_map();
  fl_value_set_string_take(result, "installed", installed);
  fl_value_set_string_take(result, "files", files);
  return result;
}

// codeFontFiles: for each family named, the files of its regular, bold,
// italic and bold italic faces as Fontconfig matches them, for the app to
// load itself (see linux_code_fonts.dart), and whether it is installed at
// all. FcFontMatch answers with a substitute too, so only a face of the
// family itself counts (for `monospace`, any monospaced one). A face in a
// collection but its first is installed without a file: Flutter's loader
// reads only the first.
static FlValue* code_font_files(FlValue* args) {
  FlValue* result = fl_value_new_map();
  if (fl_value_get_type(args) != FL_VALUE_TYPE_LIST) return result;
  for (size_t i = 0; i < fl_value_get_length(args); ++i) {
    FlValue* value = fl_value_get_list_value(args, i);
    if (fl_value_get_type(value) != FL_VALUE_TYPE_STRING) continue;
    const auto* family = reinterpret_cast<const FcChar8*>(fl_value_get_string(value));
    // Taken by the entry below: g_steal_pointer gives a gpointer in C++
    // with the GLib the release builds use.
    FlValue* files = fl_value_new_list();
    bool installed = false;
    for (int weight : {FC_WEIGHT_REGULAR, FC_WEIGHT_BOLD}) {
      for (int slant : {FC_SLANT_ROMAN, FC_SLANT_ITALIC}) {
        FcPattern* match = match_font_pattern(family, weight, slant);
        if (match == nullptr) continue;
        bool exact = pattern_has_family(match, family);
        int spacing = 0;
        if (FcStrCmpIgnoreCase(family, reinterpret_cast<const FcChar8*>("monospace")) == 0) {
          exact = FcPatternGetInteger(match, FC_SPACING, 0, &spacing) == FcResultMatch &&
                  spacing == FC_MONO;
        }
        installed = installed || exact;
        FcChar8* path;
        int index;
        if (exact && FcPatternGetInteger(match, FC_INDEX, 0, &index) == FcResultMatch &&
            index == 0 && FcPatternGetString(match, FC_FILE, 0, &path) == FcResultMatch) {
          fl_value_append_take(files, fl_value_new_string(reinterpret_cast<const char*>(path)));
        }
        FcPatternDestroy(match);
      }
    }
    FlValue* entry = fl_value_new_map();
    fl_value_set_string_take(entry, "files", files);
    fl_value_set_string_take(entry, "installed", fl_value_new_bool(installed));
    fl_value_set_string_take(result, fl_value_get_string(value), entry);
  }
  return result;
}

// baocode/window: the calls WindowControls makes when this host is a desktop.
// Menus, clipboard images and drag-out stay unimplemented (MissingPlugin);
// the app already treats those as optional.
static void window_method_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                                  gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const char* name = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (strcmp(name, "codeFontFiles") == 0) {
    g_autoptr(FlValue) result = code_font_files(args);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(name, "uiFallbackFonts") == 0) {
    g_autoptr(FlValue) result = ui_fallback_fonts(args);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(name, "heldModifiers") == 0) {
    // The modifiers held now, as the system has them: the app's own may
    // have missed one going up (see held_keys.dart).
    GdkKeymap* keymap = gdk_keymap_get_for_display(gdk_display_get_default());
    const guint state = gdk_keymap_get_modifier_state(keymap);
    g_autoptr(FlValue) result = fl_value_new_map();
    fl_value_set_string_take(result, "shift",
                             fl_value_new_bool((state & GDK_SHIFT_MASK) != 0));
    fl_value_set_string_take(
        result, "control", fl_value_new_bool((state & GDK_CONTROL_MASK) != 0));
    fl_value_set_string_take(result, "alt",
                             fl_value_new_bool((state & GDK_MOD1_MASK) != 0));
    fl_value_set_string_take(
        result, "meta",
        fl_value_new_bool(
            (state & (GDK_SUPER_MASK | GDK_MOD4_MASK | GDK_META_MASK)) != 0));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(name, "pickDirectory") == 0) {
    GSList* names = choose_files(self->window, GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER,
                                 "Open Folder", FALSE, nullptr, nullptr, FALSE);
    g_autoptr(FlValue) result = nullptr;
    if (names != nullptr) {
      result = fl_value_new_string((const char*)names->data);
    }
    free_filenames(names);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(name, "pickFiles") == 0) {
    GSList* names =
        choose_files(self->window, GTK_FILE_CHOOSER_ACTION_OPEN, "Open", TRUE,
                     nullptr, nullptr, FALSE);
    g_autoptr(FlValue) result = filenames_as_file_maps(names);
    free_filenames(names);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(name, "pickOpenFiles") == 0) {
    GSList* names = choose_files(
        self->window, GTK_FILE_CHOOSER_ACTION_OPEN, "Open File",
        map_bool(args, "multiple", TRUE), map_string(args, "directory"),
        nullptr, FALSE);
    g_autoptr(FlValue) result = filenames_as_strings(names);
    free_filenames(names);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(name, "pickSaveFile") == 0) {
    GSList* names = choose_files(
        self->window, GTK_FILE_CHOOSER_ACTION_SAVE, "Save", FALSE,
        map_string(args, "directory"), map_string(args, "name"), TRUE);
    g_autoptr(FlValue) result = nullptr;
    if (names != nullptr) {
      result = fl_value_new_string((const char*)names->data);
    }
    free_filenames(names);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(name, "revealInFinder") == 0) {
    const char* path = nullptr;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
      path = fl_value_get_string(args);
    }
    g_autoptr(FlValue) result = fl_value_new_bool(reveal_path(path));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(name, "readPasteboardText") == 0) {
    g_autoptr(FlValue) result = clipboard_text_value();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(name, "readPasteboardFiles") == 0) {
    g_autoptr(FlValue) result = clipboard_files_value();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(name, "readPasteboardImages") == 0) {
    g_autoptr(FlValue) result = clipboard_images_value();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(name, "readImageFile") == 0) {
    const char* path = nullptr;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
      path = fl_value_get_string(args);
    }
    g_autoptr(FlValue) result = clipboard_image_file_value(path);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(name, "toggleFullScreen") == 0) {
    // Answered with whether it is going to be (the window manager's to do).
    GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(self->window));
    const gboolean full_screen =
        gdk_window != nullptr &&
        (gdk_window_get_state(gdk_window) & GDK_WINDOW_STATE_FULLSCREEN) != 0;
    if (full_screen) {
      gtk_window_unfullscreen(self->window);
    } else {
      gtk_window_fullscreen(self->window);
    }
    g_autoptr(FlValue) result = fl_value_new_bool(!full_screen);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(name, "windowCommand") == 0) {
    const char* command = nullptr;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
      command = fl_value_get_string(args);
    }
    if (self->window != nullptr && command != nullptr) {
      if (strcmp(command, "minimize") == 0) {
        gtk_window_iconify(self->window);
      } else if (strcmp(command, "maximize") == 0) {
        toggle_maximized(self->window);
      } else if (strcmp(command, "close") == 0) {
        gtk_window_close(self->window);
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(name, "corners") == 0) {
    g_autoptr(FlValue) radius = fl_value_new_int(
        self->window == nullptr ? 0 : corner_radius(self->window));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(radius));
  } else if (strcmp(name, "dragWindow") == 0) {
    drag_window(self, static_cast<guint32>(map_number(args, "time")));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(name, "handleTitleDoubleClick") == 0) {
    if (self->window != nullptr) title_double_click(self->window);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(name, "showContextMenu") == 0) {
    FlValue* items = nullptr;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      items = fl_value_lookup_string(args, "items");
    }
    g_autofree gchar* chosen = show_context_menu(
        self, map_number(args, "x"), map_number(args, "y"), items);
    g_autoptr(FlValue) result =
        chosen == nullptr ? nullptr : fl_value_new_string(chosen);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  fl_method_call_respond(call, response, nullptr);
}

static void register_window_channel(MyApplication* self, FlView* view) {
  FlEngine* engine = fl_view_get_engine(view);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_clear_object(&self->window_channel);
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(engine), "baocode/window",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->window_channel,
                                             window_method_call_cb, self,
                                             nullptr);
  // The channel build's login window (see lib/channel/account/).
  login_window_register(fl_engine_get_binary_messenger(engine), self->window);
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;
  g_object_add_weak_pointer(G_OBJECT(window), (gpointer*)&self->window);

  // The app draws its own header, the window buttons at its right as on
  // Windows (see WindowControls.drawsHeader). A title bar of GTK's own that
  // is never shown makes GTK draw the window's frame itself: its shadow and
  // resize edges, with no caption of the system's over the view.
  gtk_window_set_titlebar(window, gtk_drawing_area_new());
  style_window_frame(window);
  g_signal_connect(window, "window-state-event", G_CALLBACK(window_state_cb),
                   self);
  g_signal_connect_object(gtk_widget_get_screen(GTK_WIDGET(window)),
                          "composited-changed",
                          G_CALLBACK(composited_changed_cb), self,
                          static_cast<GConnectFlags>(0));
  gtk_window_set_title(window, "BaoCode");
  gtk_window_set_default_size(window, kDefaultWidth, kDefaultHeight);
  GdkGeometry geometry = {};
  geometry.min_width = kMinWidth;
  geometry.min_height = kMinHeight;
  gtk_window_set_geometry_hints(window, nullptr, &geometry, GDK_HINT_MIN_SIZE);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  self->view = GTK_WIDGET(view);
  g_object_add_weak_pointer(G_OBJECT(view), (gpointer*)&self->view);
  g_signal_connect(view, "key-press-event", G_CALLBACK(on_key_press), self);
  // Clear: what the app leaves undrawn at the window's round corners (see
  // style_window_frame) shows what is behind the window.
  GdkRGBA background_color;
  gdk_rgba_parse(&background_color,
                 corner_radius(window) > 0 ? "rgba(0,0,0,0)" : "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  register_window_channel(self, view);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->window_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
