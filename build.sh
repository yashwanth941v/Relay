#!/bin/bash
# Builds HostelShare.app into ./build and ad-hoc signs it.
# Ad-hoc signing is fine for local use; it is not distributable.
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="HostelShare"
BUNDLE_ID="com.local.hostelshare.app"
BUILD="build"
APP="$BUILD/$APP_NAME.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>Hostel Share</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>Local utility</string>
</dict>
</plist>
EOF

echo "Compiling…"
swiftc \
    -O \
    -parse-as-library \
    -target arm64-apple-macos14.0 \
    -framework AppKit \
    -framework SwiftUI \
    -o "$APP/Contents/MacOS/$APP_NAME" \
    Sources/HostelShareApp.swift \
    Sources/ShareController.swift \
    Sources/SharePanel.swift \
    Sources/StatusReader.swift

echo "Signing…"
codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1 || \
    codesign --force --sign - "$APP"

# Install to /Applications so the copy you actually launch is never stale.
# Replacing a running app should stop it first, otherwise the old binary keeps
# executing from a deleted inode and the new build appears to do nothing.
DEST="/Applications/$APP_NAME.app"
if [ -d "$DEST" ]; then
    pkill -x "$APP_NAME" 2>/dev/null || true
    sleep 0.5
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    echo "Installed $DEST"
fi

echo "Built $APP"
