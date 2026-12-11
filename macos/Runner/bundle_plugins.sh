#!/bin/sh
# Embeds BaoCode's built-in plugins (plugins/) and the Bun plugin host SDK
# (packages/bao_plugin_host/sdk/) into Contents/Resources/ of the macOS .app
# bundle during Xcode builds (`flutter run -d macos` and `flutter build macos`).
set -eu

repo_root="$(CDPATH= cd -- "$PROJECT_DIR/.." && pwd)"
resources_dir="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"

mkdir -p "$resources_dir"

rm -rf "$resources_dir/plugin-sdk" "$resources_dir/plugins"

if [ -d "$repo_root/packages/bao_plugin_host/sdk" ]; then
  mkdir -p "$resources_dir/plugin-sdk"
  rsync -a \
    --exclude='*.test.ts' \
    --exclude='tsconfig.json' \
    --exclude='node_modules' \
    "$repo_root/packages/bao_plugin_host/sdk/" \
    "$resources_dir/plugin-sdk/"
fi

if [ -d "$repo_root/plugins" ]; then
  mkdir -p "$resources_dir/plugins"
  rsync -a \
    --exclude='*.test.ts' \
    --exclude='tsconfig.json' \
    --exclude='node_modules' \
    --exclude='.DS_Store' \
    "$repo_root/plugins/" \
    "$resources_dir/plugins/"
fi
