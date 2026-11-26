#!/bin/sh
# Makes the browser's part of the app (see bao_cef.mm): fetches CEF
# (cef.sh's, once, into ~/Library/Caches/baocode-cef) for its headers and
# C++ wrapper, and builds libbaocef.dylib and the helpers into $OUT
# (~/Library/Caches/baocode-cef/out-<version>), universal (arm64 and
# x86_64), as the app is. Xcode's "Embed CEF" phase (embed.sh) copies them
# into the app when they are there. CEF's framework is not in the app: it
# is the browser plugin, downloaded (package.sh makes it).
set -e
. "$(dirname "$0")/cef.sh"
here="$(cd "$(dirname "$0")" && pwd)"
cache="$HOME/Library/Caches/baocode-cef"
out="${OUT:-$cache/out-$CEF_VERSION}"

# cef_fetch <platform>: CEF's distribution for it, checked, in the cache.
cef_fetch() {
  name="cef_binary_${CEF_VERSION}_$1_minimal"
  if [ ! -d "$cache/$name" ]; then
    mkdir -p "$cache"
    url="$CEF_URL/$(printf %s "$name" | sed 's/+/%2B/g').tar.bz2"
    echo "Fetching $url" >&2
    curl -fL --progress-bar -o "$cache/$name.tar.bz2" "$url"
    expected=$(eval echo "\$CEF_SHA256_$1")
    actual=$(shasum -a 256 "$cache/$name.tar.bz2" | cut -d' ' -f1)
    if [ "$actual" != "$expected" ]; then
      echo "$name.tar.bz2: SHA-256 $actual, not $expected" >&2
      rm "$cache/$name.tar.bz2"
      exit 1
    fi
    tar xjf "$cache/$name.tar.bz2" -C "$cache"
    rm "$cache/$name.tar.bz2"
  fi
  echo "$cache/$name"
}

# The headers and the wrapper's sources are the same for both: one
# distribution's, built for each architecture.
cef=$(cef_fetch macosarm64)
mkdir -p "$out/arm64" "$out/x86_64"
for arch in arm64 x86_64; do
  wrapper="$cache/wrapper-$CEF_VERSION-$arch"
  if [ ! -f "$wrapper/libcef_dll_wrapper/libcef_dll_wrapper.a" ]; then
    mkdir -p "$wrapper"
    (cd "$wrapper" && cmake -G "Unix Makefiles" -DPROJECT_ARCH="$arch" \
      -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_BUILD_TYPE=Release "$cef" > cmake.log &&
      make -j"$(sysctl -n hw.ncpu)" libcef_dll_wrapper > make.log)
  fi
  flags="-arch $arch -mmacosx-version-min=13.0 -O2 -std=c++20 -fno-exceptions
    -fno-rtti -fobjc-arc -fvisibility=hidden -DNDEBUG -DWRAPPING_CEF_SHARED
    -I$cef"
  lib="$wrapper/libcef_dll_wrapper/libcef_dll_wrapper.a"
  # The library the app loads: it loads the framework itself
  # (cef_load_library), from where the app says.
  xcrun clang++ $flags -dynamiclib -install_name @rpath/libbaocef.dylib \
    -o "$out/$arch/libbaocef.dylib" "$here/bao_cef.mm" "$lib" -framework Cocoa
  xcrun clang++ $flags -o "$out/$arch/helper" "$here/helper.mm" "$lib" -framework Cocoa
done
lipo -create -output "$out/libbaocef.dylib" "$out/arm64/libbaocef.dylib" "$out/x86_64/libbaocef.dylib"
lipo -create -output "$out/helper" "$out/arm64/helper" "$out/x86_64/helper"
rm -rf "$out/arm64" "$out/x86_64"

# One helper, as many bundles as Chromium starts (GPU, renderer…): the same
# executable, named for each.
for suffix in "" " (GPU)" " (Renderer)" " (Plugin)" " (Alerts)"; do
  helper="BaoCode Helper$suffix"
  id_suffix=$(printf %s "$suffix" | tr -d ' ()' | tr '[:upper:]' '[:lower:]')
  bundle="$out/$helper.app"
  rm -rf "$bundle"
  mkdir -p "$bundle/Contents/MacOS"
  cp "$out/helper" "$bundle/Contents/MacOS/$helper"
  sed -e "s/\${EXECUTABLE_NAME}/$helper/g" \
    -e "s/\${BUNDLE_ID_SUFFIX}/${id_suffix:+.$id_suffix}/g" \
    "$here/helper-Info.plist" > "$bundle/Contents/Info.plist"
done
rm "$out/helper"
echo "$out"
