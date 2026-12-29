#!/bin/bash
# Builds "build/TellyDesk.app". Needs only Apple's Command Line Tools, not Xcode.
# Builds for this Mac's processor, or for those listed: ./scripts/build-app.sh arm64 x86_64
set -euo pipefail
cd "$(dirname "$0")/.."

app="build/TellyDesk.app"
binaries=()
for arch in "${@:-$(uname -m)}"; do
    options=(-c release --triple "$arch-apple-macosx14.0")
    swift build "${options[@]}" --product TellyDesk
    binaries+=("$(swift build "${options[@]}" --show-bin-path)/TellyDesk")
done

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/TellyDesk"
cp Support/Info.plist "$app/Contents/"
cp Support/AppIcon.icns "$app/Contents/Resources/"

# "-" signs without an Apple developer account, so other Macs ask before opening a downloaded copy.
codesign --force --options runtime --entitlements Support/TellyDesk.entitlements --sign - "$app"
codesign --verify --strict "$app"
echo "Built $PWD/$app"
