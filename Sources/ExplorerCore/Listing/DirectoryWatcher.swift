import CoreServices
import Foundation
import os

/// Reports that a folder's contents changed, and where the folder is when it moves.
///
/// Two things watch the folder:
///  - the folder itself, held open for events only (`O_EVTONLY`, which does not keep its volume from being
///    ejected). The system says at once when an entry is added, removed or renamed, when the folder's own
///    attributes change, and when the folder is renamed, moved or deleted. It does not say which entry.
///  - an FSEvents stream on the folder's path, with file-level events. It names what changed, including
///    what the first cannot see: a file written in place, and changes to size, dates and tags.
///
/// FSEvents reports the whole tree below the folder; only the folder's direct children are passed on. The
/// rest is dropped while still in the system's own buffer, before anything is allocated for it. Measured on
/// this Mac: 10,000 events from files created in a subfolder took 0.26 ms in all to look at in an optimized
/// build; the test `aBusyTreeBelowTheChildrenIsNotReported` prints the figure for the build it runs in.
///
/// The folder is opened first and watched from then on; `.started` says that watching is in place, so a
/// client that reads the folder after it misses nothing. All events arrive on `queue`.
public final class DirectoryWatcher: Sendable {
    /// What the watcher reports.
    public enum Event: Sendable, Equatable {
        /// Watching is in place: every change from now on is reported. `url` is where the folder really is
        /// (symbolic links in the given URL resolved, the spelling the volume stores). `namesAreComplete`
        /// is false when changed entries cannot all be named (a network volume, where another computer's
        /// changes arrive only as `.entriesChanged`, or the event stream could not be started).
        /// Sent again when a folder that had become `.unavailable` is there again.
        case started(url: URL, namesAreComplete: Bool)
        /// These direct children (names on disk) were created, removed, renamed, written or had their
        /// attributes changed. Which of those is not said (the system's flags are only hints): look at each.
        case changed(Set<String>)
        /// An entry was added to the folder, removed from it or renamed in it. The names follow in
        /// `.changed` when `namesAreComplete`.
        case entriesChanged
        /// The folder's own attributes changed (permissions, for one): it may have become unreadable, or
        /// readable again.
        case attributesChanged
        /// Events were lost, or the system could not narrow a change down to names in this folder: read the
        /// whole folder again. (When it only lost track of what happened *below* one child, that child is
        /// named in `.changed` instead, and what is deeper is not reported at all.)
        case rescan
        /// The folder itself was renamed or moved, also when a folder above it was. Watching continues at
        /// the new place; everything in it has a new URL.
        case relocated(URL)
        /// The folder cannot be watched: it does not exist (any more), is not a folder, or may not be read.
        /// Its path stays watched; `.started` follows if a folder is there again.
        case unavailable(ListingFailure)
    }

    /// What the event stream has delivered so far, to measure the cost of watching a busy tree.
    public struct Statistics: Sendable, Equatable {
        /// Calls from the system, each with a batch of events.
        public var callbacks = 0
        /// Events in those batches, wherever in the tree they happened.
        public var events = 0
        /// The ones about a direct child of the folder (the only ones passed on).
        public var directChildren = 0
        /// The ones that say the system lost track of single changes somewhere (see `Event.rescan`).
        public var lostEvents = 0
        /// Time spent looking at the events, in nanoseconds.
        public var nanoseconds: UInt64 = 0
    }

    /// The folder to watch, as given.
    public let url: URL
    /// The queue events are delivered on.
    public let queue: DispatchSerialQueue

    private let core: WatcherCore
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private let counters = OSAllocatedUnfairLock(initialState: Statistics())

    /// - Parameters:
    ///   - queue: where `handler` is called. A client that keeps its own state on a serial queue passes
    ///     that queue. Left out, the watcher makes one.
    ///   - handler: called on `queue` for every event.
    public init(url: URL, queue: DispatchSerialQueue? = nil, handler: @escaping @Sendable (Event) -> Void) {
        let queue = queue ?? DispatchSerialQueue(label: "explorer.directory-watcher", qos: .userInitiated)
        self.url = url
        self.queue = queue
        core = WatcherCore(url: url, queue: queue, handler: handler, stopped: stopped, counters: counters)
    }

    deinit {
        stop()
    }

