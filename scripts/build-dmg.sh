#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="BatteryMonitor"
VERSION="${VERSION:-1.4.0}"
BUNDLE_ID="io.github.batterymonitor.app"
BUILD_DIR="$ROOT_DIR/build"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
DMG_PATH="$DIST_DIR/${APP_NAME}-${VERSION}-arm64.dmg"

cd "$ROOT_DIR"

echo "==> 1. Running unit test suite..."
swift test

echo "==> 2. Building release arm64 binary..."
swift build -c release --arch arm64
BIN_PATH="$(swift build -c release --arch arm64 --show-bin-path)/${APP_NAME}"
if [[ ! -x "$BIN_PATH" ]]; then
    echo "Error: release binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> 3. Assembling ${APP_NAME}.app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
chmod +x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

SDK_VERSION="$(xcrun --show-sdk-version)"
echo "    Stamping Mach-O LC_BUILD_VERSION minos=13.0, sdk=${SDK_VERSION} via vtool (enables macOS 26+ Liquid Glass controls)"
xcrun vtool -set-build-version macos 13.0 "${SDK_VERSION}" -replace \
    -output "$APP_BUNDLE/Contents/MacOS/${APP_NAME}" \
    "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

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
    <string>13.0</string>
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
