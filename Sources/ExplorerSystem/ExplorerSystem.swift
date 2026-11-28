// ExplorerSystem: what Explorer reads from, or hands to, macOS and Finder.
//
// Finder's own settings, Finder's sidebar lists (so the two sidebars match), mounted volumes. Nothing here
// has UI.
//
//   FinderPreferences        a snapshot of the Finder and system settings Explorer follows
//   FinderViewOptions        the per-view parts of that snapshot (list, column, icon, gallery)
//   Volume, VolumeMonitor    the mounted volumes Finder would show, kept current, and Eject
//   SidebarModel             the sidebar's sections and rows
//   SidebarLists             Finder's Favorites and Locations lists, read through the C target
//   SidebarTags              Finder's sidebar tags, read from its list file
//   SidebarBuilder           the rules that turn all of the above into the sidebar's rows
//   SidebarStore             the live sidebar: re-reads when a list, a volume or the tags change
//
// Everything that reads a disk or talks to a system service does so on a queue of its own and reports back
// on the main actor; a slow or hung volume can stall one of those queues, never the UI.

import Foundation

extension DispatchQueue {
    /// Runs blocking work on this queue and returns its result to the caller.
    ///
    /// Used instead of a detached task for calls that may wait on a disk or a system service: a call that
    /// hangs then occupies this queue's thread, not one of the few threads Swift's tasks share.
    func perform<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result {
        await withCheckedContinuation { continuation in
            self.async {
                continuation.resume(returning: work())
            }
        }
    }
}
