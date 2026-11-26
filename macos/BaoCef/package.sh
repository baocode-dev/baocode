#!/bin/sh
# Makes the browser plugin for <arch> (arm64 or x64): CEF's framework
# (cef.sh's), as a Mac framework is (Versions/A), signed as the app is
# ($SIGN_IDENTITY, a Developer ID; ad hoc without) and zipped into $OUT
# (default: dist/), as cef-macos-<arch>.zip; notarised too where
# $NOTARY_KEY, $NOTARY_KEY_ID and $NOTARY_ISSUER say how. The app
# downloads it from dl.baocode.dev/tools/cef/<version>/ (cef-plugin.yml
# puts it there) and loads the framework from where it unzips it.
set -e
. "$(dirname "$0")/cef.sh"
arch="$1"
case "$arch" in
  arm64) platform=macosarm64 ;;
  x64) platform=macosx64 ;;
  *) echo "usage: package.sh arm64|x64" >&2; exit 1 ;;
esac
out="${OUT:-dist}"
cache="$HOME/Library/Caches/baocode-cef"
name="cef_binary_${CEF_VERSION}_${platform}_minimal"
if [ ! -d "$cache/$name" ]; then
  mkdir -p "$cache"
  url="$CEF_URL/$(printf %s "$name" | sed 's/+/%2B/g').tar.bz2"
  echo "Fetching $url"
  curl -fL --progress-bar -o "$cache/$name.tar.bz2" "$url"
  expected=$(eval echo "\$CEF_SHA256_$platform")
  actual=$(shasum -a 256 "$cache/$name.tar.bz2" | cut -d' ' -f1)
  [ "$actual" = "$expected" ] || { echo "SHA-256 $actual, not $expected" >&2; exit 1; }
  tar xjf "$cache/$name.tar.bz2" -C "$cache"
  rm "$cache/$name.tar.bz2"
fi

work=$(mktemp -d)
framework="$work/Chromium Embedded Framework.framework"
mkdir -p "$framework/Versions"
cp -R "$cache/$name/Release/Chromium Embedded Framework.framework" "$framework/Versions/A"
ln -s A "$framework/Versions/Current"
for item in "Chromium Embedded Framework" Libraries Resources; do
  ln -s "Versions/Current/$item" "$framework/$item"
done

identity="${SIGN_IDENTITY:--}"
options=""
if [ "$identity" != "-" ]; then options="--options runtime --timestamp"; fi
codesign --force --sign "$identity" $options "$framework/Versions/A/Libraries/"*.dylib
codesign --force --sign "$identity" $options "$framework"
codesign --verify --strict "$framework"

mkdir -p "$out"
zip="$out/cef-macos-$arch.zip"
rm -f "$zip"
ditto -c -k --keepParent "$framework" "$zip"
rm -rf "$work"
if [ -n "$NOTARY_KEY" ] && [ "$identity" != "-" ]; then
  xcrun notarytool submit "$zip" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" \
    --issuer "$NOTARY_ISSUER" --wait
fi
echo "$zip: $(stat -f %z "$zip") bytes, SHA-256 $(shasum -a 256 "$zip" | cut -d' ' -f1)"
