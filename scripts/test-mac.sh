#!/bin/bash
# The app's tests: what it decides, the page's audio, who may open the phone line. Silent, no permission needed.
# A whole call, with a browser as the phone, is in tests/phone-call.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
sources=()
for file in macos/Voce/*.swift; do [[ "$file" == */main.swift ]] || sources+=("$file"); done
swiftc -target "$(uname -m)-apple-macos12.0" -module-cache-path "$PWD/build/Modules" "${sources[@]}" tests/mac/main.swift -o build/connection-tests & one=$!
swiftc -target "$(uname -m)-apple-macos13.0" -module-cache-path "$PWD/build/Modules" "${sources[@]}" tests/mac/phone/main.swift -o build/phone-tests & two=$!
node tests/voice.js
node tests/phone-audio.js
wait $one
wait $two
build/connection-tests
node tests/phone-gate.js build/phone-tests
