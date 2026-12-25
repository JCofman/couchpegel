#!/bin/zsh
# Übersetzt Swift optimiert, auf allen Kernen und nur, was sich geändert hat:
#   tools/swiftc-cached.sh <Cache-Ordner> <Modul> <Ausgabe> <Quellen …>
# Der Cache-Ordner darf jederzeit gelöscht werden.
set -euo pipefail
CACHE=$1 MODULE=$2 OUT=$3; shift 3
mkdir -p "$CACHE"
# Zwei gleichzeitige Builds im selben Ordner würden sich die Zwischenstände zerschießen
zmodload zsh/system
: >> "$CACHE/lock"; zsystem flock "$CACHE/lock"
{
  print -r -- "{\"\": {\"swift-dependencies\": \"$CACHE/master.swiftdeps\"}"
  for f in "$@"; do
    o="$CACHE/${${f//\//-}:r}"
    print -r -- ", \"$f\": {\"object\": \"$o.o\", \"swift-dependencies\": \"$o.swiftdeps\"}"
  done
  print "}"
} > "$CACHE/files.json"
swiftc -O -incremental -enable-batch-mode -j "$(sysctl -n hw.ncpu)" \
  -parse-as-library -swift-version 5 -target arm64-apple-macos14.2 \
  -module-name "$MODULE" -output-file-map "$CACHE/files.json" \
  "$@" -o "$OUT"