    /// Opens the folder (on a thread of its own: a volume that does not answer blocks nothing else) and
    /// starts watching. The first event is `.started` or `.unavailable`. A second call does nothing.
    public func start() {
        let core = self.core
        queue.async { core.assumeIsolated { $0.start() } }
    }

    /// Stops watching. No event is delivered after this returns when it is called on `queue`; called from
    /// another thread, an event being delivered at that moment still finishes.
    public func stop() {
        stopped.withLock { $0 = true }
        let core = self.core
        queue.async { core.assumeIsolated { $0.shutdown() } }
    }

    /// What the event stream has delivered since `start`. Safe to read from any thread.
    public var statistics: Statistics {
        counters.withLock { $0 }
    }
}

/// The watcher's state. An actor that runs on the watcher's queue: the dispatch source and the event stream
/// call back on that queue, and their handlers step straight into the actor with `assumeIsolated`, so
/// nothing here is touched from two threads and nothing waits.
actor WatcherCore {
    /// Seconds the event stream may hold events back to deliver them together. With "no defer" the first
    /// event after a quiet time comes at once (about 10 ms here) and later ones in steps of this length.
    static let latency: CFTimeInterval = 0.2

    nonisolated let queue: DispatchSerialQueue
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let handler: @Sendable (DirectoryWatcher.Event) -> Void
    private let stopped: OSAllocatedUnfairLock<Bool>
    private let counters: OSAllocatedUnfairLock<DirectoryWatcher.Statistics>
    /// The folder as the client named it, for failures about a path it has never been found at.
    private let given: URL
    private let givenPath: String

    private enum Phase {
        case idle
        /// The first attempt to open the folder is under way.
        case opening
        /// The folder is open and watched.
        case watching
        /// The folder could not be opened or is gone; its path is watched for it to appear.
        case waiting
        case stopped
    }
    private var phase = Phase.idle
    /// The folder's path: as given until it has been opened, then where the system says it is.
    private var rootPath: String
    private var descriptor: Int32 = -1
    private var source: (any DispatchSourceFileSystemObject)?
    private var stream: FSEventStreamRef?
    private var streamPath: String?
    /// Counts the streams made, so a late call from a replaced stream can be told apart.
    private var streamSerial = 0
    private var isLocal = true
    private var isOpening = false
    private var wantsAnotherTry = false
    private var lastFailure: ListingFailure?

    init(url: URL, queue: DispatchSerialQueue, handler: @escaping @Sendable (DirectoryWatcher.Event) -> Void,
         stopped: OSAllocatedUnfairLock<Bool>, counters: OSAllocatedUnfairLock<DirectoryWatcher.Statistics>) {
        self.queue = queue
        self.handler = handler
        self.stopped = stopped
        self.counters = counters
        given = url
        givenPath = FilePaths.path(of: url) ?? url.path
        rootPath = givenPath
    }

    func start() {
        guard phase == .idle else { return }
        phase = .opening
        beginOpening()
    }

    func shutdown() {
        guard phase != .stopped else { return }
        phase = .stopped
        closeSource()
        stopStream()
    }

    // MARK: Opening

    /// Opens the folder on a thread of its own, since opening can wait on a volume that does not answer.
    private func beginOpening() {
        guard phase == .opening || phase == .waiting else { return }
        if isOpening {
            wantsAnotherTry = true
            return
        }
        isOpening = true
        let path = rootPath
        let queue = self.queue
        let thread = Thread { [weak self] in
            let opened = OpenedFolder(path: path)
            queue.async { [weak self] in
                if let self {
                    self.assumeIsolated { $0.finishOpening(opened) }
                } else {
                    opened.close()
                }
            }
        }
        thread.name = "Explorer folder watch"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private func finishOpening(_ opened: OpenedFolder) {
        isOpening = false
        let tryAgain = wantsAnotherTry
        wantsAnotherTry = false
        guard phase == .opening || phase == .waiting else {
            opened.close()
            return
        }
        guard opened.error == 0 else {
            phase = .waiting
            // Watch the path all the same: the stream reports when a folder appears there or its
            // permissions change (both tried on macOS 27.0), and then it is opened again.
            ensureStream(on: rootPath)
            reportUnavailable(ListingFailure(errno: opened.error, url: failureURL))
            if tryAgain { beginOpening() }
            return
        }
        descriptor = opened.descriptor
        isLocal = opened.isLocal
        rootPath = opened.path
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: opened.descriptor,
            eventMask: [.write, .link, .extend, .attrib, .rename, .delete, .revoke], queue: queue)
        source.setEventHandler(handler: onQueue { $0.sourceFired() })
        // Registration is asynchronous; `.started` is reported only once the system has it.
        source.setRegistrationHandler(handler: onQueue { $0.sourceRegistered() })
        // The descriptor may be closed only when the source has let go of it.
        source.setCancelHandler(handler: Self.closing(opened.descriptor))
        self.source = source
        source.activate()
    }

    private func sourceRegistered() {
        guard phase == .opening || phase == .waiting, descriptor >= 0 else { return }
        // The folder may have moved or gone between being opened and being watched.
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_nlink > 0 else {
            folderGone()
            return
        }
        if let now = FilePaths.path(ofOpenFile: descriptor) { rootPath = now }
        ensureStream(on: rootPath)
        phase = .watching
        lastFailure = nil
        report(.started(url: currentURL, namesAreComplete: isLocal && stream != nil))
    }

    // MARK: The folder itself

    private func sourceFired() {
        guard phase == .watching, let source else { return }
        let what = source.data
        if what.contains(.delete) || what.contains(.revoke) {
            folderGone()
            return
        }
        if what.contains(.rename) {
            _ = revalidate()
            guard phase == .watching else { return }
        }
        if !what.isDisjoint(with: [.write, .link, .extend]) { report(.entriesChanged) }
        if what.contains(.attrib) { report(.attributesChanged) }
    }

    /// Looks at where the open folder is now: gone, moved, or where it was. Returns true when it moved
    /// (and `.relocated` has been reported).
    private func revalidate() -> Bool {
        guard phase == .watching, descriptor >= 0 else { return false }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_nlink > 0 else {
            folderGone()
            return false
        }
        guard let now = FilePaths.path(ofOpenFile: descriptor), now != rootPath else { return false }
        // Renamed or moved (or a folder above it was). The stream watches a path, so it starts again at
        // the new one; the open folder is the same folder and stays watched as it is.
        rootPath = now
        ensureStream(on: now)
        report(.relocated(currentURL))
        return true
    }

    private func folderGone() {
        closeSource()
        phase = .waiting
        reportUnavailable(.notFound(failureURL))
        // The stream stays on the path and says when something appears there. It may be there already
        // (a folder replaced by another of the same name), so look once now.
        beginOpening()
    }

    // MARK: The event stream

    fileprivate func streamEvents(serial: Int, names: Set<String>, rescan: Bool, rootChanged: Bool, rootTouched: Bool) {
        guard serial == streamSerial else { return }
        switch phase {
        case .watching:
            var rescan = rescan
            if rootChanged || rootTouched {
                let moved = revalidate()
                guard phase == .watching else { return }
                if rootTouched { report(.attributesChanged) }
                // Something happened to the path (the folder or one above it renamed, replaced, put back)
                // and the folder is where it was: nothing can be said about what that did to its contents.
                // (When it moved, a fresh listing follows the `.relocated` anyway.)
                if rootChanged, !moved { rescan = true }
            }
            if rescan { report(.rescan) }
            if !names.isEmpty { report(.changed(names)) }
        case .waiting:
            if rootChanged || rootTouched || rescan { beginOpening() }
        case .idle, .opening, .stopped:
            break
        }
    }

    private func ensureStream(on path: String) {
        if stream != nil, streamPath == path { return }
        stopStream()
        streamSerial += 1
        let context = StreamContext(core: self, root: path, serial: streamSerial, counters: counters)
        let pointer = Unmanaged.passRetained(context).toOpaque()
        // The stream owns the context from here: it calls `release` when it is deallocated.
        var info = FSEventStreamContext(version: 0, info: pointer, retain: nil, release: StreamContext.release,
                                        copyDescription: nil)
        // File events: single files are named, not just the folder they are in. No defer: the first event
        // after a quiet time is delivered at once. Watch root: a change to the path itself is reported
        // (the folder or one above it renamed, deleted, created).
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
            | kFSEventStreamCreateFlagWatchRoot)
        guard let created = FSEventStreamCreate(nil, StreamContext.callback, &info, [path] as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                                Self.latency, flags) else {
            Unmanaged<StreamContext>.fromOpaque(pointer).release()
            return
        }
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return
        }
        stream = created
        streamPath = path
    }

    private func stopStream() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        streamPath = nil
    }

    // MARK: Helpers

    private var currentURL: URL {
        FilePaths.url(rootPath, isDirectory: true)
    }

    /// The URL a failure names: the client's own while the folder is (still) where the client said.
    private var failureURL: URL {
        rootPath == givenPath ? given : currentURL
    }

    private func closeSource() {
        source?.cancel()
        source = nil
        descriptor = -1
    }

    private func report(_ event: DirectoryWatcher.Event) {
        guard phase != .stopped, !stopped.withLock({ $0 }) else { return }
        handler(event)
    }

    private func reportUnavailable(_ failure: ListingFailure) {
        guard failure != lastFailure else { return }
        lastFailure = failure
        report(.unavailable(failure))
    }

    /// A handler for a dispatch source: called on the queue, it steps into the actor. Made outside the
    /// actor's isolation on purpose, so the closure is not itself tied to the actor.
    private nonisolated func onQueue(_ body: @escaping @Sendable (isolated WatcherCore) -> Void) -> @Sendable () -> Void {
        { [weak self] in self?.assumeIsolated(body) }
    }

    private static func closing(_ descriptor: Int32) -> @Sendable () -> Void {
        { close(descriptor) }
    }
}

