#!/bin/bash
# The app's tests: what it decides, the page's audio, who may open the phone line, the iPhone app's sound and line.
# Silent, no permission needed. The app runs on macOS 12; some of the tests want a newer one and are skipped there.
# A whole call, with a browser as the phone, is in tests/phone-call.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
mac=$(sw_vers -productVersion | cut -d. -f1)
sources=()
for file in macos/Voce/*.swift; do [[ "$file" == */main.swift ]] || sources+=("$file"); done
compile() { swiftc -target "$(uname -m)-apple-macos$1" -module-cache-path "$PWD/build/Modules" "${@:3}" -o "build/$2"; }
compile 12.0 connection-tests "${sources[@]}" tests/mac/main.swift & running=($!)
if (( mac >= 13 )); then compile 13.0 phone-tests "${sources[@]}" tests/mac/phone/main.swift & running+=($!); fi
if (( mac >= 15 )); then compile 15.0 app-phone ios/Voce/{Samples,Sound,Line,Call}.swift tests/ios/main.swift & running+=($!); fi
node tests/voice.js
node tests/phone-audio.js
for one in "${running[@]}"; do wait "$one"; done
build/connection-tests
(( mac >= 13 )) || { echo "SKIPPED: the phone's door needs macOS 13"; exit 0; }
node tests/phone-gate.js build/phone-tests
(( mac >= 15 )) || { echo "SKIPPED: the iPhone app's code needs macOS 15"; exit 0; }
build/app-phone units
# The iPhone app at the Mac's door, with stand-ins for Tailscale: the owner's account and another one.
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
export VOCE_PORTS=18830
VOCE_ORIGIN=http://127.0.0.1:18831 build/phone-tests gate call > /dev/null &
node tests/phone-proxy.js 18831 18830 owner@example.com &
node tests/phone-proxy.js 18832 18830 guest@example.com &
build/app-phone door
# A lock screen that is not this Mac's: the right password, five wrong ones, a call ended too soon, somebody at the Mac. It is
# locked again when it should be, and the password reaches no log.
log="${TMPDIR:-/tmp}/voce-tests.log"
rm -f "$log"
tries=()
for one in "lock 18840" "guess 18850" "leave 18860" "hand 18870"; do
  set -- $one
  export VOCE_PORTS=$2
  build/phone-tests "$1" > "build/$1.log" & tries+=($!)
  node tests/phone-proxy.js $(($2 + 1)) "$2" test@example.com &
  build/app-phone "$1" & tries+=($!)
done
for one in "${tries[@]}"; do wait "$one"; done
defaults delete voce.phone-test 2>/dev/null || true
grep -q "phone unlock: open" "$log"
! grep -qi "giusta\|sbagliata" "$log" build/{lock,guess,leave,hand}.log
