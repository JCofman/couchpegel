#!/bin/zsh
# Offline-Tests ohne App-Neustart: ./tests/run.sh   (Extension: tests/extension.html über einen lokalen Webserver)
set -euo pipefail
cd "$(dirname "$0")/.."
python3 tests/strings.py
C=build/cache; mkdir -p $C
SRC=($(ls Volumizer/*.swift | grep -v VolumizerApp.swift))
build() { tools/swiftc-cached.sh $C/test-$1 T $C/$1 $SRC tests/$1.swift }
# Testsprache nur neu aufnehmen, wenn sich der Text ändert
TEXT="Ich habe dir doch gesagt, dass wir heute Abend nicht dorthin gehen können. Warum hörst du mir nie zu? Es ist nicht so einfach, wie du denkst. Damals war alles anders, wir hatten Zeit und wir hatten uns. Komm, setz dich zu mir und erzähl mir, was wirklich passiert ist."
if [[ ! -s $C/speech.wav || "$(cat $C/speech.txt 2>/dev/null)" != "$TEXT" ]]; then
  say -v Anna -o $C/speech-new.wav --data-format=LEF32@48000 "$TEXT"
  mv $C/speech-new.wav $C/speech.wav; print -r -- "$TEXT" > $C/speech.txt
fi
build balance & P1=$!
build repeats & P2=$!
wait $P1; wait $P2
$C/balance $C/speech.wav --check
$C/repeats "$@"
