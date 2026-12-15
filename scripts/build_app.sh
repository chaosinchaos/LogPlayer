#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="LogPlayer"
EXEC_NAME="LogPlayer"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

CONFIG="${1:-release}"
echo "==> Building $EXEC_NAME ($CONFIG)..."

export TMPDIR="/tmp"
export CLANG_MODULE_CACHE_PATH="/tmp/logplayer-clang-cache"
mkdir -p "$CLANG_MODULE_CACHE_PATH"

cd "$ROOT_DIR"
swift build --disable-sandbox -c "$CONFIG" \
  -Xswiftc -module-cache-path -Xswiftc "$CLANG_MODULE_CACHE_PATH"

BIN_PATH="$(swift build --disable-sandbox -c "$CONFIG" --show-bin-path)/$EXEC_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: Binary not found at $BIN_PATH"
  exit 1
fi

echo "==> Generating AppIcon.icns..."
ICON_SCRIPT="$ROOT_DIR/scripts/generate_icon.swift"
if [[ -f "$ICON_SCRIPT" ]]; then
  swift -module-cache-path "$CLANG_MODULE_CACHE_PATH" "$ICON_SCRIPT" "$ROOT_DIR/Resources/AppIcon.icns" || true
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR/LUTs"

cp "$BIN_PATH" "$MACOS_DIR/$EXEC_NAME"
chmod +x "$MACOS_DIR/$EXEC_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS/Info.plist"

if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$RES_DIR/AppIcon.icns"
fi

if [[ -d "$ROOT_DIR/Resources/LUTs" ]]; then
  cp -R "$ROOT_DIR/Resources/LUTs/"* "$RES_DIR/LUTs/"
fi

echo "==> Ad-hoc code signing bundle..."
codesign --force --deep --sign - "$APP_BUNDLE" 2>/dev/null || true

echo "==> Done! App bundle created at:"
echo "    $APP_BUNDLE"
