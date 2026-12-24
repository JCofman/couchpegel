#!/bin/zsh
# Baut die Mac-App ohne Xcode (nur Command Line Tools nötig) nach build/Couchpegel.app
set -euo pipefail
cd "$(dirname "$0")"

APP=build/Couchpegel.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -R Volumizer/*.lproj Volumizer/AppIcon.icns "$APP/Contents/Resources/"

swiftc -O -parse-as-library -swift-version 5 \
  -target arm64-apple-macos14.2 \
  -module-name Volumizer \
  Volumizer/*.swift \
  -o "$APP/Contents/MacOS/Couchpegel"

# Kennung und Zertifikat behalten den alten Namen Volumizer: daran hängen die macOS-Erlaubnisse und Einstellungen.
sed -e 's/$(EXECUTABLE_NAME)/Couchpegel/' \
    -e 's/$(PRODUCT_BUNDLE_IDENTIFIER)/com.example.volumizer/' \
    -e 's/$(PRODUCT_NAME)/Couchpegel/' \
    -e 's/$(MARKETING_VERSION)/0.2/' \
    -e 's/$(CURRENT_PROJECT_VERSION)/2/' \
    Volumizer/Info.plist > "$APP/Contents/Info.plist"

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
echo "Fertig: $APP"
