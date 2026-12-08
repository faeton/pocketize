#!/bin/zsh
# Notarizes and staples build/Pocketize.app, then writes build/Pocketize-<version>.zip.
#
# The app must already be Developer ID signed (scripts/build-app.sh --release).
# Credentials: a notarytool keychain profile, made once with
# `xcrun notarytool store-credentials <name>`. Its name comes from NOTARY_PROFILE
# in the environment, else from ~/.config/mac-release/env.
set -euo pipefail
cd "${0:A:h}/.."
source scripts/release-config.zsh
load_mac_release_env

APP=build/Pocketize.app
VERSION=$(cat VERSION)
ZIP=build/Pocketize-$VERSION.zip
SUBMIT_ZIP=build/Pocketize-notarize.zip

if [[ -z "${NOTARY_PROFILE:-}" ]]; then
  echo "Set NOTARY_PROFILE to a notarytool keychain profile, or add it to ~/.config/mac-release/env (docs/RELEASING.md)." >&2
  exit 1
fi
AUTH=(--keychain-profile "$NOTARY_PROFILE")
echo "Notary credentials: keychain profile $NOTARY_PROFILE"

# Fail early on the usual rejection reasons.
codesign --verify --strict --deep "$APP"
# Read the signature once: grep -q on a pipe can stop reading early, and under
# pipefail the SIGPIPE that codesign then gets fails the check.
SIGNATURE=$(codesign -dvv "$APP" 2>&1)
AUTHORITY=$(print -r -- "$SIGNATURE" | sed -n '/^Authority=/{p;q;}')
if [[ "$AUTHORITY" != *"Developer ID Application"* ]]; then
  echo "App isn't signed with a Developer ID ($AUTHORITY). Build with scripts/build-app.sh --release." >&2
  exit 1
fi
CODEDIR=$(print -r -- "$SIGNATURE" | sed -n '/^CodeDirectory /{p;q;}')
[[ "$CODEDIR" == *" flags="*"(runtime"* || "$CODEDIR" == *" flags="*",runtime"* ]] || { echo "Hardened runtime is off." >&2; exit 1; }
[[ "$SIGNATURE" == *$'\n'Timestamp=* ]] || { echo "Signature has no secure timestamp." >&2; exit 1; }
# Without APPLE_TEAM_ID, expect the team named in the identity a release would
# sign with, as build-app.sh --release does.
if [[ -z "${APPLE_TEAM_ID:-}" ]]; then
  EXPECTED_ID=$(resolve_sign_identity)
  APPLE_TEAM_ID=$(identity_team "$EXPECTED_ID")
fi
check_team "$APP"

ditto -c -k --keepParent "$APP" "$SUBMIT_ZIP"
echo "Submitting to Apple notary service (usually 1–5 minutes)…"
OUTPUT=$(xcrun notarytool submit "$SUBMIT_ZIP" "${AUTH[@]}" --wait --output-format json)
echo "$OUTPUT"
STATUS=$(echo "$OUTPUT" | /usr/bin/plutil -extract status raw - 2>/dev/null || echo unknown)
if [[ "$STATUS" != "Accepted" ]]; then
  ID=$(echo "$OUTPUT" | /usr/bin/plutil -extract id raw - 2>/dev/null || true)
  [[ -n "$ID" ]] && xcrun notarytool log "$ID" "${AUTH[@]}" || true
  echo "Notarization failed: $STATUS" >&2
  exit 1
fi

xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=2 "$APP"

rm -f "$SUBMIT_ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "Notarized: $ZIP"
