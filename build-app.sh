#!/bin/bash
# Builds Halo.app from the SwiftPM target: compiles release, assembles the
# bundle (binary + resource bundle + Info.plist + icon), and ad-hoc signs it.
# Usage: ./build-app.sh [install]   — pass "install" to copy into /Applications
#        and relaunch. Without it, the signed app is left in dist/.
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

echo "▸ Signing…"
# dist/ sits under a file provider (iCloud/Drive) that RE-STAMPS
# com.apple.FinderInfo / fileprovider xattrs the instant a file is created
# there. codesign rejects them ("resource fork / Finder information") and they
# can't be stripped in place. So clone the bundle to a temp dir OUTSIDE the file
# provider, drop all xattrs (ditto --noextattr) and sign THERE.
SIGNED="${TMPDIR:-/tmp}/${APP_NAME}-signed.app"
rm -rf "$SIGNED"
ditto --noextattr --noqtn "$OUT" "$SIGNED"
# Belt-and-suspenders: $SIGNED is outside the file provider, so `xattr -cr`
# actually sticks here (unlike dist/). Guarantees no Finder-info / resource-fork
# detritus survives to codesign, which rejects it hard ("…detritus not allowed").
xattr -cr "$SIGNED" 2>/dev/null || true
# Prefer a STABLE identity: the keychain ties "always allow" to the signer, and
# an ad-hoc signature changes on every build → the permission dialog returns
# after each reinstall. Override with HALO_SIGN_ID; falls back to ad-hoc ("-").
SIGN_ID="${HALO_SIGN_ID:-}"
if [[ -z "$SIGN_ID" ]]; then
  IDS=$(security find-identity -v -p codesigning 2>/dev/null)
  # Developer ID first (long-lived), then Apple Development (yearly).
  SIGN_ID=$(awk -F'"' '/Developer ID Application/{print $2; exit}' <<<"$IDS")
  [[ -z "$SIGN_ID" ]] && SIGN_ID=$(awk -F'"' '/Apple Development/{print $2; exit}' <<<"$IDS")
fi
SIGN_ID="${SIGN_ID:--}"
[[ "$SIGN_ID" == "-" ]] && echo "  (ad-hoc signature — no identity found)" || echo "  signing as: $SIGN_ID"
codesign --force --deep --sign "$SIGN_ID" "$SIGNED" >/dev/null
codesign --verify --verbose=1 "$SIGNED" 2>&1 | tail -1

# Put the SIGNED bundle back in dist/ — the seal is already computed, so the
# xattrs the file provider re-adds afterwards don't break it. Previously dist/
# held the unsigned copy and the signed one only lived in $TMPDIR.
rm -rf "$OUT"
ditto "$SIGNED" "$OUT"

SIZE=$(du -sh "$SIGNED" | cut -f1)
echo "▸ Built ${OUT} (${SIZE}, signed)"

if [[ "${1:-}" == "install" ]]; then
  DEST="/Applications/${APP_NAME}.app"
  echo "▸ Installing to ${DEST}…"
  # Stop any running copy (installed, dist/, or .build) and wait for it to exit.
  pkill -x "${APP_NAME}" 2>/dev/null || true
  for _ in $(seq 1 20); do pgrep -x "${APP_NAME}" >/dev/null || break; sleep 0.25; done
  # Stage next to the destination, then swap — a failed copy never leaves
  # /Applications without an app.
  rm -rf "${DEST}.new"
  ditto "$SIGNED" "${DEST}.new"
  rm -rf "$DEST"
  mv "${DEST}.new" "$DEST"
  echo "▸ Installed. Relaunching…"
  open "$DEST"
fi
