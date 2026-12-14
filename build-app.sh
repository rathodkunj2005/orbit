#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
BUILD_DIR="${ORBIT_BUILD_DIR:-.build}"
OUTPUT_DIR="${ORBIT_OUTPUT_DIR:-..}"
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
swift build --scratch-path "$BUILD_DIR" -c release
STAGING=$(mktemp -d "${TMPDIR:-/tmp}/orbit-build.XXXXXX")
trap 'rm -rf "$STAGING"' EXIT
APP="$STAGING/Orbit.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD_DIR/release/Orbit" "$APP/Contents/MacOS/Orbit"
ICONSET="$BUILD_DIR/Orbit.iconset"
mkdir -p "$ICONSET"
swift scripts/make-icon.swift "$BUILD_DIR/Orbit-icon.png"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$BUILD_DIR/Orbit-icon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$BUILD_DIR/Orbit-icon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Orbit.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Orbit</string>
<key>CFBundleDisplayName</key><string>Orbit</string>
<key>CFBundleIdentifier</key><string>dev.kunj.orbit</string>
<key>CFBundleExecutable</key><string>Orbit</string>
<key>CFBundleIconFile</key><string>Orbit</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.4.0</string>
<key>CFBundleVersion</key><string>5</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
/usr/bin/xattr -cr "$APP"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
/usr/bin/ditto -c -k --norsrc --keepParent "$APP" "$OUTPUT_DIR/Orbit-macOS.zip"
/usr/bin/ditto --norsrc "$APP" "$OUTPUT_DIR/Orbit.app"
(cd "$OUTPUT_DIR" && shasum -a 256 Orbit-macOS.zip > SHA256SUMS.txt)
echo "Built $OUTPUT_DIR/Orbit-macOS.zip and $OUTPUT_DIR/Orbit.app"
