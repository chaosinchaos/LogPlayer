#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-1.0.0}"
APP_NAME="LogPlayer"
EXEC_NAME="LogPlayer"
BUILD_DIR="$ROOT_DIR/build"
RELEASE_DIR="$BUILD_DIR/release-assets"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

export TMPDIR="/tmp"
export CLANG_MODULE_CACHE_PATH="/tmp/logplayer-clang-cache"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$RELEASE_DIR"

cd "$ROOT_DIR"

echo "==> Building Universal Binary (arm64 + x86_64)..."
ARCH_LABEL="universal"
if swift build -c release --arch arm64 --arch x86_64; then
  BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/$EXEC_NAME"
else
  echo "Universal build failed, falling back to native host architecture..."
  swift build -c release
  BIN_PATH="$(swift build -c release --show-bin-path)/$EXEC_NAME"
  ARCH_LABEL="$(uname -m)"
fi

if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: Binary not found at $BIN_PATH"
  exit 1
fi

echo "==> Binary architectures:"
lipo -info "$BIN_PATH" || file "$BIN_PATH"

echo "==> Generating AppIcon.icns..."
swift "$ROOT_DIR/scripts/generate_icon.swift" "$ROOT_DIR/Resources/AppIcon.icns"

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR/LUTs"

cp "$BIN_PATH" "$MACOS_DIR/$EXEC_NAME"
chmod +x "$MACOS_DIR/$EXEC_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$RES_DIR/AppIcon.icns"
cp -R "$ROOT_DIR/Resources/LUTs/"* "$RES_DIR/LUTs/"

# Update version inside bundle Info.plist
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$CONTENTS/Info.plist"

echo "==> Ad-hoc code signing bundle..."
codesign --force --deep --sign - "$APP_BUNDLE"

ZIP_NAME="$APP_NAME-v$VERSION-macOS-$ARCH_LABEL.zip"
DMG_NAME="$APP_NAME-v$VERSION-macOS-$ARCH_LABEL.dmg"
ZIP_PATH="$RELEASE_DIR/$ZIP_NAME"
DMG_PATH="$RELEASE_DIR/$DMG_NAME"

rm -f "$ZIP_PATH" "$DMG_PATH" "$RELEASE_DIR/SHA256SUMS.txt"

echo "==> Creating ZIP archive ($ZIP_NAME)..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "==> Creating DMG image ($DMG_NAME)..."
DMG_STAGING="/tmp/logplayer-dmg-staging-$$"
rm -rf "$DMG_STAGING"
mkdir -p "$DMG_STAGING"
cp -R "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"

hdiutil create \
  -volname "$APP_NAME v$VERSION" \
  -srcfolder "$DMG_STAGING" \
  -ov -format UDZO \
  "$DMG_PATH"

rm -rf "$DMG_STAGING"

echo "==> Generating SHA256SUMS.txt..."
(
  cd "$RELEASE_DIR"
  shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > SHA256SUMS.txt
)

echo "==> Release artifacts ready in $RELEASE_DIR:"
ls -lh "$RELEASE_DIR"
cat "$RELEASE_DIR/SHA256SUMS.txt"
