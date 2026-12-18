#!/bin/bash
# Builds Minutes.app into build/ (release). With --install, also copies it to ~/Applications.
#
# The app is ad-hoc signed (no Apple developer account needed). macOS ties privacy permissions to the
# signature, so after a rebuild it may ask again for microphone / system audio access.
set -euo pipefail
cd "$(dirname "$0")/.."

INSTALL=0
[[ "${1:-}" == "--install" ]] && INSTALL=1

swift build -c release --product Minutes
swift build -c release --product minutes-mcp
BIN="$(swift build -c release --show-bin-path)"

APP=build/Minutes.app
STAGE=build/Minutes.app.new
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp Resources/Info.plist "$STAGE/Contents/Info.plist"
cp "$BIN/Minutes" "$STAGE/Contents/MacOS/Minutes"
cp "$BIN/minutes-mcp" "$STAGE/Contents/MacOS/minutes-mcp"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$STAGE/Contents/Resources/"
# Speaker-separation models (CC-BY-4.0, see NOTICE.md inside), fetched once and bundled so the app never downloads.
./scripts/fetch-models.sh
ditto Models/speaker-diarization "$STAGE/Contents/Resources/SpeakerModels"
rm -f "$STAGE/Contents/Resources/SpeakerModels"/.complete-*
# The licenses of what's built in. A missing one stops the build, as they have to ship with the app.
LIBRARY=.build/checkouts/FluidAudio
mkdir "$STAGE/Contents/Resources/Licenses"
cp LICENSE "$STAGE/Contents/Resources/Licenses/Minutes.txt"
cp "$LIBRARY/LICENSE" "$STAGE/Contents/Resources/Licenses/FluidAudio.txt"
cp "$LIBRARY/ThirdPartyLicenses/fastcluster-LICENSE.md" "$STAGE/Contents/Resources/Licenses/fastcluster.txt"
cp "$LIBRARY/ThirdPartyLicenses/vbx-LICENSE.md" "$STAGE/Contents/Resources/Licenses/VBx.txt"
# Accent colour (cobalt), so system-drawn selection and controls match the app.
xcrun actool Resources/Assets.xcassets --compile "$STAGE/Contents/Resources" \
  --platform macosx --minimum-deployment-target 26.0 --output-format human-readable-text >/dev/null

codesign --force --sign - --identifier local.minutes.mcp "$STAGE/Contents/MacOS/minutes-mcp"
codesign --force --sign - --identifier local.minutes.app "$STAGE"

# Swap in place so a running copy never sees a half-written bundle.
rm -rf "$APP.old"
[[ -d "$APP" ]] && mv "$APP" "$APP.old"
mv "$STAGE" "$APP"
rm -rf "$APP.old"
echo "Built $APP"

if [[ $INSTALL == 1 ]]; then
  DEST="$HOME/Applications/Minutes.app"
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST.new"
  ditto "$APP" "$DEST.new"
  rm -rf "$DEST.old"
  [[ -d "$DEST" ]] && mv "$DEST" "$DEST.old"
  mv "$DEST.new" "$DEST"
  rm -rf "$DEST.old"
  echo "Installed $DEST"
fi
