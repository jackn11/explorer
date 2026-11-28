#!/bin/bash
# Fails when UI code reaches outside the app anywhere but through Sources/ExplorerApp/Services (sounds, the
# clipboard, other apps, putting windows or dialogs on screen, stored settings), and when the package gains
# a dependency. Tests run on a Mac someone is working on; this is what keeps them unable to disturb that person.
# Run by scripts/test.sh and scripts/build-app.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
status=0
forbid() {  # forbid <regex> <why>
  local hits
  hits=$(grep -rnE "$1" Sources/ExplorerApp --include='*.swift' | grep -v '^Sources/ExplorerApp/Services/' | grep -vE '^[^:]+:[0-9]+:\s*//' || true)
  if [ -n "$hits" ]; then
    echo "check-sources: $2 (use AppServices instead):"
    echo "$hits" | sed 's/^/  /'
    status=1
  fi
}
forbid 'NSSound\b' 'sound played directly'
forbid 'NSPasteboard\.general' 'general pasteboard used directly'
forbid 'NSWorkspace\.shared\.(open|activateFileViewerSelecting|selectFile|recycle|duplicate)' 'NSWorkspace used directly to open or change things'
forbid '\.runModal\(' 'modal dialog run directly'
forbid 'makeKeyAndOrderFront\(|orderFrontRegardless\(' 'window put on screen directly'
forbid 'NS(App|Application\.shared)\.activate\(' 'app activated directly'
forbid 'popUpContextMenu\(|\.popUp\(positioning' 'menu popped up directly'
forbid 'UserDefaults\b' 'user defaults used directly (use services.store)'
if grep -nE '^\s*dependencies:\s*\[\s*\.package|\.package\(' Package.swift; then
  echo "check-sources: Package.swift declares a package dependency; Explorer has none."
  status=1
fi
exit $status
