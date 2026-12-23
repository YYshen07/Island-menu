#!/bin/sh
# Build a release binary and wrap it in build/Island Menu.app.
# Signs with a Developer ID Application certificate when one is in the keychain (override with
# SIGN_IDENTITY), otherwise ad-hoc.
set -eu
cd "$(dirname "$0")/.."
# Live Activities need the macOS 27.3 SDK; use the Xcode beta when it is installed side by side.
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode-beta.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer
fi
swift build -c release
# Build the bundled iphone-mirror-mcp helper from a neutral scratch path so host paths never leak.
MIRROR_SRC="refs/iphone-mirror-mcp"
MIRROR_SCRATCH="/tmp/islandmenu-mirror-build"
if [ ! -f "$MIRROR_SRC/Package.swift" ]; then
    mkdir -p refs
    git clone --depth 1 https://github.com/orshih6/iphone-mirror-mcp.git "$MIRROR_SRC"
fi
python3 scripts/patch_iphone_mirror.py "$MIRROR_SRC"
swift build -c release --package-path "$MIRROR_SRC" --scratch-path "$MIRROR_SCRATCH" --product iphone-mirror \
    -Xswiftc -file-prefix-map -Xswiftc "$PWD=." \
    -Xswiftc -file-prefix-map -Xswiftc "$HOME=." \
    -Xswiftc -file-prefix-map -Xswiftc "$MIRROR_SCRATCH=." \
    -Xcc -ffile-prefix-map="$PWD=." \
    -Xcc -ffile-prefix-map="$HOME=." \
    -Xcc -ffile-prefix-map="$MIRROR_SCRATCH=."
# The widget extension (the Live Activity's views) is an Xcode target; everything else is SwiftPM.
xcodegen generate --quiet --spec Widgets/project.yml
xcodebuild -quiet -project Widgets/IslandMenuWidgets.xcodeproj -target IslandMenuWidgets -configuration Release SYMROOT=build build 2>/dev/null
APP="build/Island Menu.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/IslandMenu "$APP/Contents/MacOS/IslandMenu"
cp .build/release/IslandMenuHelper "$APP/Contents/MacOS/IslandMenuHelper"
cp "$MIRROR_SCRATCH/release/iphone-mirror" "$APP/Contents/MacOS/iphone-mirror-mcp"
mkdir -p "$APP/Contents/Library/LaunchDaemons"
cp Resources/dev.yan.islandmenu.helper.plist "$APP/Contents/Library/LaunchDaemons/"
cp Resources/Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
# One model per body; the app picks the one matching the Mac it runs on.
for model in macbook-pro-14 macbook-pro-14-notch macbook-pro-16-notch macbook-air-13 macbook-air-15; do
    cp "assets/model/$model.usdz" "$APP/Contents/Resources/"
done
cp assets/icon/AppIcon.icns "$APP/Contents/Resources/"
if [ -f "$MIRROR_SRC/LICENSE" ]; then
    cp "$MIRROR_SRC/LICENSE" "$APP/Contents/Resources/iphone-mirror-mcp-LICENSE.txt"
fi
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
mkdir -p "$APP/Contents/PlugIns"
cp -R Widgets/build/Release/IslandMenuWidgets.appex "$APP/Contents/PlugIns/"
WIDGETS="$APP/Contents/PlugIns/IslandMenuWidgets.appex"
WIDGETS_BIN="$WIDGETS/Contents/MacOS/IslandMenuWidgets"
HELPER="$APP/Contents/MacOS/IslandMenuHelper"
MIRROR_BIN="$APP/Contents/MacOS/iphone-mirror-mcp"
MAIN_BIN="$APP/Contents/MacOS/IslandMenu"
# Strip local build debug symbols so host paths never leak into distributed binaries.
xcrun strip -S "$MAIN_BIN" "$HELPER" "$MIRROR_BIN" "$WIDGETS_BIN"
for bin in "$MAIN_BIN" "$HELPER" "$MIRROR_BIN" "$WIDGETS_BIN"; do
    if strings "$bin" | grep -E "/Users/|APP设计与开发" >/dev/null 2>&1; then
        echo "ERROR: private build path found in $bin" >&2
        exit 1
    fi
done
# Nested code is signed first (the helper with its own identifier, the widget extension with its
# sandbox entitlement); the app's signature then seals them.
if [ -n "$IDENTITY" ]; then
    codesign --force --options runtime --timestamp --identifier dev.yan.islandmenu.helper --sign "$IDENTITY" "$HELPER"
    codesign --force --options runtime --timestamp --identifier dev.yan.islandmenu.iphone-mirror-mcp --sign "$IDENTITY" "$MIRROR_BIN"
    codesign --force --options runtime --timestamp --entitlements Widgets/Widgets.entitlements --sign "$IDENTITY" "$WIDGETS"
    codesign --force --options runtime --timestamp --entitlements Resources/IslandMenu.entitlements --sign "$IDENTITY" "$APP"
else
    codesign --force --identifier dev.yan.islandmenu.helper --sign - "$HELPER"
    codesign --force --identifier dev.yan.islandmenu.iphone-mirror-mcp --sign - "$MIRROR_BIN"
    codesign --force --entitlements Widgets/Widgets.entitlements --sign - "$WIDGETS"
    codesign --force --entitlements Resources/IslandMenu.entitlements --sign - "$APP"
fi
echo "$APP"
