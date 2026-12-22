#!/bin/bash
# A whole call from a phone, on this Mac alone: the page in Chrome and in WebKit, Voce's real server, conversation and
# screen, and stand-ins for Tailscale and Claude. The transcription is the real one when it is running (it passes
# nothing on). Silent, under a minute.
#   tests/phone-call.sh [path of a Chromium browser]
#   CALL=12              Chrome hangs up after the first exchange
#   ENGINES="drop bang"  a phone made of code instead: the scenarios are in tests/phone-virtual.js. Two or three at once.
#   ENGINES="app-drop"   the same, with the code of the iPhone app: tests/ios/main.swift
set -euo pipefail
cd "$(dirname "$0")/.."
browser="${1:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
work="$PWD/build/phone-test"
mkdir -p "$work" build/Modules
cp macos/Voce/Phone/phone* "$work/"
# The stand-ins only work if nothing in a conversation calls the real services by itself: those can act on this Mac.
if grep -nE '8771|18770|Connection\.(home|ears)' macos/Voce/{Conversation,Detector}.swift | grep -vE 'init\(audio:|forHTTPHeaderField'; then
  echo "A conversation would reach the real services: stopped."; exit 1
fi
sources=()
for file in macos/Voce/*.swift; do [[ "$file" == */main.swift ]] || sources+=("$file"); done
swiftc -Onone -suppress-warnings -target "$(uname -m)-apple-macos13.0" -module-cache-path "$PWD/build/Modules" \
  "${sources[@]}" tests/mac/phone/main.swift -o "$work/phone-test" & build=$!
if [[ "${ENGINES:-}" == *app-* ]]; then
  swiftc -Onone -target "$(uname -m)-apple-macos15.0" -module-cache-path "$PWD/build/Modules" \
    ios/Voce/{Samples,Sound,Line,Call}.swift tests/ios/main.swift -o "$work/app-phone"
fi
wait $build
python3 - "$work" <<'P'
import subprocess, sys, wave
work, rate = sys.argv[1], 48000
def spoken(text):
    voice = ["-v", "Alice"] if "Alice" in subprocess.run(["say", "-v", "?"], capture_output=True, text=True).stdout else []
    subprocess.run(["say", *voice, "-o", work + "/one.wav", f"--data-format=LEI16@{rate}", text], check=True)
    with wave.open(work + "/one.wav") as f: return f.readframes(f.getnframes())
quiet = lambda seconds: bytes(int(seconds * rate) * 2)
# The third phrase starts while the second answer is still being spoken.
speech = (quiet(1.5) + spoken("Ciao, che giorno è oggi?") + quiet(8) + spoken("Leggimi la prima riga della finestra aperta sul Mac.")
          + quiet(4) + spoken("Aspetta, dimmi invece che ore sono.") + quiet(9))
with wave.open(work + "/speech.wav", "wb") as f:
    f.setnchannels(1); f.setsampwidth(2); f.setframerate(rate); f.writeframes(speech)
P
if nc -z 127.0.0.1 8771 2>/dev/null; then export VOCE_STT=http://127.0.0.1:8771/prova; fi
call() (  # engine, first port
  trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
  export VOCE_PORTS=$2
  # A phone made of code needs a reply long enough to have something happen to it.
  [[ $1 == chrome || $1 == webkit ]] || export VOCE_REPLY="Adesso ti racconto una cosa un po' più lunga, così si capisce se il telefono si riascolta da solo."
  python3 tests/phone-services.py > "$work/$1-services.log" 2>&1 &
  # The app sends the secret of a paired phone by itself.
  secret=prova; [[ $1 != app-* ]] || secret=
  node tests/phone-proxy.js $(($2 + 1)) "$2" test@example.com $secret > "$work/$1-proxy.log" 2>&1 &
  "$work/phone-test" "${1#app-}" > "$work/$1.log" 2>&1 & test=$!
  if [[ $1 == chrome ]]; then
    sleep 2
    node tests/phone-chrome.js "$browser" "$work/speech.wav" "${CALL:-26}" "$work/page.png" > "$work/chrome-page.log" 2>&1
  elif [[ $1 == webkit ]]; then wait $test
  elif [[ $1 == app-* ]]; then sleep 1; "$work/app-phone" "${1#app-}" "$work/speech.wav" > "$work/$1-phone.log" 2>&1
  else sleep 1; node tests/phone-virtual.js "$1" "$work/speech.wav" > "$work/$1-phone.log" 2>&1; fi
)
port=18790 running=()
for engine in ${ENGINES:-chrome webkit}; do call "$engine" "$port" & running+=($!); port=$((port + 10)); done
for one in "${running[@]}"; do wait "$one" || echo "a call ended with an error"; done
defaults delete voce.phone-test 2>/dev/null || true
for engine in ${ENGINES:-chrome webkit}; do
  for log in "$engine" "$engine-page" "$engine-phone" "$engine-services"; do [[ ! -f "$work/$log.log" ]] || { echo "== $log"; cut -c1-500 "$work/$log.log"; }; done
done
