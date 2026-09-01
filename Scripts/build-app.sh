#!/bin/bash
set -e

# Build RazerControl.app bundle from SPM project
# Usage: ./Scripts/build-app.sh [release|debug]

CONFIG="${1:-release}"
APP_NAME="RazerControl"
BUNDLE_ID="com.razercontrol.app"
VERSION="0.1.0"
BUILD_DIR=".build/${CONFIG}"
APP_DIR="dist/${APP_NAME}.app"

echo "=== Building RazerControl ($CONFIG) ==="

# Build
if [ "$CONFIG" = "release" ]; then
    swift build -c release 2>&1
    BINARY=".build/release/${APP_NAME}"
else
    swift build 2>&1
    BINARY=".build/debug/${APP_NAME}"
fi

# Determine architecture
ARCH=$(uname -m)
if [ "$ARCH" = "x86_64" ]; then
    BINARY=".build/${ARCH}-apple-macosx/${CONFIG}/${APP_NAME}"
fi

echo "Binary: $BINARY"

# Create app bundle structure
echo "=== Creating app bundle ==="
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

# Copy binary
cp "$BINARY" "$APP_DIR/Contents/MacOS/${APP_NAME}"

# App icon: build an .icns from Resources/AppIcon.png when present
ICON_SRC="Resources/AppIcon.png"
if [ -f "$ICON_SRC" ]; then
    ICONSET="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "$ICONSET"

    # Crop to a centred square first, so a non-square source is not stretched
    SIDE=$(sips -g pixelWidth -g pixelHeight "$ICON_SRC" | awk '/pixel/ {print $2}' | sort -n | head -1)
    SQUARE="$ICONSET/../square.png"
    sips -c $SIDE $SIDE "$ICON_SRC" --out "$SQUARE" > /dev/null

    for SIZE in 16 32 128 256 512; do
        sips -z $SIZE $SIZE "$SQUARE" --out "$ICONSET/icon_${SIZE}x${SIZE}.png" > /dev/null
        sips -z $((SIZE * 2)) $((SIZE * 2)) "$SQUARE" --out "$ICONSET/icon_${SIZE}x${SIZE}@2x.png" > /dev/null
    done
    iconutil -c icns "$ICONSET" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
    echo "Icon: AppIcon.icns"
fi

# Create Info.plist
cat > "$APP_DIR/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2024 RazerControl Contributors. GPLv2.</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
</dict>
</plist>
PLIST

# Ad-hoc sign
echo "=== Signing ==="
# Sign with a stable identity if one exists. Ad-hoc signatures change identity on
# every build, so macOS drops the Accessibility/Input Monitoring grants each time.
SIGN_ID="${SIGN_ID:-RazerControl Dev}"
security find-identity -v -p codesigning | grep -q "$SIGN_ID" || SIGN_ID="-"
echo "Identity: $SIGN_ID"
codesign --force --deep --sign "$SIGN_ID" "$APP_DIR"

echo "=== Done ==="
echo "App bundle: $APP_DIR"
echo "Size: $(du -sh "$APP_DIR" | cut -f1)"
