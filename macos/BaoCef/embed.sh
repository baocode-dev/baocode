#!/bin/sh
# Copies what build.sh made (the helpers, libbaocef.dylib) into the app's
# Contents/Frameworks and signs them as the app is: run by Xcode, a build
# phase of Runner's. Without them (build.sh not run), the app goes without
# the side panel's browser. CEF's framework is the browser plugin's,
# downloaded (package.sh); a build of one's own takes the one at
# $BAOCODE_CEF_FRAMEWORK inside too, where that is set.
set -e
. "$PROJECT_DIR/BaoCef/cef.sh"
src="${BAOCODE_CEF_OUT:-$HOME/Library/Caches/baocode-cef/out-$CEF_VERSION}"
dest="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
rm -rf "$dest/Chromium Embedded Framework.framework"
if [ ! -f "$src/libbaocef.dylib" ]; then
  echo "No CEF at $src (macos/BaoCef/build.sh): the browser is left out."
  rm -rf "$dest/libbaocef.dylib" "$dest"/BaoCode\ Helper*.app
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
if [ -n "$BAOCODE_CEF_FRAMEWORK" ]; then
  rsync -a --delete "$BAOCODE_CEF_FRAMEWORK" "$dest/"
  sign "$dest/Chromium Embedded Framework.framework/Versions/A/Libraries/"*.dylib
  sign "$dest/Chromium Embedded Framework.framework"
fi
for helper in "$src"/BaoCode\ Helper*.app; do
  rsync -a --delete "$helper" "$dest/"
  sign --entitlements "$entitlements" "$dest/$(basename "$helper")"
done
cp "$src/libbaocef.dylib" "$dest/"
sign "$dest/libbaocef.dylib"
