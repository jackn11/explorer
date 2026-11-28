#!/bin/bash
# Makes the README's pictures again: docs/images/1-columns.png to 5-semantic-search.png, taken of Explorer's
# real window (behind the desktop picture, never on screen, drawn as the window in front without taking the
# keyboard) over a folder of made-up files with a made-up
# sidebar (Tests/ExplorerAppTests/ReadmePictures.swift; the files are written to /Users/Shared/Explorer Demo
# and taken away again), and docs/images/icon.png from the app's icon. The screen must be unlocked.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/build/readme-pictures"
rm -rf "$OUT"
mkdir -p "$OUT" docs/images
EXPLORER_SNAPSHOT_DIR="$OUT" EXPLORER_TEST_FILTER=ReadmePictures scripts/test.sh
# Converted to sRGB: a picture of a window carries the colour profile of the display it was drawn for,
# which names that display.
for picture in "$OUT"/*.png; do
  sips --matchTo "/System/Library/ColorSync/Profiles/sRGB Profile.icc" "$picture" --out "docs/images/$(basename "$picture")" > /dev/null
done
sips -s format png -Z 256 Resources/AppIcon.icns --out docs/images/icon.png > /dev/null
ls -1 docs/images
