#!/bin/zsh
# Erzeugt App-Symbol, Symbole der Chrome-Erweiterung und das README-Logo aus Volumizer/Brand.swift
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/AppIcon.iconset" browser-extension/icons
swiftc -parse-as-library -swift-version 5 -target arm64-apple-macos14.2 -module-name MakeIcons \
  Volumizer/Brand.swift tools/make-icons.swift -o "$T/make-icons"
"$T/make-icons" "$T/AppIcon.iconset" browser-extension/icons docs/images "$@"
iconutil -c icns "$T/AppIcon.iconset" -o Volumizer/AppIcon.icns
echo "Fertig: Volumizer/AppIcon.icns, browser-extension/icons, docs/images/icon.png"
