import Foundation
import os

/// Reads one folder's direct children, off the main thread.
///
/// Every item in the folder is delivered, hidden ones included (leaving them out is the item list's job),
/// in batches that start small and grow, so a view can paint the first rows while a large folder is still
/// being read. The read runs on a thread of its own: a volume that stops answering blocks that thread and
/// nothing else.
///
/// Items carry URLs under the folder's real path. The system's enumerator resolves symbolic links in the
/// path it is given (a folder asked for as `/var/…` is listed as `/private/var/…`) and refuses a folder that
/// is itself a symbolic link, so the lister resolves the folder first and lists that. Each item's URL is
/// made from its path's bytes (see `FileItemReader.item(reading:)`), the same way as for an item read alone.
public final class DirectoryLister: Sendable {
    /// The first batch holds this many items; each one after it twice as many, up to `largestBatch`.
    public static let firstBatch = 256
    /// No batch holds more items than this.
    public static let largestBatch = 8192
    /// A batch that is not full is still delivered once this much time has passed since the last one, so a
    /// slow volume shows what it has. (With every attribute read, this Mac lists a little over 1,000 items
    /// in that time; without the rule the wait between batches would grow with the batch size, to most of
    /// a second.)
    static let longestWait: TimeInterval = 0.1

    /// The folder to list, as given.
    public let url: URL

    private struct State: Sendable {
        var started = false
        var cancelled = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Held while a callback runs. `cancel()` passes through it, so that once `cancel()` has returned no
    /// callback is running or will run. Recursive, so a callback may itself call `cancel()`.
    private let delivering = NSRecursiveLock()

    /// A lister for the folder at `url`. Nothing is read until `start`.
    public init(url: URL) {
        self.url = url
    }

    /// Starts reading. Both closures are called on the lister's own thread: `onBatch` for each batch, in the
    /// order the system lists the items (no particular order), then `onFinish` once, with nil when the whole
    /// folder was read or with the reason it could not be. After `cancel()` neither is called again.
    /// A second call does nothing.
    public func start(onBatch: @escaping @Sendable ([FileItem]) -> Void,
                      onFinish: @escaping @Sendable (ListingFailure?) -> Void) {
        let isFirst = state.withLock { state -> Bool in
            if state.started { return false }
            state.started = true
            return true
        }
        guard isFirst else { return }
        let thread = Thread { [self] in
            let failure = Self.list(url, isCancelled: { self.isCancelled }, onBatch: { batch in
                self.deliver { onBatch(batch) }
            })
            deliver { onFinish(failure) }
        }
        thread.name = "Explorer folder listing"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Stops the read. Safe to call at any time, from any thread, more than once. When it returns, no
    /// callback is running and none will be called. (A read stuck on a volume that does not answer stays
    /// stuck on its own thread until the system gives up; nothing waits for it.)
    public func cancel() {
        state.withLock { $0.cancelled = true }
        delivering.lock()
        delivering.unlock()
    }

    /// True once `cancel` has been called.
    public var isCancelled: Bool {
        state.withLock { $0.cancelled }
    }

    private func deliver(_ call: () -> Void) {
        delivering.lock()
        defer { delivering.unlock() }
        guard !isCancelled else { return }
        call()
    }

    /// The read itself, on the calling thread: lists `url`, handing over batches as they fill, and returns
    /// nil when it reached the end or was cancelled, or the reason the folder could not be read. Blocks
    /// while the disk works, so never call it on the main thread.
    public static func list(_ url: URL, isCancelled: () -> Bool, onBatch: ([FileItem]) -> Void) -> ListingFailure? {
        list(url, batches: Batches(), isCancelled: isCancelled, onBatch: onBatch)
    }

    /// How a listing is cut into batches. The lister always uses the values given here; tests pass others
    /// to see the rule at work on a small folder.
    struct Batches {
        var first = DirectoryLister.firstBatch
        var largest = DirectoryLister.largestBatch
        var longestWait = DirectoryLister.longestWait
    }

    static func list(_ url: URL, batches: Batches, isCancelled: () -> Bool,
                     onBatch: ([FileItem]) -> Void) -> ListingFailure? {
        let folder: URL
        switch open(url) {
        case .success(let real): folder = real
        case .failure(let failure): return failure
        }
        // From here on nothing may be downloaded: the children are only looked at.
        return DatalessFiles.withoutFetching {
            enumerate(folder, asked: url, batches: batches, isCancelled: isCancelled, onBatch: onBatch)
        }
    }

    /// Checks that `url` is a folder that can be read and returns where it really is.
    ///
    /// Opening it gives the system's own error number for the failure cases. Reading its first entry, with
    /// the thread's download setting still as the process has it, is what makes a cloud folder that has not
    /// been fetched yet arrive: going into a folder is asking for its list (TN3150: listing a dataless
    /// folder fetches it), while everything after this runs with fetching switched off.
    private static func open(_ url: URL) -> Result<URL, ListingFailure> {
        guard let path = FilePaths.path(of: url) else { return .failure(.notFound(url)) }
        let descriptor = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return .failure(ListingFailure(errno: errno, url: url)) }
        let real = FilePaths.path(ofOpenFile: descriptor) ?? path
        guard let stream = fdopendir(descriptor) else {
            let code = errno
            close(descriptor)
            return .failure(ListingFailure(errno: code, url: url))
        }
        errno = 0
        let first = readdir(stream)
        let code = errno
        closedir(stream)    // closes the descriptor too
        if first == nil, code != 0 { return .failure(ListingFailure(errno: code, url: url)) }
        return .success(FilePaths.url(real, isDirectory: true))
    }

