#!/bin/zsh
# Baut die Mac-App ohne Xcode (nur Command Line Tools nötig) nach build/Couchpegel.app
set -euo pipefail
cd "$(dirname "$0")"

APP=build/Couchpegel.app
VERSION=$(<VERSION)
# Fertige Pakete (packaging/) bekommen eine eigene, endgültige Kennung.
BUNDLE_ID="${COUCHPEGEL_BUNDLE_ID:-com.example.volumizer}"
rm -rf "$APP"
mkdir -p build/cache "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -R Volumizer/*.lproj Volumizer/AppIcon.icns browser-extension "$APP/Contents/Resources/"
find "$APP" -name .DS_Store -delete

# Erst in den Cache, dann kopieren: das Signieren ändert die Datei in der App
tools/swiftc-cached.sh build/cache/app Volumizer build/cache/Couchpegel Volumizer/*.swift
cp build/cache/Couchpegel "$APP/Contents/MacOS/Couchpegel"

# Kennung und Zertifikat behalten den alten Namen Volumizer: daran hängen die macOS-Erlaubnisse und Einstellungen.
sed -e 's/$(EXECUTABLE_NAME)/Couchpegel/' \
    -e 's/$(PRODUCT_BUNDLE_IDENTIFIER)/'"$BUNDLE_ID"'/' \
    -e 's/$(PRODUCT_NAME)/Couchpegel/' \
    -e 's/$(MARKETING_VERSION)/'"$VERSION"'/' \
    -e 's/$(CURRENT_PROJECT_VERSION)/'"$VERSION"'/' \
    Volumizer/Info.plist > "$APP/Contents/Info.plist"

# --no-sign: nur bauen (Homebrew baut abgeschottet, dort signiert erst der Befehl `couchpegel`)
[[ "${1:-}" == "--no-sign" ]] || packaging/sign-mac.sh "$APP"
echo "Fertig: $APP"
