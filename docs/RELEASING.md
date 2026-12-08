# Releasing Pocketize

Releases are Developer ID signed, notarized by Apple and stapled, so they open
without Gatekeeper warnings. Releases are made only on a local Mac: CI never
signs, notarizes or publishes, and no certificate or notary key is stored in
GitHub.

## Requirements

- A paid Apple Developer account and a **Developer ID Application** certificate
  in your login keychain (`security find-identity -v -p codesigning` lists it).
- Xcode 15+ or the Command Line Tools (`xcrun notarytool`, `xcrun stapler`).

## Settings

The release scripts take these from the environment (or `make`'s command line).
The last three fall back to `~/.config/mac-release/env` (or
`$XDG_CONFIG_HOME/mac-release/env` when that is set) if it exists: plain
`KEY=value` lines, no quotes, read by the scripts and never sourced. A variable
that is already set always wins over the file, even when set to an empty value.

| Variable | Used by | Meaning |
|---|---|---|
| `SIGN_IDENTITY` | `build-app.sh --release` | Identity to sign with: a SHA-1, or a full `Developer ID Application: …` name. Beats the next two. Either way it must be a valid Developer ID Application identity. |
| `CODESIGN_IDENTITY` | `build-app.sh --release` | Identity name, used when `SIGN_IDENTITY` is unset |
| `APPLE_TEAM_ID` | both scripts | Picks the team's Developer ID identity when neither name is set. When set, the signed app must carry this `TeamIdentifier` or the release stops before upload. Without it, the build checks against the team in the chosen certificate's name. |
| `NOTARY_PROFILE` | `notarize.sh` | notarytool keychain profile, the only notary login the scripts use. Without one, `notarize.sh` stops. |

A name or team is resolved to the SHA-1 of exactly one valid Developer ID
Application certificate in your keychains. If two match, which happens after a
renewal because the new certificate has the same name, the build stops and lists
them: delete the expired one or set `SIGN_IDENTITY` to a SHA-1. With nothing set
at all, the one Developer ID Application identity you have is used.

An example `~/.config/mac-release/env`:

```
CODESIGN_IDENTITY=Developer ID Application: Your Name (TEAMID)
APPLE_TEAM_ID=TEAMID
NOTARY_PROFILE=notary
```

`make app` and `scripts/build-app.sh` without `--release` ignore all of this and
sign ad hoc.

## Local release

1. Save notary credentials once, as a keychain profile. Either an App Store
   Connect API key (Users and Access › Integrations › Team Keys, "Developer"
   role):

   ```sh
   xcrun notarytool store-credentials notary \
     --key AuthKey_XXXX.p8 --key-id KEYID --issuer ISSUER-UUID
   ```

   or an [app-specific password](https://account.apple.com/account/manage) for
   your Apple ID (Sign-In and Security › App-Specific Passwords):

   ```sh
   xcrun notarytool store-credentials notary \
     --apple-id you@example.com --team-id TEAMID
   ```

2. Bump `VERSION`, commit, then:

   ```sh
   make release                      # settings from the env file
   make release SIGN_IDENTITY=<sha1> NOTARY_PROFILE=notary   # or explicitly
   ```

   It refuses to run with uncommitted changes, so the build is exactly a commit
   (recorded in the app's `Info.plist` as `PocketizeCommit`). It builds a
   universal binary, signs it with the hardened runtime and a secure timestamp,
   checks the team, submits it to the notary service, staples the
   ticket and checks it with `spctl`. The result is `build/Pocketize-<version>.zip`.

3. Push the commit, then publish:

   ```sh
   git push
   make publish
   ```

   `make publish` (`scripts/publish.sh`) checks before anything becomes public:
   `gh` is logged in; you are on a branch, with a clean tree that matches
   origin; tag `v<VERSION>` is new or already on HEAD, both locally and on
   origin; no release of that tag exists yet; and the app inside
   `build/Pocketize-<version>.zip` has this version, was built from HEAD, is
   notarized and stapled, and passes Gatekeeper. Then it tags, pushes the tag
   and runs `gh release create` with that zip. If you commit again after
   `make release`, run `make release` again.

If notarization is rejected, `scripts/notarize.sh` prints Apple's log. The usual
causes are a missing hardened runtime, a missing timestamp or an ad-hoc
signature, and the script checks for all three before submitting.

## Renewing the certificate

Developer ID certificates expire (check the date in Keychain Access). After you
renew, delete the old identity from your login keychain: both have the same
name, and `make release` refuses to guess between two matching certificates.

## CI

`.github/workflows/build.yml` runs read-only and without secrets. On pushes to
main and on pull requests it builds an ad-hoc signed universal app and keeps it
as the workflow artifact `Pocketize-adhoc` (`Pocketize-<version>-adhoc.zip`),
for trying a change; it is never attached to a release. On a `v*` tag it only
checks that the tag matches `VERSION`. Actions are pinned to commit SHAs, with
the version in a comment.

`make zip` likewise writes `Pocketize-<version>-adhoc.zip`, so an ad-hoc zip
can't be mistaken for the notarized `Pocketize-<version>.zip`.

## Why these settings

- **Hardened runtime, no entitlements** (`Resources/Pocketize.entitlements`):
  Pocketize doesn't need JIT, unsigned libraries or other exceptions. It runs
  the user's own `ffmpeg` as a separate process, which the hardened runtime
  allows.
- **Not sandboxed:** it writes next to the files you pick and launches ffmpeg
  from Homebrew, which a sandboxed app can't do without prompting for every folder.
  That also rules out the Mac App Store, so distribution is Developer ID only.
