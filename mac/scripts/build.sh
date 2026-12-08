#!/bin/bash
# One command: builds "mac/build/Go Quiet.app" (Apple silicon), signed with the Developer ID
# the helper is pinned to (team and bundle IDs are constants in Sources/GoQuietShared/Constants.swift).
#   ./scripts/build.sh           Release
#   ./scripts/build.sh debug     Debug build: the only one that accepts --debug-seconds / --debug-start
#   SIGN_ID="Developer ID Application: …" ./scripts/build.sh     another certificate of the same team
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
TEAM="$(sed -n 's/.*static let teamID = "\(.*\)"/\1/p' Sources/GoQuietShared/Constants.swift)"
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | sed -n "s/.*\"\(Developer ID Application: .*($TEAM)\)\"/\1/p" | head -1)}"
[ -n "$SIGN_ID" ] || { echo "No 'Developer ID Application' certificate for team $TEAM in the keychain. See README, 'Building under another team'." >&2; exit 1; }
APP="build/Go Quiet.app"

swift build -c "$CONFIG" --arch arm64
BIN="$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Fonts"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$BIN/GoQuiet" "$BIN/GoQuietHelper" "$APP/Contents/MacOS/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp Resources/Fonts/* "$APP/Contents/Resources/Fonts/"

# Hardened runtime with no entitlements: library validation stays on, so nothing
# unsigned or foreign can be loaded into the one app the helper listens to.
sign() { codesign --force --timestamp --options runtime --sign "$SIGN_ID" "$@"; }
sign --identifier com.raysvitla.goquiet.helper "$APP/Contents/MacOS/GoQuietHelper"
sign "$APP"
codesign --verify --strict "$APP"

# The same checks root and the helper will make, run here so a wrong certificate fails the build, not the install.
"$BIN/GoQuietHelper" --print-requirement client | xargs -0 -I{} codesign --verify --strict -R='{}' "$APP"
"$BIN/GoQuietHelper" --print-requirement helper | xargs -0 -I{} codesign --verify --strict -R='{}' "$APP/Contents/MacOS/GoQuietHelper"
echo "Built $PWD/$APP ($CONFIG, signed by $SIGN_ID)"
