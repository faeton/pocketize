# Releasing Pocketize

Releases are Developer ID signed, notarized by Apple and stapled, so they open
without Gatekeeper warnings. You can do this locally or let CI do it on a tag.

## Requirements

- A paid Apple Developer account and a **Developer ID Application** certificate
  in your login keychain (`security find-identity -v -p codesigning` lists it).
- Xcode 15+ or the Command Line Tools (`xcrun notarytool`, `xcrun stapler`).

## Local release

1. Save notary credentials once. Use an [app-specific password](https://account.apple.com/account/manage)
   for your Apple ID (Sign-In and Security › App-Specific Passwords):

   ```sh
   xcrun notarytool store-credentials pocketize \
     --apple-id you@example.com --team-id TEAMID
   ```

   It prompts for the app-specific password and stores it in the keychain as
   the profile `pocketize`.

2. Bump `VERSION`, commit, then:

   ```sh
   make release \
     SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
     NOTARY_PROFILE=pocketize
   ```

   This builds a universal binary, signs it with the hardened runtime and a secure
   timestamp, submits it to the notary service, staples the ticket and checks it
   with `spctl`. The result is `build/Pocketize-<version>.zip`.

3. Tag and publish:

   ```sh
   git tag v$(cat VERSION) && git push --tags
   gh release create v$(cat VERSION) build/Pocketize-$(cat VERSION).zip --generate-notes
   ```

   (Or push the tag and let CI build the release.)

If notarization is rejected, `scripts/notarize.sh` prints Apple's log. The usual
causes are a missing hardened runtime, a missing timestamp or an ad-hoc
signature, and the script checks for all three before submitting.

## Releasing from CI

`.github/workflows/build.yml` signs and notarizes when these repository secrets
exist (Settings › Secrets and variables › Actions). Without them it still builds
an ad-hoc signed app.

| Secret | Value |
|---|---|
| `MACOS_CERT_P12` | Developer ID Application certificate + private key exported from Keychain Access as .p12, then `base64 -i cert.p12 \| pbcopy` |
| `MACOS_CERT_PASSWORD` | The password you set when exporting the .p12 |
| `NOTARY_KEY_P8` | An App Store Connect API key (Users and Access › Integrations › Team Keys, "Developer" role): `base64 -i AuthKey_XXXX.p8 \| pbcopy` |
| `NOTARY_KEY_ID` | That key's ID |
| `NOTARY_ISSUER` | The Issuer ID shown above the keys list |

Pushing a `v*` tag then builds, signs, notarizes, staples and attaches the zip
to a GitHub release.

## Why these settings

- **Hardened runtime, no entitlements** (`Resources/Pocketize.entitlements`):
  Pocketize doesn't need JIT, unsigned libraries or other exceptions. It runs
  the user's own `ffmpeg` as a separate process, which the hardened runtime
  allows.
- **Not sandboxed:** it writes next to the files you pick and launches ffmpeg
  from Homebrew, which a sandboxed app can't do without prompting for every folder.
  That also rules out the Mac App Store, so distribution is Developer ID only.
