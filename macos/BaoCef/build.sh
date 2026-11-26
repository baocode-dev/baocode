#!/bin/sh
# Makes what the side panel's browser needs (see bao_cef.mm): fetches CEF
# (cef.sh's, once, into ~/Library/Caches/baocode-cef), builds its C++
# wrapper, libbaocef.dylib and the helpers, into $OUT
# (~/Library/Caches/baocode-cef/out-<version>). Run by hand once; Xcode's
# "Embed CEF" phase (embed.sh) copies them into the app when they are there.
set -e
. "$(dirname "$0")/cef.sh"
ARCH="${ARCH:-arm64}"
case "$ARCH" in
  arm64) platform=macosarm64 ;;
  x86_64) platform=macosx64 ;;
  *) echo "unknown ARCH $ARCH" >&2; exit 1 ;;
esac
here="$(cd "$(dirname "$0")" && pwd)"
cache="$HOME/Library/Caches/baocode-cef"
name="cef_binary_${CEF_VERSION}_${platform}_minimal"
cef="$cache/$name"
out="${OUT:-$cache/out-$CEF_VERSION-$ARCH}"

if [ ! -d "$cef" ]; then
  mkdir -p "$cache"
  url="$CEF_URL/$(printf %s "$name" | sed 's/+/%2B/g').tar.bz2"
  echo "Fetching $url"
  curl -fL --progress-bar -o "$cache/$name.tar.bz2" "$url"
  expected=$(eval echo "\$CEF_SHA256_$platform")
  actual=$(shasum -a 256 "$cache/$name.tar.bz2" | cut -d' ' -f1)
  if [ "$actual" != "$expected" ]; then
    echo "$name.tar.bz2: SHA-256 $actual, not $expected" >&2
    rm "$cache/$name.tar.bz2"
    exit 1
  fi
  tar xjf "$cache/$name.tar.bz2" -C "$cache"
  rm "$cache/$name.tar.bz2"
fi

wrapper="$cache/wrapper-$CEF_VERSION-$ARCH"
if [ ! -f "$wrapper/libcef_dll_wrapper/libcef_dll_wrapper.a" ]; then
  mkdir -p "$wrapper"
  (cd "$wrapper" && cmake -G "Unix Makefiles" -DPROJECT_ARCH="$ARCH" \
    -DCMAKE_BUILD_TYPE=Release "$cef" > cmake.log &&
    make -j"$(sysctl -n hw.ncpu)" libcef_dll_wrapper > make.log)
fi

mkdir -p "$out"
flags="-arch $ARCH -mmacosx-version-min=13.0 -O2 -std=c++20 -fno-exceptions
  -fno-rtti -fobjc-arc -fvisibility=hidden -DNDEBUG -DWRAPPING_CEF_SHARED
  -I$cef"
lib="$wrapper/libcef_dll_wrapper/libcef_dll_wrapper.a"

# The library the app loads: it loads the framework itself (cef_load_library).
xcrun clang++ $flags -dynamiclib -install_name @rpath/libbaocef.dylib \
  -o "$out/libbaocef.dylib" "$here/bao_cef.mm" "$lib" -framework Cocoa

# One helper, as many bundles as Chromium starts (GPU, renderer…): the same
# executable, named for each.
xcrun clang++ $flags -o "$out/helper" "$here/helper.mm" "$lib" -framework Cocoa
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
# Versioned, as a Mac framework is (Xcode will not embed CEF's flat one):
# Versions/A, the binary, Libraries and Resources linked at the top.
framework="$out/Chromium Embedded Framework.framework"
rm -rf "$framework"
mkdir -p "$framework/Versions"
cp -R "$cef/Release/Chromium Embedded Framework.framework" "$framework/Versions/A"
ln -s A "$framework/Versions/Current"
for item in "Chromium Embedded Framework" Libraries Resources; do
  ln -s "Versions/Current/$item" "$framework/$item"
done
echo "$out"
