#!/bin/zsh
# Builds build/Pocketize.app, ad-hoc signed.
#   --universal  arm64 + x86_64 binary
#   --release    sign with a Developer ID instead: the identity comes from
#                SIGN_IDENTITY, CODESIGN_IDENTITY or APPLE_TEAM_ID, which may be
#                set in ~/.config/mac-release/env (see scripts/release-config.zsh)
set -euo pipefail
cd "${0:A:h}/.."

UNIVERSAL=0
RELEASE=0
for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=1 ;;
    --release) RELEASE=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

# Resolve before the slow build, so a missing or ambiguous identity fails fast.
IDENTITY=-
if (( RELEASE )); then
  # A release must be exactly a commit, so it can be published from that commit.
  [[ -z "$(git status --porcelain)" ]] || { echo "Commit or stash your changes before a release build." >&2; exit 1; }
  source scripts/release-config.zsh
  load_mac_release_env
  IDENTITY=$(resolve_sign_identity)
  # Without APPLE_TEAM_ID, still check the team that the identity's name gives.
  [[ -n "${APPLE_TEAM_ID:-}" ]] || APPLE_TEAM_ID=$(identity_team "$IDENTITY")
  echo "Signing with $IDENTITY (team ${APPLE_TEAM_ID:-unknown})"
elif [[ -n "${SIGN_IDENTITY:-}" ]]; then
  echo "Note: SIGN_IDENTITY is ignored without --release; this build is ad-hoc signed." >&2
fi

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
# The commit it was built from, so `make publish` can tell a stale zip from HEAD.
COMMIT=$(git rev-parse HEAD 2>/dev/null || true)
[[ -z "$COMMIT" ]] || /usr/bin/plutil -insert PocketizeCommit -string "$COMMIT" "$APP/Contents/Info.plist"

# App icon from the 1024px master (re-render it with scripts/make-icon.swift).
ICONSET=$(mktemp -d)/AppIcon.iconset
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "${ICONSET:h}"

# Ad-hoc signature unless --release. Notarization needs the hardened runtime
# (--options runtime) and a secure timestamp.
SIGN_ARGS=(--force --options runtime --entitlements Resources/Pocketize.entitlements --sign "$IDENTITY")
[[ "$IDENTITY" != "-" ]] && SIGN_ARGS+=(--timestamp)
codesign "${SIGN_ARGS[@]}" "$APP"
codesign --verify --strict --verbose=1 "$APP"
if (( RELEASE )); then check_team "$APP"; fi
echo "Built $APP ($VERSION build $BUILD)"
