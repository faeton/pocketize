#!/bin/zsh
# Builds build/Pocketize.app. Pass --universal for an arm64 + x86_64 binary.
set -euo pipefail
cd "${0:A:h}/.."

UNIVERSAL=0
[[ "${1:-}" == "--universal" ]] && UNIVERSAL=1

VERSION=$(cat VERSION)
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
APP=build/Pocketize.app

if (( UNIVERSAL )); then
  swift build -c release --arch arm64 --arch x86_64
  BIN_DIR=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)
else
  swift build -c release
  BIN_DIR=$(swift build -c release --show-bin-path)
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Pocketize" "$APP/Contents/MacOS/Pocketize"
cp -R "extras/Optimize for iPhone.workflow" "$APP/Contents/Resources/"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"

# App icon from the 1024px master (re-render it with scripts/make-icon.swift).
ICONSET=$(mktemp -d)/AppIcon.iconset
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "${ICONSET:h}"

# Ad-hoc signature by default. For distribution set SIGN_IDENTITY to a
# "Developer ID Application: …" identity; notarization needs the hardened
# runtime (--options runtime) and a secure timestamp.
IDENTITY="${SIGN_IDENTITY:--}"
SIGN_ARGS=(--force --options runtime --entitlements Resources/Pocketize.entitlements --sign "$IDENTITY")
[[ "$IDENTITY" != "-" ]] && SIGN_ARGS+=(--timestamp)
codesign "${SIGN_ARGS[@]}" "$APP"
codesign --verify --strict --verbose=1 "$APP"
echo "Built $APP ($VERSION build $BUILD)"
