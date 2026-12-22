#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
DIST="$ROOT/dist"
RELEASE="$ROOT/release"
VERSION="2.5.0"
APP_NAME="StageDeck"
APP_DIR="$DIST/${APP_NAME}.app"
BUNDLE_ID="com.selftalkboss.stagedeck"

echo "=== Building ${APP_NAME} v${VERSION} (macOS Universal: arm64 + x86_64) ==="
rm -rf "$DIST" "$RELEASE"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$RELEASE"

# 1. Generate macOS AppIcon (.icns) using system Python + Pillow (fallback if Pillow missing)
ICONSET="$DIST/AppIcon.iconset"
mkdir -p "$ICONSET"
PY_BIN="/usr/bin/python3"
if [ -x "/Volumes/Fri_Disk1/roughcut_v2/venv/bin/python" ]; then
  PY_BIN="/Volumes/Fri_Disk1/roughcut_v2/venv/bin/python"
elif command -v python3 >/dev/null 2>&1; then
  PY_BIN="$(command -v python3)"
fi

if "$PY_BIN" -c "import PIL" >/dev/null 2>&1; then
  "$PY_BIN" - "$ICONSET" <<'PY'
import os, sys
from PIL import Image, ImageDraw

out_dir = sys.argv[1]
img = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
draw = ImageDraw.Draw(img)

# Dark slate rounded background
draw.rounded_rectangle([64, 64, 960, 960], radius=220, fill=(15, 23, 42, 255))
draw.rounded_rectangle([84, 84, 940, 940], radius=200, outline=(56, 189, 248, 120), width=10)

# Top display (Sky Blue)
draw.rounded_rectangle([240, 175, 784, 385], radius=34, fill=(14, 165, 233, 255))
draw.rounded_rectangle([264, 199, 520, 361], radius=18, fill=(255, 255, 255, 70))

# Middle display (Emerald)
draw.rounded_rectangle([240, 425, 784, 635], radius=34, fill=(16, 185, 129, 255))
draw.rounded_rectangle([555, 450, 756, 610], radius=18, fill=(255, 255, 255, 70))

# Bottom dock display (Slate + 4 colorful window cards)
draw.rounded_rectangle([200, 680, 824, 845], radius=30, fill=(30, 41, 59, 255), outline=(167, 139, 250, 220), width=8)
card_colors = [(56, 189, 248, 255), (52, 211, 153, 255), (167, 139, 250, 255), (251, 191, 36, 255)]
x = 232
for col in card_colors:
    draw.rounded_rectangle([x, 710, x + 122, 790], radius=16, fill=col)
    x += 142

for s in [16, 32, 64, 128, 256, 512]:
    img.resize((s, s), Image.LANCZOS).save(os.path.join(out_dir, f"icon_{s}x{s}.png"))
    img.resize((s * 2, s * 2), Image.LANCZOS).save(os.path.join(out_dir, f"icon_{s}x{s}@2x.png"))
PY
  iconutil -c icns "$ICONSET" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
fi
rm -rf "$ICONSET"

# 2. Write Info.plist
cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleName</key><string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAccessibilityUsageDescription</key><string>StageDeck needs Accessibility permission to focus, raise, and organize windows across your displays.</string>
  <key>NSScreenCaptureUsageDescription</key><string>StageDeck needs Screen Recording permission to render live window thumbnails on your control display.</string>
</dict>
</plist>
PLIST

plutil -lint "$APP_DIR/Contents/Info.plist"

# 3. Compile Universal Binary (arm64 + x86_64)
SWIFT_SRCS=(
  "$ROOT/Sources/StageDeckApp.swift"
  "$ROOT/Sources/TranslateEngine.swift"
  "$ROOT/Sources/NotionSyncEngine.swift"
  "$ROOT/Sources/ToolPanelView.swift"
)

echo "Compiling arm64..."
swiftc -O -parse-as-library -target arm64-apple-macos13.0 \
  -framework SwiftUI -framework AppKit -framework CoreGraphics -framework ApplicationServices -framework Carbon -framework AVFoundation \
  "${SWIFT_SRCS[@]}" \
  -o "$DIST/${APP_NAME}_arm64"

echo "Compiling x86_64..."
swiftc -O -parse-as-library -target x86_64-apple-macos13.0 \
  -framework SwiftUI -framework AppKit -framework CoreGraphics -framework ApplicationServices -framework Carbon -framework AVFoundation \
  "${SWIFT_SRCS[@]}" \
  -o "$DIST/${APP_NAME}_x86_64"

lipo -create -output "$APP_DIR/Contents/MacOS/${APP_NAME}" "$DIST/${APP_NAME}_arm64" "$DIST/${APP_NAME}_x86_64"
rm -f "$DIST/${APP_NAME}_arm64" "$DIST/${APP_NAME}_x86_64"

# 4. Ad-hoc codesign with bound Info.plist & stable Bundle ID
codesign --force --sign - --identifier "${BUNDLE_ID}" "$APP_DIR"

# 5. Package GitHub Release ZIP
cp "$ROOT/install.sh" "$DIST/install.sh"
chmod 755 "$DIST/install.sh"

ZIP_PATH="$RELEASE/${APP_NAME}-v${VERSION}-macOS-Universal.zip"
(cd "$DIST" && COPYFILE_DISABLE=1 zip -qry "$ZIP_PATH" "${APP_NAME}.app" install.sh)

echo "=== BUILD COMPLETE ==="
file "$APP_DIR/Contents/MacOS/${APP_NAME}"
ls -lh "$ZIP_PATH"
