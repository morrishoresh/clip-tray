#!/bin/bash
# Builds build/ClipTray.app. Pass "install" to also copy it to /Applications.
set -euo pipefail
cd "$(dirname "$0")"

APP=build/ClipTray.app
SWIFT_FLAGS=(-O -swift-version 5 -target "$(uname -m)-apple-macos13.0")

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc "${SWIFT_FLAGS[@]}" Tools/IconRenderer/main.swift -o build/icon-renderer
build/icon-renderer build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

swiftc "${SWIFT_FLAGS[@]}" Sources/ClipTray/*.swift -o "$APP/Contents/MacOS/ClipTray"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
    pkill -x ClipTray || true
    rm -rf /Applications/ClipTray.app
    cp -R "$APP" /Applications/
    echo "Installed /Applications/ClipTray.app"
fi
