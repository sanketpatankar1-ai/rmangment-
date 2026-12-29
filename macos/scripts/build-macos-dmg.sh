#!/usr/bin/env bash
set -euo pipefail

# Builds OrderRestro.app and packages it as a distributable macOS .dmg.
#
# Usage:
#   ./build-macos-dmg.sh --arch arm64
#   ./build-macos-dmg.sh --arch arm64 --include-embedded-server
#   ./build-macos-dmg.sh --arch x86_64 --include-embedded-server --sign-identity "Developer ID Application: ..."

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SWIFT_PKG="$REPO_ROOT/macos/OrderRestro"
OUT_ROOT="$REPO_ROOT/macos/out"

ARCH="$(uname -m)"
INCLUDE_SERVER=0
SKIP_BUILD=0
SIGN_IDENTITY=""
NOTARIZE_PROFILE=""
VERSION="1.0.27"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch) ARCH="$2"; shift 2 ;;
    --include-embedded-server) INCLUDE_SERVER=1; shift ;;
    --skip-server-build) SKIP_BUILD=1; shift ;;
    --sign-identity) SIGN_IDENTITY="$2"; shift 2 ;;
    --notarize-profile) NOTARIZE_PROFILE="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

case "$ARCH" in
  arm64|aarch64)
    ARCH="arm64"
    DMG_NAME="OrderRestro-macOS-AppleSilicon.dmg"
    ;;
  x86_64|amd64)
    ARCH="x86_64"
    DMG_NAME="OrderRestro-macOS-Intel.dmg"
    ;;
  *)
    echo "Unsupported arch: $ARCH (expected arm64 or x86_64)" >&2
    exit 1
    ;;
esac

APP_NAME="OrderRestro"
APP_BUNDLE="$OUT_ROOT/$ARCH/${APP_NAME}.app"
DMG_STAGE="$OUT_ROOT/$ARCH/dmg-stage"
DMG_OUT="$OUT_ROOT/${DMG_NAME}"

rm -rf "$APP_BUNDLE" "$DMG_STAGE" "$DMG_OUT"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "== Building OrderRestro macOS ($ARCH) =="
mkdir -p /tmp/clang-cache /tmp/swift-cache
TMPDIR=/tmp HOME=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-cache \
swiftc -parse-as-library -O -target "${ARCH}-apple-macosx13.0" \
  -module-cache-path /tmp/swift-cache \
  -framework AppKit -framework SwiftUI -framework WebKit -framework Network \
  "$SWIFT_PKG/Sources/OrderRestro/"*.swift \
  -o "$APP_BUNDLE/Contents/MacOS/OrderRestro"
chmod +x "$APP_BUNDLE/Contents/MacOS/OrderRestro"

# Generate AppIcon.icns from apps/web/public/logo.png if sips/iconutil are available
LOGO_PNG="$REPO_ROOT/apps/web/public/logo.png"
if [[ -f "$LOGO_PNG" ]] && command -v sips >/dev/null 2>&1 && command -v iconutil >/dev/null 2>&1; then
  ICONSET_DIR="$OUT_ROOT/$ARCH/AppIcon.iconset"
  rm -rf "$ICONSET_DIR"
  mkdir -p "$ICONSET_DIR"
  for size in 16 32 128 256 512; do
    sips -s format png -z "$size" "$size" "$LOGO_PNG" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
    dbl=$((size * 2))
    sips -s format png -z "$dbl" "$dbl" "$LOGO_PNG" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns" || true
  rm -rf "$ICONSET_DIR"
fi

# Write Info.plist
cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>OrderRestro</string>
    <key>CFBundleExecutable</key>
    <string>OrderRestro</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.nodedr.orderrestro</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>OrderRestro</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>OrderRestro connects to your restaurant's local server and lets tablets and POS terminals on the same Wi-Fi connect to this Mac.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
</dict>
</plist>
EOF

# Optionally stage embedded server into Contents/Resources/server
if [[ "$INCLUDE_SERVER" -eq 1 ]]; then
  STAGE_ARGS=(--arch "$ARCH" --out "$APP_BUNDLE/Contents/Resources/server")
  if [[ "$SKIP_BUILD" -eq 1 ]]; then
    STAGE_ARGS+=(--skip-build)
  fi
  "$SCRIPT_DIR/stage-server-assets.sh" "${STAGE_ARGS[@]}"
fi

# Code signing
xattr -cr "$APP_BUNDLE"
ENTITLEMENTS="$SWIFT_PKG/OrderRestro.entitlements"
if [[ -n "$SIGN_IDENTITY" ]]; then
  echo "-- Signing with Developer ID: $SIGN_IDENTITY"
  # Sign nested Mach-O binaries/dylibs first for Hardened Runtime & notarization
  if [[ -d "$APP_BUNDLE/Contents/Resources/server" ]]; then
    find "$APP_BUNDLE/Contents/Resources/server" -type f \( -perm +111 -o -name "*.dylib" -o -name "*.so" -o -name "*.node" \) | while read -r bin; do
      if file "$bin" | grep -q "Mach-O"; then
        codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$bin"
      fi
    done
  fi
  codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
  echo "-- Ad-hoc signing $APP_BUNDLE"
  codesign --force --deep --sign - "$APP_BUNDLE"
fi

# Create DMG
mkdir -p "$DMG_STAGE"
cp -R "$APP_BUNDLE" "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"

echo "-- Creating DMG: $DMG_OUT"
hdiutil create -volname "OrderRestro" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_OUT"
rm -rf "$DMG_STAGE"

if [[ -n "$SIGN_IDENTITY" ]]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_OUT"
fi

if [[ -n "$NOTARIZE_PROFILE" ]]; then
  echo "-- Submitting DMG for notarization (profile: $NOTARIZE_PROFILE)"
  xcrun notarytool submit "$DMG_OUT" --keychain-profile "$NOTARIZE_PROFILE" --wait
  xcrun stapler staple "$DMG_OUT"
fi

echo "== Built: $DMG_OUT =="
ls -lh "$DMG_OUT"