    private static func enumerate(_ folder: URL, asked: URL, batches: Batches, isCancelled: () -> Bool,
                                  onBatch: ([FileItem]) -> Void) -> ListingFailure? {
        let folderPath = folder.path
        var failure: ListingFailure?
        // Hidden items are wanted, so no `.skipsHiddenFiles`. Children are never entered; a package given as
        // the folder itself is listed like any folder (checked: both options leave that alone).
        let options: FileManager.DirectoryEnumerationOptions = [.skipsSubdirectoryDescendants, .skipsPackageDescendants]
        let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: FileItemReader.listingKeys, options: options,
            errorHandler: { url, error in
                // An error for the folder itself ends the listing; one for a child only loses that child
                // (it was removed while the folder was being read, and the watcher reports that).
                if url.path == folderPath { failure = ListingFailure(error: error, url: asked) }
                return true
            })
        guard let enumerator else { return .other("The folder could not be read.") }

        // Asks the system only for what the fetched facts do not already tell (see `FolderReader`).
        var reader = FileItemReader.FolderReader(folder: folder)
        var batch: [FileItem] = []
        var limit = max(batches.first, 1)
        var lastDelivery = DispatchTime.now().uptimeNanoseconds
        let waitNanoseconds = batches.longestWait.isFinite ? UInt64(batches.longestWait * 1_000_000_000) : UInt64.max
        var reachedEnd = false
        while !reachedEnd {
            if isCancelled() { return nil }
            // The enumerator hands out autoreleased objects, and this thread has no pool of its own.
            autoreleasepool {
                for _ in 0..<64 {
                    guard let next = enumerator.nextObject() else {
                        reachedEnd = true
                        return
                    }
                    // An item that cannot be read was removed while the folder was being read.
                    guard let url = next as? URL, let item = try? reader.item(reading: url) else { continue }
                    batch.append(item)
                    if batch.count >= limit {
                        onBatch(batch)
                        batch = []
                        limit = min(limit * 2, max(batches.largest, limit))
                        lastDelivery = DispatchTime.now().uptimeNanoseconds
                    }
                }
            }
            if !batch.isEmpty, DispatchTime.now().uptimeNanoseconds - lastDelivery >= waitNanoseconds {
                if isCancelled() { return nil }
                onBatch(batch)
                batch = []
                lastDelivery = DispatchTime.now().uptimeNanoseconds
            }
        }
        if let failure { return failure }
        if isCancelled() { return nil }
        if !batch.isEmpty { onBatch(batch) }
        return nil
    }
}
