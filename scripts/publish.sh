#!/bin/zsh
# Publishes the notarized build/Pocketize-<version>.zip from `make release` as
# GitHub release v<version>. Checks everything before anything becomes public:
# a clean tree that is pushed, a tag that matches VERSION, and a zip whose app is
# Developer ID signed, notarized, stapled and of this version.
set -euo pipefail
cd "${0:A:h}/.."

VERSION=$(cat VERSION)
TAG="v$VERSION"
ZIP="build/Pocketize-$VERSION.zip"

fail() { echo "$*" >&2; exit 1; }

[[ -z "$(git status --porcelain)" ]] || fail "Commit or stash your changes first."
BRANCH=$(git rev-parse --abbrev-ref HEAD)
git fetch --quiet origin "$BRANCH"
[[ "$(git rev-parse HEAD)" == "$(git rev-parse "origin/$BRANCH")" ]] \
  || fail "HEAD isn't what origin/$BRANCH has. Push first."
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  [[ "$(git rev-parse "$TAG^{commit}")" == "$(git rev-parse HEAD)" ]] \
    || fail "Tag $TAG already exists on another commit. Bump VERSION."
fi
gh release view "$TAG" >/dev/null 2>&1 && fail "Release $TAG already exists."
[[ -f "$ZIP" ]] || fail "$ZIP not found. Run make release first."

# Check the app inside the zip, not build/Pocketize.app: the zip is what ships.
CHECK=$(mktemp -d)
trap 'rm -rf "$CHECK"' EXIT
ditto -x -k "$ZIP" "$CHECK"
APP="$CHECK/Pocketize.app"
[[ -d "$APP" ]] || fail "$ZIP has no Pocketize.app."
ZIP_VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
[[ "$ZIP_VERSION" == "$VERSION" ]] || fail "$ZIP holds version $ZIP_VERSION, expected $VERSION."
codesign --verify --strict --deep "$APP"
xcrun stapler validate "$APP" >/dev/null || fail "$ZIP isn't notarized and stapled. Run make release."
spctl --assess --type execute "$APP" || fail "Gatekeeper rejects $ZIP."
echo "$ZIP: version $VERSION, notarized, accepted by Gatekeeper"

git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || git tag "$TAG"
git push origin "$TAG"
gh release create "$TAG" "$ZIP" --title "Pocketize $VERSION" --generate-notes
