import Darwin
import Foundation

/// Empty Trash: everything in the Trash folders is removed for good.
///
/// Nothing outside a Trash folder is ever touched: each item is checked to be inside one
/// (`Paths.isInTrash`) right before it is removed, whatever folders the caller hands in. Items are removed
/// one at a time, coordinated with other programs, and the work can be stopped between two items. A locked
/// item, or one that may not be removed, stays, and is reported. Not undoable, as in Finder.
///
/// The calls block: use them away from the main thread.
public enum TrashEmptier {
    /// What became of the items.
    public struct Outcome: Sendable, Equatable {
        /// How many items were removed.
        public var removed = 0
        /// The items that are still there: locked, or not permitted.
        public var kept: [URL] = []
        /// True when the work was stopped before the last item.
        public var stopped = false

        public init(removed: Int = 0, kept: [URL] = [], stopped: Bool = false) {
            self.removed = removed
            self.kept = kept
            self.stopped = stopped
        }
    }

    /// The items directly inside the Trash folders, hidden ones too, without each folder's own settings
    /// file (`.DS_Store`, in which Finder keeps where things came from). Folders that are no Trash folder
    /// give nothing.
    public static func items(in trashFolders: [URL]) -> [URL] {
        var result: [URL] = []
        for folder in trashFolders where Paths.isInTrash(folder.path) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names.sorted() where name != ".DS_Store" {
                result.append(folder.appendingPathComponent(name))
            }
        }
        return result
    }

    /// Removes the items for good. `control` shows how far the work is (files done of files in all) and
    /// stops it.
    public static func empty(_ items: [URL], control: CopyControl = CopyControl()) -> Outcome {
        var outcome = Outcome()
        control.update { $0.filesTotal = items.count }
        for item in items {
            if control.isCancelled {
                outcome.stopped = true
                break
            }
            // The one rule that must hold whatever else goes wrong: only what is in a Trash goes.
            guard Paths.isInTrash(item.standardizedFileURL.path), isInsideATrashFolder(item) else {
                outcome.kept.append(item)
                continue
            }
            if remove(item) {
                outcome.removed += 1
            } else {
                outcome.kept.append(item)
            }
            control.update { $0.filesDone += 1 }
        }
        return outcome
    }

    /// True for an item that is in a Trash folder itself, not merely somewhere under a path with such a
    /// name in it reached through a link: the folder it is in, with links followed, is still a Trash.
    static func isInsideATrashFolder(_ item: URL) -> Bool {
        let parent = item.deletingLastPathComponent().resolvingSymlinksInPath()
        return Paths.isInTrash(parent.path)
    }

    /// Removes one item, coordinated. A locked file is left alone (Finder asks about those; here they stay
    /// and are reported).
    static func remove(_ item: URL) -> Bool {
        var info = stat()
        guard item.withUnsafeFileSystemRepresentation({ lstat($0, &info) }) == 0 else { return true }
        let locks = UInt32(UF_IMMUTABLE) | UInt32(SF_IMMUTABLE)
        if info.st_flags & locks != 0 { return false }
        var removed = false
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: item, options: .forDeleting, error: &coordinationError) { target in
            do {
                try FileManager.default.removeItem(at: target)
                removed = true
            } catch {
                removed = false
            }
        }
        return removed && coordinationError == nil
    }
}

/// File > Delete Immediately… (Option-Command-Delete): the selected items are removed for good, without
/// going to the Trash, after the question Finder asks. Not undoable, as in Finder.
///
/// Never a disk, the startup disk's top, the home folder or anything that holds it: those are refused
/// whatever the caller hands in. Locked items stay and are reported, as in Empty Trash.
public enum ImmediateDeletion {
    /// True for an item this may never remove.
    public static func isProtected(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        if path == "/" || path.isEmpty { return true }
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath().path
        // The home folder and everything that holds it ("/Users").
        if home == path || home.hasPrefix(path + "/") { return true }
        // A disk's top folder.
        if let volume = (try? url.resourceValues(forKeys: [.volumeURLKey]))?.volume,
           volume.standardizedFileURL.resolvingSymlinksInPath().path == path {
            return true
        }
        return false
    }

    /// Removes the items for good, outermost first (a folder and something inside it are one item).
    public static func delete(_ items: [URL], control: CopyControl = CopyControl()) -> TrashEmptier.Outcome {
        var outcome = TrashEmptier.Outcome()
        let items = FileOperations.outermost(items)
        control.update { $0.filesTotal = items.count }
        for item in items {
            if control.isCancelled {
                outcome.stopped = true
                break
            }
            if isProtected(item) || !TrashEmptier.remove(item) {
                outcome.kept.append(item)
            } else {
                outcome.removed += 1
            }
            control.update { $0.filesDone += 1 }
        }
        return outcome
    }
}
