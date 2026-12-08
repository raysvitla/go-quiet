#!/bin/bash
# One command: builds "mac/build/Go Quiet.app" (Release, Apple silicon).
#   ./scripts/build.sh              ad-hoc signed
#   SIGN_ID="Apple Development: …" ./scripts/build.sh
set -euo pipefail
cd "$(dirname "$0")/.."
SIGN_ID="${SIGN_ID:--}"
APP="build/Go Quiet.app"

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Fonts"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$BIN/GoQuiet" "$BIN/GoQuietHelper" "$APP/Contents/MacOS/"
cp Resources/AppIcon.icns Resources/install-helper.sh Resources/uninstall-helper.sh "$APP/Contents/Resources/"
cp Resources/Fonts/* "$APP/Contents/Resources/Fonts/"

codesign --force --sign "$SIGN_ID" --identifier com.raysvitla.goquiet.helper "$APP/Contents/MacOS/GoQuietHelper"
codesign --force --sign "$SIGN_ID" "$APP"
codesign --verify --strict "$APP"
echo "Built $PWD/$APP"
