#!/bin/zsh
# Creates a self-signed code signing certificate "ShottrFree Dev" in the login keychain.
# macOS ties the Screen Recording permission to the app's signature; with a stable
# certificate the permission survives rebuilds. Run once. macOS will ask for your password
# to trust the certificate for code signing.
set -euo pipefail
NAME="ShottrFree Dev"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning | grep -q "\"$NAME\""; then
  echo "'$NAME' already exists."
  exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -subj "/CN=$NAME" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" \
  -addext "basicConstraints=critical,CA:false" 2>/dev/null

# SHA1/3DES: the keychain can't read OpenSSL 3+'s default (AES/PBKDF2) PKCS#12 encryption.
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
  -out "$TMP/id.p12" -passout pass:shottrfree -name "$NAME"

security import "$TMP/id.p12" -k "$KEYCHAIN" -P shottrfree -T /usr/bin/codesign
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem"

echo "Created '$NAME'."
security find-identity -v -p codesigning | grep "$NAME"
