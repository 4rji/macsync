#!/bin/bash
# Builds build/MacSync.app (ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

set -- -c release
# The Command Line Tools' macOS 27 SDK exposes @State as a macro but lacks its plugin.
if [[ -z "${SDKROOT:-}" && "${DEVELOPER_DIR:-$(xcode-select -p)}" == */CommandLineTools &&
      "$(xcrun --sdk macosx --show-sdk-version)" == 27.* ]]; then
  if sdk_path="$(xcrun --sdk macosx26.5 --show-sdk-path 2>/dev/null)"; then
    set -- "$@" --sdk "$sdk_path"
  fi
fi

swift build "$@"
BIN_DIR="$(swift build "$@" --show-bin-path)"
APP=build/MacSync.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MacSync" "$APP/Contents/MacOS/MacSync"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>MacSync</string>
  <key>CFBundleIdentifier</key><string>local.macsync.app</string>
  <key>CFBundleName</key><string>MacSync</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "OK -> $APP"
