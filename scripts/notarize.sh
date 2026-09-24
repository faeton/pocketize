#!/bin/zsh
# Notarizes and staples build/Pocketize.app, then writes build/Pocketize-<version>.zip.
#
# The app must already be signed with a Developer ID (make app SIGN_IDENTITY=…).
# Credentials, either:
#   NOTARY_PROFILE=<name>   a keychain profile made once with
#                           `xcrun notarytool store-credentials <name>`
# or an App Store Connect API key (what CI uses):
#   NOTARY_KEY=<path to AuthKey_XXXX.p8> NOTARY_KEY_ID=<key id> NOTARY_ISSUER=<issuer uuid>
set -euo pipefail
cd "${0:A:h}/.."

APP=build/Pocketize.app
VERSION=$(cat VERSION)
ZIP=build/Pocketize-$VERSION.zip
SUBMIT_ZIP=build/Pocketize-notarize.zip

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  AUTH=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n "${NOTARY_KEY:-}" && -n "${NOTARY_KEY_ID:-}" && -n "${NOTARY_ISSUER:-}" ]]; then
  AUTH=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
else
  echo "Set NOTARY_PROFILE, or NOTARY_KEY + NOTARY_KEY_ID + NOTARY_ISSUER." >&2
  exit 1
fi

# Fail early on the usual rejection reasons.
codesign --verify --strict --deep "$APP"
AUTHORITY=$(codesign -dvv "$APP" 2>&1 | grep -m1 '^Authority=' || true)
if [[ "$AUTHORITY" != *"Developer ID Application"* ]]; then
  echo "App isn't signed with a Developer ID ($AUTHORITY). Build with SIGN_IDENTITY set." >&2
  exit 1
fi
codesign -dvv "$APP" 2>&1 | grep -q 'flags=.*runtime' || { echo "Hardened runtime is off." >&2; exit 1; }
codesign -dvv "$APP" 2>&1 | grep -q '^Timestamp=' || { echo "Signature has no secure timestamp." >&2; exit 1; }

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
