#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
swiftc -module-cache-path "$PWD/build/Modules" macos/Voce/Connection.swift macos/Voce/Detector.swift macos/Voce/Hold.swift macos/Voce/LiveText.swift macos/Voce/Session.swift macos/Voce/Audio.swift tests/mac/main.swift -o build/connection-tests
build/connection-tests
node tests/voice.js
