#!/bin/zsh
# Builds "Screen Capture.app" and packages it as build/Screen Capture.dmg
# (open it, drag the app onto the Applications link).
set -euo pipefail
cd "$(dirname "$0")/.."

APP="Screen Capture"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)

scripts/build.sh

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R "build/$APP.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

DMG="build/$APP.dmg"
rm -f "$DMG"
hdiutil create -quiet -volname "$APP $VERSION" -srcfolder "$STAGE" -fs APFS -format ULFO "$DMG"
echo "created $DMG"
