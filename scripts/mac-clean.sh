#!/bin/bash
# Finds what a test run that was stopped in the middle may have left behind: scratch folders named
# explorer-tests-<uuid> (in the temporary folder and in /Users/Shared), disk images attached from them,
# and test processes still running. With --fix it takes them away.
set -uo pipefail
cd "$(dirname "$0")/.."
FIX=0
[[ "${1:-}" == "--fix" ]] && FIX=1
found=0
while read -r device mount; do
  [[ -n "$device" ]] || continue
  found=1; echo "disk image: $device ($mount)"
  [[ $FIX == 1 ]] && hdiutil detach -force "$device" > /dev/null
done < <(hdiutil info | awk '/^image-path/ { image = $0 } /^\/dev\/disk[0-9]+s?[0-9]*\t/ && image ~ /explorer-tests-/ { print $1, $NF }')
for folder in "${TMPDIR:-/tmp}"/explorer-tests-* /Users/Shared/explorer-tests-*; do
  [[ -e "$folder" ]] || continue
  found=1; echo "scratch folder: $folder"
  [[ $FIX == 1 ]] && rm -rf "$folder"
done
for pid in $(pgrep -f "$PWD/.build/.*(ExplorerPackageTests|xctest|swiftpm-testing-helper)" || true); do
  found=1; echo "test process: $pid"
  [[ $FIX == 1 ]] && kill "$pid"
done
if [[ $found == 0 ]]; then echo "nothing left behind"; elif [[ $FIX == 0 ]]; then echo "run with --fix to take these away"; fi
