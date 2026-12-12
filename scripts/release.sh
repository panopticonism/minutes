#!/bin/bash
# Publishes a GitHub release of Minutes, built from GitHub and nothing local.
#
#   ./scripts/release.sh 0.1.0
#
# Tags the commit that's on GitHub's main (v0.1.0) if the tag doesn't exist yet, clones that tag into a
# fresh folder, builds Minutes.app there and attaches Minutes.zip to the release. Local changes,
# unpushed commits and this folder's build/ are never used.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: release.sh <version>, e.g. 0.1.0}"
TAG="v$VERSION"
REMOTE="$(git remote get-url origin)"
REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)"

git fetch --quiet origin --tags
if ! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    git tag -a "$TAG" -m "Minutes $VERSION" origin/main
    git push --quiet origin "refs/tags/$TAG"
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
git clone --quiet --depth 1 --branch "$TAG" "$REMOTE" "$WORK/minutes"
cd "$WORK/minutes"

PLIST_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
if [[ "$PLIST_VERSION" != "$VERSION" ]]; then
    echo "Resources/Info.plist at $TAG says $PLIST_VERSION, not $VERSION. Update it on main first." >&2
    exit 1
fi

./scripts/build-app.sh
ditto -c -k --keepParent build/Minutes.app "$WORK/Minutes.zip"

gh release create "$TAG" "$WORK/Minutes.zip" --repo "$REPO" --title "Minutes $VERSION" --notes "Built from $TAG ($(git rev-parse --short HEAD)).

Install: unzip, drag Minutes.app into Applications, open it, then click **Open Anyway** in System Settings → Privacy & Security the first time (the app isn't signed with an Apple developer account).

Needs macOS 26 or later on Apple silicon."
echo "Released $TAG"
