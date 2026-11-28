import Darwin
import Foundation
import os

/// How a copy is going, and the way to stop it. One of these is shared between the thread that copies and
/// whoever shows the progress.
public final class CopyControl: Sendable {
    public struct Progress: Sendable, Equatable {
        /// Bytes of file contents copied so far, and the total found before the copy began. The total is 0
        /// for a copy that needs no reading (a clone on the same volume).
        public var bytesDone: Int64 = 0
        public var bytesTotal: Int64 = 0
        public var filesDone = 0
        public var filesTotal = 0
    }

    private struct State: Sendable {
        var progress = Progress()
        var isCancelled = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var progress: Progress { state.withLock { $0.progress } }
    public var isCancelled: Bool { state.withLock { $0.isCancelled } }

    /// Stops the copy at its next step. What was copied so far is removed; nothing appears at the
    /// destination.
    public func cancel() {
        state.withLock { $0.isCancelled = true }
    }

    func update(_ change: (inout Progress) -> Void) {
        // (The closure runs right here, on the caller's thread, under the lock.)
        state.withLockUnchecked { change(&$0.progress) }
    }
}

/// Copies files and folders the way Finder's copies behave, on top of `copyfile(3)`, the system's own
/// copier (the one Finder is built on): everything a file has comes along (dates, permissions, extended
/// attributes such as tags, access lists), symbolic links stay links, and on a volume that can clone
/// (APFS) a copy on the same volume takes no time and no space.
///
/// Two rules of Explorer's own on top of that:
///  - **Built aside, published whole.** The copy is made under a hidden name next to its destination and
///    takes its real name only when it is complete, in one step that refuses to replace anything. A copy
///    that fails or is stopped leaves nothing behind, and a half-made copy never shows under a real name.
///  - **Nothing is replaced.** A destination that exists is an error (`.nameTaken`); the caller decides
///    what happens then (another name, or the old item going to the Trash first).
///
/// The calls block while they copy: use them away from the main thread.
public enum CopyEngine {
    /// Copies `source` (a file, a link or a whole folder) to `destination`, which must not exist yet and
    /// whose folder must.
    public static func copy(_ source: URL, to destination: URL, control: CopyControl = CopyControl()) throws(FileChangeError) {
        let temporary = try copyAside(source, for: destination, control: control)
        try publish(temporary, as: destination)
    }

    /// The first half of a copy: the whole copy, made under a hidden name next to `destination`. Returns
    /// that item; the caller then publishes it (`publish`) or takes it away (`remove`). A copy that fails
    /// or is stopped leaves nothing.
    static func copyAside(_ source: URL, for destination: URL, control: CopyControl) throws(FileChangeError) -> URL {
        guard FileChanges.exists(source) else { throw .notFound(source) }
        guard !FileChanges.exists(destination) else { throw .nameTaken(destination) }
        let folder = destination.deletingLastPathComponent()
        guard FileChanges.exists(folder) else { throw .notFound(folder) }
        // A folder copied into itself would have no end.
        guard !FileChanges.isInside(folder, folder: source) else { throw .intoItself(source) }

        // A clone needs no reading, so there is nothing to count first.
        let clones = canClone(from: source, to: folder)
        if !clones {
            let totals = measure(source)
            // Finder's check before a copy: the item must fit on the disk it goes to. Nothing is written
            // when it does not.
            if let free = freeSpace(on: folder), totals.bytes > free { throw .notEnoughSpace(source) }
            control.update {
                $0.bytesTotal += totals.bytes
                $0.filesTotal += totals.files
            }
        }

        let temporary = folder.appendingPathComponent(".explorer-\(randomSuffix()).partial", isDirectory: source.hasDirectoryPath)
        let run = Run(control: control)
        var failure: FileChangeError?
        var coordinationError: NSError?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { readable in
            failure = run.copy(readable, to: temporary, cloning: clones)
        }
        if failure == nil, let coordinationError { failure = .other(coordinationError.localizedDescription) }
        if failure == nil, control.isCancelled { failure = .other(cancelledDescription) }
        if let failure {
            remove(temporary)
            throw failure
        }
        return temporary
    }

    /// The second half of a copy: the complete copy takes its real name, unless something took that name
    /// meanwhile (then the copy is taken away, and that is the error).
    static func publish(_ temporary: URL, as destination: URL) throws(FileChangeError) {
        // A locked item cannot be renamed, and the copy of a locked item is locked: the lock is taken off
        // for the renaming and put back on.
        let flags = fileFlags(of: temporary)
        let isLocked = flags & UInt32(UF_IMMUTABLE) != 0
        if isLocked { setFileFlags(flags & ~UInt32(UF_IMMUTABLE), on: temporary) }
        do throws(FileChangeError) {
            try FileChanges.move(temporary, to: destination)
        } catch {
            remove(temporary)
            throw error
        }
        if isLocked { setFileFlags(flags, on: destination) }
    }

    private static func fileFlags(of url: URL) -> UInt32 {
        var info = stat()
        guard url.withUnsafeFileSystemRepresentation({ lstat($0, &info) }) == 0 else { return 0 }
        return info.st_flags
    }

    private static func setFileFlags(_ flags: UInt32, on url: URL) {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = lchflags(path, flags)
        }
    }

    /// What `FileChangeError.other` says when a copy was stopped by `CopyControl.cancel()`.
    public static let cancelledDescription = "The copy was stopped."

    /// True when this error is a copy that was stopped, not one that failed.
    public static func wasCancelled(_ error: FileChangeError) -> Bool {
        error == .other(cancelledDescription)
    }

    // MARK: Before the copy

