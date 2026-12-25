# The Flutter tooling requires that developers have a version of CMake 3.10 or later
# installed. You should not increase this version, as doing so will cause the plugin
# to fail to compile for some customers of the plugin.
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
pkg_check_modules(X11 REQUIRED IMPORTED_TARGET x11 xext xdamage xtst xrandr xfixes)

find_package(Threads REQUIRED)

target_link_libraries(${PLUGIN_NAME} PRIVATE
  flutter
  PkgConfig::GTK
  PkgConfig::X11
  Threads::Threads
  ${CMAKE_DL_LIBS}
)

# === Bundle Cisco OpenH264 (BSD-2-Clause) as libopenh264.so ===
# Linux desktops do not ship libopenh264 by default. Build pure C++ OpenH264
# (USE_ASM=No, requiring only make + C++ compiler already in build-essential /
# clang on Ubuntu 20.04+ x64 & arm64) and install it into bundle/lib/ beside
# libbao_screen_plugin.so, where h264_codec.cc loads it via dladdr($ORIGIN).
set(OPENH264_VERSION "2.6.0")
set(OPENH264_URL
  "https://github.com/cisco/openh264/archive/refs/tags/v${OPENH264_VERSION}.tar.gz")
set(OPENH264_SHA256
  "558544ad358283a7ab2930d69a9ceddf913f4a51ee9bf1bfb9e377322af81a69")

set(OPENH264_WORK_DIR "${CMAKE_CURRENT_BINARY_DIR}/openh264")
set(OPENH264_TARBALL "${OPENH264_WORK_DIR}/openh264-v${OPENH264_VERSION}.tar.gz")
set(OPENH264_SRC_DIR "${OPENH264_WORK_DIR}/openh264-${OPENH264_VERSION}")
set(OPENH264_BUNDLED_SO "${CMAKE_CURRENT_BINARY_DIR}/libopenh264.so")

set(_bao_screen_bundled_libs "")
file(MAKE_DIRECTORY "${OPENH264_WORK_DIR}")

# 1. Explicit prebuilt override via cache var or environment variable.
set(_openh264_override "")
if(DEFINED BAO_OPENH264_LIB AND EXISTS "${BAO_OPENH264_LIB}")
  set(_openh264_override "${BAO_OPENH264_LIB}")
elseif(DEFINED ENV{BAO_OPENH264_LIB} AND EXISTS "$ENV{BAO_OPENH264_LIB}")
  set(_openh264_override "$ENV{BAO_OPENH264_LIB}")
endif()

if(_openh264_override)
  get_filename_component(_openh264_real "${_openh264_override}" REALPATH)
  configure_file("${_openh264_real}" "${OPENH264_BUNDLED_SO}" COPYONLY)
  set(_bao_screen_bundled_libs "${OPENH264_BUNDLED_SO}")
elseif(EXISTS "${OPENH264_BUNDLED_SO}" AND NOT EXISTS "${OPENH264_SRC_DIR}/Makefile")
  # Pre-populated bundled .so cached in build directory (0s incremental).
  set(_bao_screen_bundled_libs "${OPENH264_BUNDLED_SO}")
else()
  find_program(OPENH264_MAKE_EXECUTABLE NAMES make gmake)
  set(_openh264_have_source FALSE)

  if(OPENH264_MAKE_EXECUTABLE)
    if(EXISTS "${OPENH264_SRC_DIR}/Makefile")
      set(_openh264_have_source TRUE)
    else()
      if(EXISTS "${OPENH264_TARBALL}")
        file(SHA256 "${OPENH264_TARBALL}" _existing_sha)
        if(NOT _existing_sha STREQUAL "${OPENH264_SHA256}")
          file(REMOVE "${OPENH264_TARBALL}")
        endif()
      endif()

      if(NOT EXISTS "${OPENH264_TARBALL}")
        message(STATUS "bao_screen: downloading OpenH264 v${OPENH264_VERSION}...")
        file(DOWNLOAD "${OPENH264_URL}" "${OPENH264_TARBALL}"
          EXPECTED_HASH "SHA256=${OPENH264_SHA256}"
          TIMEOUT 120
          TLS_VERIFY ON
          STATUS _dl_status)
        list(GET _dl_status 0 _dl_code)
        if(NOT _dl_code EQUAL 0)
          list(GET _dl_status 1 _dl_msg)
          message(WARNING
            "bao_screen: failed to download OpenH264 (${_dl_msg}); "
            "falling back to system libopenh264 if available")
          file(REMOVE "${OPENH264_TARBALL}")
        endif()
      endif()

      if(EXISTS "${OPENH264_TARBALL}")
        execute_process(
          COMMAND "${CMAKE_COMMAND}" -E tar xzf "${OPENH264_TARBALL}"
          WORKING_DIRECTORY "${OPENH264_WORK_DIR}"
          RESULT_VARIABLE _tar_res)
        if(_tar_res EQUAL 0 AND EXISTS "${OPENH264_SRC_DIR}/Makefile")
          set(_openh264_have_source TRUE)
        else()
          message(WARNING
            "bao_screen: failed to extract OpenH264 tarball (rc=${_tar_res})")
        endif()
      endif()
    endif()
  endif()

  if(_openh264_have_source)
    include(ProcessorCount)
    ProcessorCount(_openh264_jobs)
    if(NOT _openh264_jobs OR _openh264_jobs LESS 1)
      set(_openh264_jobs 2)
    endif()

    find_program(_openh264_cc NAMES clang gcc cc)
    set(_make_args
      -j${_openh264_jobs}
      USE_ASM=No
      BUILDTYPE=Release
      V=No
      "CXX=${CMAKE_CXX_COMPILER}"
    )
    if(_openh264_cc)
      list(APPEND _make_args "CC=${_openh264_cc}")
    endif()
    list(APPEND _make_args libopenh264.so)

    add_custom_command(
      OUTPUT "${OPENH264_BUNDLED_SO}"
      COMMAND "${OPENH264_MAKE_EXECUTABLE}" ${_make_args}
      COMMAND cp -L "${OPENH264_SRC_DIR}/libopenh264.so" "${OPENH264_BUNDLED_SO}"
      WORKING_DIRECTORY "${OPENH264_SRC_DIR}"
      COMMENT "Building bundled OpenH264 v${OPENH264_VERSION} (USE_ASM=No)"
      VERBATIM
    )
    add_custom_target(bao_screen_openh264 ALL
      DEPENDS "${OPENH264_BUNDLED_SO}"
    )
    add_dependencies(${PLUGIN_NAME} bao_screen_openh264)
    set(_bao_screen_bundled_libs "${OPENH264_BUNDLED_SO}")
  else()
    # Offline fallback: bundle system libopenh264 if installed.
    find_library(_sys_openh264
      NAMES openh264 libopenh264.so.8 libopenh264.so.7 libopenh264.so.6 libopenh264.so.5)
    if(_sys_openh264)
      get_filename_component(_sys_openh264_real "${_sys_openh264}" REALPATH)
      configure_file("${_sys_openh264_real}" "${OPENH264_BUNDLED_SO}" COPYONLY)
      set(_bao_screen_bundled_libs "${OPENH264_BUNDLED_SO}")
      message(STATUS "bao_screen: bundling system OpenH264 (${_sys_openh264_real})")
    else()
      message(WARNING
        "bao_screen: OpenH264 could not be built or found; Linux H.264 "
        "capture/decode will require libopenh264 at runtime")
    endif()
  endif()
endif()

set(bao_screen_bundled_libraries
  ${_bao_screen_bundled_libs}
  PARENT_SCOPE
)
