#!/bin/bash
# Explorer's own log lines: scripts/mac-logs.sh [how far back, default 1h]. The app writes counts, times
# and fixed words there, never a file's name or a path.
ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$(dirname "$0")/../Resources/Info.plist")
/usr/bin/log show --last "${1:-1h}" --info --style compact --predicate "subsystem == \"$ID\""
