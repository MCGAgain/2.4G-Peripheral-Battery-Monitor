#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="BatteryMonitor"
VERSION="${VERSION:-1.4.10}"
BUNDLE_ID="io.github.batterymonitor.app"
BUILD_DIR="$ROOT_DIR/build"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
DMG_PATH="$DIST_DIR/${APP_NAME}-${VERSION}-arm64.dmg"

cd "$ROOT_DIR"

SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
MIN_OS=27.3
if [[ "${SDK_VERSION%%.*}" -lt 27 ]]; then
    echo "macOS 27.3 SDK or later required" >&2
    exit 1
fi

echo "==> 1. Running unit test suite..."
swift test --sdk "$SDKROOT"

echo "==> 2. Building release arm64 binary..."
flags=(-c release --arch arm64 --sdk "$SDKROOT")
swift build "${flags[@]}"
BIN_PATH="$(swift build "${flags[@]}" --show-bin-path)/${APP_NAME}"
BUILD_INFO=$(xcrun vtool -show-build "$BIN_PATH")
LINKED_SDK=$(awk '$1 == "sdk" { print $2 }' <<< "$BUILD_INFO")
LINKED_MIN=$(awk '$1 == "minos" { print $2 }' <<< "$BUILD_INFO")
if [[ "$LINKED_SDK" != "$SDK_VERSION" || "$LINKED_MIN" != "$MIN_OS" ]]; then
    echo "Unexpected link target: SDK $LINKED_SDK, macOS $LINKED_MIN" >&2
    exit 1
fi

echo "==> 3. Assembling ${APP_NAME}.app bundle..."
mkdir -p "$BUILD_DIR"
APP_BUNDLE="$(mktemp -d "$BUILD_DIR/native.XXXXXXXX")/${APP_NAME}.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
install -m 755 "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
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
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_OS}</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "==> 4. Generating monochrome AppIcon.icns..."
swift "$ROOT_DIR/scripts/generate-icon.swift" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "==> 5. Ad-hoc signing ${APP_NAME}.app..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

if [[ "${PACKAGE_FORMAT:-dmg}" == zip ]]; then
    mkdir -p "$DIST_DIR"
    ZIP_PATH="$DIST_DIR/${APP_NAME}-${VERSION}-arm64.zip"
    ditto -c -k --norsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
    unzip -tq "$ZIP_PATH"
    exit 0
fi

echo "==> 6. Packaging ${DMG_PATH}..."
mkdir -p "$DIST_DIR"
rm -f "$DMG_PATH"

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT
cp -R "$APP_BUNDLE" "$STAGE_DIR/"
ln -s /Applications "$STAGE_DIR/Applications"

for attempt in 1 2 3; do
    if hdiutil create \
        -volname "$APP_NAME" \
        -srcfolder "$STAGE_DIR" \
        -ov \
        -format UDZO \
        "$DMG_PATH"; then
        break
    fi
    if [[ "$attempt" -eq 3 ]]; then
        echo "Error: hdiutil create failed after 3 attempts" >&2
        exit 1
    fi
    echo "hdiutil busy, retrying ($attempt/3)..." >&2
    sleep 2
done

echo "==> Done!"
ls -lh "$DMG_PATH"
