#!/bin/bash
# Builds ClaudeOrb.app from the SwiftPM target: compiles release, assembles the
# bundle (binary + resource bundle + Info.plist + icon), and ad-hoc signs it.
# Usage: ./build-app.sh [install]   — pass "install" to copy into /Applications.
set -euo pipefail

cd "$(dirname "$0")"
APP_NAME="Halo"
BUNDLE_ID="com.halo.claudemetrics"
VERSION="1.0.0"
OUT="dist/${APP_NAME}.app"

echo "▸ Compiling (release)…"
# Strip the com.apple.provenance xattrs the system re-adds to generated
# resources; otherwise codesign fails with "resource fork / Finder information".
xattr -cr Sources 2>/dev/null || true
swift build -c release >/dev/null

BIN=".build/release/${APP_NAME}"
RESBUNDLE=".build/release/${APP_NAME}_${APP_NAME}.bundle"

echo "▸ Assembling ${OUT}…"
rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"

cp "$BIN" "$OUT/Contents/MacOS/${APP_NAME}"
# Resource bundle next to the binary so Bundle.module resolves inside the .app.
cp -R "$RESBUNDLE" "$OUT/Contents/Resources/"
# App icon for Finder/Dock/notifications.
cp "Sources/${APP_NAME}/Resources/AppIcon.icns" "$OUT/Contents/Resources/AppIcon.icns"

cat > "$OUT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleExecutable</key><string>${APP_NAME}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
</dict>
</plist>
PLIST

echo "▸ Signing (ad-hoc)…"
xattr -cr "$OUT"
codesign --force --deep --sign - "$OUT" >/dev/null
codesign --verify --verbose=1 "$OUT" 2>&1 | tail -1

SIZE=$(du -sh "$OUT" | cut -f1)
echo "▸ Built ${OUT} (${SIZE})"

if [[ "${1:-}" == "install" ]]; then
  echo "▸ Installing to /Applications…"
  pkill -f "/Applications/${APP_NAME}.app/Contents/MacOS/${APP_NAME}" 2>/dev/null || true
  sleep 1
  rm -rf "/Applications/${APP_NAME}.app"
  ditto "$OUT" "/Applications/${APP_NAME}.app"
  echo "▸ Installed."
fi