/// The result of trying to open a folder for watching. Made on a thread of its own.
private struct OpenedFolder: Sendable {
    var descriptor: Int32 = -1
    /// Where the folder really is, when it could be opened; the path tried otherwise.
    var path: String
    /// False for a network volume.
    var isLocal = true
    /// The system's error number when it could not be opened, else 0.
    var error: Int32 = 0

    init(path: String) {
        self.path = path
        let opened = open(path, O_EVTONLY | O_CLOEXEC)
        guard opened >= 0 else {
            error = errno
            return
        }
        var info = stat()
        guard fstat(opened, &info) == 0 else {
            error = errno
            Darwin.close(opened)
            return
        }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            error = ENOTDIR
            Darwin.close(opened)
            return
        }
        descriptor = opened
        if let real = FilePaths.path(ofOpenFile: opened) { self.path = real }
        var volume = statfs()
        if fstatfs(opened, &volume) == 0 { isLocal = volume.f_flags & UInt32(MNT_LOCAL) != 0 }
    }

    func close() {
        if descriptor >= 0 { Darwin.close(descriptor) }
    }
}

private struct WeakCore: Sendable {
    weak var core: WatcherCore?
}

/// What one event stream's callback needs. The stream keeps it alive; it only points weakly at the watcher,
/// so a callback that comes late finds nothing to call.
private final class StreamContext: Sendable {
    private let owner: WeakCore
    /// The watched path's bytes, without a trailing "/" (so the root folder "/" is empty).
    private let root: [UInt8]
    private let serial: Int
    private let counters: OSAllocatedUnfairLock<DirectoryWatcher.Statistics>

