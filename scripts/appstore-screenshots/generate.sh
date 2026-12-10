#!/usr/bin/env bash
# Composes App Store screenshots from the raw captures in out/raw (see capture.sh).
# Writes fastlane/screenshots/<locale>/ for iPhone (1320x2868) and iPad (ipad-*-2064x2752).
# Does not build or launch the simulator.
#
# Usage: scripts/appstore-screenshots/generate.sh [locale ...]
# With no arguments, composes en-US.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"

LOCALES=("$@")
if [ ${#LOCALES[@]} -eq 0 ]; then
  LOCALES=(en-US)
fi

missing=()
for locale in "${LOCALES[@]}"; do
  for kind in iphone ipad; do
    if [ ! -d "$DIR/out/raw/$locale/$kind" ]; then
      missing+=("$locale/$kind")
    fi
  done
done
if [ ${#missing[@]} -gt 0 ]; then
  echo "No raw captures in out/raw for: ${missing[*]}" >&2
  echo "generate.sh only recomposes existing captures. Run capture.sh for those locales first." >&2
  exit 1
fi

mkdir -p "$DIR/out"
swiftc -O "$DIR/compose.swift" -o "$DIR/out/compose"

for locale in "${LOCALES[@]}"; do
  out="$REPO/fastlane/screenshots/$locale"
  rm -rf "$out"
  "$DIR/out/compose" "$locale" "$DIR/out/raw/$locale" "$out" "$DIR/captions.json"
  count="$(find "$out" -name '*.png' | wc -l | tr -d ' ')"
  echo "$locale: $count screenshots"
  if [ "$count" -lt 1 ]; then
    echo "No screenshots were written for $locale" >&2
    exit 1
  fi
done
