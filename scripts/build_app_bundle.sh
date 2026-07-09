#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

BIN_DIR="$(swift build -c release --show-bin-path)"
swift build -c release

APP_DIR="$ROOT_DIR/.build/Everby.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_DIR/Everby" "$MACOS_DIR/Everby"
if [[ -d "$ROOT_DIR/Resources" ]]; then
    ditto "$ROOT_DIR/Resources" "$RESOURCES_DIR"
fi

# Generate the .icns app icon from the logo so Finder, notifications, and the DMG
# show the real brand mark instead of the generic executable icon.
LOGO="$ROOT_DIR/Resources/EverbyLogo.png"
if [[ -f "$LOGO" ]]; then
    ICON_TMP="$(mktemp -d)"
    ICONSET_DIR="$ICON_TMP/Everby.iconset"
    mkdir -p "$ICONSET_DIR"

    # macOS app icons keep the artwork inside an 824x824 box on the 1024 canvas;
    # a full-bleed logo looks oversized next to other Dock icons. Pad it here so
    # the source logo file can stay full-bleed for in-app use.
    PADDED_LOGO="$ICON_TMP/EverbyLogoPadded.png"
    cat > "$ICON_TMP/pad_icon.swift" <<'SWIFT'
import AppKit

let input = CommandLine.arguments[1]
let output = CommandLine.arguments[2]
guard let source = NSImage(contentsOfFile: input) else {
    fatalError("Could not read logo at \(input)")
}
let canvas = 1024
let content = 824
let inset = (canvas - content) / 2
guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: canvas, pixelsHigh: canvas,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
) else {
    fatalError("Could not create bitmap")
}
rep.size = NSSize(width: canvas, height: canvas)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high
source.draw(
    in: NSRect(x: inset, y: inset, width: content, height: content),
    from: .zero, operation: .sourceOver, fraction: 1.0
)
NSGraphicsContext.restoreGraphicsState()
guard let png = rep.representation(using: .png, properties: [:]) else {
    fatalError("Could not encode PNG")
}
try png.write(to: URL(fileURLWithPath: output))
SWIFT
    swift "$ICON_TMP/pad_icon.swift" "$LOGO" "$PADDED_LOGO"

    for size in 16 32 128 256 512; do
        sips -z "$size" "$size" "$PADDED_LOGO" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
        double=$((size * 2))
        sips -z "$double" "$double" "$PADDED_LOGO" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/Everby.icns"
    rm -rf "$ICON_TMP"
fi

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>Everby</string>
    <key>CFBundleIdentifier</key>
    <string>com.sathwik.everby</string>
    <key>CFBundleName</key>
    <string>Everby</string>
    <key>CFBundleDisplayName</key>
    <string>Everby</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleIconFile</key>
    <string>Everby</string>
    <key>NSUserNotificationAlertStyle</key>
    <string>banner</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Everby uses the microphone so you can dictate messages instead of typing them.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Everby transcribes your voice on this Mac so you can speak your check-ins.</string>
</dict>
</plist>
PLIST

if command -v codesign >/dev/null 2>&1; then
    codesign --force --deep --sign - "$APP_DIR"
fi

echo "Built $APP_DIR"