    /// Single events were merged into "everything below this path may have changed".
    private static let mustScan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)
    /// Events were dropped on the way: everything watched must be read again, whatever the path says.
    private static let dropped = FSEventStreamEventFlags(kFSEventStreamEventFlagUserDropped
        | kFSEventStreamEventFlagKernelDropped)
    private static let rootChanged = FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)
    private static let historyDone = FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone)

    init(core: WatcherCore, root: String, serial: Int, counters: OSAllocatedUnfairLock<DirectoryWatcher.Statistics>) {
        owner = WeakCore(core: core)
        self.root = WatchedPath.bytes(of: root)
        self.serial = serial
        self.counters = counters
    }

    static let release: CFAllocatorReleaseCallBack = { info in
        if let info { Unmanaged<StreamContext>.fromOpaque(info).release() }
    }

    static let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
        guard let info else { return }
        let context = Unmanaged<StreamContext>.fromOpaque(info).takeUnretainedValue()
        // Without the "use CF types" flag the paths are a C array of C strings.
        context.handle(count: count, paths: paths.assumingMemoryBound(to: UnsafePointer<CChar>.self), flags: flags)
    }

    /// Runs on the watcher's queue, outside the actor: sorts the batch into what concerns the folder,
    /// touching only the system's buffers for everything that does not.
    private func handle(count: Int, paths: UnsafePointer<UnsafePointer<CChar>>, flags: UnsafePointer<FSEventStreamEventFlags>) {
        let began = DispatchTime.now().uptimeNanoseconds
        var names = Set<String>()
        var direct = 0
        var losses = 0
        var rescan = false
        var rootChanged = false
        var rootTouched = false
        for index in 0..<count {
            let flag = flags[index]
            if flag & Self.dropped != 0 {
                losses += 1
                rescan = true
            } else if flag & Self.mustScan != 0 {
                // The system merged single events into "everything from this path down may have changed"
                // (it does that when a tree is very busy). What that means here depends on the path.
                losses += 1
                switch WatchedPath.place(of: paths[index], under: root) {
                case .root, .above:
                    rescan = true
                case .child(let name):
                    // Whatever happened below the child is not this folder's business, but a change to the
                    // child itself may be among what was merged: look at the child.
                    direct += 1
                    names.insert(name)
                case .below, .outside:
                    break
                }
            } else if flag & Self.rootChanged != 0 {
                rootChanged = true
            } else if flag & Self.historyDone == 0 {
                switch WatchedPath.place(of: paths[index], under: root) {
                case .root: rootTouched = true
                case .child(let name):
                    direct += 1
                    names.insert(name)
                case .above, .below, .outside: break
                }
            }
        }
        let spent = DispatchTime.now().uptimeNanoseconds - began
        let children = direct
        let merged = losses
        counters.withLock {
            $0.callbacks += 1
            $0.events += count
            $0.directChildren += children
            $0.lostEvents += merged
            $0.nanoseconds += spent
        }
        guard rescan || rootChanged || rootTouched || !names.isEmpty else { return }
        // Only values that may cross into the actor are captured, never the system's pointers.
        let serial = self.serial
        let changed = names
        let lost = rescan
        let moved = rootChanged
        let touched = rootTouched
        owner.core?.assumeIsolated {
            $0.streamEvents(serial: serial, names: changed, rescan: lost, rootChanged: moved, rootTouched: touched)
        }
    }
}

