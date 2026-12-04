#!/bin/bash
# Builds Beemr.app from the Swift package.
#   ./scripts/build-app.sh          build into ./build/Beemr.app
#   ./scripts/build-app.sh --zip    also make build/Beemr.zip to send to the team
#   ./scripts/build-app.sh --open   build and launch
set -euo pipefail
cd "$(dirname "$0")/.."

APP=build/Beemr.app
VERSION="${VERSION:-0.6.0}"

echo "Compiling (release)…"
swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/Beemr"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Beemr"

if [ -f Config/google-client.json ]; then
  cp Config/google-client.json "$APP/Contents/Resources/google-client.json"
  echo "Bundled Google sign-in config."
else
  echo "warning: Config/google-client.json not found. The app will show a setup screen." >&2
fi
if [ -f Config/dropbox-client.json ]; then
  cp Config/dropbox-client.json "$APP/Contents/Resources/dropbox-client.json"
  echo "Bundled Dropbox app key."
fi
# App icon: build an .icns from Config/AppIcon.png (1024x1024) with the macOS tools.
if [ -f Config/AppIcon.png ]; then
  ICONSET="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for size in 16 32 128 256 512; do
    sips -z $size $size Config/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size*2)) $((size*2)) Config/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Beemr</string>
  <key>CFBundleDisplayName</key><string>Beemr</string>
  <key>CFBundleIdentifier</key><string>app.beemr.uploader</string>
  <key>CFBundleExecutable</key><string>Beemr</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSRemovableVolumesUsageDescription</key><string>Beemr reads the folder you choose on your external drive so it can upload it.</string>
</dict>
</plist>
PLIST

# Sign with a stable local identity (made by scripts/make-signing-cert.sh) so
# Keychain keeps trusting Beemr across rebuilds; an ad-hoc signature changes
# every build, which makes macOS ask for your password again. For wide
# distribution, sign with a Developer ID and notarize instead (see SETUP.md).
SIGN_ID="${SIGN_ID:-Beemr Local Signing}"
if security find-certificate -c "$SIGN_ID" >/dev/null 2>&1; then
  codesign --force --deep --sign "$SIGN_ID" "$APP"
else
  echo "note: \"$SIGN_ID\" not found (run scripts/make-signing-cert.sh). Signing ad-hoc." >&2
  codesign --force --deep --sign - "$APP"
fi
echo "Built $APP"

for arg in "$@"; do
  case "$arg" in
    --zip) (cd build && rm -f Beemr.zip && ditto -c -k --keepParent Beemr.app Beemr.zip) && echo "Made build/Beemr.zip" ;;
    --open) open "$APP" ;;
  esac
done
