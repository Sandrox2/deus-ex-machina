#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
swiftc -module-cache-path "$PWD/build/Modules" macos/Voce/Connection.swift tests/mac/main.swift -o build/connection-tests
build/connection-tests
node tests/mac/bridge.js
node tests/voice.js
