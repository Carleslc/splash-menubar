#!/bin/sh
# Builds "Splash Menu Bar.app" in build/ (a menu bar app with no Dock icon), signed ad hoc.
# Usage: scripts/build-app.sh [--install]   (--install copies it to /Applications)
set -eu
cd "$(dirname "$0")/.."

swift build -c release
APP="build/Splash Menu Bar.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/SplashMenuBar "$APP/Contents/MacOS/SplashMenuBar"
# The icon is drawn by the app itself (Icon.swift)
rm -rf build/icons
.build/release/SplashMenuBar --render-icons build/icons >/dev/null
iconutil -c icns build/icons/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>SplashMenuBar</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>local.splash-menubar</string>
    <key>CFBundleName</key><string>Splash Menu Bar</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSAppTransportSecurity</key>
    <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP"
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
    # /Applications: the folder Finder's sidebar shows (admins can write to it without sudo)
    rm -rf "/Applications/Splash Menu Bar.app" "$HOME/Applications/Splash Menu Bar.app"
    cp -R "$APP" /Applications/
    echo "Installed in /Applications/Splash Menu Bar.app"
fi
