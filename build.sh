#!/bin/bash
# Builds Relay.app into ./build and ad-hoc signs it.
# Ad-hoc signing is fine for local use; it is not distributable.
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="Relay"
BUNDLE_ID="com.local.relay.app"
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
  <key>CFBundleDisplayName</key><string>Relay</string>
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
    Sources/RelayApp.swift \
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
pkill -x "$APP_NAME" 2>/dev/null || true
sleep 0.5
rm -rf "$DEST"
cp -R "$APP" "$DEST"
echo "Installed $DEST"

# The daemon lives outside the bundle and is easy to forget. Editing
# daemon/relay and running only this script used to leave the old root daemon in
# place, so the app and the thing that actually configures the network drifted
# apart - which is exactly how the NAT anchor bug reached a live session.
# Install it here so there is only one place to build.
if [ -f daemon/relay ]; then
    if cmp -s daemon/relay /usr/local/bin/relay; then
        echo "Daemon already up to date"
    else
        sudo install -m 755 -o root -g wheel daemon/relay /usr/local/bin/relay
        sudo launchctl kickstart -k system/com.local.relay 2>/dev/null || true
        echo "Installed daemon -> /usr/local/bin/relay"
    fi
fi

echo "Built $APP"
