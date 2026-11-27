#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="NotchFlow"
APP_BUNDLE="$PROJECT_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Building $APP_NAME (release)..."
cd "$PROJECT_DIR"
export TMPDIR=/tmp
export CLANG_MODULE_CACHE_PATH=/tmp/clang-mod-cache
swift build -c release \
    --disable-sandbox \
    --cache-path /tmp/swiftpm-cache \
    --scratch-path "$PROJECT_DIR/.build" \
    -Xswiftc -module-cache-path -Xswiftc /tmp/swift-mod-cache

BIN_PATH="$(swift build -c release --disable-sandbox --cache-path /tmp/swiftpm-cache --scratch-path "$PROJECT_DIR/.build" --show-bin-path)/$APP_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: Built binary not found at $BIN_PATH"
    exit 1
fi

echo "==> Packaging $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

if [[ -d "$PROJECT_DIR/integrations" ]]; then
    chmod +x "$PROJECT_DIR/integrations/"*.sh 2>/dev/null || true
    cp -R "$PROJECT_DIR/integrations" "$RESOURCES_DIR/integrations"
fi

# Generate AppIcon.icns directly via Swift CoreGraphics (no external sips/iconutil needed)
if swift -module-cache-path /tmp/swift-mod-cache - "$RESOURCES_DIR/AppIcon.icns" << 'ICON_SWIFT'
import AppKit
import Foundation

let outPath = CommandLine.arguments[1]

func renderIconPNG(size: Int) -> Data? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let s = CGFloat(size)
    let scale = s / 1024.0
    let pad = 44.0 * scale
    let rect = NSRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let bgPath = NSBezierPath(roundedRect: rect, xRadius: 210 * scale, yRadius: 210 * scale)
    let grad = NSGradient(colors: [
        NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.14, alpha: 1.0),
        NSColor(calibratedRed: 0.02, green: 0.02, blue: 0.03, alpha: 1.0)
    ])!
    grad.draw(in: bgPath, angle: -90)

    NSColor(white: 1.0, alpha: 0.14).setStroke()
    bgPath.lineWidth = max(1.0, 8.0 * scale)
    bgPath.stroke()

    let notchRect = NSRect(x: 242 * scale, y: 740 * scale, width: 540 * scale, height: 240 * scale)
    let notchPath = NSBezierPath(roundedRect: notchRect, xRadius: 68 * scale, yRadius: 68 * scale)
    NSColor.black.setFill()
    notchPath.fill()
    NSColor(white: 1.0, alpha: 0.22).setStroke()
    notchPath.lineWidth = max(1.0, 5.0 * scale)
    notchPath.stroke()

    let barHeights: [CGFloat] = [130, 250, 340, 210, 290, 160]
    let barColors: [NSColor] = [
        NSColor(calibratedRed: 0.36, green: 0.72, blue: 1.0, alpha: 1),
        NSColor(calibratedRed: 0.52, green: 0.65, blue: 1.0, alpha: 1),
        NSColor(calibratedRed: 0.25, green: 0.87, blue: 0.56, alpha: 1),
        NSColor(calibratedRed: 0.25, green: 0.87, blue: 0.56, alpha: 1),
        NSColor(calibratedRed: 1.0, green: 0.65, blue: 0.25, alpha: 1),
        NSColor(calibratedRed: 1.0, green: 0.48, blue: 0.28, alpha: 1)
    ]
    let barW = 44 * scale
    let gap = 28 * scale
    let totalW = CGFloat(barHeights.count) * barW + CGFloat(barHeights.count - 1) * gap
    let startX = (s - totalW) / 2.0
    for (idx, hRaw) in barHeights.enumerated() {
        let h = hRaw * scale
        let x = startX + CGFloat(idx) * (barW + gap)
        let y = 390 * scale - h / 2.0
        let bar = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: barW, height: h), xRadius: barW / 2, yRadius: barW / 2)
        barColors[idx].setFill()
        bar.fill()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let entries: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024)
]

var bodyData = Data()
for (osType, px) in entries {
    guard let png = renderIconPNG(size: px) else { continue }
    bodyData.append(contentsOf: osType.utf8)
    var chunkLen = UInt32(8 + png.count).bigEndian
    withUnsafeBytes(of: &chunkLen) { bodyData.append(contentsOf: $0) }
    bodyData.append(png)
}

var icnsData = Data("icns".utf8)
var totalLen = UInt32(8 + bodyData.count).bigEndian
withUnsafeBytes(of: &totalLen) { icnsData.append(contentsOf: $0) }
icnsData.append(bodyData)
try icnsData.write(to: URL(fileURLWithPath: outPath))
ICON_SWIFT
then
    echo "==> Generated $RESOURCES_DIR/AppIcon.icns"
fi

cat > "$CONTENTS_DIR/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>NotchFlow</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.notchflow.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>NotchFlow</string>
    <key>CFBundleDisplayName</key>
    <string>NotchFlow</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.2</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAudioCaptureUsageDescription</key>
    <string>NotchFlow 需要系统音频访问权限，以便在刘海面板中单独调节各个正在发声软件的音量。</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>NotchFlow 需要自动化权限以读取 Apple Music / Spotify 正在播放的曲目信息并控制播放。</string>
</dict>
</plist>
PLIST

plutil -lint "$CONTENTS_DIR/Info.plist"

if codesign --force --deep --sign - "$APP_BUNDLE" 2>/dev/null; then
    echo "==> Ad-hoc signed $APP_BUNDLE"
else
    echo "==> Note: codesign skipped or restricted in current environment (non-fatal)"
fi

echo "==> Done: $APP_BUNDLE"