/// Where an event's path lies relative to the watched folder. FSEvents reports the whole tree below it;
/// this is the filter that lets only the folder's direct children through.
enum WatchedPath {
    enum Place: Equatable {
        /// The watched folder itself.
        case root
        /// A direct child, by its name on disk.
        case child(String)
        /// Deeper in the tree than a child.
        case below
        /// A folder the watched folder is inside of.
        case above
        /// Neither in the watched folder nor around it.
        case outside
    }

    /// A folder's path as the bytes to compare with, without a trailing "/" (so the root folder "/" is
    /// empty, and every path is the folder's bytes, then "/", then the rest).
    static func bytes(of folder: String) -> [UInt8] {
        var bytes = Array(folder.utf8)
        while bytes.last == UInt8(ascii: "/") { bytes.removeLast() }
        return bytes
    }

    /// Looks only at the bytes the system handed over; nothing is allocated unless the path is a direct
    /// child, whose name is then copied out.
    static func place(of path: UnsafePointer<CChar>, under root: [UInt8]) -> Place {
        root.withUnsafeBufferPointer { bytes -> Place in
            let count = bytes.count
            let slash = CChar(UInt8(ascii: "/"))
            if count > 0 {
                guard let base = bytes.baseAddress else { return .outside }
                let folder = UnsafeRawPointer(base).assumingMemoryBound(to: CChar.self)
                guard strncmp(path, folder, count) == 0 else {
                    // Not in the folder. It is around the folder when the folder's path goes on from it
                    // with a "/" ("/a" for "/a/b"; "/" for everything).
                    var length = strlen(path)
                    while length > 0, path[length - 1] == slash { length -= 1 }
                    let isAbove = length < count && strncmp(path, folder, length) == 0 && folder[length] == slash
                    return isAbove ? .above : .outside
                }
            }
            if path[count] == 0 { return .root }
            guard path[count] == slash else { return .outside }
            let rest = path + count + 1
            if rest[0] == 0 { return .root }
            guard let next = strchr(rest, Int32(slash)) else { return .child(String(cString: rest)) }
            // A slash further on: below a child, unless it only ends the child's own path (file events
            // name folders without one; were one to come, the folder is still the child).
            guard next[1] == 0 else { return .below }
            let length = UnsafePointer(next) - rest
            return .child(String(decoding: UnsafeRawBufferPointer(start: rest, count: length), as: UTF8.self))
        }
    }
}
