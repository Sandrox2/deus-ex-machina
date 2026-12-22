#!/bin/bash
# Builds the iPhone app and puts it on your iPhone, by cable or over the same Wi-Fi. Needs Xcode with its iOS platform, an
# Apple account signed in there (Settings > Apple Accounts) and the phone paired with it. With a free account iOS stops
# opening the app after seven days: run this again, nothing has to be paired or typed a second time.
#   scripts/release-iphone.sh            build and install
#   scripts/release-iphone.sh check      only compile, without account or phone
#   TEAM=… PHONE=… BUNDLE=…              when there is more than one of them, or the app's name is already taken
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -version > /dev/null 2>&1 || { echo "Xcode is missing, or not selected: sudo xcode-select -s /Applications/Xcode.app"; exit 1; }
bundle="${BUNDLE:-com.lemons.voce.iphone}"
build() { xcodebuild -quiet -project ios/Voce.xcodeproj -scheme Voce -derivedDataPath build/iphone "$@" PRODUCT_BUNDLE_IDENTIFIER="$bundle" build; }
if [[ "${1:-}" == check ]]; then
  build -destination generic/platform=iOS CODE_SIGNING_ALLOWED=NO
  echo "It compiles."; exit 0
fi

# The team is in the certificate that Xcode made for the account. It stays out of the repository.
team="${TEAM:-$(security find-certificate -a -c "Apple Development" -p 2>/dev/null | python3 -c '
import re, subprocess, sys
pems = re.findall("-----BEGIN.*?END CERTIFICATE-----", sys.stdin.read(), re.S)
names = [subprocess.run(["openssl", "x509", "-noout", "-subject"], input=p, capture_output=True, text=True).stdout for p in pems]
print("\n".join(sorted({m[1] for n in names if (m := re.search(r"OU\s*=\s*(\w{10})", n))})))')}"
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || { echo "Which team? Xcode > Settings > Apple Accounts > Manage Certificates > + > Apple Development makes the certificate. With more than one: TEAM=<id>. Found: ${team:-none}"; exit 1; }
devices="$(mktemp)"; trap 'rm -f "$devices"' EXIT
xcrun devicectl list devices --json-output "$devices" > /dev/null
phone="${PHONE:-$(python3 - "$devices" <<'P'
import json, sys
def find(x, key):
    if isinstance(x, dict):
        if isinstance(x.get(key), str): yield x[key]
        for v in x.values(): yield from find(v, key)
    elif isinstance(x, list):
        for v in x: yield from find(v, key)
phones = [d for d in json.load(open(sys.argv[1]))["result"]["devices"] if "iPhone" in " ".join(find(d, "productType")) + " ".join(find(d, "deviceType"))]
print("\n".join(sorted({next(find(d, "udid"), "") for d in phones})))
P
)}"
[[ -n "$phone" && "$phone" != *$'\n'* ]] || { echo "Which iPhone? Pair it in Xcode (Window > Devices), or PHONE=<udid>. Found: ${phone:-none}"; exit 1; }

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
