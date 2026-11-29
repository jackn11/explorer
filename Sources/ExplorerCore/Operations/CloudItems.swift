import Foundation

/// Items kept in iCloud whose contents are not on this Mac, and sending for them.
///
/// Such an item is downloaded before it can leave iCloud, as its move is made: most of a second even for the
/// smallest file, where every other move takes a few milliseconds. A filing that moved several out paid that for
/// each, one after another (eight files of 4 KB: 4.6 s). Sent for together before anything moves, they come down
/// side by side, and each move waits only for what is still on its way (the same eight: 1.1 s).
public enum CloudItems {
    /// True for an item in iCloud whose contents are not on this Mac. Asking fetches nothing.
    public static func isAway(_ url: URL) -> Bool {
        DatalessFiles.withoutFetching {
            var fresh = url
            fresh.removeAllCachedResourceValues()
            guard let values = try? fresh.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]) else { return false }
            return values.isUbiquitousItem == true && values.ubiquitousItemDownloadingStatus == .notDownloaded
        }
    }

    /// True for a place in iCloud: the folder itself or, where it is not there yet, the nearest folder above it
    /// that is.
    public static func isInCloud(_ folder: URL) -> Bool {
        var walk = folder.standardizedFileURL
        while !FileChanges.exists(walk), walk.path != "/" { walk = walk.deletingLastPathComponent() }
        return (try? walk.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
    }

    /// Asks iCloud for the contents of each item. Returns at once: they come down in the system's own time, and a
    /// move made meanwhile waits for its own.
    public static func sendFor(_ items: [URL]) {
        for item in items { try? FileManager.default.startDownloadingUbiquitousItem(at: item) }
    }
}
