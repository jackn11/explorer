import Foundation

/// Why a change to a file could not be made.
public enum FileChangeError: Error, Equatable, Sendable {
    /// Something with that name is already there.
    case nameTaken(URL)
    /// The item (or the folder it should go into) is not there.
    case notFound(URL)
    /// The system refused: permissions, a locked item, a read-only volume, or a missing privacy permission.
    case notPermitted(URL)
    /// The name is too long for the volume.
    case nameTooLong(URL)
    /// The item would have to go to another volume, which a plain move cannot do.
    case otherVolume(URL)
    /// A folder cannot be copied or moved into itself (or into a folder inside it).
    case intoItself(URL)
    /// The item, or something inside it, is locked: it can be copied but not moved to another disk.
    case locked(URL)
    /// The item changed while it was being copied to another disk; it was left where it was, and the
    /// copy was taken away.
    case changedWhileMoving(URL)
    /// The item was copied to another disk and could not be removed from where it was afterwards: it is
    /// in both places now.
    case sourceNotRemoved(URL)
    /// The disk the item should be copied to has less room than the item needs. Nothing was copied.
    case notEnoughSpace(URL)
    /// Anything else, with the system's own description.
    case other(String)

    static func from(errno code: Int32, at url: URL) -> FileChangeError {
        switch code {
        case EEXIST, ENOTEMPTY: return .nameTaken(url)
        case ENOENT, ENOTDIR: return .notFound(url)
        case EACCES, EPERM, EROFS: return .notPermitted(url)
        case ENAMETOOLONG: return .nameTooLong(url)
        case ENOSPC: return .notEnoughSpace(url)
        case EXDEV: return .otherVolume(url)
        default: return .other(String(cString: strerror(code)))
        }
    }
}

/// An item a change made or moved, with what identifies it later: undoing a change first checks that the
/// item at the place is still the one the change left there.
public struct ChangedItem: Equatable, Sendable {
    public let url: URL
    public let identity: FileIdentity?
    public let created: Date?

    public init(url: URL, identity: FileIdentity?, created: Date?) {
        self.url = url
        self.identity = identity
        self.created = created
    }

    /// The item at `url` as it is on disk now; nil when nothing is there.
    public static func read(_ url: URL) -> ChangedItem? {
        // Only what tells the item from another is asked of the system. (Everything a listing shows was read for
        // it, its kind and its tags among the rest: a tenth of a millisecond an item, for a question asked of
        // every item of the history at every reading of the Filing page, and of every item filed.)
        guard let facts = FileItemReader.identity(at: url) else { return nil }
        return ChangedItem(url: url, identity: facts.identity, created: facts.created)
    }

    /// True when the item at `url` now is this one: the same file identity (or, on a volume without
    /// lasting identities, the same creation date).
    public var isStillThere: Bool {
        guard let now = ChangedItem.read(url) else { return false }
        if let identity, let other = now.identity { return identity == other }
        return created != nil && created == now.created
    }

    /// True when something else is at `url` now: an item is there and it is known not to be this one.
    /// Nothing being there is not this (the move that follows says so itself), and neither is an item
    /// whose identity could never be read (in a folder the app may not look into).
    public var wasReplaced: Bool {
        guard identity != nil || created != nil, let now = ChangedItem.read(url) else { return false }
        if let identity, let other = now.identity { return identity != other }
        return created != now.created
    }
}

