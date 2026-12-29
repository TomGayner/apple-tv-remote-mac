#!/bin/bash
# Builds "build/TellyDesk.dmg", a disk image for sharing. It works on Apple silicon and Intel Macs.
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build-app.sh arm64 x86_64

folder="$(mktemp -d)"
trap 'rm -rf "$folder"' EXIT
ditto "build/TellyDesk.app" "$folder/TellyDesk.app"
ln -s /Applications "$folder/Applications"
cp "Support/How to install.txt" THIRD-PARTY-NOTICES.md "$folder/"
hdiutil create -quiet -ov -volname "TellyDesk" -srcfolder "$folder" -format UDZO "build/TellyDesk.dmg"
hdiutil verify -quiet "build/TellyDesk.dmg"
echo "Built $PWD/build/TellyDesk.dmg"
