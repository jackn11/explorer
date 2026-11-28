#!/bin/zsh
# Makes Explorer the Mac's file viewer, or Finder again. It changes two settings outside the app; `status`
# changes nothing.
#
#   scripts/default-file-viewer.sh status   what is set now
#   scripts/default-file-viewer.sh on       Explorer shows files other apps ask to be shown, and opens folders
#   scripts/default-file-viewer.sh off      both back to Finder (run this before Explorer is ever deleted)
#
# The two settings:
#   1. NSFileViewer in the global defaults (undocumented; what other file managers set): the app that
#      "Show in Finder", `open -R` and NSWorkspace's "select this file" go to. Absent means Finder.
#      `open -R <file>` then reaches Explorer, which selects the file.
#   2. The handler for folders (LSSetDefaultRoleHandlerForContentType, documented): the app `open <folder>`
#      and a folder chosen in Spotlight go to. macOS 27.0 refuses this for every app but Finder (error -50,
#      from the newer NSWorkspace.setDefaultApplication too), so `on` then writes the entry itself into Launch
#      Services' own list of handlers (the LSHandlers array of
#      ~/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist, the way other file
#      managers' instructions do it), after copying the file to ~/Library/Application Support/Explorer/Backups.
#      Launch Services reads that list when it starts, so the entry counts from the next login (or restart) on;
#      `status` says what is in the file and what Launch Services answers now. `off` takes the entry out.
# Apps notice after they are next started; nothing is restarted here.
MODE=${1:-status}
case "$MODE" in status|on|off) ;; *) echo "usage: $0 status|on|off" >&2; exit 2 ;; esac
# The installed app's identifier, else the one this repository builds with.
ID=""
for app in "$HOME/Applications/Explorer.app" "/Applications/Explorer.app"; do
  [[ -z $ID && -f "$app/Contents/Info.plist" ]] && ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist")
done
[[ -n $ID ]] || ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$(dirname "$0")/../Resources/Info.plist")
set -u
PLIST="$HOME/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist"
handler() {
  /usr/bin/swift - "$@" 2>/dev/null <<'SWIFT'
import CoreServices
import Foundation
let arguments = CommandLine.arguments.dropFirst()
if let wanted = arguments.first {
    let status = LSSetDefaultRoleHandlerForContentType("public.folder" as CFString, .all, wanted as CFString)
    print(status == noErr ? "folder handler set to \(wanted)" : "folder handler: macOS refused the documented call (error \(status))")
} else {
    let now = LSCopyDefaultRoleHandlerForContentType("public.folder" as CFString, .all)?.takeRetainedValue() as String?
    print("folder handler, as Launch Services answers now: \(now ?? "none set (Finder)")")
}
SWIFT
}
# The entry for folders in Launch Services' own list: show | add <bundle id> | remove
entry() {
  /usr/bin/swift - "$@" 2>/dev/null <<'SWIFT'
import Foundation
let domain = "com.apple.LaunchServices/com.apple.launchservices.secure" as CFString
let key = "LSHandlers" as CFString
let arguments = Array(CommandLine.arguments.dropFirst())
var handlers = (CFPreferencesCopyAppValue(key, domain) as? [[String: Any]]) ?? []
func isFolder(_ entry: [String: Any]) -> Bool { (entry["LSHandlerContentType"] as? String) == "public.folder" }
func save() -> Bool {
    CFPreferencesSetAppValue(key, handlers as CFArray, domain)
    return CFPreferencesAppSynchronize(domain)
}
switch arguments.first ?? "show" {
case "add":
    guard arguments.count > 1 else { print("no app named"); exit(2) }
    handlers.removeAll(where: isFolder)
    handlers.append(["LSHandlerContentType": "public.folder", "LSHandlerRoleAll": arguments[1],
                     "LSHandlerPreferredVersions": ["LSHandlerRoleAll": "-"],
                     "LSHandlerModificationDate": Int(Date().timeIntervalSinceReferenceDate)])
    print(save() ? "folder entry written to Launch Services' list: \(arguments[1])" : "folder entry NOT written")
case "remove":
    let had = handlers.contains(where: isFolder)
    handlers.removeAll(where: isFolder)
    print(!had ? "no folder entry in Launch Services' list" : (save() ? "folder entry taken out of Launch Services' list" : "folder entry NOT taken out"))
default:
    let found = handlers.first(where: isFolder)?["LSHandlerRoleAll"] as? String
    print("folder entry in Launch Services' list: \(found ?? "none (Finder)")")
}
SWIFT
}
viewer() { defaults read -g NSFileViewer 2>/dev/null || echo "not set (Finder)"; }
backup() {
  [[ -f "$PLIST" ]] || return 0
  mkdir -p "$HOME/Library/Application Support/Explorer/Backups"
  local copy="$HOME/Library/Application Support/Explorer/Backups/launchservices.secure-$(date +%Y%m%d-%H%M%S).plist"
  cp -p "$PLIST" "$copy" && echo "copy of Launch Services' list kept: ${copy/#$HOME/~}"
}
case "$MODE" in
  status)
    echo "file viewer: $(viewer)"
    entry show
    handler
    ;;
  on)
    [[ -d "$HOME/Applications/Explorer.app" || -d "/Applications/Explorer.app" ]] || { echo "Explorer is not installed; nothing changed."; exit 1; }
    defaults write -g NSFileViewer -string "$ID"
    echo "file viewer: $(viewer)"
    if handler "$ID" | tee /dev/stderr | grep -q "refused"; then
      # Refused: the entry goes into Launch Services' own list by hand (see the top of this script).
      if entry show | grep -q "list: $ID\$"; then
        echo "folder entry is in Launch Services' list already: $ID"
      else
        backup
        entry add "$ID"
      fi
    fi 2>&1
    handler
    echo "Undo with: scripts/default-file-viewer.sh off"
    ;;
  off)
    defaults delete -g NSFileViewer 2>/dev/null || true
    echo "file viewer: $(viewer)"
    if entry show | grep -q "none (Finder)"; then
      echo "no folder entry in Launch Services' list"
    else
      backup
      entry remove
    fi
    handler
    ;;
esac
