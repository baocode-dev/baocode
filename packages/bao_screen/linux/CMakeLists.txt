# The Flutter tooling requires that developers have CMake 3.10 or later
# installed. You should not increase this version, as doing so will cause
# the plugin to fail to compile for some customers of the plugin.
cmake_minimum_required(VERSION 3.10)

set(PROJECT_NAME "bao_screen")
project(${PROJECT_NAME} LANGUAGES CXX)

cmake_policy(VERSION 3.10...3.24)

# This value is used when generating builds using this plugin, so it must
# not be changed.
set(PLUGIN_NAME "bao_screen_plugin")

list(APPEND PLUGIN_SOURCES
  "bao_screen_plugin.cc"
  "h264_codec.cc"
  "h264_codec.h"
  "linux_texture.cc"
  "linux_texture.h"
  "wayland_portal.cc"
  "wayland_portal.h"
  "x11_capture.cc"
  "x11_capture.h"
)

add_library(${PLUGIN_NAME} SHARED
  ${PLUGIN_SOURCES}
)

apply_standard_settings(${PLUGIN_NAME})
target_compile_features(${PLUGIN_NAME} PRIVATE cxx_std_17)

set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)

target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")

find_package(PkgConfig REQUIRED)
pkg_check_modules(X11 REQUIRED IMPORTED_TARGET x11 xext xdamage xtst xrandr)

find_package(Threads REQUIRED)

target_link_libraries(${PLUGIN_NAME} PRIVATE
  flutter
  PkgConfig::GTK
  PkgConfig::X11
  Threads::Threads
  ${CMAKE_DL_LIBS}
)

set(bao_screen_bundled_libraries
  ""
  PARENT_SCOPE
)
