#!/bin/bash
# Builds the iPhone app and puts it on your iPhone, by cable or over the same Wi-Fi. Needs Xcode (not the iOS simulator it
# offers to download), an Apple account signed in there (Settings > Apple Accounts) and the phone paired with it. With a
# free account iOS stops opening the app after seven days: run this again, nothing has to be paired or typed a second time.
#   scripts/release-iphone.sh            build and install
#   scripts/release-iphone.sh check      only compile, without account or phone
#   TEAM=… PHONE=… BUNDLE=…              when there is more than one of them, or the app's name is already taken
set -euo pipefail
cd "$(dirname "$0")/.."
# The Command Line Tools may stay the ones in use for everything else.
if ! xcodebuild -version > /dev/null 2>&1; then export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer; fi
xcodebuild -version > /dev/null 2>&1 || { echo "Xcode is missing: install it from the App Store. If it is not in Applications: sudo xcode-select -s <path to Xcode.app>"; exit 1; }
bundle="${BUNDLE:-com.lemons.voce.iphone}"
build() { xcodebuild -quiet -project ios/Voce.xcodeproj -scheme Voce -derivedDataPath build/iphone "$@" PRODUCT_BUNDLE_IDENTIFIER="$bundle" build; }
if [[ "${1:-}" == check ]]; then
  build -destination generic/platform=iOS CODE_SIGNING_ALLOWED=NO
  echo "It compiles."; exit 0
fi

# The team is that of the account signed in to Xcode, or of its certificate. It stays out of the repository.
teams() { python3 - <<'P'
import plistlib, re, subprocess
def run(*words, given=None): return subprocess.run(words, input=given, capture_output=True).stdout
try: accounts = plistlib.loads(run("defaults", "export", "com.apple.dt.Xcode", "-")).get("IDEProvisioningTeamByIdentifier", {})
except plistlib.InvalidFileException: accounts = {}
found = {team["teamID"] for account in accounts.values() for team in account}
if not found:
    for pem in re.findall(b"-----BEGIN.*?END CERTIFICATE-----", run("security", "find-certificate", "-a", "-c", "Apple Development", "-p"), re.S):
        found |= set(re.findall(r"OU\s*=\s*(\w{10})", run("openssl", "x509", "-noout", "-subject", given=pem).decode()))
print("\n".join(sorted(found)))
P
}
phones() { python3 - "$1" <<'P'
import json, sys
def find(x, key):
    if isinstance(x, dict):
        if isinstance(x.get(key), str): yield x[key]
        for v in x.values(): yield from find(v, key)
    elif isinstance(x, list):
        for v in x: yield from find(v, key)
phones = [d for d in json.load(open(sys.argv[1]))["result"]["devices"] if "simulated" not in find(d, "reality")
          and "iPhone" in " ".join(find(d, "productType")) + " ".join(find(d, "deviceType"))]
print("\n".join(sorted({next(find(d, "udid"), "") for d in phones})))
P
}
team="${TEAM:-$(teams)}"
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || { echo "Which team? Sign in to Xcode > Settings > Apple Accounts and open the account there once. With more than one: TEAM=<id>. Found: ${team:-none}"; exit 1; }
devices="$(mktemp)"; trap 'rm -f "$devices"' EXIT
xcrun devicectl list devices --json-output "$devices" > /dev/null
phone="${PHONE:-$(phones "$devices")}"
[[ -n "$phone" && "$phone" != *$'\n'* ]] || { echo "Which iPhone? Connect it with a cable, unlock it and tap Trust, or PHONE=<udid>. Found: ${phone:-none}"; exit 1; }

# Xcode signs again with the permit it has, even if it ends tomorrow. Put aside, it asks for a new one.
expiry() { security cms -D -i "$1" 2>/dev/null | plutil -extract "$2" raw - 2>/dev/null || true; }
mkdir -p build/old-permits
for permit in ~/Library/Developer/Xcode/UserData/"Provisioning Profiles"/*.mobileprovision; do
  if [[ -f "$permit" && "$(expiry "$permit" Entitlements.application-identifier)" == "$team.$bundle" ]]; then mv "$permit" build/old-permits/; fi
done
build -destination "id=$phone" -allowProvisioningUpdates -allowProvisioningDeviceRegistration DEVELOPMENT_TEAM="$team"
app=build/iphone/Build/Products/Release-iphoneos/Voce.app
xcrun devicectl device install app --device "$phone" "$app"
echo "Voce is on the iPhone. It opens until $(expiry "$app/embedded.mobileprovision" ExpirationDate)."
