#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT_DIR/dist/AIDynamicIsland.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"

mkdir -p /tmp/swift-cache /tmp/swift-home
HOME=/tmp/swift-home TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/swift-cache \
  swift build -c release --disable-sandbox -Xswiftc -module-cache-path -Xswiftc /tmp/swift-cache

BIN_DIR="$ROOT_DIR/.build/release"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$CONTENTS/Resources"

cp "$BIN_DIR/AIDynamicIsland" "$MACOS_DIR/AIDynamicIsland"
cp "$BIN_DIR/aidi-hook-bridge" "$MACOS_DIR/aidi-hook-bridge"
chmod +x "$MACOS_DIR/AIDynamicIsland" "$MACOS_DIR/aidi-hook-bridge"

cat > "$CONTENTS/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>AIDynamicIsland</string>
  <key>CFBundleIdentifier</key>
  <string>com.lixuekaibit.ai-dynamic-island</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>AI Dynamic Island</string>
  <key>CFBundleDisplayName</key>
  <string>AI 灵动岛</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

echo "Built macOS app bundle: $APP_DIR"
