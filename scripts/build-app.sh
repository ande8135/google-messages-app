#!/usr/bin/env bash
# Builds Relay.app (Apple Silicon, release) and optionally installs it.
#
#   ./scripts/build-app.sh             # -> dist/Relay.app
#   ./scripts/build-app.sh --install   # also copies to /Applications and opens it
#   ./scripts/build-app.sh --universal # arm64 + x86_64
#   ./scripts/build-app.sh --dmg       # also packages dist/Relay-<version>.dmg
set -euo pipefail

cd "$(dirname "$0")/.."
APP_NAME="Relay"
BUNDLE_ID="${RELAY_BUNDLE_ID:-app.relay.messages}"
VERSION="${RELAY_VERSION:-1.0.0}"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
INSTALL=0
DMG=0
ARCHS=(--arch arm64)

for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    --dmg) DMG=1 ;;
    --universal) ARCHS=(--arch arm64 --arch x86_64) ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

echo "▸ Compiling (release, ${ARCHS[*]})"
swift build -c release "${ARCHS[@]}"
BIN_DIR="$(swift build -c release "${ARCHS[@]}" --show-bin-path 2>/dev/null)"

APP="dist/${APP_NAME}.app"
echo "▸ Assembling ${APP}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp Resources/bridge.js Resources/page-shim.js Resources/theme.css "$APP/Contents/Resources/"
sed -e "s/__BUNDLE_ID__/$BUNDLE_ID/" -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" \
  Resources/Info.plist > "$APP/Contents/Info.plist"

echo "▸ Building icon"
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z $size $size Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

echo "▸ Signing (ad hoc)"
# Hardened runtime. Set SIGN_IDENTITY (e.g. a self-signed "Relay Dev" certificate from Keychain Access)
# so the signature stays the same across rebuilds; macOS then keeps notification permission and login item.
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" --timestamp=none "$APP"

echo "✓ Built $APP"

if [[ $DMG == 1 ]]; then
  DMG_PATH="dist/${APP_NAME}-${VERSION}.dmg"
  STAGING="$(mktemp -d)"
  cp -R "$APP" "$STAGING/"
  ln -s /Applications "$STAGING/Applications" # the drag-to-install target
  hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -ov -format UDZO "$DMG_PATH" >/dev/null
  rm -rf "$STAGING"
  echo "✓ Packaged $DMG_PATH"
fi

if [[ $INSTALL == 1 ]]; then
  osascript -e "quit app \"$APP_NAME\"" >/dev/null 2>&1 || true
  rm -rf "/Applications/${APP_NAME}.app"
  cp -R "$APP" /Applications/
  echo "✓ Installed /Applications/${APP_NAME}.app"
  open "/Applications/${APP_NAME}.app"
fi
