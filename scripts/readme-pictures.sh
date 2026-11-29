#!/bin/bash
# Makes the README's pictures again: docs/images/1-columns.png, 5-semantic-search.png and 6-filing.png, taken
# of Explorer's real window (behind the desktop picture, never on screen, drawn as the window in front without
# taking the keyboard) over a folder of made-up files with a made-up sidebar
# (Tests/ExplorerAppTests/ReadmePictures.swift, and FilingPictures.swift for the Filing page; the files are
# written to /Users/Shared/Explorer Demo and taken away again), and docs/images/icon.png from the app's icon.
# The screen must be unlocked.
# The test takes a picture of every view; the ones the README does not show (list, icons, gallery) stay in
# build/readme-pictures.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/build/readme-pictures"
rm -rf "$OUT"
mkdir -p "$OUT" docs/images
EXPLORER_SNAPSHOT_DIR="$OUT" EXPLORER_TEST_FILTER='ReadmePictures|FilingPictures' scripts/test.sh
# Converted to sRGB: a picture of a window carries the colour profile of the display it was drawn for,
# which names that display.
for name in 1-columns 5-semantic-search 6-filing; do
  sips --matchTo "/System/Library/ColorSync/Profiles/sRGB Profile.icc" "$OUT/$name.png" --out "docs/images/$name.png" > /dev/null
done
sips -s format png -Z 256 Resources/AppIcon.icns --out docs/images/icon.png > /dev/null
ls -1 docs/images
