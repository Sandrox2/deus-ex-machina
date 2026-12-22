#!/bin/bash
# Builds the iPhone app and puts it on your iPhone, by cable or over the same Wi-Fi. Needs Xcode (not the iOS simulator it
# offers to download), an Apple account signed in there (Settings > Apple Accounts) and the phone paired with it. With a
# free account iOS stops opening the app after seven days, unless it gets a new permit: Voce on the Mac does that by itself.
#   scripts/release-iphone.sh            build and install
#   scripts/release-iphone.sh renew      only a new permit for the app put on a phone last, which can stay locked
#   scripts/release-iphone.sh check      only compile, without account or phone
#   TEAM=… PHONE=… BUNDLE=…              when there is more than one of them, or the app's name is already taken
# Ends with 3 if the phone is not near, 4 if the Mac is locked, 5 if the Apple account has to be signed in again, 75 if
# another one is at work.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
# One at a time: two builds in the same folder would mix.
[[ -n "${ALONE:-}" ]] || ALONE=1 exec /usr/bin/lockf -k -t 0 build/iphone.lock /bin/bash scripts/release-iphone.sh "$@"
# The Command Line Tools may stay the ones in use for everything else.
if ! xcodebuild -version > /dev/null 2>&1; then export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer; fi
xcodebuild -version > /dev/null 2>&1 || { echo "Xcode is missing: install it from the App Store. If it is not in Applications: sudo xcode-select -s <path to Xcode.app>"; exit 1; }
# What this script put on a phone last. Renewing is about that app, that account and that phone, whatever else there is now.
read -r was_bundle was_team was_phone was_signer was_permit <<< "$(defaults read com.lemons.voce phoneApp 2> /dev/null || true)"
if [[ "${1:-}" == renew ]]; then
  [[ -n "$was_permit" ]] || { echo "Nothing to renew yet: put the app on the phone with scripts/release-iphone.sh."; exit 1; }
  BUNDLE="${BUNDLE:-$was_bundle}" TEAM="${TEAM:-$was_team}" PHONE="${PHONE:-$was_phone}"
fi
bundle="${BUNDLE:-com.lemons.voce.iphone}"
# Fifteen minutes at most: a build that hangs would keep Voce from ever trying again.
build() { perl -e 'alarm 900; exec @ARGV' xcodebuild -quiet -project ios/Voce.xcodeproj -scheme Voce -derivedDataPath build/iphone "$@" PRODUCT_BUNDLE_IDENTIFIER="$bundle" build; }
if [[ "${1:-}" == check ]]; then
  build -destination generic/platform=iOS CODE_SIGNING_ALLOWED=NO
  echo "It compiles."; exit 0
fi
# Asked for a permit behind a locked screen, Xcode 27 forgets the Apple account.
unlocked() { [[ "$(ioreg -n Root -d1)" != *'"CGSSessionScreenIsLocked"=Yes'* ]] || { echo "The Mac is locked: unlock it first."; exit 4; }; }
unlocked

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
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
devices="$work/devices"
xcrun devicectl list devices --timeout 60 --json-output "$devices" > /dev/null
phone="${PHONE:-$(phones "$devices")}"
[[ -n "$phone" && "$phone" != *$'\n'* ]] || { echo "Which iPhone? Connect it with a cable, unlock it and tap Trust, or PHONE=<udid>. Found: ${phone:-none}"; exit 1; }
near() { python3 - "$devices" "$phone" <<'P'
import json, sys
ours = [d for d in json.load(open(sys.argv[1]))["result"]["devices"] if sys.argv[2] in json.dumps(d)]
sys.exit(not any(d.get("connectionProperties", {}).get("transportType") for d in ours))
P
}
near || { echo "The iPhone is not here: same Wi-Fi as the Mac, or a cable."; exit 3; }

# Xcode signs again with the permit it has, even if it ends tomorrow. Put aside, it asks for a new one.
expiry() { security cms -D -i "$1" 2>/dev/null | plutil -extract "$2" raw - 2>/dev/null || true; }
mkdir -p build/old-permits
find build/old-permits -name '*.mobileprovision' -mtime +30 -delete
for permit in ~/Library/Developer/Xcode/UserData/"Provisioning Profiles"/*.mobileprovision; do
  if [[ -f "$permit" && "$(expiry "$permit" Entitlements.application-identifier)" == "$team.$bundle" ]]; then mv "$permit" build/old-permits/; fi
done
app=build/iphone/Build/Products/Release-iphoneos/Voce.app
new="$app/embedded.mobileprovision"
if ! build -destination "id=$phone" -allowProvisioningUpdates -allowProvisioningDeviceRegistration DEVELOPMENT_TEAM="$team" 2>&1 | tee "$work/build"; then
  if grep -qiE "No Accounts?|session has expired|Xcode-Username|Unable to log in|sign in" "$work/build"; then
    echo "Apple wants the account again: Xcode > Settings > Apple Accounts."; exit 5
  fi
  exit 1
fi
codesign -d --extract-certificates="$work/signer" "$app" 2> /dev/null
signer="$(shasum "$work/signer0" | cut -d' ' -f1)"
permit="$(expiry "$new" UUID)"
[[ "$permit" =~ ^[0-9A-Fa-f-]{36}$ ]] || { echo "The build has no permit in it."; exit 1; }

# iOS opens an app if any permit on the phone names whoever signed it. So for an app signed by the same certificate a new
# permit is enough: it takes a second, over Wi-Fi too, and the app is not touched. Once it is there, the one this script
# had put before goes; whatever else is on the phone is somebody else's.
if [[ "${1:-}" == renew && "$bundle $team $phone $signer" == "$was_bundle $was_team $was_phone $was_signer" ]]; then
  xcrun devicectl device profile install --device "$phone" --timeout 60 "$new" > /dev/null
  xcrun devicectl device profile list --device "$phone" --type provisioning --timeout 60 --json-output "$work/permits" > /dev/null
  grep -qi "$permit" "$work/permits" || { echo "The phone does not have the new permit."; exit 1; }
  if [[ -n "$was_permit" && "$was_permit" != "$permit" ]] && old="$(grep -iom1 "$was_permit" "$work/permits")"; then
    xcrun devicectl device profile remove --device "$phone" --timeout 60 "$old" > /dev/null || true
  fi
else
  xcrun devicectl device install app --device "$phone" --timeout 300 "$app"
fi
# Voce on the Mac reads when to do it again.
defaults write com.lemons.voce phoneApp "$bundle $team $phone $signer $permit"
defaults write com.lemons.voce phoneAppUntil -date "$(expiry "$new" ExpirationDate)"
echo "Voce is on the iPhone. It opens until $(expiry "$new" ExpirationDate)."
