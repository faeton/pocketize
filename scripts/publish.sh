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

gh auth status >/dev/null 2>&1 || fail "gh isn't logged in (gh auth login)."
[[ -z "$(git status --porcelain)" ]] || fail "Commit or stash your changes first."
git symbolic-ref -q HEAD >/dev/null || fail "HEAD is detached. Check out the branch to release."
BRANCH=$(git symbolic-ref --short HEAD)
HEAD_SHA=$(git rev-parse HEAD)
git fetch --quiet origin "$BRANCH"
[[ "$HEAD_SHA" == "$(git rev-parse "origin/$BRANCH")" ]] \
  || fail "HEAD isn't what origin/$BRANCH has. Push first."

# The tag may exist locally, on origin, or both; each copy must point at HEAD.
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  [[ "$(git rev-parse "$TAG^{commit}")" == "$HEAD_SHA" ]] \
    || fail "Tag $TAG already exists on another commit. Bump VERSION."
fi
REMOTE_TAG=$(git ls-remote origin "refs/tags/$TAG" "refs/tags/$TAG^{}" | awk 'END {print $1}')
[[ -z "$REMOTE_TAG" || "$REMOTE_TAG" == "$HEAD_SHA" ]] \
  || fail "Tag $TAG already exists on origin on another commit. Bump VERSION."

# "release not found" is the only failure that means there is no release.
if VIEW=$(gh release view "$TAG" 2>&1); then
  fail "Release $TAG already exists."
elif [[ "$VIEW" != *"release not found"* ]]; then
  fail "Can't check for release $TAG: $VIEW"
fi
[[ -f "$ZIP" ]] || fail "$ZIP not found. Run make release first."

# Check the app inside the zip, not build/Pocketize.app: the zip is what ships.
CHECK=$(mktemp -d)
trap 'rm -rf "$CHECK"' EXIT
ditto -x -k "$ZIP" "$CHECK"
APP="$CHECK/Pocketize.app"
[[ -d "$APP" ]] || fail "$ZIP has no Pocketize.app."
ZIP_VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
[[ "$ZIP_VERSION" == "$VERSION" ]] || fail "$ZIP holds version $ZIP_VERSION, expected $VERSION."
ZIP_COMMIT=$(/usr/libexec/PlistBuddy -c 'Print :PocketizeCommit' "$APP/Contents/Info.plist" 2>/dev/null || true)
[[ "$ZIP_COMMIT" == "$HEAD_SHA" ]] \
  || fail "$ZIP was built from ${ZIP_COMMIT:-an unknown commit}, not HEAD ($HEAD_SHA). Run make release again."
codesign --verify --strict --deep "$APP"
xcrun stapler validate "$APP" >/dev/null || fail "$ZIP isn't notarized and stapled. Run make release."
spctl --assess --type execute "$APP" || fail "Gatekeeper rejects $ZIP."
echo "$ZIP: version $VERSION, notarized, accepted by Gatekeeper"

git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || git tag "$TAG"
git push origin "$TAG"
gh release create "$TAG" "$ZIP" --title "Pocketize $VERSION" --generate-notes
