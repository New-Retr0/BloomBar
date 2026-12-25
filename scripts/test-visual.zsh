#!/bin/zsh
# Run an offscreen fixture pass. A fresh folder prevents stale PNGs hiding
# failures. Retain failed renders under build/ for local investigation.
set -euo pipefail
cd "${0:A:h:h}"
binary="build/BloomBar for Darkbloom.app/Contents/MacOS/BloomBar"
[[ -x "$binary" ]] || { print -u2 'Run ./build-menu-bar.sh --distribution first.'; exit 1; }
output=$(mktemp -d "$PWD/build/snapshots.XXXXXX")
print -r -- "Checking snapshots in $output"
"$binary" --snapshot "$output"
/usr/bin/swift scripts/check-snapshots.swift "$output"
rm -rf "$output"
