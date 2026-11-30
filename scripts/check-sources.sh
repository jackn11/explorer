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
# A drag destination's optional calls (the end of a drag, periodic updates, a change of the dragged items) are
# not methods of every system view: NSView, NSTableView and NSOutlineView have no draggingEnded:, and Swift lets
# a subclass pass the call on all the same. Passed on to a class that has none, it raises an exception inside
# the system's own end of the drag, and the system then takes a drag to be in progress for as long as the app
# runs. So such a call is passed on only on a line that first asks whether there is anything to pass it on to.
unasked=$(grep -rnE 'super\.(draggingEnded|wantsPeriodicDraggingUpdates|updateDraggingItems)\b' Sources --include='*.swift' | grep -vE ':[0-9]+:\s*(//|if )' || true)
if [ -n "$unasked" ]; then
  echo "check-sources: an optional drag call is passed on to the system class without asking whether it has one (instancesRespond(to:)):"
  echo "$unasked" | sed 's/^/  /'
  status=1
fi
# A picture is shown in a DisplayImageView. The system's image view signs up to be given dragged files even
# when it takes none, and a drag over it then goes to it and not to the list or the page it lies in: files
# could not be dropped on a folder's picture in the icon view.
plain=$(grep -rnE 'NSImageView\(|:[[:space:]]*NSImageView\b' Sources --include='*.swift' | grep -v '^Sources/ExplorerApp/Views/DisplayImageView.swift:' | grep -vE ':[0-9]+:[[:space:]]*//' || true)
if [ -n "$plain" ]; then
  echo "check-sources: a picture is shown in the system's image view, which takes drags away from what it lies in (use DisplayImageView):"
  echo "$plain" | sed 's/^/  /'
  status=1
fi
exit $status
