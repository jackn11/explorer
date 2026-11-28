#!/bin/bash
# Runs the tests with pictures switched on: the picture tests photograph windows (behind the desktop
# picture, never on screen) into build/snapshots/ for a look. The screen must be unlocked: a locked Mac
# lets no app's windows be photographed. EXPLORER_TEST_FILTER narrows the run, as for scripts/test.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
rm -rf build/snapshots
mkdir -p build/snapshots
EXPLORER_SNAPSHOT_DIR="$PWD/build/snapshots" scripts/test.sh
ls -1 build/snapshots | sed 's/^/snapshot: /'
