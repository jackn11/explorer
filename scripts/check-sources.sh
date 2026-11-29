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
# One package dependency only: Sparkle, which installs updates, used only in Services/Updates.swift.
others=$(grep -nE '\.package\(' Package.swift | grep -v 'https://github.com/sparkle-project/Sparkle"' || true)
if [ -n "$others" ]; then
  echo "check-sources: Package.swift declares a package dependency other than Sparkle:"
  echo "$others" | sed 's/^/  /'
  status=1
fi
sparkle=$(grep -rln '^import Sparkle' Sources Tests --include='*.swift' | grep -vx 'Sources/ExplorerApp/Services/Updates.swift' || true)
if [ -n "$sparkle" ]; then
  echo "check-sources: Sparkle imported outside Sources/ExplorerApp/Services/Updates.swift:"
  echo "$sparkle" | sed 's/^/  /'
  status=1
fi
# A context menu goes to AppKit through ContextMenus.shown, which keeps the system's Services out of it (for
# files those are Finder's own: "Show in Finder", "Show Info in Finder").
for file in $(grep -rlE 'func menu\(for event: NSEvent\)' Sources/ExplorerApp --include='*.swift'); do
  handed=$(grep -cE 'func menu\(for event: NSEvent\)' "$file")
  through=$(grep -c 'ContextMenus\.shown(' "$file" || true)
  if [ "$through" -lt "$handed" ]; then
    echo "check-sources: $file hands AppKit a context menu without ContextMenus.shown"
    status=1
  fi
done
exit $status