    /// How much there is to read: the sizes of every file under `url` (or of the file itself), and how
    /// many files. Files that live only in the cloud are counted by the size they will have; nothing is
    /// downloaded to find out.
    static func measure(_ url: URL) -> (bytes: Int64, files: Int) {
        DatalessFiles.withoutFetching {
            let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .totalFileSizeKey]
            func size(_ item: URL) -> (Int64, Int) {
                guard let values = try? item.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return (0, 0) }
                return (Int64(values.totalFileSize ?? values.fileSize ?? 0), 1)
            }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else {
                return size(url)
            }
            var bytes: Int64 = 0
            var files = 0
            for case let item as URL in walker {
                let (itemBytes, count) = size(item)
                bytes += itemBytes
                files += count
            }
            return (bytes, files)
        }
    }

    /// The room there is on the disk `folder` is on: what the system says can be had for something the
    /// user asked for (it counts what macOS can clear away by itself, as Finder's "available" does), or
    /// the plain free space where a disk has no such number. Nil when the disk does not say.
    static func freeSpace(on folder: URL) -> Int64? {
        var fresh = folder
        fresh.removeAllCachedResourceValues()
        guard let values = try? fresh.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else {
            return nil
        }
        let important = values.volumeAvailableCapacityForImportantUsage ?? 0
        // (A disk without the first number reports it as nothing: only the plain one can say "full".)
        guard let plain = values.volumeAvailableCapacity else { return important > 0 ? important : nil }
        return max(important, Int64(plain))
    }

    /// True when a copy from `source` into `folder` can be a clone: both on one volume, and that volume
    /// supports cloning.
    static func canClone(from source: URL, to folder: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.volumeIdentifierKey, .volumeSupportsFileCloningKey]
        guard let from = try? source.resourceValues(forKeys: keys), let to = try? folder.resourceValues(forKeys: keys),
              let fromVolume = from.volumeIdentifier, let toVolume = to.volumeIdentifier else { return false }
        return fromVolume.isEqual(toVolume) && to.volumeSupportsFileCloning == true
    }

    private static func randomSuffix() -> String {
        String(UInt32.random(in: 0...UInt32.max), radix: 16)
    }

    /// Takes away a copy that was not finished. Locked items inside it are unlocked first (a locked file
    /// is copied locked).
    static func remove(_ url: URL) {
        guard FileChanges.exists(url) else { return }
        unlock(url)
        try? FileManager.default.removeItem(at: url)
    }

    private static func unlock(_ url: URL) {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = lchflags(path, 0)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) else { return }
        for case let item as URL in walker {
            item.withUnsafeFileSystemRepresentation { path in
                guard let path else { return }
                _ = lchflags(path, 0)
            }
        }
    }

    // MARK: The copy itself

    /// One call of `copyfile`, with what its callback needs.
    private final class Run {
        let control: CopyControl
        /// The first error the copier reported, as `errno`.
        var errorNumber: Int32 = 0
        /// Bytes of the file being copied that were reported so far.
        var currentFileBytes: Int64 = 0

        init(control: CopyControl) {
            self.control = control
        }

        func copy(_ source: URL, to destination: URL, cloning: Bool) -> FileChangeError? {
            guard let state = copyfile_state_alloc() else { return .other("The copy could not be started.") }
            defer { copyfile_state_free(state) }
            let callback: copyfile_callback_t = { what, stage, state, _, _, context in
                // `errno` is read first: anything else may change it.
                let number = errno
                guard let context else { return COPYFILE_CONTINUE }
                return Unmanaged<Run>.fromOpaque(context).takeUnretainedValue().step(what, stage, state, number)
            }
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(self).toOpaque())
            // Everything the item has, folders with their contents, links as links, never onto something
            // that exists, holes in files kept as holes.
            var flags = COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW_SRC | COPYFILE_EXCL | COPYFILE_DATA_SPARSE
            if cloning { flags |= COPYFILE_CLONE }
            let result = source.withUnsafeFileSystemRepresentation { from in
                destination.withUnsafeFileSystemRepresentation { to in
                    copyfile(from, to, state, copyfile_flags_t(flags))
                }
            }
            if result == 0, !control.isCancelled { return nil }
            if control.isCancelled { return .other(CopyEngine.cancelledDescription) }
            let number = errorNumber != 0 ? errorNumber : errno
            return .from(errno: number, at: number == EEXIST ? destination : source)
        }

        func step(_ what: Int32, _ stage: Int32, _ state: copyfile_state_t?, _ number: Int32) -> Int32 {
            if control.isCancelled { return COPYFILE_QUIT }
            switch (what, stage) {
            case (COPYFILE_RECURSE_FILE, COPYFILE_START), (COPYFILE_COPY_DATA, COPYFILE_START):
                currentFileBytes = 0
            case (COPYFILE_COPY_DATA, COPYFILE_PROGRESS):
                var copied: off_t = 0
                if let state, copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 {
                    let more = Int64(copied) - currentFileBytes
                    currentFileBytes = Int64(copied)
                    if more > 0 { control.update { $0.bytesDone += more } }
                }
            case (COPYFILE_RECURSE_FILE, COPYFILE_FINISH):
                control.update { $0.filesDone += 1 }
            case (_, COPYFILE_ERR):
                // An extended attribute that could not be copied is no reason to give the file up.
                if what == COPYFILE_COPY_XATTR { return COPYFILE_CONTINUE }
                if errorNumber == 0 { errorNumber = number }
                return COPYFILE_QUIT
            default:
                break
            }
            return COPYFILE_CONTINUE
        }
    }
}
