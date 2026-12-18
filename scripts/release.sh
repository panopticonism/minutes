#!/bin/bash
# Publishes a GitHub release of Minutes, built from GitHub and nothing local.
#
#   ./scripts/release.sh 0.1.0
#
# Clones the commit that's on GitHub's main into a fresh folder, checks the version, runs the tests and
# builds Minutes.app there. Only when all of that works is the commit tagged (v0.1.0) and Minutes.zip
# published. If the tag exists already, its commit is used. Local changes, unpushed commits and this
# folder's build/ are never used.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: release.sh <version>, e.g. 0.1.0}"
TAG="v$VERSION"
REMOTE="$(git remote get-url origin)"
REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)"

if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
    echo "$TAG is published already." >&2
    exit 1
fi
TAGGED="$(git ls-remote "$REMOTE" "refs/tags/$TAG")"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
git clone --quiet --depth 1 --branch "$([[ -n "$TAGGED" ]] && echo "$TAG" || echo main)" "$REMOTE" "$WORK/minutes"
cd "$WORK/minutes"

PLIST_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
if [[ "$PLIST_VERSION" != "$VERSION" ]]; then
    echo "Resources/Info.plist on GitHub says $PLIST_VERSION, not $VERSION. Update it on main first." >&2
    exit 1
fi

swift test
./scripts/build-app.sh
ditto -c -k --keepParent build/Minutes.app "$WORK/Minutes.zip"

if [[ -z "$TAGGED" ]]; then
    git tag -a "$TAG" -m "Minutes $VERSION"
    git push --quiet origin "refs/tags/$TAG"
fi
gh release create "$TAG" "$WORK/Minutes.zip" --repo "$REPO" --title "Minutes $VERSION" --notes "Built from $TAG ($(git rev-parse --short HEAD)).

Install: unzip, drag Minutes.app into Applications, open it, then click **Open Anyway** in System Settings → Privacy & Security the first time (the app isn't signed with an Apple developer account).

Needs macOS 26 or later on Apple silicon."
echo "Released $TAG"
