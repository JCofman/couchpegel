#!/bin/zsh
# Offline-Tests ohne App-Neustart: ./tests/run.sh   (Extension: tests/extension.html über einen lokalen Webserver)
set -euo pipefail
cd "$(dirname "$0")/.."
python3 tests/strings.py
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
SRC=($(ls Volumizer/*.swift | grep -v VolumizerApp.swift))
B=(swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos14.2 -module-name T)
say -v Anna -o $T/sp.wav --data-format=LEF32@48000 "Ich habe dir doch gesagt, dass wir heute Abend nicht dorthin gehen können. Warum hörst du mir nie zu? Es ist nicht so einfach, wie du denkst. Damals war alles anders, wir hatten Zeit und wir hatten uns. Komm, setz dich zu mir und erzähl mir, was wirklich passiert ist."
$B $SRC tests/balance.swift -o $T/balance & P1=$!
$B $SRC tests/repeats.swift -o $T/repeats & P2=$!
$B $SRC tests/hotkey.swift -o $T/hotkey & P3=$!
wait $P1; wait $P2; wait $P3
$T/hotkey
$T/balance $T/sp.wav --check
$T/repeats "$@"
