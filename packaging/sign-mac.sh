#!/bin/zsh
# Signiert eine fertige App mit dem eigenen Zertifikat dieses Macs: packaging/sign-mac.sh <App>
set -euo pipefail
APP="$1"

# Feste Signatur statt ad-hoc: macOS merkt sich Freigaben (Audio-/Bildschirmaufnahme) an der Signatur.
# Ad-hoc ändert sich bei jedem Neubau, dann fragt macOS immer wieder. Darum ein selbst erstelltes
# Zertifikat in einem eigenen Schlüsselbund (nicht im Anmelde-Schlüsselbund), einmalig angelegt.
SIGN_DIR="$HOME/.config/volumizer-signing"
KC="$SIGN_DIR/volumizer.keychain-db"
KC_PW="volumizer-local"
IDENTITY="Volumizer Local Signing"
if [[ ! -f "$KC" ]]; then
  mkdir -p "$SIGN_DIR"
  TMP=$(mktemp -d)
  cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $IDENTITY
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
  openssl pkcs12 -export -legacy -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -out "$TMP/id.p12" -passout pass:$KC_PW 2>/dev/null \
  || openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/id.p12" -passout pass:$KC_PW
  security create-keychain -p "$KC_PW" "$KC"
  security set-keychain-settings "$KC"            # nicht automatisch sperren
  security import "$TMP/id.p12" -k "$KC" -P "$KC_PW" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$KC_PW" "$KC" >/dev/null
  rm -rf "$TMP"
  echo "Signatur-Zertifikat angelegt: $KC"
fi
chmod 700 "$SIGN_DIR"                              # andere Benutzer dieses Macs dürfen nicht an den Schlüssel
security unlock-keychain -p "$KC_PW" "$KC"
codesign --force --keychain "$KC" --sign "$IDENTITY" "$APP"
