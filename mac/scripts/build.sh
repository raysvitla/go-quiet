#!/bin/bash
# One command: builds "mac/build/Go Quiet.app" (Apple silicon).
#   ./scripts/build.sh                 Release, ad-hoc signed
#   ./scripts/build.sh debug           Debug build: the only one that accepts --debug-seconds / --debug-start
#   SIGN_ID="Apple Development: …" ./scripts/build.sh     signed with your free Apple ID certificate
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
SIGN_ID="${SIGN_ID:--}"
APP="build/Go Quiet.app"

swift build -c "$CONFIG" --arch arm64
BIN="$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Fonts"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$BIN/GoQuiet" "$BIN/GoQuietHelper" "$APP/Contents/MacOS/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp Resources/Fonts/* "$APP/Contents/Resources/Fonts/"

# Sign the helper first, then pin its hash in Info.plist. The app's signature seals
# Info.plist, and the installer refuses any helper that does not match the pin.
codesign --force --sign "$SIGN_ID" --identifier com.raysvitla.goquiet.helper "$APP/Contents/MacOS/GoQuietHelper"
HASH="$(shasum -a 256 "$APP/Contents/MacOS/GoQuietHelper" | cut -d' ' -f1)"
/usr/libexec/PlistBuddy -c "Add :GQHelperSHA256 string $HASH" "$APP/Contents/Info.plist"
codesign --force --sign "$SIGN_ID" "$APP"
codesign --verify --strict "$APP"
echo "Built $PWD/$APP ($CONFIG, helper sha256 $HASH)"
