import Foundation

/// Where an item the record of changes knows is now.
public enum Whereabouts: Equatable, Sendable {
    /// At the recorded place, and it is the same item.
    case there
    /// Something is at the recorded place, but not the item that was put there, and that item is nowhere
    /// else: most often an app saved over it the safe way (a new file renamed over the old one).
    case changedSince
    /// Not at the recorded place; found by its file number at this place.
    case movedTo(URL)
    /// Found in a Trash folder.
    case inTrash(URL)
    /// No item with that file number any more: deleted, the Trash emptied, or taken to another disk.
    case gone
    /// The disk it was on is not connected.
    case diskNotConnected
}

/// Finds an item again from what was written down about it: the recorded path first (so a file edited in
/// place is still found there), then its file number on its volume (`fsgetpath`), which follows renames
/// and moves within the volume. About 14 microseconds a lookup, so a page asks only for the rows it shows.
public enum ItemFinder {
    /// Where the item recorded at `path` with `identity` is now. `trashFolders` are the folders that count
    /// as a Trash (the app passes every Trash it knows, iCloud Drive's included); a path through a folder
    /// named `.Trash` or `.Trashes` counts too.
    public static func whereabouts(path: URL, identity: FileIdentity?, trashFolders: [URL] = []) -> Whereabouts {
        let here = ChangedItem.read(path)
        guard let identity else {
            // Nothing identifies it: what is at the place is believed to be it.
            return here != nil ? place(path, trashFolders: trashFolders, ifMoved: false) : .gone
        }
        if let here, here.identity == identity {
            return place(path, trashFolders: trashFolders, ifMoved: false)
        }
        guard let mount = mountPoint(ofVolume: identity.volume, near: path) else { return .diskNotConnected }
        if let found = Self.path(of: identity.file, onVolumeAt: mount),
           Location.key(found) != Location.key(path) {
            return place(found, trashFolders: trashFolders, ifMoved: true)
        }
        return here != nil ? .changedSince : .gone
    }

    /// `.there` or `.movedTo`, or `.inTrash` when the place is in a Trash.
    private static func place(_ url: URL, trashFolders: [URL], ifMoved: Bool) -> Whereabouts {
        if isInTrash(url, trashFolders: trashFolders) { return .inTrash(url) }
        return ifMoved ? .movedTo(url) : .there
    }

    /// True for a place inside one of `trashFolders`, or under a folder named `.Trash` or `.Trashes`.
    public static func isInTrash(_ url: URL, trashFolders: [URL]) -> Bool {
        let path = url.standardized.path
        if path.contains("/.Trash/") || path.contains("/.Trashes/") { return true }
        guard !trashFolders.isEmpty else { return false }
        // Both sides resolved the same way, so "/var" and "/private/var" (and links) agree.
        let resolved = url.resolvingSymlinksInPath().path
        return trashFolders.contains { folder in
            let base = folder.resolvingSymlinksInPath().path
            return resolved.hasPrefix(base.hasSuffix("/") ? base : base + "/")
        }
    }

    /// The path of the item with file number `file` on the volume mounted at `mount`, if it is still there.
    /// The system answers with the volume's own path (for the start-up disk's data volume that begins with
    /// /System/Volumes/Data); the path the rest of the system uses for the same item is preferred.
    public static func path(of file: UInt64, onVolumeAt mount: URL) -> URL? {
        var info = statfs()
        guard mount.withUnsafeFileSystemRepresentation({ statfs($0!, &info) }) == 0 else { return nil }
        var fsid = info.f_fsid
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let length = fsgetpath(&buffer, buffer.count, &fsid, file)
        guard length > 0 else { return nil }
        let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        let data = "/System/Volumes/Data"
        if path.hasPrefix(data + "/") {
            let short = String(path.dropFirst(data.count))
            if FileChanges.isSameItem(URL(fileURLWithPath: short), URL(fileURLWithPath: path)) { return URL(fileURLWithPath: short) }
        }
        return URL(fileURLWithPath: path)
    }

    /// Where the volume a `FileIdentity` names is mounted: the volume of the nearest existing folder of
    /// `near` when it is that one, else the connected volume with that UUID; or the volume string is itself
    /// the mount path (a volume without a UUID). Nil when no such volume is connected.
    public static func mountPoint(ofVolume volume: String, near: URL? = nil) -> URL? {
        if volume.hasPrefix("/") {
            return FileChanges.exists(URL(fileURLWithPath: volume)) ? URL(fileURLWithPath: volume, isDirectory: true) : nil
        }
        var folder = near?.deletingLastPathComponent()
        while let current = folder, current.path != "/" {
            if FileChanges.exists(current) {
                let values = try? current.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeURLKey])
                if values?.volumeUUIDString == volume, let url = values?.volume { return url }
                break
            }
            folder = current.deletingLastPathComponent()
        }
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeUUIDStringKey], options: []) ?? []
        return mounted.first { url in
            (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString == volume
        }
    }
}
