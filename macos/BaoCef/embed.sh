#!/bin/sh
# Copies what build.sh made (CEF's framework, its helpers, libbaocef.dylib)
# into the app's Contents/Frameworks and signs them as the app is: run by
# Xcode, a build phase of Runner's. Without them (build.sh not run), the
# app goes without the side panel's browser.
set -e
CEF_VERSION="158.0.6+g23f1736+chromium-158.0.8127.89"
arch="${NATIVE_ARCH_ACTUAL:-arm64}"
src="${BAOCODE_CEF_OUT:-$HOME/Library/Caches/baocode-cef/out-$CEF_VERSION-$arch}"
dest="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
if [ ! -f "$src/libbaocef.dylib" ]; then
  echo "No CEF at $src (macos/BaoCef/build.sh): the browser is left out."
  rm -rf "$dest/libbaocef.dylib" "$dest/Chromium Embedded Framework.framework" \
    "$dest"/BaoCode\ Helper*.app
  exit 0
fi
mkdir -p "$dest"
identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
options=""
if [ "$ENABLE_HARDENED_RUNTIME" = "YES" ]; then options="--options runtime"; fi
entitlements="$PROJECT_DIR/BaoCef/helper.entitlements"
sign() {
  codesign --force --sign "$identity" $options --timestamp=none "$@"
}
rsync -a --delete "$src/Chromium Embedded Framework.framework" "$dest/"
sign "$dest/Chromium Embedded Framework.framework/Versions/A/Libraries/"*.dylib
sign "$dest/Chromium Embedded Framework.framework"
for helper in "$src"/BaoCode\ Helper*.app; do
  rsync -a --delete "$helper" "$dest/"
  sign --entitlements "$entitlements" "$dest/$(basename "$helper")"
done
cp "$src/libbaocef.dylib" "$dest/"
sign "$dest/libbaocef.dylib"