/// The changes Explorer makes to files itself, each one blocking, coordinated with other programs that
/// present the same files, and never replacing anything: a name that is taken is an error, not an
/// invitation. Call them away from the main thread.
public enum FileChanges {
    /// Renames or moves an item within one volume. Nothing at `destination` is ever replaced.
    ///
    /// A change of case only ("readme" to "README" on a volume that does not tell the two apart) is the
    /// one rename whose destination "exists": it is the item itself, and is renamed plainly.
    public static func move(_ source: URL, to destination: URL) throws(FileChangeError) {
        var failure: FileChangeError?
        var coordinationError: NSError?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: source, options: .forMoving, writingItemAt: destination, options: .forReplacing,
                               error: &coordinationError) { from, to in
            let result: Int32
            if isSameItem(from, to), !areTwoNamesOfOneFile(from, to) {
                result = from.withUnsafeFileSystemRepresentation { old in
                    to.withUnsafeFileSystemRepresentation { new in rename(old, new) }
                }
            } else {
                result = from.withUnsafeFileSystemRepresentation { old in
                    to.withUnsafeFileSystemRepresentation { new in renamex_np(old, new, UInt32(RENAME_EXCL)) }
                }
            }
            if result != 0 {
                let code = errno
                failure = .from(errno: code, at: code == EEXIST || code == ENOTEMPTY ? to : from)
            } else {
                coordinator.item(at: from, didMoveTo: to)
            }
        }
        if let failure { throw failure }
        if let coordinationError { throw .other(coordinationError.localizedDescription) }
    }

    /// Makes an empty folder. The folder that is to hold it must exist; a name that is taken is an error.
    public static func makeFolder(at url: URL) throws(FileChangeError) {
        var failure: FileChangeError?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            let result = target.withUnsafeFileSystemRepresentation { path in mkdir(path, 0o777) }     // less the umask
            if result != 0 {
                let code = errno
                failure = .from(errno: code, at: code == ENOENT ? target.deletingLastPathComponent() : target)
            }
        }
        if let failure { throw failure }
        if let coordinationError { throw .other(coordinationError.localizedDescription) }
    }

    /// Gives a disk another name (its own name, as Finder's Rename does for a disk). Where it is mounted is
    /// the system's business: a disk under /Volumes may be mounted under its new name afterwards.
    public static func renameVolume(_ url: URL, to name: String) throws(FileChangeError) {
        var target = url
        var values = URLResourceValues()
        values.volumeName = name
        do {
            try target.setResourceValues(values)
        } catch {
            throw .notPermitted(url)
        }
    }

    /// True when `destination` is `folder` itself or lies inside it: a folder cannot go there. Compared by
    /// the real paths, so a link into the folder does not hide it. A symbolic link holds nothing: when
    /// `folder` is one itself (the link is what is copied or moved, not the folder it leads to), nothing is
    /// inside it, and the link may go into the folder it leads to.
    public static func isInside(_ destination: URL, folder: URL) -> Bool {
        var info = stat()
        if folder.withUnsafeFileSystemRepresentation({ lstat($0, &info) }) == 0, info.st_mode & S_IFMT == S_IFLNK { return false }
        let inner = destination.resolvingSymlinksInPath().standardizedFileURL.path
        let outer = folder.resolvingSymlinksInPath().standardizedFileURL.path
        return inner == outer || inner.hasPrefix(outer.hasSuffix("/") ? outer : outer + "/")
    }

    /// Whether a name is taken in a folder, asked of the disk (so that case and Unicode form are compared
    /// the way that volume compares them).
    public static func exists(_ url: URL) -> Bool {
        var info = stat()
        return url.withUnsafeFileSystemRepresentation { path in lstat(path, &info) } == 0
    }

    /// True when both URLs name the same existing item (the same file on the same volume): a rename
    /// between them changes only how the name is written.
    static func isSameItem(_ a: URL, _ b: URL) -> Bool {
        var first = stat(), second = stat()
        guard a.withUnsafeFileSystemRepresentation({ lstat($0, &first) }) == 0,
              b.withUnsafeFileSystemRepresentation({ lstat($0, &second) }) == 0 else { return false }
        return first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    /// True when `a` and `b`, which name the same file, are two names it has (hard links) and not one name
    /// written two ways. A rename between two such names does nothing and reports that it worked, so for a
    /// move the second name is a name that is taken, like any other.
    static func areTwoNamesOfOneFile(_ a: URL, _ b: URL) -> Bool {
        var info = stat()
        guard a.withUnsafeFileSystemRepresentation({ lstat($0, &info) }) == 0, info.st_nlink > 1,
              info.st_mode & S_IFMT != S_IFDIR else { return false }
        // One name written two ways is in one folder; the same spelling in another folder is another name.
        guard isSameItem(a.deletingLastPathComponent(), b.deletingLastPathComponent()) else { return true }
        return a.lastPathComponent.caseInsensitiveCompare(b.lastPathComponent) != .orderedSame
    }
}
