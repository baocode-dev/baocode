# The Flutter tooling requires that developers have a version of Visual Studio
# installed that includes CMake 3.14 or later. You should not increase this
# version, as doing so will cause the plugin to fail to compile for some
# customers of the plugin.
cmake_minimum_required(VERSION 3.14)

set(PROJECT_NAME "bao_screen")
project(${PROJECT_NAME} LANGUAGES CXX)

# This value is used when generating builds using this plugin, so it must
# not be changed.
set(PLUGIN_NAME "bao_screen_plugin")

list(APPEND PLUGIN_SOURCES
  "bao_screen_plugin.cpp"
  "bao_screen_plugin.h"
  "dxgi_capture.cpp"
  "dxgi_capture.h"
  "mf_h264_encoder.cpp"
  "mf_h264_encoder.h"
  "mf_h264_decoder.cpp"
  "mf_h264_decoder.h"
  "vdd_client.cpp"
  "vdd_client.h"
  "win_input.cpp"
  "win_input.h"
  "privacy_screen.cpp"
  "privacy_screen.h"
)

add_executable(baocode-vdd-helper WIN32
  "vdd_helper.cpp"
)
apply_standard_settings(baocode-vdd-helper)
target_compile_definitions(baocode-vdd-helper PRIVATE
  NOMINMAX
  WIN32_LEAN_AND_MEAN
)
target_compile_options(baocode-vdd-helper PRIVATE /utf-8)
target_link_options(baocode-vdd-helper PRIVATE "/ENTRY:wmainCRTStartup")
target_link_libraries(baocode-vdd-helper PRIVATE
  advapi32
  cfgmgr32
  crypt32
  newdev
  setupapi
  wintrust
  wtsapi32
)

add_library(${PLUGIN_NAME} SHARED
  "include/bao_screen/bao_screen_plugin_c_api.h"
  "bao_screen_plugin_c_api.cpp"
  ${PLUGIN_SOURCES}
)
add_dependencies(${PLUGIN_NAME} baocode-vdd-helper)

apply_standard_settings(${PLUGIN_NAME})

set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE
  FLUTTER_PLUGIN_IMPL
  NOMINMAX
  WIN32_LEAN_AND_MEAN
)
target_compile_options(${PLUGIN_NAME} PRIVATE /utf-8)

target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")

target_link_libraries(${PLUGIN_NAME} PRIVATE
  flutter
  flutter_wrapper_plugin
  cfgmgr32
  d3d11
  dxgi
  mfplat
  mfuuid
  mf
  setupapi
  wmcodecdspuuid
  strmiids
  ole32
  oleaut32
  gdi32
  user32
  shell32
  windowscodecs
  wtsapi32
)

set(bao_screen_bundled_libraries
  "$<TARGET_FILE:baocode-vdd-helper>"
  PARENT_SCOPE
)
