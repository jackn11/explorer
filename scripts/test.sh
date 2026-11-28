#!/bin/bash
# Runs the tests: scripts/test.sh, or EXPLORER_TEST_FILTER=<pattern> scripts/test.sh for some of them (a
# `swift test --filter` pattern; several joined with |).
#
# The UI tests make real windows, but outside every display or behind the desktop picture, and never
# give them the keyboard: you can keep working while they run. They never touch your files: what a test
# needs is made in a scratch folder named explorer-tests-<uuid> (in the temporary folder, or in
# /Users/Shared when Spotlight has to index it) and taken away again; scripts/mac-clean.sh finds any
# left behind. Some tests ask Spotlight and need a minute after the Mac wakes before they pass.
#
# A test run can end in the middle with status 0 when AppKit stops its run loop, so the tests that
# started are counted against the tests that finished.
set -uo pipefail
cd "$(dirname "$0")/.."
scripts/check-sources.sh || exit 1
mkdir -p build
LOG=build/test-$(date +%Y%m%d-%H%M%S).log
ARGS=()
[[ -n "${EXPLORER_TEST_FILTER:-}" ]] && ARGS=(--filter "$EXPLORER_TEST_FILTER")
swift test ${ARGS[@]+"${ARGS[@]}"} 2>&1 | tee "$LOG" | grep -E --line-buffered "error:|✘|Test run with"
STATUS=${PIPESTATUS[0]}
PLAIN=$(sed "s/\x1b\[[0-9;]*m//g" "$LOG")
STARTED=$(echo "$PLAIN" | grep "^◇ Test .* started\." | grep -vc "^◇ Test case " || true)
ENDED=$(echo "$PLAIN" | grep -v "^◇" | grep -cE "^[^[:space:]]+ Test .* (passed|failed) " || true)
if [[ $STATUS != 0 ]]; then
  echo "TESTS FAILED (full log: $LOG)"
  exit 1
fi
if (( STARTED != ENDED )); then
  echo "TESTS INCOMPLETE: $STARTED started, $ENDED finished; the test process ended early (full log: $LOG)"
  exit 1
fi
echo "tests passed (log: $LOG)"
