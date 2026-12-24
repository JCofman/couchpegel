#!/bin/zsh
# Baut die Downloads für GitHub Releases nach build/release/. Veröffentlicht nichts.
set -euo pipefail
cd "$(dirname "$0")/.."
V=$(<VERSION); R=$PWD/build/release
rm -rf "$R"; mkdir -p "$R"
# In einer Kopie des letzten Commits bauen, damit nichts Unfertiges in den Download gerät
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
git archive HEAD | tar -x -C "$T"
(cd "$T" && COUCHPEGEL_BUNDLE_ID=io.github.jcofman.couchpegel ./build-mac.sh)
# --norsrc: sonst entstehen beim Entpacken mit unzip ._-Dateien, die die Signatur brechen
ditto -c -k --norsrc --keepParent "$T/build/Couchpegel.app" "$R/Couchpegel-$V.zip"
mv "$T/browser-extension" "$T/Couchpegel Chrome Extension"
ditto -c -k --norsrc --keepParent "$T/Couchpegel Chrome Extension" "$R/Couchpegel-Chrome-Extension-$V.zip"
(cd "$R" && shasum -a 256 *.zip | tee SHA256SUMS.txt)
