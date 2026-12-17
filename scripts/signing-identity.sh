#!/bin/bash
# One-time per Mac: a local code-signing identity, so macOS keeps Voce's microphone and automation
# permissions across updates. An ad-hoc signature changes with every build and macOS asks again each time.
# The key stays in the login keychain, non-extractable. The certificate is trusted for code signing only,
# for this user only. macOS asks for the login password once here, and once at the first signature.
set -euo pipefail
name="Voce Local Signing"
if security find-identity -v -p codesigning | grep -q "\"$name\""; then
    echo "Identity already present."
    exit 0
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/cert.conf" <<CONF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONF
# The system OpenSSL writes a PKCS#12 that the keychain can read.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work/cert.conf" \
    -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
pass=$(/usr/bin/openssl rand -hex 16)
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "$name" \
    -out "$work/id.p12" -passout "pass:$pass"
keychain="$HOME/Library/Keychains/login.keychain-db"
security import "$work/id.p12" -k "$keychain" -P "$pass" -T /usr/bin/codesign -x
security add-trusted-cert -r trustRoot -p codeSign -k "$keychain" "$work/cert.pem"
security find-identity -v -p codesigning | grep -q "\"$name\"" || { echo "Identity not usable." >&2; exit 1; }
echo "Identity ready: $name"
