#!/bin/bash
# Builds "build/TellyDesk.app". Needs only Apple's Command Line Tools, not Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product TellyDesk

app="build/TellyDesk.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/TellyDesk" "$app/Contents/MacOS/"
cp Support/Info.plist "$app/Contents/"
cp Support/AppIcon.icns "$app/Contents/Resources/"

# "-" signs for use on this Mac only.
codesign --force --options runtime --entitlements Support/TellyDesk.entitlements --sign - "$app"
codesign --verify --strict "$app"
echo "Built $PWD/$app"
