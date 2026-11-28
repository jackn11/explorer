import Darwin
import Foundation

/// A move to another disk: what a rename cannot do (it fails with `EXDEV`).
///
/// The item is copied (made under a hidden name in the folder it goes to, `CopyEngine.copyAside`), the disk
/// it went to is made to write everything out, the original is checked to be exactly as it was before the
/// copy began, and only then does the copy take its name and the original go. Anything that is not as it
/// should be keeps the original where it was:
///  - the original, or something inside it, is locked, or cannot be removed from where it is: nothing is
///    copied (`locked`, `notPermitted`);
///  - it changed while it was being copied: the copy is taken away (`changedWhileMoving`);
///  - the copy failed or was stopped: nothing is left of it (as for any copy).
///
/// The calls block while they copy: use them away from the main thread.
public enum CrossVolumeMove {
    /// True when `item` and `folder` are on one volume, so that a rename moves the item between them.
    /// When either cannot be looked at, true: the rename then says what is wrong.
    public static func isSameVolume(_ item: URL, _ folder: URL) -> Bool {
        var itemInfo = stat()
        var folderInfo = stat()
        guard item.withUnsafeFileSystemRepresentation({ lstat($0, &itemInfo) }) == 0,
              folder.withUnsafeFileSystemRepresentation({ stat($0, &folderInfo) }) == 0 else { return true }
        return itemInfo.st_dev == folderInfo.st_dev
    }

    /// Moves `source` to `destination` on another volume. `destination` must not exist; its folder must.
    /// `afterCopy` runs once the copy is complete and before the original is checked (tests change the
    /// original there).
    public static func move(_ source: URL, to destination: URL, control: CopyControl = CopyControl(),
                            afterCopy: (() -> Void)? = nil) throws(FileChangeError) {
        guard FileChanges.exists(source) else { throw .notFound(source) }
        try checkRemovable(source)
        let before = snapshot(source)
        let temporary = try CopyEngine.copyAside(source, for: destination, control: control)
        afterCopy?()
        // Everything copied is on the disk before the original goes: a stick pulled out right after the
        // move loses nothing.
        destination.deletingLastPathComponent().withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = sync_volume_np(path, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT)
        }
        if control.isCancelled {
            CopyEngine.remove(temporary)
            throw .other(CopyEngine.cancelledDescription)
        }
        guard snapshot(source) == before else {
            CopyEngine.remove(temporary)
            throw .changedWhileMoving(source)
        }
        try CopyEngine.publish(temporary, as: destination)
        do throws(FileChangeError) {
            try remove(source)
        } catch {
            throw .sourceNotRemoved(source)
        }
    }

    // MARK: Before

    /// Refuses, before anything is copied, an item that could not be removed afterwards: one that is
    /// locked or holds a locked item, one in a folder that may not be changed, one holding a folder whose
    /// contents may not be removed.
    static func checkRemovable(_ source: URL) throws(FileChangeError) {
        let parent = source.deletingLastPathComponent()
        guard parent.withUnsafeFileSystemRepresentation({ access($0, W_OK) }) == 0 else { throw .notPermitted(source) }
        let locks = UInt32(UF_IMMUTABLE) | UInt32(SF_IMMUTABLE) | UInt32(UF_APPEND) | UInt32(SF_APPEND)
        var refusal: FileChangeError?
        DatalessFiles.withoutFetching {
            for (url, info) in entries(of: source) {
                if info.st_flags & locks != 0 {
                    refusal = .locked(url)
                    return
                }
                if info.st_mode & S_IFMT == S_IFDIR,
                   url.withUnsafeFileSystemRepresentation({ access($0, W_OK) }) != 0 {
                    refusal = .notPermitted(url)
                    return
                }
            }
        }
        if let refusal { throw refusal }
    }

    // MARK: The original, before and after

    /// What a file or a folder tree is made of, as far as telling a change goes: for every entry (by its
    /// path inside the item), its file number, kind, size and modification time.
    struct Snapshot: Equatable {
        struct Facts: Equatable {
            var file: UInt64
            var kind: UInt16
            var size: Int64
            var modified: Int
            var modifiedNanoseconds: Int
        }
        var entries: [String: Facts] = [:]
    }

    /// Read without fetching anything that is only in the cloud.
    static func snapshot(_ source: URL) -> Snapshot {
        DatalessFiles.withoutFetching {
            var result = Snapshot()
            let base = source.path
            for (url, info) in entries(of: source) {
                let path = url.path
                let relative = path == base ? "" : String(path.dropFirst(base.count))
                result.entries[relative] = Snapshot.Facts(file: UInt64(info.st_ino), kind: UInt16(info.st_mode & S_IFMT),
                                                         size: Int64(info.st_size), modified: info.st_mtimespec.tv_sec,
                                                         modifiedNanoseconds: info.st_mtimespec.tv_nsec)
            }
            return result
        }
    }

    /// The item itself and, for a folder, everything inside it (links are not followed), each with what
    /// `lstat` says of it.
    private static func entries(of source: URL) -> [(URL, stat)] {
        var result: [(URL, stat)] = []
        func add(_ url: URL) {
            var info = stat()
            guard url.withUnsafeFileSystemRepresentation({ lstat($0, &info) }) == 0 else { return }
            result.append((url, info))
        }
        add(source)
        guard let first = result.first, first.1.st_mode & S_IFMT == S_IFDIR,
              let walker = FileManager.default.enumerator(at: source, includingPropertiesForKeys: nil, options: [],
                                                          errorHandler: { _, _ in true }) else { return result }
        for case let url as URL in walker { add(url) }
        return result
    }

    // MARK: After

    /// Removes the original, coordinated with other programs that present it.
    static func remove(_ url: URL) throws(FileChangeError) {
        var failure: FileChangeError?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { target in
            do {
                try FileManager.default.removeItem(at: target)
            } catch {
                failure = .notPermitted(url)
            }
        }
        if let failure { throw failure }
        if let coordinationError { throw .other(coordinationError.localizedDescription) }
    }
}
