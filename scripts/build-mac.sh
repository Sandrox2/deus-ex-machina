#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
work=$(mktemp -d "$PWD/build/Voce.XXXXXXXX")
app="$work/Voce.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp macos/Voce/Info.plist "$app/Contents/Info.plist"
revision=$(git rev-parse HEAD)
if [[ -n $(git status --porcelain --untracked-files=normal) ]]; then revision="dev-$revision"; fi
plutil -insert GitCommit -string "$revision" "$app/Contents/Info.plist"
# Where this checkout lives on this Mac: the app starts the transcription service from here when no Claude
# session has done it (dictation works without one). Written at build time, never committed.
plutil -insert SourceRoot -string "$PWD" "$app/Contents/Info.plist"
cp macos/Voce/Avvia-Claude.command macos/Voce/Terminal.applescript macos/Voce/Phone/phone* "$app/Contents/Resources/"
mkdir -p "$work/Voce.iconset"
swift -module-cache-path "$PWD/build/Modules" scripts/icon.swift "$work/Voce.iconset"
iconutil -c icns "$work/Voce.iconset" -o "$app/Contents/Resources/Voce.icns"
cp "$work/Voce.iconset/icon_256x256.png" "$app/Contents/Resources/voce.png"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
swiftc -O -target arm64-apple-macos12.0 -module-cache-path "$PWD/build/Modules" \
    macos/Voce/*.swift -o "$app/Contents/MacOS/Voce"
# A stable local identity keeps macOS permissions across updates (scripts/signing-identity.sh, once per Mac).
# Without it the signature is ad hoc and macOS asks for the microphone again after every build.
identity="-"
if security find-identity -v -p codesigning 2>/dev/null | grep -q '"Voce Local Signing"'; then identity="Voce Local Signing"; fi
codesign --force --sign "$identity" "$app"
codesign --verify --strict "$app"
printf 'Built %s\n' "$app"
